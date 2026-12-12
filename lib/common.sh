#!/usr/bin/env bash
# Shared validation has no source-time side effects or privileged operations.

xvk_error() { printf 'xray-vps-kit: %s\n' "$1" >&2; }

xvk_require_commands() {
    local command_name
    for command_name in "$@"; do
        command -v "$command_name" > /dev/null 2>&1 || {
            xvk_error "Missing required command: $command_name"; return 1;
        }
    done
}

xvk_require_value() {
    if (( $# < 2 )) || [[ -z $2 || $2 == --* ]]; then
        xvk_error 'Option requires a value'; return 1
    fi
}

xvk_validate_port() {
    [[ ${1:-} =~ ^[0-9]{1,5}$ ]] && (( 10#$1 >= 1 && 10#$1 <= 65535 ))
}

xvk_validate_name() { [[ ${1:-} =~ ^[A-Za-z0-9_@.-]{1,32}$ ]]; }
# TLS client fingerprints a profile may name; fp is a client-side setting, the server accepts any.
xvk_validate_fp() { [[ ${1:-} =~ ^(chrome|firefox|safari|ios|android|edge|random|randomized)$ ]]; }

xvk_validate_host() {
    local host=${1:-} label octet
    local -a labels
    [[ -n $host && ${#host} -le 253 && $host != *[!a-zA-Z0-9.-]* ]] || return 1
    [[ $host != .* && $host != *. && $host != *..* ]] || return 1
    IFS=. read -r -a labels <<< "$host"
    if [[ $host =~ ^[0-9.]+$ ]]; then
        (( ${#labels[@]} == 4 )) || return 1
        for octet in "${labels[@]}"; do
            [[ $octet =~ ^(0|[1-9][0-9]{0,2})$ ]] && (( 10#$octet <= 255 )) || return 1
        done
    else
        for label in "${labels[@]}"; do
            [[ ${#label} -le 63 && $label =~ ^[a-zA-Z0-9]([a-zA-Z0-9-]*[a-zA-Z0-9])?$ ]] || return 1
        done
    fi
}

# Literal IPv6 address without brackets: hex groups, at most one "::", 8 groups when no "::".
xvk_validate_ipv6() {
    local value=${1:-} group compressed=false count=0
    local -a groups
    [[ -n $value && ${#value} -le 45 && $value == *:* && $value != *[!0-9a-fA-F:]* ]] || return 1
    [[ $value != *:::* ]] || return 1
    if [[ $value == *::* ]]; then
        [[ ${value#*::} != *::* ]] || return 1
        compressed=true
    fi
    # A single leading or trailing colon is only valid as part of "::".
    [[ $value != :[!:]* && $value != *[!:]: ]] || return 1
    IFS=: read -r -a groups <<< "$value"
    for group in "${groups[@]}"; do
        [[ -z $group ]] && continue
        [[ $group =~ ^[0-9a-fA-F]{1,4}$ ]] || return 1
        count=$((count + 1))
    done
    if [[ $compressed == true ]]; then (( count <= 7 )); else (( count == 8 )); fi
}

# What a client dials: a DNS name, an IPv4 address or an IPv6 literal.
xvk_validate_endpoint() { xvk_validate_host "${1:-}" || xvk_validate_ipv6 "${1:-}"; }

xvk_validate_target() {
    local value=${1:-}
    [[ $value == *:* && ${value#*:} != *:* ]] || return 1
    xvk_validate_host "${value%:*}" && xvk_validate_port "${value##*:}"
}

xvk_platform() {
    (( $# == 3 )) || return 1
    case "$1:$2" in
        debian:12|debian:13|ubuntu:22.04|ubuntu:24.04|ubuntu:26.04) ;;
        *)
            # Escape hatch for derivatives and newer releases; nothing here is tested on them.
            [[ ${XVK_ALLOW_UNSUPPORTED_OS:-} == 1 ]] || { xvk_error 'Unsupported operating system'; return 1; }
            xvk_error "Warning: unsupported operating system $1 $2, continuing because XVK_ALLOW_UNSUPPORTED_OS=1" ;;
    esac
    case $3 in
        x86_64|amd64) printf 'amd64\n' ;;
        aarch64|arm64) printf 'arm64\n' ;;
        *) xvk_error 'Unsupported architecture'; return 1 ;;
    esac
}

# Reject traversal lexically before any filesystem resolution can hide it.
# This guard is also used for regular files, including their ancestor paths.
xvk_no_symlink_path() {
    local path=${1:-} component cursor=''
    local -a components
    [[ $path == /* && $path != *$'\n'* && $path != *$'\r'* && $path != *//* ]] || return 1
    IFS=/ read -r -a components <<< "${path#/}"
    for component in "${components[@]}"; do
        [[ -n $component && $component != . && $component != .. ]] || return 1
        cursor+=/"$component"
        [[ ! -L $cursor ]] || return 1
    done
}

xvk_regular_file() {
    [[ -f ${1:-} && ! -L $1 ]] && xvk_no_symlink_path "$1"
}

xvk_private_file() {
    # EUID is root for installed state; unprivileged tests use their own UID.
    xvk_regular_file "$1" &&
        [[ $(stat -c %u -- "$1") == "$EUID" && $(stat -c %a -- "$1") == 600 && $(stat -c %h -- "$1") == 1 ]]
}

xvk_validate_test_root() {
    local path=${1:-} cursor owner mode bits
    [[ $path != / && -d $path ]] && xvk_no_symlink_path "$path" || return 1
    [[ $(stat -c %u -- "$path") == "$EUID" ]] || return 1
    cursor=$path
    while [[ $cursor != / ]]; do
        owner=$(stat -c %u -- "$cursor") || return 1
        mode=$(stat -c %a -- "$cursor") || return 1
        [[ $owner == 0 || $owner == "$EUID" ]] || return 1
        bits=$((8#$mode))
        # Root-owned sticky /tmp is safe when the child belongs to the caller.
        if (( (bits & 0022) != 0 )); then
            [[ $owner == 0 ]] && (( (bits & 01000) != 0 )) || return 1
        fi
        cursor=${cursor%/*}
        [[ -n $cursor ]] || cursor=/
    done
}

xvk_require_empty_test_root() {
    xvk_validate_test_root "$1" && [[ -z $(find "$1" -mindepth 1 -maxdepth 1 -print -quit) ]]
}

xvk_private_temp() {
    # Caller owns and validates parent first; same-filesystem staging can be
    # selected by passing the intended destination's parent directory.
    local parent=$1
    [[ -d $parent ]] && xvk_no_symlink_path "$parent" || return 1
    (umask 077; mktemp -- "$parent/.xvk.XXXXXXXXXX")
}

xvk_host_addresses() {
    { timeout 5 getent ahosts "$1" 2> /dev/null || true; } | awk '{print $1}' | sort -u
}

# True when HOST:PORT leads back to the kit's own wildcard listener. REALITY would then dial
# itself for every unauthenticated handshake. The TLS probe cannot notice that: while the old
# target still works, the listener relays the probe to it. ENDPOINT covers a public address
# that is not on an interface (NAT). An unresolvable host is left to the probe.
xvk_target_is_self() {
    local target=$1 port=$2 endpoint=$3 address own
    (( 10#${target##*:} == 10#$port )) || return 1
    own=$({ ip -o addr show 2> /dev/null || true; } | awk '{sub(/\/.*/, "", $4); print $4}'; xvk_host_addresses "$endpoint")
    while IFS= read -r address; do
        case $address in 127.*|0.0.0.0|::|::1) return 0 ;; esac
        if grep -q -x -F -e "$address" <<< "$own"; then return 0; fi
    done < <(xvk_host_addresses "${target%:*}")
    return 1
}

xvk_probe_target() (
    local target=$1 sni=$2 output
    output=$(mktemp) || exit 1
    trap 'rm -f -- "$output"' EXIT
    if ! timeout 12 openssl s_client -connect "$target" -servername "$sni" \
        -verify_hostname "$sni" -verify_return_error -tls1_3 -alpn h2 \
        < /dev/null > "$output" 2>&1; then
        xvk_error 'Target TLS/certificate probe failed'; exit 1
    fi
    if ! grep -q 'TLSv1.3' "$output" || ! grep -q 'ALPN protocol: h2' "$output" ||
        ! grep -q 'Verify return code: 0 (ok)' "$output"; then
        xvk_error 'Target must support verified TLS1.3 and h2'; exit 1
    fi
)
