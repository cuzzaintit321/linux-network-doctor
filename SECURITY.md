# Security Policy

## Supported versions

| Version | Supported |
| --- | --- |
| `1.1.x` | Yes |
| `< 1.1.0` | Upgrade to `1.1.x` |

## Security design and guarantees

`linux-network-doctor` is designed as a read-only local diagnostic CLI and enforces the following controls:

- **Strict input validation**: Rejects leading `-` option-like values, control characters, whitespace in network identifiers, non-canonical IPv4 octets, malformed IPv6 addresses, zone IDs, and non-`https://` URLs before invoking external tools.
- **Command option termination**: Passes `--` before user-controlled hosts/URLs on `getent`, `resolvectl`, `curl`, and `ping`, and disables `curl` (`.curlrc`) and `dig` (`.digrc`) user config files as well as proxy environment overrides (`--noproxy '*'`).
- **TLS & redirect hardening**: `--https` and `--url` verify TLS certificates, forbid embedded URL credentials (`user:pass@`), constrain protocols to `https`, and do not follow HTTP redirects.
- **Bounded execution**: Every subprocess check runs under GNU coreutils `timeout` with explicit limits (`1`–`300` seconds).
- **Safe report file creation**: `--report` refuses pre-existing files, special files, and symlinks (including dangling symlinks), creates new files with `umask 077` (`0600`) and `set -o noclobber`, and removes incomplete report files on write failures or `SIGINT`/`SIGTERM`/`SIGHUP`.
- **Minimal metadata exposure**: Reports omit raw interface names, local IP addresses, route hops, and socket addresses.
- **Zero-secret CI posture**: [`.github/workflows/checks.yml`](.github/workflows/checks.yml) runs offline fixture tests with `permissions: contents: read`.

## Reporting a vulnerability

Please **do not** disclose security vulnerabilities in public GitHub issues before coordination.

- Preferred: Open a private vulnerability report via GitHub Security Advisories on `cuzzaintit321/linux-network-doctor`.
- Alternative: Contact the maintainer directly through [jasonpauledwards.com](https://jasonpauledwards.com/).

Include:

1. A description of the vulnerability and affected CLI flags or validation functions.
2. Steps to reproduce cleanly (preferably using local mock inputs without external targets).
3. Potential impact and any suggested remediation.

The maintainer aims to acknowledge reports promptly and verify fixes with regression tests in [`tests/run.sh`](tests/run.sh).
