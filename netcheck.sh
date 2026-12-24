#!/usr/bin/env bash
# Read-only Linux network diagnostics. Bash 4.2+, Linux, coreutils timeout.
set -euo pipefail
IFS=$'\n\t'

readonly VERSION='1.1.0'

target='example.com'
target_type='hostname'
target_explicit=0
https=0
https_url=''
dns_server=''
ping_check=0
sockets_check=0
timeout_override=''
json_output=0
report=''
report_pending=0
captured_at=''

warns=0
skips=0
passes=0
declare -a check_states=()
declare -a check_names=()
declare -a check_details=()

usage() {
    printf '%s\n' \
        "Linux Network Doctor v${VERSION}" \
        'Usage: netcheck.sh [OPTIONS]' \
        '' \
        'Read-only checks for Linux network interfaces, default route, DNS resolution,' \
        'and optional HTTPS, ICMP ping, or listening-socket inspection.' \
        '' \
        'Options:' \
        '  --target HOST          ASCII hostname, IPv4, or IPv6 target (default: example.com)' \
        '  --https [URL]          Run verified HTTPS GET check (or --https=URL)' \
        '  --url URL              Explicit https:// URL for HTTPS check (sets target if unset)' \
        '  --dns SERVER           Query specific DNS resolver (IPv4/IPv6/hostname via dig)' \
        '  --ping                 Run single bounded ICMP echo check against target' \
        '  --sockets              Count listening/bound TCP/UDP sockets via ss' \
        '  --timeout SECONDS      Per-check timeout in seconds (1-300)' \
        '  --json                 Emit structured JSON output' \
        '  --report NEW_FILE      Write output atomically to a new file (refuses overwrites/symlinks)' \
        '  -V, --version          Print version and exit' \
        '  -h, --help             Print this help text and exit' \
        '' \
        'Exit codes:' \
        '  0  All requested checks passed' \
        '  1  One or more checks reported a warning' \
        '  2  Invalid CLI input, missing timeout utility, report write error, or skipped check'
}

version() {
    printf 'linux-network-doctor %s\n' "$VERSION"
}

has_control_or_space() {
    local val="$1"
    local LC_ALL=C
    [[ "$val" == *[[:cntrl:]]* || "$val" == *[[:space:]]* ]]
}

has_control_chars() {
    local val="$1"
    local LC_ALL=C
    [[ "$val" == *[[:cntrl:]]* ]]
}

