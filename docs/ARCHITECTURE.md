# Architecture

## Overview

`linux-network-doctor` is a self-contained, read-only Bash CLI (`netcheck.sh`) targeting Bash 4.2+ and Linux userland utilities. It separates network troubleshooting into independent diagnostic layers so a passing local link check never masks a routing, resolver, or TLS failure.

## Execution pipeline

```text
main()
  ├─► parse_args()
  │     ├─ validate_https_url()
  │     ├─ validate_host_or_ip()  ──► is_valid_ipv4() / is_valid_ipv6()
  │     ├─ validate_timeout()
  │     ├─ validate_report_path()
  │     └─ verify coreutils `timeout` exists
  ├─► [if --report] install EXIT/INT/TERM/HUP cleanup traps + open_report_fd() (fd 3, 0600, noclobber)
  ├─► run_checks()
  │     ├─ check_interfaces()       ──► `ip -o link show up`
  │     ├─ check_route()            ──► `ip -4|-6 route show default`
  │     ├─ check_resolution()       ──► `dig` (--dns) or `getent` -> `resolvectl` -> `dig`
  │     ├─ [if --https] check_https()
  │     ├─ [if --ping] check_ping()
  │     └─ [if --sockets] check_sockets()
  ├─► compute_exit_code()           ──► 1 if WARN > 0, 2 if SKIP > 0, else 0
  └─► emit_report()                 ──► emit_text_report() or emit_json_report() (via json_escape())
```

## Module responsibilities in `netcheck.sh`

### 1. Input validation (`validate_*`, `is_valid_*`)

All CLI inputs are validated before any external tool runs:

- **Option boundary checks (`require_option_value`, `require_eq_value`)**: Rejects missing values, empty strings, and option-like values starting with `-` to prevent flag injection into external binaries (`getent`, `curl`, `ping`, `dig`).
- **Host & IP literals (`validate_host_or_ip`, `is_valid_ipv4`, `is_valid_ipv6`)**:
  - Enforces ASCII (`LC_ALL=C`), rejects control characters, whitespace, URL delimiters, and numeric TLDs.
  - Enforces canonical 4-octet dotted-decimal IPv4 (`0`–`255` without leading zeros).
  - Validates full and compressed IPv6 syntax, including embedded IPv4 tails (`::ffff:192.0.2.1`), while rejecting zone IDs (`%eth0`) and malformed colons.
- **HTTPS URLs (`validate_https_url`)**: Permits only `https://`, rejects userinfo (`@`), backslashes, fragments (`#`), disallowed path/query characters, and out-of-range/leading-zero ports (`1`–`65535`). Extracts host into `REPLY` to synchronize `--target` when `--target` is omitted.
- **Timeouts & report paths (`validate_timeout`, `validate_report_path`)**: Constrains timeouts to `1`–`300` seconds and rejects leading `-`, control characters, whitespace-only strings, and trailing `/` directory paths.

### 2. Diagnostic probes (`check_*`)

Every external command runs under GNU coreutils `timeout` and uses `--` option termination where inputs appear (`getent`, `resolvectl`, `curl`, `ping`):

- **`check_interfaces`**: Inspects `ip -o link show up`, filters loopback (`lo`), and counts administratively up non-loopback interfaces without exposing interface names in reports.
- **`check_route`**: Inspects main-table default route for `-4` (default/IPv4/hostname) or `-6` (IPv6 targets).
- **`check_resolution`**:
  - When `--dns SERVER` is provided, requires a hostname target and executes `dig -r +short +timeout=T +tries=1 @SERVER -q TARGET -t A|AAAA`.
  - Otherwise tries `getent ahostsv4|ahostsv6 -- TARGET`, falling back to `resolvectl query -- TARGET` or `dig` for hostname targets.
- **`check_https`**: Executes `curl --disable --silent --output /dev/null --write-out '%{http_code}' --connect-timeout ... --max-time ... --proto '=https' --proto-redir '=https' --noproxy '*' -- URL`. Verifies TLS, ignores `.curlrc` and environment proxies, disables redirects, and validates HTTP status codes numerically.
- **`check_ping`**: Executes `ping -c 1 -W T -n -- TARGET`, disabling reverse DNS (`-n`) to prevent DNS stalls during ICMP checks.
- **`check_sockets`**: Counts non-header lines from `ss -tuln` without logging IP addresses or ports.

### 3. Safe reporting & escaping (`open_report_fd`, `emit_*`, `json_escape`)

- **Atomic private creation**: `open_report_fd` refuses existing files, special files, and symlinks (`-e` / `-L`), temporarily sets `umask 077` and `set -o noclobber`, opens file descriptor `3`, and restores the caller's `umask` and `noclobber` setting.
- **Signal-safe cleanup**: When `--report` creates a file, `main` registers `EXIT`, `INT`, `TERM`, and `HUP` handlers via `cleanup_pending_report()` so interrupted or failed runs unlink incomplete report files without touching pre-existing files.
- **Pure-Bash JSON serialization**: `json_escape()` runs under `LC_ALL=C` and escapes `\`, `"`, `\b`, `\f`, `\n`, `\r`, `\t`, and other control bytes (`\u00xx`) with zero external dependencies while preserving valid UTF-8 byte sequences.

### 4. Test architecture (`tests/run.sh`)

- Builds isolated mock directories (`bin/`, `timeout-only/`, `resolvectl-only/`, `dig-only/`, `empty-bin/`) in a temporary directory cleaned on `EXIT`.
- Replaces system binaries with controllable shell fixtures (`MOCK_*` environment variables) so tests execute offline with zero network traffic.
- Sources `netcheck.sh` (guarded by `if [[ "${BASH_SOURCE[0]:-}" == "$0" ]]`) to unit-test `is_valid_ipv6()` and `json_escape()` directly against Python's `json` parser.
