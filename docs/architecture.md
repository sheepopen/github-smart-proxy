# Architecture

## Overview

GitHub Smart Proxy is split into a pure routing-policy module and a small loopback server:

| Component | Responsibility |
| --- | --- |
| `src/lib.js` | Domain allowlist, candidate pools, per-host probe policies, candidate ordering, PAC generation, `CONNECT` target parsing |
| `src/smart-proxy.js` | Loopback HTTP server, PAC/status endpoints, `CONNECT` tunneling, HTTPS health probes, route cache, failover, logging |
| `scripts/install-smart-proxy.ps1` | Per-user installation, registry backup, hidden launcher, PAC configuration |
| `scripts/uninstall-smart-proxy.ps1` | Stops the verified helper process and restores saved settings |
| `scripts/New-GitHubFastLogin.ps1` | Optional standalone Edge shortcut with an isolated profile |

The runtime uses only Node.js built-in modules. There is no package install step, bundler, remote configuration, or telemetry.

## Traffic flow

```text
┌────────────────────────┐
│ Edge / Chrome (normal) │
└───────────┬────────────┘
            │ reads HKCU Internet Settings\AutoConfigURL
            ▼
┌──────────────────────────────────────┐
│ http://127.0.0.1:17890/proxy.pac     │
│ GitHub-related host?                 │
│   yes -> PROXY 127.0.0.1:17890; DIRECT│
│   no  -> DIRECT                      │
└───────────┬──────────────────────────┘
            │ CONNECT host:443
            ▼
┌──────────────────────────────────────┐
│ smart-proxy.js on 127.0.0.1:17890    │
│ - allowlist + port 443 check         │
│ - route cache / in-flight coalescing │
│ - HTTPS health probes to candidates  │
│ - TCP connect + failover             │
└───────────┬──────────────────────────┘
            │ raw encrypted stream
            ▼
      selected GitHub IP
```

The browser and GitHub still negotiate TLS end-to-end. After replying `200 Connection Established`, the helper only pipes bytes in both directions.

## Domain policy

`isGitHubHost()` accepts a domain only when it exactly equals, or is a subdomain of:

- `github.com`
- `githubusercontent.com`
- `githubassets.com`
- `github.io`
- `octocaptcha.com`

Hosts such as `evilgithub.com`, `github.com.evil.com`, or arbitrary third-party sites are rejected, both by the PAC and by the `CONNECT` handler. Only port `443` is tunneled.

## Probe policies

Every candidate must pass a real HTTPS request before it is cached. Node's `https.request` is given a custom `lookup` that returns the candidate IP while keeping the original hostname for SNI and certificate verification (`rejectUnauthorized: true`).

| Host class | Probe target | Accepted HTTP status | Extra check |
| --- | --- | --- | --- |
| `github.com` | `/login` | `200` | body contains `Sign in to GitHub` |
| `www.github.com`, `gist.github.com` | `/robots.txt` | `200, 301, 302, 404` | — |
| `api.github.com` | `/` | `200` | system DNS answers first |
| `codeload.github.com` | `/` | `200, 301, 302` | headers only; system DNS first |
| `raw.githubusercontent.com` | `/github/gitignore/main/Node.gitignore` | `200` | at least 10 bytes |
| `avatars.githubusercontent.com` | `/u/9919?v=4` | `200` | at least 1000 bytes |
| `objects.githubusercontent.com` | `/` | `404` | — |
| `user-images.githubusercontent.com` | `/` | `403, 404` | — |
| `github.githubassets.com` | `/favicons/favicon.svg` | `200` | at least 100 bytes |
| `octocaptcha.com` and subdomains | `/` | `200, 301, 302, 403, 404` | — |
| other `*.github.com` | `/robots.txt` | `200, 301, 302, 403, 404` | — |
| `*.github.io` | `/` | `200, 301, 302, 403, 404` | — |
| other `*.githubusercontent.com` | `/` | `200, 301, 302, 403, 404` | — |
| other `*.githubassets.com` | `/favicons/favicon.svg` | `200, 404` | — |