is_valid_ipv4() {
    local addr="$1"
    local emit_errors="${2:-0}"
    local LC_ALL=C
    local -a octets=()
    local octet

    if [[ ! "$addr" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
        if ((emit_errors)); then
            printf 'Invalid IPv4 address: must use 4 canonical dotted-decimal octets.\n' >&2
        fi
        return 1
    fi

    IFS='.' read -r -a octets <<< "$addr"
    ((${#octets[@]} == 4)) || return 1

    for octet in "${octets[@]}"; do
        if [[ -z "$octet" ]] || ((${#octet} > 3)) || [[ "$octet" == 0[0-9]* ]]; then
            if ((emit_errors)); then
                printf 'Invalid IPv4 address: octets must use canonical decimal form.\n' >&2
            fi
            return 1
        fi
        if ((10#$octet > 255)); then
            if ((emit_errors)); then
                printf 'Invalid IPv4 address: an octet exceeds 255.\n' >&2
            fi
            return 1
        fi
    done
    return 0
}

is_valid_ipv6() {
    local addr="$1"
    local LC_ALL=C
    local has_double_colon=0
    local embedded_ipv4=0
    local left='' right='' tail_seg=''
    local -a left_parts=() right_parts=()
    local part group_count=0

    [[ -n "$addr" ]] || return 1
    [[ "$addr" == *:* ]] || return 1
    [[ "$addr" =~ ^[0-9A-Fa-f:.]+$ ]] || return 1
    [[ "$addr" != *:::* ]] || return 1

    if [[ "$addr" == :* && "$addr" != ::* ]]; then
        return 1
    fi
    if [[ "$addr" == *: && "$addr" != *:: ]]; then
        return 1
    fi

    if [[ "$addr" == *::* ]]; then
        has_double_colon=1
        left="${addr%%::*}"
        right="${addr#*::}"
        if [[ "$right" == *::* ]]; then
            return 1
        fi
    else
        left="$addr"
    fi

    if [[ "$addr" == *.* ]]; then
        if ((has_double_colon)); then
            if [[ "$left" == *.* ]]; then
                return 1
            fi
            if [[ "$right" == *:* ]]; then
                tail_seg="${right##*:}"
                right="${right%:*}"
            else
                tail_seg="$right"
                right=''
            fi
        else
            tail_seg="${left##*:}"
            left="${left%:*}"
        fi
        is_valid_ipv4 "$tail_seg" || return 1
        embedded_ipv4=1
    fi

    if [[ -n "$left" ]]; then
        [[ "$left" != :* && "$left" != *: ]] || return 1
        IFS=':' read -r -a left_parts <<< "$left"
        for part in "${left_parts[@]}"; do
            [[ "$part" =~ ^[0-9A-Fa-f]{1,4}$ ]] || return 1
            group_count=$((group_count + 1))
        done
    fi

    if [[ -n "$right" ]]; then
        [[ "$right" != :* && "$right" != *: ]] || return 1
        IFS=':' read -r -a right_parts <<< "$right"
        for part in "${right_parts[@]}"; do
            [[ "$part" =~ ^[0-9A-Fa-f]{1,4}$ ]] || return 1
            group_count=$((group_count + 1))
        done
    fi

    if ((embedded_ipv4)); then
        group_count=$((group_count + 2))
    fi

    if ((has_double_colon)); then
        ((group_count < 8)) || return 1
    else
        ((group_count == 8)) || return 1
    fi
    return 0
}

# Validates hostname, IPv4, or IPv6 (when allow_ipv6=1). Prints detected type via REPLY.
validate_host_or_ip() {
    local val="$1"
    local label="$2"
    local allow_ipv6="${3:-1}"
    local LC_ALL=C
    local -a labels=()
    local lbl last_lbl

    if [[ -z "$val" || "$val" == -* ]] || has_control_or_space "$val"; then
        printf '%s must be a non-empty hostname or IP address without leading "-" or whitespace.\n' "$label" >&2
        return 2
    fi

    if [[ "$val" == */* || "$val" == *@* || "$val" == *\\* || "$val" == *\?* || "$val" == *#* ]]; then
        printf '%s must be an ASCII hostname, IPv4 address, or IPv6 address, without URL or port.\n' "$label" >&2
        return 2
    fi

    if [[ "$val" == *:* ]]; then
        if ((allow_ipv6)) && is_valid_ipv6 "$val"; then
            REPLY='ipv6'
            return 0
        fi
        printf '%s must be a valid IPv6 address, IPv4 address, or ASCII hostname (without URL or port).\n' "$label" >&2
        return 2
    fi

    if [[ "$val" =~ ^[0-9]+(\.[0-9]+)*$ ]]; then
        is_valid_ipv4 "$val" 1 || return 2
        REPLY='ipv4'
        return 0
    fi

    if ((${#val} > 253)) || [[ ! "$val" =~ ^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$ ]]; then
        printf '%s must be an ASCII hostname or IP address, without URL or port.\n' "$label" >&2
        return 2
    fi

    IFS='.' read -r -a labels <<< "$val"
    for lbl in "${labels[@]}"; do
        if [[ -z "$lbl" ]] || ((${#lbl} > 63)) || [[ "$lbl" == -* || "$lbl" == *- ]]; then
            printf 'Invalid hostname label.\n' >&2
            return 2
        fi
    done

    last_lbl="${labels[${#labels[@]} - 1]}"
    if [[ "$last_lbl" =~ ^[0-9]+$ ]]; then
        printf 'Invalid hostname: top-level label cannot be numeric.\n' >&2
        return 2
    fi

    REPLY='hostname'
    return 0
}

# Validates strict https:// URL; stores extracted host in REPLY.
validate_https_url() {
    local url="$1"
    local LC_ALL=C
    local rest authority suffix='' host='' port=''

    if [[ -z "$url" || "$url" == -* ]] || has_control_or_space "$url"; then
        printf 'HTTPS URL must be a non-empty https:// URL without leading "-" or whitespace.\n' >&2
        return 2
    fi

    if [[ "$url" == *\\* ]]; then
        printf 'Invalid HTTPS URL: backslashes are not permitted.\n' >&2
        return 2
    fi

    if [[ "$url" != https://* ]]; then
        printf 'Invalid HTTPS URL: only the https:// scheme is permitted.\n' >&2
        return 2
    fi

    rest="${url#https://}"
    if [[ -z "$rest" || "$rest" == [/?#]* ]]; then
        printf 'Invalid HTTPS URL: missing host.\n' >&2
        return 2
    fi

    if [[ "$rest" =~ ^([^/?#]+)([/?#].*)$ ]]; then
        authority="${BASH_REMATCH[1]}"
        suffix="${BASH_REMATCH[2]}"
    else
        authority="$rest"
    fi

    local suffix_re='^[/?][A-Za-z0-9._~:/?&=+%,-]*$'
    if [[ -n "$suffix" ]] && [[ ! "$suffix" =~ $suffix_re ]]; then
        printf 'Invalid HTTPS URL: path or query contains disallowed characters.\n' >&2
        return 2
    fi

    if [[ "$authority" == *@* ]]; then
        printf 'Invalid HTTPS URL: embedded userinfo is not permitted.\n' >&2
        return 2
    fi

    if [[ "$authority" == \[* ]]; then
        if [[ "$authority" =~ ^\[([^]]+)\](:([0-9]+))?$ ]]; then
            host="${BASH_REMATCH[1]}"
            port="${BASH_REMATCH[3]:-}"
            if ! is_valid_ipv6 "$host"; then
                printf 'Invalid HTTPS URL: malformed IPv6 host.\n' >&2
                return 2
            fi
        else
            printf 'Invalid HTTPS URL: malformed bracketed host.\n' >&2
            return 2
        fi
    else
        if [[ "$authority" == *\[* || "$authority" == *\]* ]]; then
            printf 'Invalid HTTPS URL: unexpected bracket in host.\n' >&2
            return 2
        fi
        if [[ "$authority" == *:* ]]; then
            host="${authority%%:*}"
            port="${authority#*:}"
            if [[ -z "$host" || -z "$port" || "$host" == *:* || "$port" == *:* ]]; then
                printf 'Invalid HTTPS URL: malformed host or port.\n' >&2
                return 2
            fi
        else
            host="$authority"
        fi
        validate_host_or_ip "$host" 'HTTPS URL host' 0 || return 2
    fi

    if [[ -n "$port" ]]; then
        if [[ ! "$port" =~ ^[1-9][0-9]{0,4}$ ]] || ((10#$port > 65535)); then
            printf 'Invalid HTTPS URL: port must be between 1 and 65535.\n' >&2
            return 2
        fi
    fi

    REPLY="$host"
    return 0
}

validate_timeout() {
    local val="$1"
    local LC_ALL=C

    if [[ -z "$val" || "$val" == -* ]] || has_control_or_space "$val"; then
        printf 'Invalid timeout: provide an integer between 1 and 300 seconds.\n' >&2
        return 2
    fi
    if [[ ! "$val" =~ ^[1-9][0-9]{0,2}$ ]] || ((10#$val > 300)); then
        printf 'Invalid timeout: provide an integer between 1 and 300 seconds.\n' >&2
        return 2
    fi
}

validate_report_path() {
    local val="$1"

    if [[ -z "$val" || "$val" == -* || "$val" == */ ]] || has_control_chars "$val" || [[ "$val" =~ ^[[:space:]]+$ ]]; then
        printf 'Invalid report path: provide a non-empty file path without leading "-" or control characters.\n' >&2
        return 2
    fi
}

json_escape() {
    local s="$1"
    local LC_ALL=C
    local out='' i len ch code hex

    if [[ "$s" != *\\* && "$s" != *\"* && "$s" != *[[:cntrl:]]* ]]; then
        printf '%s' "$s"
        return 0
    fi

    len=${#s}
    for ((i = 0; i < len; ++i)); do
        ch="${s:i:1}"
        case "$ch" in
            "\\") out+="\\\\" ;;
            '"') out+='\"' ;;
            $'\b') out+='\b' ;;
            $'\f') out+='\f' ;;
            $'\n') out+='\n' ;;
            $'\r') out+='\r' ;;
            $'\t') out+='\t' ;;
            [[:cntrl:]])
                printf -v code '%d' "'$ch"
                printf -v hex '\\u%04x' "$code"
                out+="$hex"
                ;;
            *) out+="$ch" ;;
        esac
    done
    printf '%s' "$out"
}

require_option_value() {
    local opt="$1" argc="$2" val="${3:-}"
    if ((argc < 2)); then
        printf 'Missing value for %s\n' "$opt" >&2
        return 2
    fi
    if [[ -z "$val" || "$val" == -* ]]; then
        printf 'Missing or invalid value for %s (values cannot be empty or start with "-")\n' "$opt" >&2
        return 2
    fi
}

require_eq_value() {
    local opt_name="$1" val="$2"
    if [[ -z "$val" ]]; then
        printf 'Missing value for %s=\n' "$opt_name" >&2
        return 2
    fi
}

parse_args() {
    local url_host

    while (($#)); do
        case "$1" in
            --target)
                require_option_value "$1" "$#" "${2:-}" || exit 2
                target="$2"
                target_explicit=1
                shift 2
                ;;
            --target=*)
                require_eq_value '--target' "${1#*=}" || exit 2
                target="${1#*=}"
                target_explicit=1
                shift
                ;;
            --report)
                require_option_value "$1" "$#" "${2:-}" || exit 2
                report="$2"
                shift 2
                ;;
            --report=*)
                require_eq_value '--report' "${1#*=}" || exit 2
                report="${1#*=}"
                shift
                ;;
            --dns)
                require_option_value "$1" "$#" "${2:-}" || exit 2
                dns_server="$2"
                shift 2
                ;;
            --dns=*)
                require_eq_value '--dns' "${1#*=}" || exit 2
                dns_server="${1#*=}"
                shift
                ;;
            --timeout)
                require_option_value "$1" "$#" "${2:-}" || exit 2
                timeout_override="$2"
                shift 2
                ;;
            --timeout=*)
                require_eq_value '--timeout' "${1#*=}" || exit 2
                timeout_override="${1#*=}"
                shift
                ;;
            --https)
                https=1
                if (($# >= 2)) && [[ "$2" != -* ]]; then
                    if [[ -z "$2" ]]; then
                        printf 'Missing or invalid value for --https (URL cannot be empty)\n' >&2
                        exit 2
                    fi
                    https_url="$2"
                    shift 2
                else
                    shift
                fi
                ;;
            --https=*)
                https=1
                require_eq_value '--https' "${1#*=}" || exit 2
                https_url="${1#*=}"
                shift
                ;;
            --url)
                require_option_value "$1" "$#" "${2:-}" || exit 2
                https=1
                https_url="$2"
                shift 2
                ;;
            --url=*)
                https=1
                require_eq_value '--url' "${1#*=}" || exit 2
                https_url="${1#*=}"
                shift
                ;;
            --ping)
                ping_check=1
                shift
                ;;
            --sockets)
                sockets_check=1
                shift
                ;;
            --json)
                json_output=1
                shift
                ;;
            --version|-V)
                version
                exit 0
                ;;
            --help|-h)
                usage
                exit 0
                ;;
            *)
                printf 'Unknown option: %s\n' "$1" >&2
                usage >&2
                exit 2
                ;;
        esac
    done

    if [[ -n "$https_url" ]]; then
        validate_https_url "$https_url" || exit 2
        url_host="$REPLY"
        if ((target_explicit == 0)); then
            target="$url_host"
        fi
    fi

    validate_host_or_ip "$target" 'Target' 1 || exit 2
    target_type="$REPLY"

    if [[ -n "$dns_server" ]]; then
        validate_host_or_ip "$dns_server" 'DNS server' 1 || exit 2
    fi

    if [[ -n "$timeout_override" ]]; then
        validate_timeout "$timeout_override" || exit 2
    fi

    if [[ -n "$report" ]]; then
        validate_report_path "$report" || exit 2
    fi

    if ! command -v timeout >/dev/null 2>&1; then
        printf 'Missing coreutils timeout; checks cannot run with bounded waits.\n' >&2
        exit 2
    fi
}

