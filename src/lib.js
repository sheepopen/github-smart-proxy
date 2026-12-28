'use strict';

// Pure routing policy for GitHub Smart Proxy. Kept dependency-free so the
// rules can be unit-tested without opening network connections or sockets.

const net = require('net');

const VERSION = '0.1.0';
const DEFAULT_PORT = 17890;
const USER_AGENT = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/159.0.0.0 Safari/537.36 Edg/159.0.0.0';

// Domains handled by the loopback proxy. Everything else is returned as
// DIRECT by the PAC script and never enters this process.
const GITHUB_DOMAINS = [
  'github.com',
  'githubusercontent.com',
  'githubassets.com',
  'github.io',
  'octocaptcha.com'
];

// Candidate addresses are bootstrap hints only. Every address is validated
// live over HTTPS with certificate verification before it is used.
const WEB_POOL = [
  '57.155.223.240', '20.27.177.113', '20.205.243.166', '20.29.134.23',
  '20.6.7.17', '140.82.112.3', '140.82.114.3', '20.200.245.247',
  '20.87.245.0', '20.247.166.64', '20.201.28.151', '140.82.113.3',
  '140.82.116.3'
];
const CODELOAD_POOL = ['57.155.223.241', '20.205.243.165'].concat(WEB_POOL);
const FASTLY_133 = ['185.199.110.133', '185.199.109.133', '185.199.111.133', '185.199.108.133'];
const ASSETS_215 = ['185.199.110.215', '185.199.109.215', '185.199.111.215', '185.199.108.215'];
const PAGES_153 = ['185.199.110.153', '185.199.109.153', '185.199.111.153', '185.199.108.153'];
const OCTO_POOL = ['20.169.109.160', '172.182.252.133', '4.236.95.112'];

function isGitHubHost(host) {
  const h = String(host || '').toLowerCase();
  return GITHUB_DOMAINS.some((domain) => h === domain || h.endsWith('.' + domain));
}

function classify(host) {
  const h = String(host || '').toLowerCase();
  if (h === 'github.com') {
    return { pool: WEB_POOL, path: '/login', ok: [200], bodyMust: 'Sign in to GitHub', timeout: 2200 };
  }
  if (h === 'www.github.com' || h === 'gist.github.com') {
    return { pool: WEB_POOL, path: '/robots.txt', ok: [200, 301, 302, 404], timeout: 1800 };
  }
  if (h === 'api.github.com') {
    return { pool: WEB_POOL, sysFirst: true, path: '/', ok: [200], timeout: 1800 };
  }
  if (h === 'codeload.github.com') {
    return { pool: CODELOAD_POOL, sysFirst: true, path: '/', ok: [200, 301, 302], headersOnly: true, timeout: 1800 };
  }
  if (h === 'raw.githubusercontent.com') {
    return { pool: FASTLY_133, path: '/github/gitignore/main/Node.gitignore', ok: [200], minBytes: 10, timeout: 1600 };
  }
  if (h === 'avatars.githubusercontent.com') {
    return { pool: FASTLY_133, path: '/u/9919?v=4', ok: [200], minBytes: 1000, timeout: 1600 };
  }
  if (h === 'objects.githubusercontent.com') {
    return { pool: FASTLY_133, path: '/', ok: [404], timeout: 1600 };
  }
  if (h === 'user-images.githubusercontent.com') {
    return { pool: FASTLY_133, path: '/', ok: [403, 404], timeout: 1600 };
  }
  if (h === 'github.githubassets.com') {
    return { pool: ASSETS_215, path: '/favicons/favicon.svg', ok: [200], minBytes: 100, timeout: 1600 };
  }
  if (h === 'octocaptcha.com' || h.endsWith('.octocaptcha.com')) {
    return { pool: OCTO_POOL, path: '/', ok: [200, 301, 302, 403, 404], timeout: 1600 };
  }
  if (h.endsWith('.github.com')) {
    return { pool: WEB_POOL, path: '/robots.txt', ok: [200, 301, 302, 403, 404], timeout: 1800 };
  }
  if (h === 'github.io' || h.endsWith('.github.io')) {
    return { pool: PAGES_153, path: '/', ok: [200, 301, 302, 403, 404], timeout: 1800 };
  }
  if (h === 'githubusercontent.com' || h.endsWith('.githubusercontent.com')) {
    return { pool: FASTLY_133, path: '/', ok: [200, 301, 302, 403, 404], timeout: 1800 };
  }
  if (h === 'githubassets.com' || h.endsWith('.githubassets.com')) {
    return { pool: ASSETS_215, path: '/favicons/favicon.svg', ok: [200, 404], timeout: 1600 };
  }
  return null;
}

// Build ordered candidate addresses from bootstrap hints and the current
// system-resolver answers, removing duplicates and recently failed addresses.
function orderCandidates(systemIps, cfg, badIps, now) {
  const ordered = [];
  const add = (ip) => {
    if (!ip || !net.isIPv4(ip) || ordered.includes(ip)) return;
    const badUntil = badIps ? badIps.get(ip) : 0;
    if (badUntil && badUntil > now) return;
    ordered.push(ip);
  };
  const resolved = Array.isArray(systemIps) ? systemIps : [];
  if (cfg && cfg.sysFirst) resolved.forEach(add);
  if (cfg && Array.isArray(cfg.pool)) cfg.pool.forEach(add);
  if (!cfg || !cfg.sysFirst) resolved.forEach(add);
  return ordered;
}

function parseConnectTarget(authority) {
  const raw = String(authority || '').trim();
  const split = raw.lastIndexOf(':');
  const host = (split > 0 ? raw.slice(0, split) : raw).toLowerCase();
  const port = Number(split > 0 ? raw.slice(split + 1) : 443) || 443;
  return { host, port };
}

// PAC uses ES5 because Windows WinINET/Chromium PAC engines are conservative.
function buildPac(port) {
  const p = Number(port) || DEFAULT_PORT;
  return [
    'function FindProxyForURL(url, host) {',
    '  host = String(host).toLowerCase();',
    "  if (host === 'github.com' || dnsDomainIs(host, '.github.com') ||",
    "      host === 'githubusercontent.com' || dnsDomainIs(host, '.githubusercontent.com') ||",
    "      host === 'githubassets.com' || dnsDomainIs(host, '.githubassets.com') ||",
    "      host === 'github.io' || dnsDomainIs(host, '.github.io') ||",
    "      host === 'octocaptcha.com' || dnsDomainIs(host, '.octocaptcha.com')) {",
    "    return 'PROXY 127.0.0.1:" + p + "; DIRECT';",
    '  }',
    "  return 'DIRECT';",
    '}',
    ''
  ].join('\n');
}

module.exports = {
  VERSION,
  DEFAULT_PORT,
  USER_AGENT,
  GITHUB_DOMAINS,
  isGitHubHost,
  classify,
  orderCandidates,
  parseConnectTarget,
  buildPac
};
