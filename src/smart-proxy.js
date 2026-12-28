'use strict';

// GitHub Smart Proxy
// A loopback-only HTTP proxy + PAC server for GitHub domains.
//
// It selects currently reachable IPs, fails over when a tunnel fails, and
// falls back to direct system DNS. TLS stays end-to-end between the browser
// and GitHub: after CONNECT this process only tunnels encrypted bytes.
// No third-party dependencies. Requires Node.js 18+.

const http = require('http');
const https = require('https');
const net = require('net');
const dns = require('dns');
const fs = require('fs');
const path = require('path');
const {
  VERSION,
  DEFAULT_PORT,
  USER_AGENT,
  isGitHubHost,
  classify,
  orderCandidates,
  parseConnectTarget,
  buildPac
} = require('./lib');

const LISTEN_HOST = '127.0.0.1';
const STATE_DIR = process.env.GITHUB_SMART_PROXY_STATE ||
  path.join(process.env.LOCALAPPDATA || path.join(__dirname, '.state'), 'GitHubSmartProxy');
const LOG_FILE = path.join(STATE_DIR, 'proxy.log');
const MAX_LOG_BYTES = 512 * 1024;
const POSITIVE_TTL_MS = Number(process.env.GITHUB_SMART_PROXY_TTL_MS || 90000);
const NEGATIVE_TTL_MS = 15000;
const BAD_IP_MS = 30000;
const PROBE_TIMEOUT_MS = 2200;
const CONNECT_TIMEOUT_MS = 2200;
const PROBE_CONCURRENCY = 3;

const routes = new Map();
const routeInflight = new Map();
const badIps = new Map();
const stats = { startedAt: Date.now(), tunnels: 0, byHost: {}, noRoute: 0 };
let logWrites = 0;

function resolvePort() {
  const args = process.argv.slice(2);
  const fromArgs = [];
  for (let i = 0; i < args.length; i += 1) {
    if (args[i] === '--port' && args[i + 1]) fromArgs.push(args[i + 1]);
    if (args[i].startsWith('--port=')) fromArgs.push(args[i].slice('--port='.length));
  }
  for (const candidate of fromArgs.concat([process.env.GITHUB_SMART_PROXY_PORT])) {
    const value = Number(candidate);
    if (Number.isInteger(value) && value > 0 && value < 65536) return value;
  }
  return DEFAULT_PORT;
}

const PORT = resolvePort();

function ensureStateDir() {
  fs.mkdirSync(STATE_DIR, { recursive: true });
}

function log(message) {
  try {
    ensureStateDir();
    if (logWrites++ % 20 === 0) {
      try {
        const size = fs.statSync(LOG_FILE).size;
        if (size > MAX_LOG_BYTES) {
          const old = LOG_FILE + '.1';
          if (fs.existsSync(old)) fs.unlinkSync(old);
          fs.renameSync(LOG_FILE, old);
        }
      } catch (_) { /* first log or rotation race */ }
    }
    fs.appendFileSync(LOG_FILE, '[' + new Date().toISOString() + '] ' + message + '\n');
  } catch (_) { /* logging must never take the proxy down */ }
}

function resolveSystem(host, timeoutMs) {
  return new Promise((resolve) => {
    let done = false;
    const finish = (value) => {
      if (done) return;
      done = true;
      clearTimeout(timer);
      resolve(value);
    };
    const timer = setTimeout(() => finish([]), timeoutMs || 900);
    dns.resolve4(host, (err, addresses) => {
      if (err || !Array.isArray(addresses)) return finish([]);
      finish(addresses.filter((ip) => net.isIPv4(ip)));
    });
  });
}

function probeIp(host, ip, cfg) {
  return new Promise((resolve) => {
    let finished = false;
    let timer = null;
    let req = null;
    let bytes = 0;
    const chunks = [];
    const started = Date.now();
    const finish = (value) => {
      if (finished) return;
      finished = true;
      if (timer) clearTimeout(timer);
      if (req) {
        try { req.destroy(); } catch (_) { /* ignore */ }
      }
      resolve(value);
    };

    try {
      req = https.request({
        hostname: host,
        port: 443,
        path: cfg.path,
        method: 'GET',
        servername: host,
        agent: false,
        rejectUnauthorized: true,
        family: 4,
        lookup: (hostname, options, cb) => {
          if (options && options.all) return cb(null, [{ address: ip, family: 4 }]);
          return cb(null, ip, 4);
        },
        headers: {
          'User-Agent': USER_AGENT,
          'Accept': '*/*',
          'Accept-Encoding': 'identity',
          'Connection': 'close'
        }
      }, (res) => {
        const status = res.statusCode;
        if (cfg.headersOnly) {
          finish(cfg.ok.includes(status) ? { ip, status, ms: Date.now() - started, bytes: 0 } : null);
          return;
        }
        res.on('data', (chunk) => {
          bytes += chunk.length;
          if (bytes > 2 * 1024 * 1024) return finish(null);
          if (cfg.bodyMust && bytes <= 256 * 1024) chunks.push(chunk);
        });
        res.on('end', () => {
          if (!cfg.ok.includes(status)) return finish(null);
          if (cfg.minBytes && bytes < cfg.minBytes) return finish(null);
          if (cfg.bodyMust) {
            const text = Buffer.concat(chunks).toString('utf8');
            if (!text.includes(cfg.bodyMust)) return finish(null);
          }
          finish({ ip, status, ms: Date.now() - started, bytes });
        });
        res.on('aborted', () => finish(null));
        res.on('error', () => finish(null));
      });
    } catch (_) {
      resolve(null);
      return;
    }

    timer = setTimeout(() => finish(null), cfg.timeout || PROBE_TIMEOUT_MS);
    req.on('error', () => finish(null));
    req.end();
  });
}