result() {
    local state="$1" name="$2" detail="$3"
    check_states+=("$state")
    check_names+=("$name")
    check_details+=("$detail")
    case "$state" in
        PASS) passes=$((passes + 1)) ;;
        WARN) warns=$((warns + 1)) ;;
        SKIP) skips=$((skips + 1)) ;;
    esac
}

check_interfaces() {
    local t="${timeout_override:-5}"
    local output='' code=0 line found=0

    if ! command -v ip >/dev/null 2>&1; then
        result SKIP 'Interfaces' 'ip command missing (iproute2/iproute).'
        return
    fi

    output=$(timeout "${t}s" ip -o link show up 2>/dev/null) || code=$?
    if ((code != 0)); then
        if ((code == 124)); then
            result WARN 'Interfaces' "Inspection timed out after ${t}s."
        else
            result WARN 'Interfaces' "Inspection failed (exit $code)."
        fi
        return
    fi

    while IFS= read -r line; do
        [[ -z "$line" ]] && continue
        [[ "$line" =~ ^[0-9]+:[[:space:]]+lo: ]] && continue
        found=$((found + 1))
    done <<< "$output"

    if ((found)); then
        result PASS 'Interfaces' "$found non-loopback interface(s) administratively up; this does not prove carrier or connectivity."
    else
        result WARN 'Interfaces' 'No non-loopback interfaces are administratively up.'
    fi
}

