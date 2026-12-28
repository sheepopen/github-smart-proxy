# Changelog

All notable changes to this project are documented in this file.

The format follows the spirit of [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project uses semantic versioning for releases.

## [0.1.0] - 2026-12-28

### Added

- Per-user Windows PAC integration that routes only GitHub-related domains to a loopback proxy.
- Loopback Node.js proxy with live HTTPS route validation, certificate verification, response checks, a 90-second positive cache, negative caching, and TCP-failure failover.
- Candidate pools for GitHub web, API, codeload, GitHub Assets, avatars/objects/user-images, GitHub Pages, and `octocaptcha.com`.
- Concurrent route-lookup coalescing so parallel browser connections do not duplicate probes.
- Installer with registry backup, hidden logon launcher, health check, and uninstaller that restores the saved settings.
- Optional standalone Edge shortcut mode with an isolated profile and Chromium host resolver rules.
- Unit tests for host allowlisting, route policies, candidate ordering, `CONNECT` parsing, and PAC behavior.
- English and Simplified Chinese documentation, security policy, contribution guide, and AI assistant skill notes.

### Known limitations

- Windows only.
- Some networks reset specific GitHub hostnames (observed with `raw.githubusercontent.com` and `gist.github.com`); changing IP addresses does not resolve hostname/SNI-level interference.
- Availability and speed depend on the local network and GitHub edge behavior; no guarantee is provided.