Candidate pools in `src/lib.js` are bootstrap hints gathered from observed GitHub edge behavior. They are not trusted blindly: stale or blocked addresses fail validation and are skipped. System DNS answers are added to each pool, either before or after the static hints depending on the host policy.

## Route selection and failover

1. A `CONNECT` request arrives for an allowlisted host and port `443`.
2. `getRoute(host)` returns a cached healthy route if its TTL (default 90 seconds) has not expired.
3. If the route is expired or missing, concurrent requests for the same host share one in-flight promise (`routeInflight`), so one probe sequence runs per hostname.
4. Candidate IPs are ordered and de-duplicated. Recently failed IPs are skipped for 30 seconds.
5. Up to three candidates are probed concurrently; the first valid result wins. If a batch fails, the next batch starts.
6. A successful route is cached for 90 seconds. If none succeed, a negative cache entry lasts 15 seconds.
7. The proxy opens a TCP connection to the selected IP. If that connect fails, the IP is marked bad, the cached route is removed, and another probe/failover attempt runs.
8. If no pinned candidate works, the proxy attempts a direct fallback using current system-DNS answers. If that also fails, it returns `502`.
9. Once connected, the proxy writes `HTTP/1.1 200 Connection Established` and pipes encrypted bytes.

Health probes validate TCP/TLS/HTTP, but a network can still block an already established or newly opened tunnel later. The short TTL and reconnect-triggered re-probing limit stale-route exposure without probing on every request.

## HTTP endpoints

| Endpoint | Purpose |
| --- | --- |
| `GET /proxy.pac` | Returns the PAC script for this process. |
| `GET /status` | Returns JSON status: version, PID, port, uptime, tunnel counters by host, no-route count, and cached route metadata. |
| `CONNECT host:443` | Tunnels an allowlisted GitHub-related hostname. |
| Other requests | Return `404`; plain `http://` GitHub requests received by the proxy receive a `301` upgrade to HTTPS. |

The server binds `127.0.0.1` only. It is not reachable from other machines.

## Runtime files

For an installed per-user instance, `%LOCALAPPDATA%\GitHubSmartProxy\` contains:

| File | Purpose |
| --- | --- |
| `smart-proxy.js`, `lib.js` | Runtime copy of the source |
| `start-hidden.vbs` | Hidden `wscript.exe` launcher for Node.js |
| `registry-backup.json` | Original proxy/autostart values saved once |
| `proxy.log` | Local diagnostic log, rotated at 512 KB to `proxy.log.1` |

The hidden launcher is written as UTF-16LE with BOM so non-ASCII user-profile paths work in Windows Script Host.

## Configuration for manual runs

| Setting | Default | Notes |
| --- | --- | --- |
| `--port <n>` or `GITHUB_SMART_PROXY_PORT` | `17890` | Manual runs only; the installer scripts assume `17890`. |
| `GITHUB_SMART_PROXY_STATE` | `%LOCALAPPDATA%\GitHubSmartProxy` | Overrides runtime state directory for manual runs/tests. |
| `GITHUB_SMART_PROXY_TTL_MS` | `90000` | Positive route-cache lifetime. |

## Optional shortcut mode

`New-GitHubFastLogin.ps1` is independent of the daily PAC mode. It creates a desktop `.lnk` that launches Edge with:

- `--user-data-dir="%LOCALAPPDATA%\GitHubFastLogin\edge-profile"` — isolated profile so the user's normal Edge state is untouched;
- `--host-resolver-rules="MAP ..."` — pins the three login-critical hostnames to addresses chosen by live `curl --resolve` probes;
- `--no-first-run --no-default-browser-check --disable-sync --new-window https://github.com/login`.

The shortcut script reuses the profile path from an existing shortcut when present, so re-probing does not discard the dedicated window's login session. It refuses to treat a `Forbidden`/error-looking window title as success.
