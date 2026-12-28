# Security Policy

## Supported versions

Security fixes are provided for the latest released version. The current release line is `0.1.x`.

## Reporting a vulnerability

Please report security issues privately through GitHub's **Security → Report a vulnerability** (private vulnerability reporting / Security Advisories) for this repository. Do not open a public issue for a vulnerability before a fix or mitigation is available.

Include:

- affected version and operating system;
- a clear description of the issue and its impact;
- minimal reproduction steps or a proof of concept that does not contain real credentials or personal data;
- any suggested mitigation.

Never send GitHub tokens, cookies, browser profiles, proxy logs containing private hostnames, or other credentials. The maintainers will acknowledge reports as capacity allows and coordinate disclosure after a fix is ready. This is a volunteer project and no response-time guarantee is made.

## Design and threat model

GitHub Smart Proxy is a per-user local helper. Its intended trust boundary is the current Windows user session.

### What the helper can see

- It listens on `127.0.0.1:17890` only.
- It accepts HTTP `CONNECT` requests only for allowlisted GitHub-related hostnames (`github.com`, `githubusercontent.com`, `githubassets.com`, `github.io`, `octocaptcha.com`, and their subdomains) on port `443`.
- It tunnels encrypted TLS bytes between the browser and the selected GitHub IP. It does not install a certificate, terminate TLS for browser traffic, decrypt payloads, or read credentials, cookies, or page content.
- Health probes originate from the helper itself. They use HTTPS with normal certificate verification (`rejectUnauthorized: true`) and send a minimal request to a small probe URL for the target hostname.
- Logs contain timestamps, hostnames, selected IP addresses, probe HTTP status/latency, and error reasons. Logs do **not** contain full URLs, query strings, request bodies, cookies, headers, or credentials.
- The status endpoint returns version, PID, port, counters by hostname, and cached route metadata on loopback. It contains no credentials.

### What the installer changes

Everything is per-user; administrator rights are not required or requested.

- `HKCU\Software\Microsoft\Windows\CurrentVersion\Internet Settings\AutoConfigURL` is set to the loopback PAC URL.
- `HKCU\Software\Microsoft\Windows\CurrentVersion\Run\GitHubSmartProxy` starts a hidden launcher at logon.
- Runtime files are copied to `%LOCALAPPDATA%\GitHubSmartProxy\`.
- Original proxy-related values are backed up to `registry-backup.json` before the first change. `uninstall-smart-proxy.ps1` stops the verified helper process and restores those values.

The helper does **not**:

- change system-wide DNS, the hosts file, router settings, or Windows Firewall rules;
- install a root certificate or intercept TLS;
- install packages, run a remote shell, or accept remote connections;
- include telemetry, auto-update, or third-party analytics;
- read browser profiles, password stores, or cookies.

### Trust assumptions and limitations

- The browser still performs normal TLS certificate validation against GitHub. A local network attacker who can redirect traffic cannot silently impersonate GitHub without breaking that validation.
- The selected IP is validated before use, but the helper cannot prevent a network from blocking a connection later. Availability issues are documented in `docs/troubleshooting.md`, not treated as security vulnerabilities unless they violate the boundaries above.
- The PowerShell scripts are executed with the user's privileges. Review the source before running; do not run modified scripts from untrusted sources.
- A malicious local process running as the same user can already control that user's proxy settings and traffic. Protecting against a compromised same-user session is outside the threat model.
- Browsers and applications that ignore Windows per-user PAC settings will not use the helper.

## Safe contribution and release checks

Contributors should keep the listener loopback-only, keep the hostname allowlist strict, avoid adding payload logging, and add tests for any allowlist or routing changes. Releases are built from tagged source in this repository; no prebuilt binaries are required.
