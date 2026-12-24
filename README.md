# Linux Network Doctor

[![checks](https://github.com/cuzzaintit321/linux-network-doctor/actions/workflows/checks.yml/badge.svg)](https://github.com/cuzzaintit321/linux-network-doctor/actions/workflows/checks.yml)

![linux-network-doctor project banner](docs/project-banner.webp)

A **Bash** command-line utility for read-only Linux network diagnostics. Checks administrative interface state, IPv4/IPv6 main-table default routing, name resolution (`getent`, `resolvectl`, or `dig`), and optional HTTPS, ICMP ping, and listening-socket probes with strict input validation and structured text or JSON reporting.

## Engineering overview

Linux Network Doctor runs a bounded, read-only diagnostic sequence that isolates link/interface state, default routing, name resolution, and optional reachability probes without modifying system configuration or inferring end-to-end health from a single passing step.

**Repository map**

- [`netcheck.sh`](netcheck.sh) — Diagnostic CLI, input validators, bounded probes, and text/JSON reporters.
- [`tests/run.sh`](tests/run.sh) — Deterministic command-fixture and sourced unit test suite (154 scenarios, zero network requests).
- [`publish.sh`](publish.sh) — Initial GitHub publication helper via `gh` CLI.
- [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md) — Execution pipeline, validation boundaries, and security model.
- [`SECURITY.md`](SECURITY.md) — Security controls and vulnerability reporting policy.
- [`CONTRIBUTING.md`](CONTRIBUTING.md) — Contribution rules, coding standards, and verification steps.
- [`CHANGELOG.md`](CHANGELOG.md) — Version history and release notes.

## Requirements & install

Requires Linux, **Bash 4.2+**, and GNU coreutils `timeout`. No root privileges, Python runtime, Node.js runtime, or system configuration changes are required to run `netcheck.sh`.

Individual checks use standard system tools when available (missing optional tools report `SKIP` rather than failing silently or inventing success):

- `ip` and `ss` (`iproute2` on Debian/Ubuntu, `iproute` on Fedora/RHEL) for interface, default route, and socket inspection
- `getent` (glibc), `resolvectl` (systemd-resolved), or `dig` (`dnsutils` / `bind-utils`) for name resolution (`--dns` requires `dig`)
- `curl` for `--https` / `--url` probes
- `ping` (`iputils-ping`) for `--ping` probes
- `python3` (only required to run JSON validation assertions in [`tests/run.sh`](tests/run.sh))

Run directly from a clone without installation:

```bash
git clone https://github.com/cuzzaintit321/linux-network-doctor.git
cd linux-network-doctor
./netcheck.sh --help
```

## Usage

```bash
./netcheck.sh
./netcheck.sh --target example.com --https
./netcheck.sh --target 2001:db8::1 --ping --sockets
./netcheck.sh --url https://example.com/healthz --dns 192.0.2.53 --timeout 4 --json
```

### Options

| Flag | Description |
| --- | --- |
| `--target HOST` | ASCII hostname, canonical dotted-decimal IPv4, or IPv6 literal (default: `example.com`) |
| `--https [URL]` | Run verified HTTPS `GET` check (accepts optional `https://` URL via `--https URL` or `--https=URL`) |
| `--url URL` | Explicit `https://` URL for the HTTPS probe (sets `--target` from URL host if `--target` is omitted) |
| `--dns SERVER` | Query a specific DNS resolver (`IPv4`, `IPv6`, or hostname) via `dig` |
| `--ping` | Run a single bounded ICMP echo check (`ping -c 1 -W ... -n`) against `--target` |
| `--sockets` | Count listening/bound TCP and UDP sockets via `ss -tuln` (addresses omitted) |
| `--timeout SECONDS` | Override per-check timeout in seconds (`1`–`300`) |
| `--json` | Emit structured JSON output |
| `--report NEW_FILE` | Write text or JSON output to a new private file (`0600`, refuses overwrites and symlinks) |
| `-V`, `--version` | Print tool name and version (`linux-network-doctor 1.1.0`) and exit |
| `-h`, `--help` | Print CLI usage summary and exit |

Default behavior checks `example.com` via the system resolver. `--target` validates ASCII hostnames, strict four-octet canonical IPv4 addresses (0–255, no leading zeros), and valid IPv6 addresses (without zone IDs). `--https` / `--url` permits only `https://` URLs without embedded userinfo, backslashes, or fragments, verifies TLS, disables redirects (`--proto-redir =https` with no `-L`), and ignores `.curlrc` (`--disable`) and proxy settings (`--noproxy '*'`). Use targets you are permitted to contact; this tool is not a port scanner or network sweep.

## What the results mean

| Check | Evidence | Limits |
| --- | --- | --- |
| Interfaces | Non-loopback interface administratively up | Does not prove physical carrier, an IP address, or connectivity |
| IPv4 / IPv6 default route | Main-table default route exists (`-4`, or `-6` for IPv6 targets) | Does not prove reachability; policy routing or dual-stack may behave differently |
| Name resolution | System resolver (`getent`/`resolvectl`/`dig`) or explicit `--dns` returns address records | System resolver may use `/etc/hosts` or cache; numeric targets do not exercise DNS |
| HTTPS (optional) | TLS verified and HTTP `2xx`/`3xx` returned | Redirect destinations are not followed; proxy-only networks may fail direct access |
| ICMP ping (optional) | Single ICMP echo reply received from target | ICMP filtering can cause warnings even when TCP/HTTPS works |
| Listening sockets (optional) | Count of bound/listening TCP and UDP sockets observed | Socket addresses are intentionally omitted; does not inspect firewall rules |

HTTP `4xx`/`5xx` responses emit `WARN` with an explicit note that a server HTTP error does not prove a network failure.

Default per-check timeouts are: interface/route/ping/sockets `5s`, resolution `8s`, HTTPS `10s` (`4s` connect timeout, `12s` outer `timeout` guard), or `--timeout SECONDS` (`1`–`300`).

### Exit codes

- **0**: All requested checks passed
- **1**: One or more checks reported `WARN`
- **2**: Invalid CLI arguments, missing coreutils `timeout`, report write error, or one or more `SKIP` checks without warnings

## JSON output

Passing `--json` outputs a machine-readable JSON document containing tool metadata, active options, per-check results, and summary counts:

```json
{
  "tool": "linux-network-doctor",
  "version": "1.1.0",
  "captured_at": "2026-12-24T07:45:00+0000",
  "target": "example.com",
  "options": {
    "https": true,
    "https_url": null,
    "dns_server": null,
    "ping": false,
    "sockets": false,
    "timeout_seconds": null
  },
  "checks": [
    {
      "name": "Interfaces",
      "status": "PASS",
      "detail": "1 non-loopback interface(s) administratively up; this does not prove carrier or connectivity."
    }
  ],
  "summary": {
    "passed": 4,
    "warnings": 0,
    "skipped": 0,
    "exit_code": 0,
    "read_only": true
  }
}
```

When `--json` and `--report NEW_FILE` are combined, the full JSON report is written to `NEW_FILE` and stdout prints `{"report_saved":"NEW_FILE","exit_code":0}`.

## Save a report

```bash
mkdir -p reports
./netcheck.sh --https --report reports/home.report.txt
./netcheck.sh --https --json --report reports/home.report.json
```

Choose a new filename; existing files, special files, and symlinks (including dangling symlinks) are refused via preflight checks and `set -o noclobber` (`O_CREAT | O_EXCL`). Report files are created with `0600` (`umask 077`) permissions, preserve the diagnostic exit status, and automatically remove incomplete output if interrupted (`SIGINT`, `SIGTERM`, `SIGHUP`) or if a write fails. Reports omit raw local IP addresses, route details, interface names, and socket addresses; review custom `--target` / `--url` values before sharing. Store reports under the ignored `reports/` folder (`*.report.txt` and `*.report.json` are also ignored in `.gitignore`).

## Test

```bash
bash -n netcheck.sh tests/run.sh publish.sh
shellcheck -x -P SCRIPTDIR netcheck.sh tests/run.sh publish.sh
bash tests/run.sh
```

[`tests/run.sh`](tests/run.sh) runs 154 deterministic scenarios covering healthy paths, missing links/routes, resolver fallbacks (`getent`, `resolvectl`, `dig`), HTTP/TLS errors, IPv4/IPv6/URL/flag-injection validation, symlink/overwrite refusal, `0600` permissions, `SIGTERM` report cleanup, JSON schema integrity, and sourced unit tests for `is_valid_ipv6` and `json_escape`. Command fixtures replace `ip`, `getent`, `dig`, `resolvectl`, `curl`, `ping`, `ss`, and `timeout`; the suite makes **no network requests**.

GitHub Actions ([`.github/workflows/checks.yml`](.github/workflows/checks.yml)) runs ShellCheck, `bash -n`, CLI `--help`/`--version` smoke checks, and `bash tests/run.sh` on every push and pull request using read-only `contents: read` permissions.

## Publish

With your GitHub CLI already signed in:

```bash
bash publish.sh
```

This creates public repository `cuzzaintit321/linux-network-doctor`, adds the repository description, and pushes the code. It stops if a local Git checkout or the remote repository already exists. Inspect any partially completed publication before retrying. This repository includes a proprietary [LICENSE](LICENSE). Public availability does not grant permission to redistribute or commercially reuse its original material; review the license and contact the author for separate commercial terms.

## Skills demonstrated

Defensive Bash scripting (`set -euo pipefail`, strict quoting, pure-Bash validation and JSON escaping), CLI argument hardening against flag injection, exit code semantics, bounded subprocess execution, atomic private file creation (`noclobber` + `umask 077` + signal cleanup), deterministic fixture testing without network access, and ShellCheck-enforced GitHub Actions CI. This is a portfolio troubleshooting aid, not a claim of professional incident response or production deployment.

## Commercial Licensing

Original proprietary material is reserved to Jason Paul Edwards. Commercial use, redistribution, resale and white-label licensing require prior written authorization and agreed licensing fees, except where existing licenses, applicable law or GitHub terms permit otherwise. Third-party materials retain their respective licenses.

For pricing and licensing inquiries, visit [jasonpauledwards.com](https://jasonpauledwards.com/). See [LICENSE](LICENSE) for applicable terms.