check_route() {
    local t="${timeout_override:-5}"
    local output='' code=0
    local family='-4' label='IPv4 default route'

    if [[ "$target_type" == 'ipv6' ]]; then
        family='-6'
        label='IPv6 default route'
    fi

    if ! command -v ip >/dev/null 2>&1; then
        result SKIP "$label" 'ip command missing.'
        return
    fi

    output=$(timeout "${t}s" ip "$family" route show default 2>/dev/null) || code=$?
    if ((code == 124)); then
        result WARN "$label" "Inspection timed out after ${t}s."
    elif ((code != 0)); then
        result WARN "$label" "Inspection failed (exit $code)."
    elif [[ -n "$output" ]]; then
        result PASS "$label" 'A default route exists in the main table; reachability is not proven.'
    else
        if [[ "$family" == '-4' ]]; then
            result WARN "$label" 'No default route in the main IPv4 table. IPv6-only or policy-routed hosts may still work.'
        else
            result WARN "$label" 'No default route in the main IPv6 table. Policy-routed or IPv4-only hosts may still work.'
        fi
    fi
}

check_resolution() {
    local t="${timeout_override:-8}"
    local output='' code=0 qtype='A' db='ahostsv4' proto='IPv4'

    if [[ "$target_type" == 'ipv6' ]]; then
        qtype='AAAA'
        db='ahostsv6'
        proto='IPv6'
    fi

    if [[ -n "$dns_server" ]]; then
        if [[ "$target_type" != 'hostname' ]]; then
            result SKIP 'Name resolution' "Target $target is a numeric IP literal; forward DNS lookup via --dns skipped."
            return
        fi
        if ! command -v dig >/dev/null 2>&1; then
            result SKIP 'Name resolution' 'dig command missing (bind-utils/dnsutils) for --dns lookup.'
            return
        fi
        output=$(timeout "${t}s" dig -r +short "+timeout=$t" +tries=1 "@$dns_server" -q "$target" -t "$qtype" 2>/dev/null) || code=$?
        if ((code == 0)) && [[ -n "${output//[[:space:]]/}" && "$output" != *";;"* ]]; then
            result PASS 'Name resolution' "$target resolved ($qtype) via DNS server $dns_server."
        elif ((code == 124)); then
            result WARN 'Name resolution' "$target lookup via DNS server $dns_server timed out after ${t}s."
        else
            result WARN 'Name resolution' "$target did not resolve ($qtype) via DNS server $dns_server (exit $code)."
        fi
        return
    fi

    if command -v getent >/dev/null 2>&1; then
        output=$(timeout "${t}s" getent "$db" -- "$target" 2>/dev/null) || code=$?
        if ((code == 0)) && [[ -n "${output//[[:space:]]/}" ]]; then
            result PASS 'Name resolution' "$target resolved to $proto using the system resolver."
        elif ((code == 124)); then
            result WARN 'Name resolution' "$target resolution timed out after ${t}s."
        else
            result WARN 'Name resolution' "$target did not resolve to $proto (exit $code). Check resolver settings; numeric targets do not test DNS."
        fi
    elif [[ "$target_type" != 'hostname' ]]; then
        result SKIP 'Name resolution' "Target $target is a numeric IP literal; getent missing and forward DNS lookup skipped."
    elif command -v resolvectl >/dev/null 2>&1; then
        output=$(timeout "${t}s" resolvectl query -- "$target" 2>/dev/null) || code=$?
        if ((code == 0)) && [[ -n "${output//[[:space:]]/}" ]]; then
            result PASS 'Name resolution' "$target resolved using resolvectl."
        elif ((code == 124)); then
            result WARN 'Name resolution' "$target resolution via resolvectl timed out after ${t}s."
        else
            result WARN 'Name resolution' "$target did not resolve via resolvectl (exit $code)."
        fi
    elif command -v dig >/dev/null 2>&1; then
        output=$(timeout "${t}s" dig -r +short "+timeout=$t" +tries=1 -q "$target" -t "$qtype" 2>/dev/null) || code=$?
        if ((code == 0)) && [[ -n "${output//[[:space:]]/}" && "$output" != *";;"* ]]; then
            result PASS 'Name resolution' "$target resolved ($qtype) using dig."
        elif ((code == 124)); then
            result WARN 'Name resolution' "$target lookup via dig timed out after ${t}s."
        else
            result WARN 'Name resolution' "$target did not resolve ($qtype) via dig (exit $code)."
        fi
    else
        result SKIP 'Name resolution' 'getent, resolvectl, and dig commands missing.'
    fi
}