async function getCandidates(host, cfg) {
  const systemIps = await resolveSystem(host, 900);
  const badForHost = new Map();
  const prefix = host + '|';
  for (const [key, until] of badIps.entries()) {
    if (key.startsWith(prefix)) badForHost.set(key.slice(prefix.length), until);
  }
  return orderCandidates(systemIps, cfg, badForHost, Date.now());
}

async function chooseHealthy(host, cfg) {
  const candidates = await getCandidates(host, cfg);
  if (candidates.length === 0) return null;
  return new Promise((resolve) => {
    let next = 0;
    let active = 0;
    let done = false;
    const launch = () => {
      while (!done && active < PROBE_CONCURRENCY && next < candidates.length) {
        const ip = candidates[next++];
        active += 1;
        probeIp(host, ip, cfg).then((result) => {
          active -= 1;
          if (done) return;
          if (result) {
            done = true;
            resolve(result);
            return;
          }
          if (active === 0 && next >= candidates.length) {
            done = true;
            resolve(null);
            return;
          }
          launch();
        }).catch(() => {
          active -= 1;
          if (!done && active === 0 && next >= candidates.length) {
            done = true;
            resolve(null);
          }
        });
      }
    };
    launch();
  });
}

async function getRoute(host) {
  const now = Date.now();
  const cached = routes.get(host);
  if (cached && cached.expires > now) return cached;

  // Browser pages open many parallel connections; coalesce concurrent route
  // lookups so one hostname is probed only once at a time.
  if (routeInflight.has(host)) return routeInflight.get(host);
  const pending = computeRoute(host);
  routeInflight.set(host, pending);
  try {
    return await pending;
  } finally {
    if (routeInflight.get(host) === pending) routeInflight.delete(host);
  }
}

async function computeRoute(host) {
  const now = Date.now();
  const cfg = classify(host);
  if (!cfg) {
    const miss = { ip: null, healthy: false, expires: now + NEGATIVE_TTL_MS };
    routes.set(host, miss);
    return miss;
  }

  const result = await chooseHealthy(host, cfg);
  let entry;
  if (result) {
    entry = {
      ip: result.ip,
      healthy: true,
      status: result.status,
      ms: result.ms,
      expires: Date.now() + POSITIVE_TTL_MS
    };
    log('route ' + host + ' -> ' + result.ip + ' (HTTP ' + result.status + ', ' + result.ms + ' ms)');
  } else {
    entry = { ip: null, healthy: false, expires: Date.now() + NEGATIVE_TTL_MS };
    log('route ' + host + ' -> no healthy pinned IP; direct fallback');
  }
  routes.set(host, entry);
  return entry;
}

function connectTcp(ip, port, timeoutMs) {
  return new Promise((resolve) => {
    let done = false;
    const socket = net.connect({ host: ip, port });
    const finish = (value) => {
      if (done) return;
      done = true;
      clearTimeout(timer);
      if (!value) {
        try { socket.destroy(); } catch (_) { /* ignore */ }
      }
      resolve(value);
    };
    const timer = setTimeout(() => finish(null), timeoutMs);
    socket.once('connect', () => finish(socket));
    socket.once('error', () => finish(null));
  });
}

async function fallbackDirect(host, port) {
  const ips = await resolveSystem(host, 1200);
  for (const ip of ips) {
    const socket = await connectTcp(ip, port, CONNECT_TIMEOUT_MS);
    if (socket) return socket;
  }
  return null;
}

function statusObject() {
  const now = Date.now();
  const routeList = [];
  for (const [host, entry] of routes.entries()) {
    routeList.push({
      host,
      ip: entry.ip,
      healthy: entry.healthy,
      status: entry.status || null,
      probeMs: entry.ms || null,
      expiresInMs: Math.max(0, entry.expires - now)
    });
  }
  routeList.sort((a, b) => a.host.localeCompare(b.host));
  return {
    ok: true,
    version: VERSION,
    pid: process.pid,
    port: PORT,
    uptimeSeconds: Math.round((now - stats.startedAt) / 1000),
    tunnels: stats.tunnels,
    byHost: stats.byHost,
    noRoute: stats.noRoute,
    routes: routeList
  };
}

