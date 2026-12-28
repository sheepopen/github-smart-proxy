# Troubleshooting

## First checks

Run these in a normal PowerShell window. They do not require administrator rights.

```powershell
curl.exe --noproxy '*' -sS --max-time 3 http://127.0.0.1:17890/status
(Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings').AutoConfigURL
(Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run').GitHubSmartProxy
```

Expected:

- status returns JSON with `"ok": true` and a `github.com` route with `"healthy": true`;
- `AutoConfigURL` is `http://127.0.0.1:17890/proxy.pac`;
- the Run value points to `wscript.exe` running `%LOCALAPPDATA%\GitHubSmartProxy\start-hidden.vbs`.

If the values exist but status does not respond, start the hidden launcher:

```powershell
Start-Process -FilePath "$env:LOCALAPPDATA\GitHubSmartProxy\start-hidden.vbs" -WindowStyle Hidden
Start-Sleep -Seconds 2
curl.exe --noproxy '*' -sS --max-time 3 http://127.0.0.1:17890/status
```

If the launcher is missing, rerun the installer from the repository root:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\scripts\install-smart-proxy.ps1
```

The installer refuses to kill an unknown process if port `17890` is already occupied. Find the owner with `Get-NetTCPConnection -LocalPort 17890` and stop that application yourself before installing.

## Normal Edge still looks slow or seems to ignore the helper

1. Check that `/status` works and `AutoConfigURL` is set.
2. Close the existing GitHub tabs and reopen them, or restart Edge. Browsers may cache proxy/PAC state and existing connections.
3. Confirm in `/status` that `tunnels` or `byHost.github.com` increases after you open GitHub.
4. Visit a non-GitHub site such as `https://example.com/`. Its hostname should **not** appear in `byHost`; PAC returns `DIRECT` for it.
5. Do not add hosts entries or change system DNS on top of this tool unless you have a separate reason. Stacking changes makes diagnosis harder.

## Status shows `ip: null` or `healthy: false` for a host

No candidate passed the live HTTPS check at that moment. The proxy falls back to direct system DNS for that host.

- Wait 1–3 minutes and reload; network conditions can change quickly.
- Check whether basic connectivity works, for example `curl.exe -sS --max-time 10 https://api.github.com/rate_limit`. If that is also blocked, the local network or upstream connection is the problem, not the allowlist.
- Check `%LOCALAPPDATA%\GitHubSmartProxy\proxy.log` for `no healthy pinned IP` and for which host it happened.
- For an unrecognized hostname pattern, open an issue with the sanitized hostname (no cookies or query strings).

## `raw.githubusercontent.com` or `gist.github.com` fails

These were observed to fail with TLS resets/timeouts in testing even when another domain on the same CDN IP worked. That indicates hostname/SNI-level interference rather than a bad IP choice. The helper cannot fix that without TLS interception, which this project deliberately does not do.

Workarounds for public content:

- View repository files on `github.com/.../blob/...` instead of clicking Raw.
- Use the official GitHub REST API, for example `https://api.github.com/repos/{owner}/{repo}/contents/{path}`, subject to anonymous rate limits.
- For gists, try the official `https://api.github.com/gists/{id}` endpoint if you only need public data.

Do not route authenticated or private GitHub traffic through untrusted third-party mirrors or install unknown root certificates.

## `Forbidden` page, blank page, or timed-out login

- GitHub may temporarily rate-limit repeated requests from an IP or session. Stop refreshing for 1–3 minutes.
- Check `/status` for a healthy `github.com` route and try closing/reopening the tab.
- Do not run repeated rapid probes or reload loops; health checks are cached and coalesced specifically to reduce this risk.
- If the problem persists with a specific network, capture only the sanitized status JSON and timestamps in an issue.

## `octocaptcha.com` or other optional domains time out

The allowlist and candidate pool include `octocaptcha.com`, but if every candidate is unreachable the helper falls back to direct DNS. If a sign-in flow needs a domain that still fails, report the hostname (without any session tokens) and the sanitized status log. Never paste a login page's cookies or challenge tokens.

## Helper takes a long time on the first request

A cold route lookup may try several candidates with short connection timeouts. Once a healthy route is found it is cached for 90 seconds. If a route repeatedly expires or fails on the same host, the hostname may be intermittently blocked by the network; waiting often helps.

## Port 17890 is occupied

The installer and scripts currently assume `17890`. Identify the owner with:

```powershell
Get-NetTCPConnection -LocalPort 17890 -State Listen -ErrorAction SilentlyContinue
```

Stop that application or use a machine/port that is free. Manual runs of `src/smart-proxy.js` accept `--port <n>` or `GITHUB_SMART_PROXY_PORT`, but the installer, uninstaller, and PAC URL also need matching changes if you want a different port permanently.

## Uninstall does not seem to finish

Run the uninstall script from a normal PowerShell window:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\scripts\uninstall-smart-proxy.ps1
```

It only stops a process whose command line contains `smart-proxy.js` and restores values from `registry-backup.json`. If the script reports an error, copy the error text (without registry backup secrets; the backup contains only proxy settings). Logs and backups remain after uninstall and can be deleted manually from `%LOCALAPPDATA%\GitHubSmartProxy\`.

## Collecting diagnostics safely

Useful, non-sensitive information:

```powershell
curl.exe --noproxy '*' -sS --max-time 3 http://127.0.0.1:17890/status
```

Also useful: Windows version, Edge/Chrome version, Node.js version (`node --version`), whether the daily proxy or shortcut mode reproduces the issue, and recent timestamps from `proxy.log`.

Never include:

- GitHub cookies, session tokens, passwords, or verification codes;
- full browser profile folders;
- `edge-profile` or normal browser user-data directories;
- `registry-backup.json` from a machine with unrelated sensitive proxy settings;
- screenshots that show private email addresses, account menus, or one-time codes.
