#!/usr/bin/env bash
case "${1:-all}" in
    all|connect-and-survive-update|invalid-revoked-and-private|ipv6-dual-stack|block-ru|selfsteal-local-target) selected=${1:-all} ;;
    *) printf 'Unknown e2e case\n' >&2; exit 1 ;;
esac
# Real transport proof: privileged because it needs a network namespace, so it
# belongs in a disposable guest, never the everyday WSL distro.
if (( EUID != 0 )) || ! command -v ip > /dev/null || ! command -v curl > /dev/null || ! command -v python3 > /dev/null; then
    printf 'e2e needs root, ip, curl and python3 in a disposable Linux guest\n' >&2
    exit 1
fi
# shellcheck source=tests/helpers/sandbox.sh
source "$TESTS_DIR/helpers/sandbox.sh"
scratch=$(mktemp -d)
namespace="xvk-e2e-$$"
pids=()
cleanup() {
    local pid
    for pid in "${pids[@]}"; do kill "$pid" 2> /dev/null || true; done
    for pid in "${pids[@]}"; do wait "$pid" 2> /dev/null || true; done
    # Clients started inside command substitutions are not tracked in pids.
    ip netns pids "$namespace" 2> /dev/null | xargs -r kill 2> /dev/null || true
    ip netns delete "$namespace" 2> /dev/null || true
    rm -rf -- "/etc/netns/$namespace"
    rm -rf -- "$scratch"
}
trap cleanup EXIT
xvk_test_probe_path "$scratch"
archive=$(bash "$TESTS_DIR/download-core.sh" --arch amd64)
token=$(openssl rand -hex 8)
endpoint=198.18.0.1
target=198.18.0.2
origin=93.184.216.34
russian=77.88.55.242

in_ns() { ip netns exec "$namespace" "$@"; }

wait_for_port() {
    local address=$1 port=$2
    for _ in $(seq 1 50); do
        # Positional parameters are expanded by the inner shell, not this one.
        # shellcheck disable=SC2016
        if in_ns bash -c 'exec 3<>"/dev/tcp/$1/$2"' _ "$address" "$port" 2> /dev/null; then return 0; fi
        # Bounded readiness poll of an external process.
        sleep 0.2
    done
    return 1
}

start_background() {
    local log=$1
    shift
    # Run ip directly (not through the in_ns function): ip netns exec replaces itself
    # with the command, so $! is the real process and kill reaches it.
    ip netns exec "$namespace" "$@" > "$log" 2>&1 &
    pids+=("$!")
    started_pid=$!
}

stop_background() {
    local pid=$1 index
    kill "$pid" 2> /dev/null || true
    wait "$pid" 2> /dev/null || true
    for index in "${!pids[@]}"; do
        [[ ${pids[index]} != "$pid" ]] || unset 'pids[index]'
    done
}

setup_namespace() {
    # ip netns exec mounts this over /etc/hosts: the own domain points at the kit itself.
    mkdir -p "/etc/netns/$namespace"
    {
        printf '127.0.0.1 localhost\n%s selfsteal.test\n' "$endpoint"
        # block-ru: a .ru name hosted abroad, a neutral name on a Russian address, an ordinary site.
        printf '%s site.ru www.site.ru foreign.test\n%s hidden.test\n' "$origin" "$russian"
    } > "/etc/netns/$namespace/hosts"
    ip netns add "$namespace"
    in_ns ip link set lo up
    for address in "$endpoint" "$target" "$origin" "$russian" 10.77.0.1 169.254.169.254; do
        in_ns ip addr add "$address/32" dev lo
    done
    in_ns ip -6 addr add fd00:e2e::1/128 dev lo
    openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 1 \
        -subj /CN=e2e-target.test -addext subjectAltName=DNS:e2e-target.test,DNS:selfsteal.test -keyout "$scratch/target.key" -out "$scratch/target.crt" 2> /dev/null
    start_background "$scratch/fixtures.log" python3 "$TESTS_DIR/helpers/e2e-fixtures.py" \
        "$scratch/target.crt" "$scratch/target.key" "$token" "$scratch/ready"
    for _ in $(seq 1 50); do [[ -s $scratch/ready ]] && break; sleep 0.2; done
    [[ -s $scratch/ready ]] || { cat "$scratch/fixtures.log" >&2; return 1; }
}

