# Contributing

Thanks for helping improve GitHub Smart Proxy.

## Before opening an issue

- Check the README and `docs/troubleshooting.md`.
- Run `curl.exe --noproxy '*' -sS http://127.0.0.1:17890/status` and include only the sanitized, relevant fields.
- Remove usernames, machine paths, cookies, tokens, and full browsing logs. **Never** paste registry backups, browser profiles, or authentication data.
- Network conditions differ. Include Windows version, Edge/Chrome version, Node.js version, and whether the issue reproduces with both the daily proxy and the optional shortcut mode.

## Development setup

Requirements: Node.js 18+ and Windows PowerShell 5.1 or PowerShell 7 for the install scripts.

```powershell
git clone https://github.com/sheepopen/github-smart-proxy.git
cd github-smart-proxy
npm test
npm run check
```

There are no npm dependencies. Please avoid adding third-party runtime packages unless there is a strong reason and the security impact has been discussed first.

## Making changes

1. Open an issue for significant behavior or security-sensitive changes.
2. Keep the proxy loopback-only and the `CONNECT` allowlist strict (GitHub-related hostnames, port 443 only).
3. Do not log URLs, request bodies, headers, cookies, or credentials. Keep log rotation bounded.
4. Add or update tests in `tests/` for pure routing rules, host allowlisting, candidate ordering, and PAC behavior.
5. Keep PowerShell scripts compatible with Windows PowerShell 5.1; avoid non-ASCII characters in `.ps1` files unless the file encoding is explicitly handled.
6. Update `README.md`, `README.zh-CN.md`, and `docs/` when behavior, installation, or limitations change.
7. Run `npm run check` and, if you changed PowerShell, parse-check the scripts under Windows PowerShell.

## Pull requests

- Describe the problem, the change, and how it was tested.
- State any privacy, security, or compatibility impact.
- Keep each pull request focused and avoid committing generated logs, backups, screenshots with personal information, or editor settings.
- By contributing, you agree that your contribution is licensed under the repository's MIT License.

## Commit style

Short imperative subjects are preferred, for example:

```text
fix: avoid duplicate route probes for parallel connections
docs: clarify raw.githubusercontent.com limitation
test: cover CONNECT authority parsing
```

## Reporting security issues

Do not open a public issue for a vulnerability. Follow `SECURITY.md` and use GitHub private vulnerability reporting.