check_https() {
    local max_t="${timeout_override:-10}"
    local connect_t=4 outer_t
    local effective_url='' output='' code=0

    if ((max_t < 4)); then
        connect_t="$max_t"
    fi
    outer_t=$((max_t + 2))

    if ! command -v curl >/dev/null 2>&1; then
        result SKIP 'HTTPS' 'curl command missing.'
        return
    fi

    if [[ -n "$https_url" ]]; then
        effective_url="$https_url"
    elif [[ "$target_type" == 'ipv6' ]]; then
        effective_url="https://[$target]/"
    else
        effective_url="https://$target/"
    fi

    # --disable ignores .curlrc. No redirects, no TLS bypass, no proxy, no credentials.
    output=$(timeout "${outer_t}s" curl --disable --silent --output /dev/null \
        --write-out '%{http_code}' --connect-timeout "$connect_t" --max-time "$max_t" \
        --proto '=https' --proto-redir '=https' --noproxy '*' \
        -- "$effective_url" 2>/dev/null) || code=$?

    if ((code != 0)); then
        result WARN 'HTTPS' "Connection, TLS verification, or transfer failed (exit $code). Direct access may be blocked on proxy-only networks."
    elif [[ "$output" =~ ^[23][0-9][0-9]$ ]]; then
        result PASS 'HTTPS' "Verified TLS and received HTTP $output; redirects were not followed."
    elif [[ "$output" =~ ^[0-9]{3}$ ]]; then
        result WARN 'HTTPS' "Server returned HTTP $output. An HTTP error is not proof of a network failure."
    else
        result WARN 'HTTPS' 'HTTPS probe returned an unexpected non-numeric status.'
    fi
}