install_kit() {
    root=$(mktemp -d "$scratch/root.XXXXXXXX")
    xvk_test_install "$root" "$archive" --endpoint "$endpoint" --server-name e2e-target.test \
        --target "$target:8444" > /dev/null
    manager="$root/usr/local/bin/xray-client"
    cfg="$root/etc/xray-vps-kit"
}

start_server() {
    local log="$scratch/server-$RANDOM.log"
    start_background "$log" "$root/opt/xray-vps-kit/current/xray" run -config "$cfg/config.json"
    server_pid=$started_pid
    wait_for_port "$endpoint" 443 || { printf 'server did not listen; core log:\n' >&2; cat "$log" >&2; return 1; }
}

restart_server() {
    stop_background "$server_pid"
    start_server
}

# fetch_via URI LABEL URL [uri-client overrides...]: prints the body, returns curl's status.
# A non-empty fetch_host is sent as the HTTP Host, the name Xray can sniff.
fetch_host=''
fetch_via() {
    local uri=$1 label=$2 url=$3 port=$((20000 + RANDOM % 20000)) status=0 client_pid
    shift 3
    python3 "$TESTS_DIR/helpers/uri-client.py" "$uri" "$port" "$@" > "$scratch/client-$label.json" || return 99
    start_background "$scratch/client-$label.log" "$root/opt/xray-vps-kit/current/xray" run -config "$scratch/client-$label.json"
    client_pid=$started_pid
    if wait_for_port 127.0.0.1 "$port"; then
        in_ns curl --silent --show-error --max-time 6 ${fetch_host:+--header "Host: $fetch_host"} --socks5-hostname "127.0.0.1:$port" "$url" 2> /dev/null || status=$?
    else
        status=98
    fi
    stop_background "$client_pid"
    return "$status"
}

uri_of() { bash "$manager" show "$1" | grep '^vless://'; }
expect_body() { printf '%s-%s\n' "$1" "$token"; }

setup_namespace
install_kit
start_server

if [[ $selected == all || $selected == connect-and-survive-update ]]; then
    main_uri=$(uri_of main-user)
    body=$(fetch_via "$main_uri" initial "http://$origin:8080/" || true)
    assert_eq "$(expect_body origin)" "$body" 'exported URI fetches the origin body through REALITY'

    report=$(XVK_PROBE_URL="http://$origin:8080/" in_ns bash "$manager" doctor --probe-reality 2>&1 || true)
    assert_success 'doctor --probe-reality passes against a working server'         grep -q -F '[ok]   REALITY tunnel works' <<< "$report"
    assert_failure 'the probe output holds no UUID or key'         grep -q -F -e "$(jq -r '.clients[0].uuid' "$cfg/state.json")" -e "$(jq -r .publicKey "$cfg/state.json")" <<< "$report"
    stop_background "$server_pid"
    report=$(XVK_PROBE_URL="http://$origin:8080/" in_ns bash "$manager" doctor --probe-reality 2>&1 || true)
    assert_success 'doctor --probe-reality fails when nothing serves the port'         grep -q -F '[FAIL] REALITY tunnel works' <<< "$report"
    start_server
    restart_server
    body=$(fetch_via "$main_uri" restarted "http://$origin:8080/" || true)
    assert_eq "$(expect_body origin)" "$body" 'a freshly started server accepts the same profile'

    bundle_before=$(readlink "$root/opt/xray-vps-kit/current")
    config_before=$(sha256sum "$cfg/config.json")
    fixture="$scratch/bad-kit"
    mkdir "$fixture"
    cp "$PROJECT_DIR/VERSION" "$PROJECT_DIR/xray-client" "$PROJECT_DIR/block-ping" "$PROJECT_DIR/update.sh" "$fixture/"
    cp -a "$PROJECT_DIR/lib" "$PROJECT_DIR/releases" "$PROJECT_DIR/templates" "$fixture/"
    printf '0.2.0\n' > "$fixture/VERSION"
    printf 'if then invalid shell syntax\n' > "$fixture/xray-client"
    assert_failure 'a broken candidate update is refused' bash "$fixture/update.sh" --root "$root" --archive "$archive"
    assert_eq "$bundle_before" "$(readlink "$root/opt/xray-vps-kit/current")" 'refused update keeps the running bundle selected'
    assert_eq "$config_before" "$(sha256sum "$cfg/config.json")" 'refused update keeps the config byte-identical'
    body=$(fetch_via "$main_uri" after-failed-update "http://$origin:8080/" || true)
    assert_eq "$(expect_body origin)" "$body" 'traffic continues after the failed update without a restart'

    cp "$PROJECT_DIR/xray-client" "$fixture/xray-client"
    assert_success 'a coherent update commits' bash "$fixture/update.sh" --root "$root" --archive "$archive"
    assert_failure 'update selected a new bundle' test "$(readlink "$root/opt/xray-vps-kit/current")" = "$bundle_before"
    restart_server
    body=$(fetch_via "$(uri_of main-user)" after-update "http://$origin:8080/" || true)
    assert_eq "$(expect_body origin)" "$body" 'the updated core serves the preserved profile'
    assert_eq "$main_uri" "$(uri_of main-user)" 'update leaves the exported URI byte-identical'