const server = http.createServer((req, res) => {
  if (req.url === '/proxy.pac') {
    const pac = buildPac(PORT);
    res.writeHead(200, {
      'Content-Type': 'application/x-ns-proxy-autoconfig; charset=utf-8',
      'Cache-Control': 'no-store',
      'Content-Length': Buffer.byteLength(pac)
    });
    res.end(pac);
    return;
  }
  if (req.url === '/status') {
    const body = JSON.stringify(statusObject(), null, 2);
    res.writeHead(200, {
      'Content-Type': 'application/json; charset=utf-8',
      'Cache-Control': 'no-store',
      'Content-Length': Buffer.byteLength(body)
    });
    res.end(body);
    return;
  }
  // Browsers with HSTS normally use HTTPS directly. If a plain HTTP proxy
  // request arrives for a GitHub host, upgrade it instead of forwarding in
  // clear text.
  if (typeof req.url === 'string' && req.url.startsWith('http://')) {
    try {
      const target = new URL(req.url);
      if (isGitHubHost(target.hostname)) {
        res.writeHead(301, { Location: 'https://' + target.host + target.pathname + target.search });
        res.end();
        return;
      }
    } catch (_) { /* fall through */ }
  }
  res.writeHead(404, { 'Content-Type': 'text/plain; charset=utf-8' });
  res.end('GitHub Smart Proxy: local PAC/status endpoint only.\n');
});

server.on('connect', (req, clientSocket, head) => {
  clientSocket.on('error', () => {});
  (async () => {
    const target = parseConnectTarget(req.url);
    const host = target.host;
    const port = target.port;

    if (!isGitHubHost(host) || port !== 443) {
      log('reject CONNECT ' + host + ':' + port);
      clientSocket.write('HTTP/1.1 403 Forbidden\r\nConnection: close\r\n\r\n');
      clientSocket.destroy();
      return;
    }

    let entry = await getRoute(host);
    let remote = null;
    let chosenLabel = null;

    if (entry.ip) {
      remote = await connectTcp(entry.ip, 443, CONNECT_TIMEOUT_MS);
      if (remote) {
        chosenLabel = entry.ip;
      } else {
        badIps.set(host + '|' + entry.ip, Date.now() + BAD_IP_MS);
        routes.delete(host);
        log('tcp connect failed for ' + host + ' via ' + entry.ip + '; re-probing');
        entry = await getRoute(host);
        if (entry.ip) {
          remote = await connectTcp(entry.ip, 443, CONNECT_TIMEOUT_MS);
          if (remote) chosenLabel = entry.ip;
          else badIps.set(host + '|' + entry.ip, Date.now() + BAD_IP_MS);
        }
      }
    }

    if (!remote) {
      remote = await fallbackDirect(host, 443);
      if (remote) chosenLabel = 'direct';
    }
    if (!remote) {
      stats.noRoute += 1;
      log('502 ' + host + ':443 (no route)');
      clientSocket.write('HTTP/1.1 502 Bad Gateway\r\nConnection: close\r\n\r\n');
      clientSocket.destroy();
      return;
    }

    stats.tunnels += 1;
    stats.byHost[host] = (stats.byHost[host] || 0) + 1;
    if (chosenLabel === 'direct') log('tunnel ' + host + ' via direct fallback');

    remote.on('error', () => { try { clientSocket.destroy(); } catch (_) {} });
    clientSocket.on('error', () => { try { remote.destroy(); } catch (_) {} });
    remote.on('close', () => { try { clientSocket.destroy(); } catch (_) {} });
    clientSocket.on('close', () => { try { remote.destroy(); } catch (_) {} });

    clientSocket.write('HTTP/1.1 200 Connection Established\r\n\r\n');
    if (head && head.length) remote.write(head);
    remote.pipe(clientSocket);
    clientSocket.pipe(remote);
  })().catch((err) => {
    log('connect handler error: ' + (err && err.message ? err.message : String(err)));
    try { clientSocket.write('HTTP/1.1 502 Bad Gateway\r\nConnection: close\r\n\r\n'); } catch (_) {}
    try { clientSocket.destroy(); } catch (_) {}
  });
});

server.on('error', (err) => {
  log('server error: ' + (err.code || err.message));
  if (err.code === 'EADDRINUSE') process.exit(0);
  process.exit(1);
});

process.on('uncaughtException', (err) => {
  log('uncaughtException: ' + (err && err.stack ? err.stack : String(err)));
});
process.on('unhandledRejection', (err) => {
  log('unhandledRejection: ' + (err && err.stack ? err.stack : String(err)));
});

function shutdown() {
  log('stopping pid=' + process.pid);
  try { server.close(() => process.exit(0)); } catch (_) { process.exit(0); }
  setTimeout(() => process.exit(0), 700).unref();
}
process.on('SIGTERM', shutdown);
process.on('SIGINT', shutdown);

ensureStateDir();
server.listen(PORT, LISTEN_HOST, () => {
  log('started pid=' + process.pid + ' version=' + VERSION + ' listening on http://' + LISTEN_HOST + ':' + PORT);
  console.log('[github-smart-proxy] v' + VERSION + ' listening on http://' + LISTEN_HOST + ':' + PORT);
});
