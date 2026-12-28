'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const {
  VERSION,
  DEFAULT_PORT,
  isGitHubHost,
  classify,
  orderCandidates,
  parseConnectTarget,
  buildPac
} = require('../src/lib');

test('version and default port are stable', () => {
  assert.equal(VERSION, '0.1.0');
  assert.equal(DEFAULT_PORT, 17890);
});

test('GitHub host matching accepts only intended domains and subdomains', () => {
  const allowed = [
    'github.com',
    'api.github.com',
    'gist.github.com',
    'raw.githubusercontent.com',
    'github.githubassets.com',
    'user.github.io',
    'octocaptcha.com',
    'cdn.octocaptcha.com',
    'GITHUB.COM'
  ];
  for (const host of allowed) assert.equal(isGitHubHost(host), true, host);

  const rejected = [
    'evilgithub.com',
    'github.com.evil.com',
    'githubusercontent.com.evil.com',
    'notgithub.io',
    'example.com',
    '127.0.0.1',
    '',
    null
  ];
  for (const host of rejected) assert.equal(isGitHubHost(host), false, String(host));
});

test('special hosts get the right probe policy', () => {
  const login = classify('github.com');
  assert.equal(login.path, '/login');
  assert.equal(login.bodyMust, 'Sign in to GitHub');
  assert.deepEqual(login.ok, [200]);

  const api = classify('api.github.com');
  assert.equal(api.sysFirst, true);
  assert.equal(api.path, '/');

  const codeload = classify('codeload.github.com');
  assert.equal(codeload.sysFirst, true);
  assert.equal(codeload.headersOnly, true);

  const raw = classify('raw.githubusercontent.com');
  assert.equal(raw.path, '/github/gitignore/main/Node.gitignore');
  assert.equal(raw.ok.includes(200), true);

  const assets = classify('github.githubassets.com');
  assert.equal(assets.path, '/favicons/favicon.svg');

  const unknownSubdomain = classify('some-subdomain.github.com');
  assert.equal(unknownSubdomain.path, '/robots.txt');

  assert.equal(classify('example.com'), null);
});

test('candidate ordering is static-first, deduplicated, IPv4-only, and respects bad-IP cache', () => {
  const cfg = classify('github.com');
  const withSystem = orderCandidates(['20.6.7.17', '57.155.223.240', 'not-an-ip', '999.1.1.1'], cfg, new Map(), 1000);
  assert.equal(withSystem[0], '57.155.223.240');
  assert.equal(withSystem.filter((ip) => ip === '57.155.223.240').length, 1);
  assert.equal(withSystem.includes('20.6.7.17'), true);
  assert.equal(withSystem.includes('not-an-ip'), false);
  assert.equal(withSystem.includes('999.1.1.1'), false);

  const bad = new Map([['57.155.223.240', 2000]]);
  assert.equal(orderCandidates([], cfg, bad, 1000).includes('57.155.223.240'), false);
  assert.equal(orderCandidates([], cfg, bad, 3000).includes('57.155.223.240'), true);

  const sysFirst = orderCandidates(['20.205.243.168', '1.1.1.1'], classify('api.github.com'), new Map(), 1000);
  assert.equal(sysFirst[0], '20.205.243.168');
});

test('CONNECT authority parsing handles ports, defaults, and case', () => {
  assert.deepEqual(parseConnectTarget('github.com:443'), { host: 'github.com', port: 443 });
  assert.deepEqual(parseConnectTarget('API.GitHub.com:8443'), { host: 'api.github.com', port: 8443 });
  assert.deepEqual(parseConnectTarget('github.com'), { host: 'github.com', port: 443 });
  assert.deepEqual(parseConnectTarget(''), { host: '', port: 443 });
});

test('PAC routes only GitHub domains to the loopback proxy', () => {
  const pac = buildPac(17890);
  const compile = new Function('dnsDomainIs', pac + '\nreturn FindProxyForURL;');
  const find = compile((host, suffix) => host.endsWith(suffix));
  const proxied = 'PROXY 127.0.0.1:17890; DIRECT';

  for (const host of [
    'github.com',
    'api.github.com',
    'raw.githubusercontent.com',
    'github.githubassets.com',
    'user.github.io',
    'cdn.octocaptcha.com'
  ]) {
    assert.equal(find('https://' + host + '/', host), proxied, host);
  }
  for (const host of ['example.com', 'evilgithub.com', 'github.com.evil.com', 'notgithub.io']) {
    assert.equal(find('https://' + host + '/', host), 'DIRECT', host);
  }
});

test('PAC uses default port for invalid values and custom valid ports', () => {
  assert.match(buildPac(0), /PROXY 127\.0\.0\.1:17890; DIRECT/);
  assert.match(buildPac(19999), /PROXY 127\.0\.0\.1:19999; DIRECT/);
});