fi

if [[ $selected == all || $selected == invalid-revoked-and-private ]]; then
    main_uri=$(uri_of main-user)
    origin_url="http://$origin:8080/"
    # Positive control first: the negative results below only mean something while the path works.
    body=$(fetch_via "$main_uri" control "$origin_url" || true)
    assert_eq "$(expect_body origin)" "$body" 'healthy control fetches the origin body'

    wrong_uuid=$(python3 -c 'import uuid; print(uuid.uuid4())')
    wrong_short_id=$(openssl rand -hex 8)
    wrong_key=$("$root/opt/xray-vps-kit/current/xray" x25519 | sed -n 's/^Password (PublicKey): //p')
    status=0; body=$(fetch_via "$main_uri" bad-uuid "$origin_url" --uuid "$wrong_uuid") || status=$?
    assert_failure 'wrong UUID cannot fetch' test "$status" -eq 0
    assert_eq '' "$body" 'wrong UUID receives no origin body'
    status=0; body=$(fetch_via "$main_uri" bad-sid "$origin_url" --short-id "$wrong_short_id") || status=$?
    assert_failure 'wrong shortId cannot fetch' test "$status" -eq 0
    assert_eq '' "$body" 'wrong shortId receives no origin body'
    status=0; body=$(fetch_via "$main_uri" bad-key "$origin_url" --public-key "$wrong_key") || status=$?
    assert_failure 'wrong public key cannot fetch' test "$status" -eq 0
    assert_eq '' "$body" 'wrong public key receives no origin body'

    bash "$manager" add second-user > /dev/null
    restart_server
    second_uri=$(uri_of second-user)
    body=$(fetch_via "$main_uri" both-main "$origin_url" || true)
    assert_eq "$(expect_body origin)" "$body" 'first client connects after a second is added'
    body=$(fetch_via "$second_uri" both-second "$origin_url" || true)
    assert_eq "$(expect_body origin)" "$body" 'second client connects after the server re-reads its config'

    bash "$manager" remove main-user > /dev/null
    restart_server
    status=0; body=$(fetch_via "$main_uri" revoked "$origin_url") || status=$?
    assert_failure 'revoked client cannot fetch' test "$status" -eq 0
    assert_eq '' "$body" 'revoked client receives no origin body'
    body=$(fetch_via "$second_uri" survivor "$origin_url" || true)
    assert_eq "$(expect_body origin)" "$body" 'surviving client still connects after revocation'

    # Each blocked origin is reachable directly, so only the server policy can explain a refusal.
    for private in "10.77.0.1:8080 private" "127.0.0.1:8081 loopback" "169.254.169.254:8080 metadata"; do
        body=$(in_ns curl --silent --max-time 5 "http://${private% *}/" || true)
        assert_eq "$(expect_body "${private#* }")" "$body" "${private#* } origin is reachable without the proxy"
    done
    for private in "10.77.0.1:8080 private" "127.0.0.1:8081 loopback" "169.254.169.254:8080 metadata"; do
        status=0; body=$(fetch_via "$second_uri" "blocked-${private#* }" "http://${private% *}/") || status=$?
        assert_failure "authenticated request to ${private#* } destination is refused" test "$status" -eq 0
        assert_eq '' "$body" "${private#* } origin body is never returned"
    done
    body=$(fetch_via "$second_uri" control-after "$origin_url" || true)
    assert_eq "$(expect_body origin)" "$body" 'the same client still reaches the public origin after the blocked attempts'
fi

if [[ $selected == all || $selected == ipv6-dual-stack ]]; then
    # Xray turns the 0.0.0.0 wildcard into one dual-stack socket, so IPv6 clients already work
    # on the default listener; the ipv6 switch only manages the firewall side and the state.
    ipv6_client=main-user
    [[ $selected != all ]] || ipv6_client=second-user
    v4_uri=$(uri_of "$ipv6_client")
    v6_uri=${v4_uri/@$endpoint:/@[fd00:e2e::1]:}
    # shellcheck disable=SC2016
    assert_success 'the listener is a wildcard socket for both families' bash -c 'ip netns exec "$1" /usr/bin/ss -H -ltn "sport = :443" | grep -q -e "^LISTEN.*[[:space:]]\*:443" -e "\[::\]:443"' _ "$namespace"
    body=$(fetch_via "$v6_uri" v6-default "http://$origin:8080/" || true)
    assert_eq "$(expect_body origin)" "$body" 'a client reaches the origin over IPv6 through REALITY'
    assert_success 'ipv6 on commits' bash "$manager" ipv6 on
    restart_server
    body=$(fetch_via "$v6_uri" v6-on "http://$origin:8080/" || true)
    assert_eq "$(expect_body origin)" "$body" 'IPv6 keeps working with the switch on'
    body=$(fetch_via "$v4_uri" v4-on "http://$origin:8080/" || true)
    assert_eq "$(expect_body origin)" "$body" 'IPv4 keeps working with the switch on'
    # The suite puts a fake ss first on PATH; doctor needs the real one here.
    report=$(in_ns env PATH="/usr/sbin:/usr/bin:/sbin:/bin" bash "$manager" doctor 2>&1 || true)
    assert_success 'doctor sees the IPv6 listener' grep -q -F '[ok]   IPv6 listener present' <<< "$report"
    assert_success 'ipv6 off commits' bash "$manager" ipv6 off
fi

if [[ $selected == all || $selected == block-ru ]]; then
    ru_client=$(bash "$manager" list | head -n 1)
    ru_uri=$(uri_of "$ru_client")
    bash "$manager" add ru-guest > /dev/null
    guest_uri=$(uri_of ru-guest)
    # expect_fetch URI LABEL URL HOST ORIGIN DESCRIPTION; ORIGIN "refused" means no answer at all.
    expect_fetch() {
        local uri=$1 label=$2 url=$3 origin_label=$5 status=0
        fetch_host=$4
        body=$(fetch_via "$uri" "$label" "$url") || status=$?
        fetch_host=''
        if [[ $origin_label == refused ]]; then
            assert_failure "$6" test "$status" -eq 0
            assert_eq '' "$body" "$6: no body"
            # A timeout would mean the client hangs; a refusal must close the connection.
            assert_failure "$6: closed at once" test "$status" -eq 28
        else
            assert_eq "$(expect_body "$origin_label")" "$body" "$6"
        fi
    }
    restart_server
    expect_fetch "$ru_uri" ru-off "http://$russian:8080/" '' russian 'off: a Russian address is reachable'
    expect_fetch "$ru_uri" ru-off-name http://site.ru:8080/ '' origin 'off: a .ru name is reachable'
    assert_success 'block-ru on commits' bash "$manager" block-ru on
    restart_server
    expect_fetch "$ru_uri" ru-foreign http://foreign.test:8080/ '' origin 'on: a foreign site works by name'
    expect_fetch "$ru_uri" ru-foreign-ip "http://$origin:8080/" '' origin 'on: a foreign site works by address'
    expect_fetch "$ru_uri" ru-name http://site.ru:8080/ '' refused 'on: a .ru name hosted abroad is refused'
    expect_fetch "$ru_uri" ru-ip "http://$russian:8080/" '' refused 'on: a Russian address is refused'
    expect_fetch "$ru_uri" ru-hidden http://hidden.test:8080/ '' refused 'on: a neutral name on a Russian address is refused'
    expect_fetch "$ru_uri" ru-sniff "http://$origin:8080/" site.ru refused 'on: a sniffed .ru name is refused'
    expect_fetch "$ru_uri" ru-spoof "http://$russian:8080/" foreign.test refused 'on: a foreign Host does not hide a Russian address'
    expect_fetch "$ru_uri" ru-private http://10.77.0.1:8080/ foreign.test refused 'on: a foreign Host does not hide a private address'
    expect_fetch "$ru_uri" ru-metadata http://169.254.169.254:8080/ foreign.test refused 'on: a foreign Host does not hide the metadata address'
    bash "$manager" block-ru allow-domain site.ru > /dev/null
    bash "$manager" block-ru allow-client ru-guest > /dev/null
    restart_server
    expect_fetch "$ru_uri" ru-allowed http://www.site.ru:8080/ '' origin 'an allowed domain works with its subdomains'
    expect_fetch "$ru_uri" ru-allowed-private http://10.77.0.1:8080/ site.ru refused 'an allowed domain does not open private addresses'
    expect_fetch "$ru_uri" ru-still "http://$russian:8080/" '' refused 'other Russian addresses stay refused'
    expect_fetch "$guest_uri" ru-guest "http://$russian:8080/" '' russian 'an allowed client reaches Russian addresses'
    expect_fetch "$guest_uri" ru-guest-private http://10.77.0.1:8080/ '' refused 'an allowed client does not reach private addresses'
    bash "$manager" block-ru off > /dev/null
    bash "$manager" remove ru-guest > /dev/null
    restart_server
    expect_fetch "$ru_uri" ru-off-again "http://$russian:8080/" '' russian 'off again: Russian addresses are reachable'
fi

if [[ $selected == all || $selected == selfsteal-local-target ]]; then
    own_client=$(bash "$manager" list | head -n 1)
    # Real openssl instead of the suite's stub: target probes here must be genuine.
    in_ns_real() { in_ns env PATH="/usr/sbin:/usr/bin:/sbin:/bin" SSL_CERT_FILE="$scratch/target.crt" "$@"; }
    assert_success 'a local web server becomes the target' in_ns_real bash "$manager" sni selfsteal.test --target 127.0.0.1:8444
    restart_server
    body=$(fetch_via "$(uri_of "$own_client")" selfsteal "http://$origin:8080/" || true)
    assert_eq "$(expect_body origin)" "$body" 'a client reaches the origin with the own domain as SNI'
    # shellcheck disable=SC2016
    assert_success 'a visitor of the own domain gets the local site with a valid certificate' in_ns_real \
        bash -c 'source "$1/lib/common.sh"; xvk_probe_target selfsteal.test:443 selfsteal.test' _ "$PROJECT_DIR"
    # That probe passes through the listener, so only the explicit guard can stop the loop.
    status=0; in_ns_real bash "$manager" sni selfsteal.test 2> "$scratch/loop-error" || status=$?
    assert_failure 'the default DOMAIN:443 target is refused as a loop' test "$status" -eq 0
    assert_success 'the refusal names the loop' grep -q -F 'own Xray listener' "$scratch/loop-error"
    assert_eq 127.0.0.1:8444 "$(jq -r .target "$cfg/state.json")" 'the refused change keeps the local target'
    report=$(in_ns_real bash "$manager" doctor --probe-target 2>&1 || true)
    assert_success 'doctor warns about a certificate close to expiry' grep -q -F 'expires in less than 10 days' <<< "$report"
    assert_failure 'doctor sees no loop with the local target' grep -q -F 'own listener' <<< "$report"
fi