check_ping() {
    local t="${timeout_override:-5}"
    local outer_t=$((t + 2))
    local code=0

    if ! command -v ping >/dev/null 2>&1; then
        result SKIP 'ICMP ping' 'ping command missing.'
        return
    fi

    timeout "${outer_t}s" ping -c 1 -W "$t" -n -- "$target" >/dev/null 2>&1 || code=$?
    if ((code == 0)); then
        result PASS 'ICMP ping' "ICMP echo reply received from $target."
    elif ((code == 124)); then
        result WARN 'ICMP ping' "ICMP echo timed out after ${t}s."
    else
        result WARN 'ICMP ping' "ICMP echo did not succeed (exit $code); ICMP may be filtered or host unreachable."
    fi
}

check_sockets() {
    local t="${timeout_override:-5}"
    local output='' code=0 line count=0

    if ! command -v ss >/dev/null 2>&1; then
        result SKIP 'Listening sockets' 'ss command missing (iproute2/iproute).'
        return
    fi

    output=$(timeout "${t}s" ss -tuln 2>/dev/null) || code=$?
    if ((code == 124)); then
        result WARN 'Listening sockets' "Socket inspection timed out after ${t}s."
        return
    elif ((code != 0)); then
        result WARN 'Listening sockets' "Socket inspection failed (exit $code)."
        return
    fi

    while IFS= read -r line; do
        [[ -z "$line" ]] && continue
        [[ "$line" == Netid* || "$line" == State* ]] && continue
        count=$((count + 1))
    done <<< "$output"

    result PASS 'Listening sockets' "$count listening/bound TCP/UDP socket(s) observed (addresses omitted)."
}

