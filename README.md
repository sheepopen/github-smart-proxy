# GitHub Smart Proxy

[English](README.md) | [简体中文](README.zh-CN.md)

A per-user Windows utility that makes GitHub browsing and sign-in more reliable when some GitHub edge IPs are slow, throttled, or temporarily unreachable.

GitHub Smart Proxy combines a **loopback-only PAC proxy** with **live HTTPS route checks**. Normal Edge or Chrome keeps working as usual: only GitHub-related domains are handed to the local helper, which picks a currently working IP and switches routes when a connection fails. Every other website stays direct.

![GitHub sign-in page rendered through the local proxy](docs/assets/login-page.png)

## Features

- **Works with normal browsing** — no special browser window or changed DNS/hosts required.
- **Scoped by domain** — PAC sends only GitHub-related domains to `127.0.0.1`; all other traffic is `DIRECT`.
- **Live validation** — candidate IPs are checked with HTTPS, certificate verification, status codes, and small content checks before use.
- **Automatic failover** — if TCP connect fails, the helper invalidates the route and probes alternatives.
- **Concurrency-safe probes** — many parallel browser connections for one hostname share a single route lookup.
- **Per-user and reversible** — no administrator rights, no root certificate, no TLS interception; uninstall restores the previous proxy settings.
- **Zero third-party dependencies** — the runtime uses only Node.js built-ins; PowerShell scripts are plain and auditable.
- **Optional shortcut mode** — a separate, background-free Edge profile can be created for a dedicated GitHub window.

## How it works

```text
Normal Edge / Chrome
       │ reads per-user Internet Settings -> AutoConfigURL
       ▼
http://127.0.0.1:17890/proxy.pac
       │ GitHub domains  -> PROXY 127.0.0.1:17890; DIRECT
       │ other domains   -> DIRECT (never enters the helper)
       ▼
GitHub Smart Proxy (Node.js, loopback only)
       │ resolves candidates, checks HTTPS routes, caches a healthy IP
       │ fails over on TCP failure; direct system-DNS fallback if none work
       ▼
browser ⇄ GitHub over an end-to-end TLS tunnel
```

The proxy only handles `CONNECT` requests to allowlisted GitHub-related hostnames on port `443`. It forwards encrypted bytes and does not decrypt, inspect, or modify HTTPS payloads.

More detail: [docs/architecture.md](docs/architecture.md).

## Requirements

- Windows 10 or Windows 11
- Microsoft Edge or Google Chrome (browsers that honor Windows per-user PAC settings)
- Node.js 18 or newer (tested with Node.js 26)
- `curl.exe` (included with supported Windows versions) for installer health checks
- Windows PowerShell 5.1 or PowerShell 7 for the install scripts

macOS and Linux are not supported by the installer in v0.1.0. The proxy library itself is plain Node.js, but per-user PAC integration is Windows-specific.

## Install

Review the scripts first. Run PowerShell as a normal user; do **not** open an administrator shell.

```powershell
git clone https://github.com/sheepopen/github-smart-proxy.git
cd github-smart-proxy
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\scripts\install-smart-proxy.ps1
```

What the installer changes (per-user only):

