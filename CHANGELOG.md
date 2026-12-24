# Changelog

All notable changes to `linux-network-doctor` are documented in this file.

## [1.1.0] - 2026-12-24

### Added
- IPv6 literal target validation (`is_valid_ipv6`), IPv6 main-table route checking (`ip -6 route show default`), `ahostsv6` resolution, and bracketed IPv6 URL formatting for HTTPS probes.
- Optional diagnostic flags: `--url URL`, `--https [URL]`, `--dns SERVER` (via `dig`), `--ping` (bounded ICMP echo with `-n`), `--sockets` (`ss -tuln` count), `--timeout SECONDS` (`1`–`300`), `--json`, and `-V` / `--version`.
- Pure-Bash RFC 8259 string escaping (`json_escape`) and structured JSON output (`emit_json_report`).
- Resolver fallback order: `getent` -> `resolvectl` -> `dig` (skipping forward DNS lookups on numeric IP literals when `getent` is absent).
- Signal-safe cleanup (`EXIT`, `INT`, `TERM`, `HUP`) removing incomplete `--report` files on interruption or write error without affecting existing files.
- ShellCheck static analysis, workflow `concurrency`, and CLI smoke checks in [`.github/workflows/checks.yml`](.github/workflows/checks.yml).
- Expanded deterministic test suite in [`tests/run.sh`](tests/run.sh) (154 offline fixture and sourced unit test scenarios).
- Engineering documentation: [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md), [`SECURITY.md`](SECURITY.md), [`CONTRIBUTING.md`](CONTRIBUTING.md), and [`CHANGELOG.md`](CHANGELOG.md).

### Security & Hardening
- Enabled `set -euo pipefail` and `IFS=$'\n\t'` across `netcheck.sh` and `publish.sh`.
- Blocked single-dash flag injection (`-k`, `-v`), empty option values (`--https ""`, `--opt=`), whitespace, and control characters across all CLI inputs.
- Added `--` option termination on `getent`, `resolvectl`, `curl`, and `ping`, plus `--proto-redir '=https'` on `curl` and `-r` on `dig`.
- Added explicit preflight `-e` / `-L` checks alongside `umask 077` and `set -o noclobber` in `open_report_fd()`, restoring caller `umask` and `noclobber` state after opening fd 3.
- Added `*.report.json` to [`.gitignore`](.gitignore).

## [1.0.0] - 2026-12-14

### Added
- Initial read-only Linux network diagnostic CLI (`netcheck.sh`) checking interfaces, IPv4 default route, system name resolution, and optional HTTPS reachability.
- Strict canonical IPv4 dotted-decimal validation rejecting leading zeros and out-of-range octets.
- Private report output (`--report`) failing safely on write errors and refusing overwrites.
- Deterministic 17-scenario fixture test suite (`tests/run.sh`), GitHub Actions syntax/test workflow (`checks.yml`), `publish.sh`, proprietary `LICENSE`, project banner, and `README.md`.