run_checks() {
    printf -v captured_at '%(%Y-%m-%dT%H:%M:%S%z)T' -1
    check_interfaces
    check_route
    check_resolution
    if ((https)); then check_https; fi
    if ((ping_check)); then check_ping; fi
    if ((sockets_check)); then check_sockets; fi
}

compute_exit_code() {
    if ((warns > 0)); then
        printf '1'
    elif ((skips > 0)); then
        printf '2'
    else
        printf '0'
    fi
}

emit_text_report() {
    local i
    printf 'LINUX NETWORK DOCTOR\n' || return 2
    printf 'Captured: %s\n' "$captured_at" || return 2
    printf 'Target: %s | HTTPS: %s' "$target" "$https" || return 2
    if [[ -n "$dns_server" ]]; then
        printf ' | DNS: %s' "$dns_server" || return 2
    fi
    if [[ -n "$timeout_override" ]]; then
        printf ' | Timeout: %ss' "$timeout_override" || return 2
    fi
    printf '\n\n' || return 2

    for ((i = 0; i < ${#check_states[@]}; ++i)); do
        printf '[%-4s] %-20s %s\n' "${check_states[i]}" "${check_names[i]}" "${check_details[i]}" || return 2
    done

    printf '\nSummary: %d passed, %d warnings, %d skipped.\n' "$passes" "$warns" "$skips" || return 2
    printf 'Read-only checks; no configuration was changed.\n' || return 2
}

json_bool() {
    if (($1)); then
        printf 'true'
    else
        printf 'false'
    fi
}

json_nullable_string() {
    if [[ -n "$1" ]]; then
        printf '"%s"' "$(json_escape "$1")"
    else
        printf 'null'
    fi
}

emit_json_report() {
    local exit_code="$1"
    local i sep='' timeout_json='null'

    if [[ -n "$timeout_override" ]]; then
        timeout_json="$timeout_override"
    fi

    printf '{\n' || return 2
    printf '  "tool": "linux-network-doctor",\n' || return 2
    printf '  "version": "%s",\n' "$(json_escape "$VERSION")" || return 2
    printf '  "captured_at": "%s",\n' "$(json_escape "$captured_at")" || return 2
    printf '  "target": "%s",\n' "$(json_escape "$target")" || return 2
    printf '  "options": {\n' || return 2
    printf '    "https": %s,\n' "$(json_bool "$https")" || return 2
    printf '    "https_url": %s,\n' "$(json_nullable_string "$https_url")" || return 2
    printf '    "dns_server": %s,\n' "$(json_nullable_string "$dns_server")" || return 2
    printf '    "ping": %s,\n' "$(json_bool "$ping_check")" || return 2
    printf '    "sockets": %s,\n' "$(json_bool "$sockets_check")" || return 2
    printf '    "timeout_seconds": %s\n' "$timeout_json" || return 2
    printf '  },\n' || return 2
    printf '  "checks": [\n' || return 2
    for ((i = 0; i < ${#check_states[@]}; ++i)); do
        printf '%s    {\n' "$sep" || return 2
        printf '      "name": "%s",\n' "$(json_escape "${check_names[i]}")" || return 2
        printf '      "status": "%s",\n' "$(json_escape "${check_states[i]}")" || return 2
        printf '      "detail": "%s"\n' "$(json_escape "${check_details[i]}")" || return 2
        printf '    }' || return 2
        sep=$',\n'
    done
    printf '\n  ],\n' || return 2
    printf '  "summary": {\n' || return 2
    printf '    "passed": %d,\n' "$passes" || return 2
    printf '    "warnings": %d,\n' "$warns" || return 2
    printf '    "skipped": %d,\n' "$skips" || return 2
    printf '    "exit_code": %d,\n' "$exit_code" || return 2
    printf '    "read_only": true\n' || return 2
    printf '  }\n' || return 2
    printf '}\n' || return 2
}

emit_report() {
    local exit_code="$1"
    if ((json_output)); then
        emit_json_report "$exit_code"
    else
        emit_text_report
    fi
}

cleanup_pending_report() {
    if ((report_pending)); then
        exec 3>&- 2>/dev/null || true
        rm -f -- "$report" 2>/dev/null || true
        report_pending=0
    fi
}

open_report_fd() {
    local parent_dir old_umask had_noclobber=0
    if [[ -e "$report" || -L "$report" ]]; then
        printf 'Cannot create report; choose a new writable filename.\n' >&2
        exit 2
    fi
    if [[ "$report" == */* ]]; then
        parent_dir="${report%/*}"
        if [[ -z "$parent_dir" ]]; then
            parent_dir='/'
        fi
    else
        parent_dir='.'
    fi
    if [[ ! -d "$parent_dir" || ! -w "$parent_dir" ]]; then
        printf 'Cannot create report; choose a new writable filename.\n' >&2
        exit 2
    fi
    # Refuse existing files/symlinks; only create new files with private permissions.
    old_umask=$(umask)
    if [[ -o noclobber ]]; then
        had_noclobber=1
    fi
    umask 077
    set -o noclobber
    if ! { exec 3> "$report"; } 2>/dev/null; then
        umask "$old_umask"
        ((had_noclobber)) || set +o noclobber
        printf 'Cannot create report; choose a new writable filename.\n' >&2
        exit 2
    fi
    umask "$old_umask"
    ((had_noclobber)) || set +o noclobber
    report_pending=1
}

main() {
    local status

    parse_args "$@"

    if [[ -n "$report" ]]; then
        trap 'cleanup_pending_report' EXIT
        trap 'cleanup_pending_report; exit 130' INT
        trap 'cleanup_pending_report; exit 143' TERM
        trap 'cleanup_pending_report; exit 129' HUP
        open_report_fd
        run_checks
        status=$(compute_exit_code)
        if ! emit_report "$status" >&3; then
            cleanup_pending_report
            printf 'Failed while writing report file.\n' >&2
            exit 2
        fi
        exec 3>&-
        report_pending=0
        if ((json_output)); then
            printf '{"report_saved":"%s","exit_code":%d}\n' "$(json_escape "$report")" "$status" || exit 2
        else
            printf 'Report saved: %s\n' "$report" || exit 2
        fi
        exit "$status"
    fi

    run_checks
    status=$(compute_exit_code)
    emit_report "$status" || exit 2
    exit "$status"
}

if [[ "${BASH_SOURCE[0]:-}" == "$0" ]]; then
    main "$@"
fi
