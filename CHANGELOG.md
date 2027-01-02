# Changelog

All notable changes to this project are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

<!--
Please ADD ALL Changes to the UNRELEASED SECTION and not a specific release
-->

## [Unreleased]
### Security
- Egress allow-list uses the reverse proxies' DMZ VLAN addresses (192.168.140.250/.251 and IPv6)
- Host egress lockdown via `firewall/configure`; observation mode until GICKUP_FIREWALL_ENFORCE=true
### Added
- Added .ai-instructions and ai/local/index.md from cs-template standard
- Added investigation of replacing gickup with a bare git clone/fetch script
- ./update runs hourly from gickup-update.timer at UPDATE_MINUTE (default 50), not during a backup
### Fixed
- egress takes a lock and uses a unique temp file, so concurrent runs no longer FileNotFoundError
- Fixed docker-compose.yml trailing blank line
- Fixed conf.yml comment formatting
- `./update` now re-runs itself after `git pull` so script changes apply on the same run
- gickup-firewall-sync shares the ./update lock and gickup-update waits for it, so pulls never race
### Changed
- Watchtower uses WATCHTOWER_SCHEDULE (overridable via .env) with cleanup; added example .env
- Host egress firewall is now one atomically loaded nftables table (`inet gku_egress`)
- Gickup Docker backup replaced by a host systemd timer running a git clone --bare/fetch script
- GitHub backup limited to GICKUP_BACKUP_GITHUB_OWNERS; starred repos and star/age filters removed
- Update egress ranges workflow to use the shared commit action instead of git-auto-commit-action
### Deprecated
### Removed
### Deployment Changes

<!--
Releases that have at least been deployed to staging, BUT NOT necessarily released to live.  Changes should be moved from [Unreleased] into here as they are merged into the appropriate release branch
-->

## [0.0.0] - Project created