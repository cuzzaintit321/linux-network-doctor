#!/usr/bin/env bash
# Controlled command fixtures and unit tests: zero network requests are made.
set -euo pipefail
IFS=$'\n\t'

root=$(cd -- "$(dirname -- "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT

mkdir -p "$work/bin" "$work/timeout-only" "$work/empty-bin" "$work/resolvectl-only" "$work/dig-only"

write_mock() {
    local dest="$1"
    {
        printf '#!%s\n' "$BASH"
        cat
    } > "$dest"
    chmod +x "$dest"
}

write_mock "$work/bin/timeout" <<'SH'
shift
if [[ -n "${MOCK_TIMEOUT_EXIT:-}" ]]; then
    exit "$MOCK_TIMEOUT_EXIT"
fi
"$@"
SH

write_mock "$work/bin/ip" <<'SH'
if [[ -n "${MOCK_IP_READY_FIFO:-}" ]]; then
    printf 'ready\n' > "$MOCK_IP_READY_FIFO"
    read -r _ < "$MOCK_IP_FIFO" || true
fi
if [[ "${1:-}" == '-o' ]]; then
    printf '1: lo: <LOOPBACK,UP>\n'
    if [[ "${MOCK_LINK:-up}" == 'up' ]]; then
        printf '2: enp2s0: <BROADCAST,UP>\n'
    fi
elif [[ "${1:-}" == '-6' ]]; then
    if [[ "${MOCK_ROUTE6:-yes}" == 'yes' ]]; then
        printf 'default via 2001:db8::1 dev enp2s0\n'
    fi
else
    if [[ "${MOCK_ROUTE:-yes}" == 'yes' ]]; then
        printf 'default via 192.0.2.1 dev enp2s0\n'
    fi
fi
exit "${MOCK_IP_EXIT:-0}"
SH

write_mock "$work/bin/getent" <<'SH'
if [[ "${MOCK_DNS:-yes}" == 'yes' ]]; then
    printf '192.0.2.2 STREAM example.com\n'
else
    exit 2
fi
SH

write_mock "$work/bin/dig" <<'SH'
if [[ -n "${MOCK_DIG_LOG:-}" ]]; then
    printf '%s\n' "$*" > "$MOCK_DIG_LOG"
fi
if [[ "${MOCK_DIG_ERR:-0}" == '1' ]]; then
    printf ';; connection timed out; no servers could be reached\n'
    exit 9
fi
if [[ "${MOCK_DIG_NXDOMAIN:-0}" == '1' ]]; then
    exit 0
fi
if [[ "${MOCK_DIG_WS:-0}" == '1' ]]; then
    printf '   \n'
    exit 0
fi
printf '192.0.2.2\n'
exit 0
SH

write_mock "$work/bin/resolvectl" <<'SH'
if [[ "${MOCK_RESOLVECTL:-yes}" == 'yes' ]]; then
    printf 'example.com: 192.0.2.2\n'
    exit 0
fi
exit 1
SH

write_mock "$work/bin/curl" <<'SH'
if [[ -n "${MOCK_CURL_LOG:-}" ]]; then
    printf '%s\n' "$*" > "$MOCK_CURL_LOG"
fi
printf '%s' "${MOCK_HTTP:-200}"
exit "${MOCK_CURL_EXIT:-0}"
SH

write_mock "$work/bin/ping" <<'SH'
exit "${MOCK_PING_EXIT:-0}"
SH

write_mock "$work/bin/ss" <<'SH'
if [[ -n "${MOCK_SS_EXIT:-}" ]]; then
    exit "$MOCK_SS_EXIT"
fi
printf 'Netid State Recv-Q Send-Q Local Address:Port Peer Address:Port\n'
printf 'udp UNCONN 0 0 127.0.0.1:323 0.0.0.0:*\n'
printf 'tcp LISTEN 0 128 0.0.0.0:22 0.0.0.0:*\n'
exit 0
SH

cp "$work/bin/timeout" "$work/timeout-only/timeout"
cp "$work/bin/timeout" "$work/bin/ip" "$work/bin/resolvectl" "$work/resolvectl-only/"
cp "$work/bin/timeout" "$work/bin/ip" "$work/bin/dig" "$work/dig-only/"

export PATH="$work/bin:$PATH"
tests=0

assert_fail() {
    printf 'FAIL: %s\n' "$1" >&2
    if [[ -s "$work/output" ]]; then
        cat "$work/output" >&2
    fi
    exit 1
}

run() {
    local expected="$1" pattern="$2" status=0
    local child_path="${MOCK_PATH_OVERRIDE:-$PATH}"
    shift 2
    PATH="$child_path" "$BASH" "$root/netcheck.sh" "$@" > "$work/output" 2>&1 || status=$?
    if [[ "$status" != "$expected" ]] || ! grep -qF -- "$pattern" "$work/output"; then
        printf 'FAIL expected exit=%s pattern=%s got exit=%s\n' "$expected" "$pattern" "$status" >&2
        cat "$work/output" >&2
        exit 1
    fi
    tests=$((tests + 1))
}

run_json_valid() {
    local expected="$1"
    local child_path="${MOCK_PATH_OVERRIDE:-$PATH}"
    shift
    local status=0
    PATH="$child_path" "$BASH" "$root/netcheck.sh" --json "$@" > "$work/output" 2>"$work/stderr" || status=$?
    if [[ "$status" != "$expected" ]]; then
        cat "$work/stderr" >&2
        assert_fail "JSON run expected exit=$expected got exit=$status"
    fi
    if ! python3 -c 'import json,sys; json.load(sys.stdin)' < "$work/output"; then
        assert_fail "Output is not valid JSON"
    fi
    tests=$((tests + 1))
}

# 1. Baseline 17 compatibility scenarios + default no-arg check
run 0 '3 passed, 0 warnings'
run 0 '3 passed, 0 warnings' --target example.com
run 0 '4 passed, 0 warnings' --https
MOCK_DNS=no run 1 'did not resolve' --target example.com
MOCK_ROUTE=no run 1 'No default route' --target example.com
MOCK_LINK=down run 1 'No non-loopback' --target example.com
MOCK_HTTP=503 run 1 'HTTP 503' --https
MOCK_CURL_EXIT=60 run 1 'TLS verification' --https
run 2 'Target must be' --target 'https://example.com/'
run 2 'Missing value' --target
run 2 'Invalid hostname' --target 'bad..example'
run 0 '3 passed, 0 warnings' --target '192.0.2.1'
run 2 'Invalid IPv4 address' --target '256.1.2.3'
run 2 'Invalid IPv4 address' --target '999.999.999.999'
run 2 'Invalid IPv4 address' --target '192.168.001.1'
run 2 'Invalid IPv4 address' --target '0000.1.2.3'
run 0 'Report saved' --report "$work/report.txt"
[[ -s "$work/report.txt" ]] || assert_fail 'report.txt was not created or is empty'
run 2 'Cannot create report' --report "$work/report.txt"

# 2. Help, version, direct invocation, unknown options, and publish.sh CLI checks
run 0 'Usage: netcheck.sh' --help
run 0 'Usage: netcheck.sh' -h
run 0 'linux-network-doctor ' --version
run 0 'linux-network-doctor ' -V
run 2 'Unknown option:' --bogus-flag
if [[ -x "$root/netcheck.sh" ]]; then
    "$root/netcheck.sh" --help > "$work/output" 2>&1 || assert_fail 'Direct ./netcheck.sh --help failed'
    tests=$((tests + 1))
else
    assert_fail 'netcheck.sh is not executable'
fi
if [[ -x "$root/publish.sh" ]]; then
    "$root/publish.sh" --help > "$work/output" 2>&1 || assert_fail 'Direct ./publish.sh --help failed'
    tests=$((tests + 1))
else
    assert_fail 'publish.sh is not executable'
fi
pub_bad=0
"$BASH" "$root/publish.sh" --invalid-opt > "$work/output" 2>&1 || pub_bad=$?
[[ "$pub_bad" == 2 ]] || assert_fail "publish.sh --invalid-opt expected exit 2 got $pub_bad"
tests=$((tests + 1))

# 3. Flag injection, control chars, whitespace, and --opt= validation
run 2 'cannot be empty or start with "-"' --target '-v'
run 2 'cannot be empty or start with "-"' --target '--help'
run 2 'without leading "-"' --target=-k
run 2 'Missing value for --target=' --target=
run 2 'cannot be empty or start with "-"' --dns '-o'
run 2 'without leading "-"' --dns=-evil
run 2 'Missing value for --dns=' --dns=
run 2 'cannot be empty or start with "-"' --url '-k'
run 2 'without leading "-"' --url=--insecure
run 2 'Missing value for --url=' --url=
run 2 'without leading "-"' --https=-k
run 2 'Missing value for --https=' --https=
run 2 'Missing or invalid value for --https' --https ''
run 2 'Unknown option: -k' --https -k
run 2 'cannot be empty or start with "-"' --report '-o'
run 2 'without leading "-"' --report=-o
run 2 'Missing value for --report=' --report=
run 2 'Invalid report path' --report "$work/trailing/"
run 2 'cannot be empty or start with "-"' --timeout '-5'
run 2 'Invalid timeout' --timeout=0
run 2 'Invalid timeout' --timeout 301
run 2 'Invalid timeout' --timeout 05
run 2 'Invalid timeout' --timeout abc
run 2 'without leading "-" or whitespace' --target $'example.com\nevil'
run 2 'without leading "-" or whitespace' --target $'example.com\revil'
run 2 'without leading "-" or whitespace' --target 'example.com evil'
run 2 'without leading "-" or whitespace' --dns $'1.1.1.1\t'
run 2 'without leading "-" or whitespace' --url $'https://example.com/\n'
run 2 'Invalid report path' --report "$work/bad"$'\n'"name.txt"

# 4. Strict IPv4, IPv6, hostname, and https:// URL validation
run 2 'Invalid IPv4 address' --target '127.1'
run 2 'Invalid IPv4 address' --target '2130706433'
run 2 'Invalid IPv4 address' --target '192.168.1'
run 2 'Invalid IPv4 address' --target '1.2.3.4.5'
run 2 'top-level label cannot be numeric' --target 'example.123'
run 2 'Target must be' --target 'example.com:443'

# Valid IPv6 literals
run 0 'IPv6 default route' --target '::1'
run 0 'IPv6 default route' --target '2001:db8::1'
run 0 'IPv6 default route' --target 'fe80::1ff:fe23:4567:890a'
run 0 'IPv6 default route' --target '::ffff:192.0.2.1'
run 0 'IPv6 default route' --target '2001:0db8:85a3:0000:0000:8a2e:0370:7334'

# Invalid IPv6 literals
run 2 'valid IPv6 address' --target '2001:db8:::1'
run 2 'valid IPv6 address' --target '2001:db8::1::2'
run 2 'valid IPv6 address' --target '1:2:3:4:5:6:7:8:9'
run 2 'valid IPv6 address' --target '1:2:3:4:5:6:7::8'
run 2 'valid IPv6 address' --target '2001:db8::12345'
run 2 'valid IPv6 address' --target 'gggg::1'
run 2 'valid IPv6 address' --target ':2001:db8::1'
run 2 'valid IPv6 address' --target '2001:db8::1:'
run 2 'valid IPv6 address' --target 'fe80::1%eth0'
run 2 'valid IPv6 address' --target '2001:db8::999.0.2.1'

# Valid & invalid https:// URLs
MOCK_CURL_LOG="$work/curl_args.log" run 0 '4 passed, 0 warnings' --https 'https://example.com/healthz?check=1'
grep -qF -- '--disable' "$work/curl_args.log" || assert_fail 'curl missing --disable'
grep -qF -- '--proto =https' "$work/curl_args.log" || assert_fail 'curl missing --proto =https'
grep -qF -- '--max-time' "$work/curl_args.log" || assert_fail 'curl missing --max-time'
grep -qF -- '--connect-timeout' "$work/curl_args.log" || assert_fail 'curl missing --connect-timeout'
grep -qF -- '-- https://example.com/healthz?check=1' "$work/curl_args.log" || assert_fail 'curl missing -- URL'
tests=$((tests + 1))

MOCK_CURL_LOG="$work/curl_v6.log" run 0 '4 passed, 0 warnings' --url 'https://[2001:db8::1]:8443/status'
grep -qF -- 'https://[2001:db8::1]:8443/status' "$work/curl_v6.log" || assert_fail 'IPv6 URL not passed cleanly to curl'
tests=$((tests + 1))

run 0 '4 passed, 0 warnings' --https='https://192.0.2.1:443/'
run 0 '4 passed, 0 warnings' --url 'https://example.com'
run 0 '4 passed, 0 warnings' --url 'https://example.com:65535/'
run 0 '4 passed, 0 warnings' --url 'https://example.com:1/'
run 0 '4 passed, 0 warnings' --url 'https://[2001:db8::1]/path'
run 2 'only the https:// scheme' --https 'http://example.com/'
run 2 'only the https:// scheme' --url 'ftp://example.com/'
run 2 'only the https:// scheme' --url 'file:///etc/passwd'
run 2 'userinfo is not permitted' --url 'https://user:pass@example.com/'
run 2 'port must be between 1 and 65535' --url 'https://example.com:0/'
run 2 'port must be between 1 and 65535' --url 'https://example.com:080/'
run 2 'port must be between 1 and 65535' --url 'https://example.com:65536/'
run 2 'backslashes are not permitted' --url 'https://example.com\evil'
run 2 'disallowed characters' --url 'https://example.com/"bad"'
run 2 'disallowed characters' --url 'https://example.com/#frag'
run 2 'missing host' --url 'https:///missinghost'

# 5. Report file security: symlinks, dangling symlinks, missing parent dir, private permissions
ln -s "$work/report.txt" "$work/existing_symlink.txt"
run 2 'Cannot create report' --report "$work/existing_symlink.txt"
ln -s "$work/should_not_exist.txt" "$work/dangling_symlink.txt"
run 2 'Cannot create report' --report "$work/dangling_symlink.txt"
[[ ! -e "$work/should_not_exist.txt" ]] || assert_fail 'Dangling symlink target was created!'
run 2 'Cannot create report' --report "$work/no-such-dir/report.txt"
perms=$(stat -c '%a' "$work/report.txt")
[[ "$perms" == '600' ]] || assert_fail "Expected report permissions 600, got $perms"
tests=$((tests + 1))

# 6. External tools: dig (--dns), ping (--ping), ss (--sockets), timeout (124), malformed curl stdout
MOCK_DIG_LOG="$work/dig_args.log" run 0 'via DNS server 192.0.2.53' --target example.com --dns 192.0.2.53 --timeout 4
grep -qF -- '-r' "$work/dig_args.log" || assert_fail 'dig missing -r'
grep -qF -- '@192.0.2.53' "$work/dig_args.log" || assert_fail 'dig missing @server'
grep -qF -- '-q example.com' "$work/dig_args.log" || assert_fail 'dig missing -q target'
tests=$((tests + 1))

MOCK_DIG_NXDOMAIN=1 run 1 'did not resolve' --target example.com --dns 192.0.2.53
MOCK_DIG_WS=1 run 1 'did not resolve' --target example.com --dns 192.0.2.53
MOCK_DIG_ERR=1 run 1 'did not resolve' --target example.com --dns 192.0.2.53
run 2 'numeric IP literal' --target 192.0.2.1 --dns 192.0.2.53
run 0 '5 passed, 0 warnings' --ping --sockets --timeout 3
MOCK_PING_EXIT=1 run 1 'ICMP echo did not succeed' --ping
MOCK_SS_EXIT=1 run 1 'Socket inspection failed' --sockets
MOCK_IP_EXIT=2 run 1 'Inspection failed (exit 2)' --target example.com
MOCK_TIMEOUT_EXIT=124 run 1 'timed out' --target example.com --https --ping --sockets --dns 192.0.2.53
MOCK_HTTP=$'500 "bad"\nline' run 1 'unexpected non-numeric status' --https
(cd -- "$work" && "$BASH" "$root/netcheck.sh" --report local-report.txt > "$work/output" 2>&1) || assert_fail 'Relative filename --report failed'
[[ -s "$work/local-report.txt" ]] || assert_fail 'local-report.txt empty'
tests=$((tests + 1))

# Graceful SIGTERM cleanup removes incomplete --report file without touching existing files
mkfifo "$work/ready.fifo" "$work/ip.fifo"
MOCK_IP_READY_FIFO="$work/ready.fifo" MOCK_IP_FIFO="$work/ip.fifo" "$BASH" "$root/netcheck.sh" --report "$work/sigterm-report.txt" > "$work/sigterm.out" 2>&1 &
sig_pid=$!
read -r _ < "$work/ready.fifo"
kill -TERM "$sig_pid" 2>/dev/null || true
: > "$work/ip.fifo" 2>/dev/null || true
sig_rc=0
wait "$sig_pid" || sig_rc=$?
[[ "$sig_rc" == 143 ]] || assert_fail "SIGTERM run expected exit 143 got $sig_rc"
[[ ! -e "$work/sigterm-report.txt" ]] || assert_fail 'Incomplete report file left behind after SIGTERM'
[[ -s "$work/report.txt" ]] || assert_fail 'Existing report.txt was altered'
tests=$((tests + 1))

# 7. Missing optional commands & missing timeout on isolated PATH
MOCK_PATH_OVERRIDE="$work/timeout-only" run 2 '0 passed, 0 warnings, 3 skipped' --target example.com
MOCK_PATH_OVERRIDE="$work/timeout-only" run 2 '0 passed, 0 warnings, 6 skipped' --https --ping --sockets --target example.com
MOCK_PATH_OVERRIDE="$work/resolvectl-only" run 0 'resolved using resolvectl' --target example.com
MOCK_PATH_OVERRIDE="$work/dig-only" run 0 'resolved (A) using dig' --target example.com
MOCK_PATH_OVERRIDE="$work/dig-only" run 2 'getent missing and forward DNS lookup skipped' --target 192.0.2.1
MOCK_PATH_OVERRIDE="$work/empty-bin" run 2 'Missing coreutils timeout' --target example.com

# 8. JSON output & pure-Bash json_escape unit tests (quotes, backslashes, newlines, control chars, &)
run_json_valid 0 --target example.com --https --ping --sockets --timeout 5
python3 - <<'PY' "$work/output"
import json, sys
with open(sys.argv[1], 'r', encoding='utf-8') as f:
    data = json.load(f)
assert data['tool'] == 'linux-network-doctor'
assert data['target'] == 'example.com'
assert data['options']['https'] is True
assert data['options']['ping'] is True
assert data['options']['sockets'] is True
assert data['options']['timeout_seconds'] == 5
assert data['summary']['passed'] == 6
assert data['summary']['warnings'] == 0
assert data['summary']['skipped'] == 0
assert data['summary']['exit_code'] == 0
assert data['summary']['read_only'] is True
assert len(data['checks']) == 6
PY
tests=$((tests + 1))

quote_report="$work/my \"quoted\" & report.json"
run_json_valid 0 --report "$quote_report" --target example.com
python3 - <<'PY' "$work/output" "$quote_report"
import json, sys
with open(sys.argv[1], 'r', encoding='utf-8') as f:
    outer = json.load(f)
assert outer['report_saved'] == sys.argv[2]
assert outer['exit_code'] == 0
with open(sys.argv[2], 'r', encoding='utf-8') as f:
    inner = json.load(f)
assert inner['summary']['passed'] == 3
PY
tests=$((tests + 1))

run_json_valid 2 --url 'https://[2001:db8::1]:8443/status' --dns 192.0.2.53
python3 - <<'PY' "$work/output"
import json, sys
with open(sys.argv[1], 'r', encoding='utf-8') as f:
    data = json.load(f)
assert data['target'] == '2001:db8::1'
assert data['options']['https'] is True
assert data['options']['https_url'] == 'https://[2001:db8::1]:8443/status'
assert data['options']['dns_server'] == '192.0.2.53'
assert data['summary']['skipped'] == 1
assert data['summary']['exit_code'] == 2
PY
tests=$((tests + 1))

run_json_valid 0 --url 'https://example.com/healthz' --dns 192.0.2.53
python3 - <<'PY' "$work/output"
import json, sys
with open(sys.argv[1], 'r', encoding='utf-8') as f:
    data = json.load(f)
assert data['target'] == 'example.com'
assert data['options']['https_url'] == 'https://example.com/healthz'
assert data['options']['dns_server'] == '192.0.2.53'
assert data['summary']['passed'] == 4
assert data['summary']['exit_code'] == 0
PY
tests=$((tests + 1))

MOCK_DNS=no run_json_valid 1 --target example.com
python3 -c 'import json,sys; d=json.load(sys.stdin); assert d["summary"]["warnings"]==1 and d["summary"]["exit_code"]==1' < "$work/output" || assert_fail 'JSON warning summary mismatch'
tests=$((tests + 1))

MOCK_PATH_OVERRIDE="$work/timeout-only" run_json_valid 2 --target example.com
python3 -c 'import json,sys; d=json.load(sys.stdin); assert d["summary"]["skipped"]==3 and d["summary"]["exit_code"]==2' < "$work/output" || assert_fail 'JSON skip summary mismatch'
tests=$((tests + 1))

# Unit test json_escape and validators by sourcing netcheck.sh
# shellcheck source=../netcheck.sh
source "$root/netcheck.sh"

for valid_v6 in '::' '::1' '1::' '1:2:3:4:5:6:7:8' '1:2:3:4:5::192.0.2.1'; do
    is_valid_ipv6 "$valid_v6" || assert_fail "Expected valid IPv6: $valid_v6"
    tests=$((tests + 1))
done
for invalid_v6 in '1:2:3:4:5:6::192.0.2.1' '192.0.2.1::1' '::ffff:.192.0.2.1' '2001:db8::1:' ':'; do
    if is_valid_ipv6 "$invalid_v6"; then
        assert_fail "Expected invalid IPv6: $invalid_v6"
    fi
    tests=$((tests + 1))
done

test_json_strings=(
    'plain ascii'
    'double "quotes" here'
    'back\slash\path'
    $'line1\nline2\nline3'
    $'car\rreturn'
    $'tab\tseparated'
    $'back\bspace\fform'
    $'esc\x1b[31mred\x1b[0m'
    $'\x01\x7f'
    "single 'quotes' & <tags>"
    'ampersand & && \ test'
    'utf8 café & "quotes"'
)

for raw in "${test_json_strings[@]}"; do
    escaped=$(json_escape "$raw")
    python3 -c 'import json, sys; parsed = json.loads("\"" + sys.argv[1] + "\""); assert parsed == sys.argv[2], (parsed, sys.argv[2])' "$escaped" "$raw" || assert_fail "json_escape mismatch for: $raw"
    tests=$((tests + 1))
done

printf 'PASS: %d scenarios; no network requests made\n' "$tests"