| Item | Value |
| --- | --- |
| Internet Settings | `HKCU\Software\Microsoft\Windows\CurrentVersion\Internet Settings\AutoConfigURL` → `http://127.0.0.1:17890/proxy.pac` |
| Logon auto-start | `HKCU\Software\Microsoft\Windows\CurrentVersion\Run\GitHubSmartProxy` → hidden `wscript.exe` launcher |
| Runtime files | `%LOCALAPPDATA%\GitHubSmartProxy\` (`smart-proxy.js`, `lib.js`, hidden launcher, backup, logs) |

The original `AutoConfigURL`, `ProxyEnable`, `ProxyServer`, `ProxyOverride`, and any previous `GitHubSmartProxy` Run value are backed up once to `%LOCALAPPDATA%\GitHubSmartProxy\registry-backup.json`.

### Verify

```powershell
curl.exe --noproxy '*' -sS --max-time 3 http://127.0.0.1:17890/status
```

A healthy response contains `"ok": true`, a `pid`, `port: 17890`, and a `routes` entry for `github.com` with `"healthy": true`. Then open or refresh <https://github.com/> in normal Edge/Chrome. Edge may need existing GitHub tabs to be closed and reopened to pick up the new proxy settings.

To inspect the registry values:

```powershell
(Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings').AutoConfigURL
(Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run').GitHubSmartProxy
```

### Uninstall / rollback

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\scripts\uninstall-smart-proxy.ps1
```

The uninstaller stops the helper, removes the logon entry, restores the saved proxy values, and notifies WinINET to refresh. Logs and backups remain in `%LOCALAPPDATA%\GitHubSmartProxy\`; delete that folder if you also want to remove them.

### Update

Pull the new source, then run the installer again. It stops and replaces the previously installed runtime copy and preserves the original settings backup.

## Optional: dedicated Edge shortcut

If you prefer no background process, want a separate browser profile, or only need a quick GitHub login window:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\scripts\New-GitHubFastLogin.ps1
```

This creates a desktop shortcut (`GitHub 快速登录.lnk` on Chinese systems; the name is generated from Unicode code points) with:

- an isolated Edge profile under `%LOCALAPPDATA%\GitHubFastLogin\edge-profile`
- Chromium `--host-resolver-rules` mappings for `github.com`, `github.githubassets.com`, and `avatars.githubusercontent.com`
- automatic route probing before creating the shortcut

The shortcut mode does not touch your normal Edge profile. If a dedicated window using that profile is already running, close it before reopening the shortcut so new mappings take effect.

## Tests and checks

```powershell
npm test
npm run check
```

The tests cover host allowlisting, per-host probe policies, candidate ordering and de-duplication, `CONNECT` parsing, and the PAC routing function. CI runs the tests on Node.js 18 and 22 and validates the PowerShell scripts on Windows.

## Limitations and troubleshooting

- **This is not a VPN and does not bypass authentication, encryption, or access controls.** It only selects among direct IP routes for GitHub hostnames.
- **Some networks interfere per hostname/SNI.** In testing, `raw.githubusercontent.com` and `gist.github.com` were reset even when another domain on the same CDN address worked. Changing IPs did not help. GitHub main-site pages, API, avatars, assets, and `codeload.github.com` downloads worked, but `raw` links and gist pages may remain unavailable on such networks.
- If every candidate for `github.com` is temporarily unreachable, the helper falls back to direct system DNS; wait 1–3 minutes and retry. Avoid aggressive refreshing, which can trigger GitHub rate limiting.
- If the helper is not running, the PAC still resolves to a failed local proxy followed by `DIRECT`, so browsing degrades to direct access instead of breaking completely.
- Browsers or tools that ignore the Windows per-user PAC (for example command-line `curl` by default, or Firefox with its own proxy settings) do not use the helper automatically.
- Repeated probing is intentionally rate-limited by caching and in-flight de-duplication. TTL defaults to 90 seconds and can be changed for manual runs with `GITHUB_SMART_PROXY_TTL_MS`.

More: [docs/troubleshooting.md](docs/troubleshooting.md).

## Security and privacy

- Listener binds only to `127.0.0.1:17890`.
- Only `CONNECT` to allowlisted GitHub-related domains on port `443` is accepted; the helper is not an open proxy.
- HTTPS remains end-to-end between the browser and GitHub. No certificate is installed, no TLS interception is performed, and no page content or credentials are read.
- Logs contain only timestamps, hostnames, chosen IPs, probe status/latency, and error reasons. They do not contain URLs, query strings, cookies, or request bodies. `proxy.log` rotates at 512 KB and stays on the local machine.
- The helper makes outbound probes only to GitHub-related hostnames and candidate IPs. There is no telemetry, account system, or remote configuration.
- Runtime and probe details are documented in [SECURITY.md](SECURITY.md).

Please report vulnerabilities privately as described in [SECURITY.md](SECURITY.md).

## Legal and acceptable use

This project is a local connectivity and routing utility intended for users who need dependable access to GitHub on networks where some edge addresses perform poorly. It is not designed to evade authentication, payment, access controls, or the law. You are responsible for ensuring that your use complies with applicable laws and regulations, your organization's and network provider's policies, and GitHub's terms. No guarantee of availability, speed, or fitness for a particular purpose is provided; the software is supplied under the MIT License and without warranty.

## Repository layout

| Path | Purpose |
| --- | --- |
| `src/lib.js` | Pure routing policy, candidate pools, PAC generation, helpers |
| `src/smart-proxy.js` | Loopback proxy and PAC/status server |
| `scripts/install-smart-proxy.ps1` | Per-user installer with settings backup |
| `scripts/uninstall-smart-proxy.ps1` | Rollback helper |
| `scripts/New-GitHubFastLogin.ps1` | Optional dedicated Edge shortcut creator |
| `tests/lib.test.js` | Unit tests using Node's built-in test runner |
| `docs/architecture.md` | Design and data flow |
| `docs/troubleshooting.md` | Diagnostics and known network limitations |
| `docs/ai-skill/SKILL.md` | Portable instructions for AI coding assistants |
| `.github/workflows/ci.yml` | Cross-version Node tests and PowerShell syntax checks |

## Contributing

Issues and pull requests are welcome. Read [CONTRIBUTING.md](CONTRIBUTING.md) before participating. Never attach cookies, browser profiles, tokens, or unsanitized status logs to an issue.

## License

[MIT](LICENSE) © 2026 github-smart-proxy contributors.
