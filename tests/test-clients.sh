#!/usr/bin/env bash
case "${1:-all}" in
    all|add-list-show-remove|failed-add-and-remove|concurrent-mutations) selected=${1:-all} ;;
    *) printf 'Unknown clients case\n' >&2; exit 1 ;;
esac
# shellcheck source=tests/helpers/sandbox.sh
source "$TESTS_DIR/helpers/sandbox.sh"
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
xvk_test_probe_path "$scratch"
archive=$(bash "$TESTS_DIR/download-core.sh" --arch amd64)
root=$(mktemp -d "$scratch/root.XXXXXXXX")
xvk_test_install "$root" "$archive" > /dev/null
manager="$root/usr/local/bin/xray-client"
state="$root/etc/xray-vps-kit/state.json"
config="$root/etc/xray-vps-kit/config.json"
if [[ $selected != failed-add-and-remove && $selected != concurrent-mutations ]]; then
    assert_success 'add phone commits and exports a profile' bash "$manager" add phone
    assert_success 'add tablet survives fresh process state load' bash "$manager" add tablet
    bash "$manager" add printed > "$scratch/add-output"
    assert_success 'add prints the URI and a QR code' grep -q -e '^vless://' -e '^QR code:' "$scratch/add-output"
    assert_eq 2 "$(grep -c -e '^vless://' -e '^QR code:' "$scratch/add-output")" 'add output has both the URI and the QR heading'
    bash "$manager" remove printed
    assert_eq 'main-user,phone,tablet' "$(bash "$manager" list | LC_ALL=C sort | paste -sd ,)" 'list contains only client names'
    bash "$manager" show phone | grep '^vless://' > "$scratch/profile"
    jq '.clients |= map(select(.name=="phone"))' "$state" > "$scratch/selected-state.json"
    assert_success 'show profile independently parses to stored identity' python3 "$TESTS_DIR/helpers/uri-check.py" "$scratch/selected-state.json" "$scratch/profile"
    bash "$manager" show phone --fp firefox | grep '^vless://' > "$scratch/profile-firefox"
    assert_success 'show --fp firefox prints that fingerprint' grep -q -F '&fp=firefox&' "$scratch/profile-firefox"
    assert_success 'show --fp changes only the fingerprint' cmp -s "$scratch/profile-firefox" <(sed 's/&fp=chrome&/\&fp=firefox\&/' "$scratch/profile")
    assert_failure 'show with an unknown fingerprint fails' bash "$manager" show phone --fp bogus
    assert_failure 'show with a stray argument fails' bash "$manager" show phone --fingerprint firefox
    bash "$manager" add fpdevice --fp safari | grep '^vless://' > "$scratch/add-safari"
    assert_success 'add --fp safari prints that fingerprint' grep -q -F '&fp=safari&' "$scratch/add-safari"
    assert_failure 'add with an unknown fingerprint creates no client' bash "$manager" add fpbad --fp bogus
    assert_failure 'rejected fingerprint left no client behind' bash "$manager" show fpbad
    bash "$manager" remove fpdevice
    phone_uuid=$(jq -r '.clients[]|select(.name=="phone")|.uuid' "$state")
    phone_sid=$(jq -r '.clients[]|select(.name=="phone")|.shortId' "$state")
    survivor=$(jq -c '.clients[]|select(.name=="tablet")' "$state")
    assert_success 'remove phone commits revocation' bash "$manager" remove phone
    assert_eq "$survivor" "$(jq -c '.clients[]|select(.name=="tablet")' "$state")" 'survivor identity remains unchanged'
    # jq variables intentionally remain literal.
    # shellcheck disable=SC2016
    assert_success 'revoked UUID and shortId absent from config' jq -e --arg uuid "$phone_uuid" --arg sid "$phone_sid" \
        '[..|strings]|index($uuid)==null and index($sid)==null' "$config"
    assert_failure 'removed profile is no longer exportable' bash "$manager" show phone
    # IPv6 switch: state flag and listener move together, clients and the generation survive.
    generation=$(jq .generation "$state")
    config_before=$(sha256sum < "$config")
    assert_success 'ipv6 on commits' bash "$manager" ipv6 on
    assert_eq "$config_before" "$(sha256sum < "$config")" 'ipv6 on leaves the rendered config byte-identical'
    assert_eq true "$(jq -r .ipv6 "$state")" 'ipv6 on records the flag in the state'
    assert_eq "$((generation + 1))" "$(jq .generation "$state")" 'ipv6 on advances the generation once'
    assert_failure 'ipv6 on twice is refused' bash "$manager" ipv6 on
    assert_success 'a client can be added while dual stack' bash "$manager" add v6client
    assert_eq 'main-user,tablet,v6client' "$(bash "$manager" list | LC_ALL=C sort | paste -sd ,)" 'clients survive the switch'
    assert_success 'ipv6 off commits' bash "$manager" ipv6 off
    assert_eq null "$(jq '.ipv6' "$state")" 'ipv6 off removes the flag'
    assert_failure 'ipv6 off twice is refused' bash "$manager" ipv6 off
    assert_failure 'ipv6 needs on or off' bash "$manager" ipv6 maybe
    bash "$manager" remove v6client
    # Endpoint change (new server IP): profiles follow, the server config and the identities do not.
    generation=$(jq .generation "$state")
    config_before=$(sha256sum < "$config")
    tablet_before=$(jq -c '.clients[]|select(.name=="tablet")' "$state")
    assert_success 'endpoint change commits' bash "$manager" endpoint 203.0.113.77
    assert_eq 203.0.113.77 "$(jq -r .endpoint "$state")" 'endpoint is recorded in the state'
    assert_eq "$config_before" "$(sha256sum < "$config")" 'endpoint change leaves the rendered config byte-identical'
    assert_eq "$((generation + 1))" "$(jq .generation "$state")" 'endpoint change advances the generation once'
    assert_eq "$tablet_before" "$(jq -c '.clients[]|select(.name=="tablet")' "$state")" 'endpoint change keeps client identities'
    assert_success 'show prints the new address' bash -c "bash '$manager' show tablet | grep -q '@203.0.113.77:'"
    assert_failure 'the same endpoint twice is refused' bash "$manager" endpoint 203.0.113.77
    assert_failure 'an invalid endpoint is refused' bash "$manager" endpoint 'not an address!'
    assert_failure 'a missing endpoint is refused' bash "$manager" endpoint
    assert_eq 203.0.113.77 "$(jq -r .endpoint "$state")" 'refused changes leave the endpoint alone'
    assert_success 'an IPv6 endpoint is accepted' bash "$manager" endpoint 2001:db8::9
    assert_success 'an IPv6 endpoint is bracketed in the profile' bash -c "bash '$manager' show tablet | grep -q '@\[2001:db8::9\]:'"
    assert_success 'a DNS endpoint is accepted' bash "$manager" endpoint vpn.example.net
    # Sandbox doctor cannot pass as a whole (no live service); its integrity lines must stay ok.
    bash "$manager" doctor > "$scratch/doctor-endpoint" 2>&1 || true
    assert_success 'doctor still verifies state and manifest after an endpoint change' grep -q -F '[ok]   installed state and manifest' "$scratch/doctor-endpoint"
    assert_success 'doctor still matches config to state after an endpoint change' grep -q -F '[ok]   configuration matches installed state' "$scratch/doctor-endpoint"
    # block-ru: switch, exceptions and the way back to the plain config.
    generation=$(jq .generation "$state")
    config_before=$(sha256sum < "$config")
    assert_success 'block-ru status works while off' bash -c "bash '$manager' block-ru status | grep -q 'allowed (block-ru is off)'"
    assert_failure 'block-ru off while off is refused' bash "$manager" block-ru off
    assert_success 'block-ru on commits' bash "$manager" block-ru on
    assert_eq "$((generation + 1))" "$(jq .generation "$state")" 'block-ru on advances the generation once'
    assert_eq true "$(jq '.inbounds[0].sniffing.enabled' "$config")" 'block-ru on changes the config'
    assert_failure 'block-ru on twice is refused' bash "$manager" block-ru on
    assert_success 'a domain exception commits in lower case' bash "$manager" block-ru allow-domain Example.RU
    assert_eq example.ru "$(jq -r '.blockRu.domains[0]' "$state")" 'the domain is stored in lower case'
    assert_failure 'the same domain twice is refused' bash "$manager" block-ru allow-domain example.ru
    for bad in 'geosite:cn' 'bad/host' 203.0.113.5 'пример.рф' ''; do
        assert_failure "invalid domain exception '$bad' is refused" bash "$manager" block-ru allow-domain "$bad"
    done
    assert_success 'a client exception commits' bash "$manager" block-ru allow-client tablet
    assert_failure 'an unknown client cannot be excepted' bash "$manager" block-ru allow-client absent
    assert_failure 'the same client twice is refused' bash "$manager" block-ru allow-client tablet
    assert_eq 1 "$(jq '[.inbounds[0].settings.clients[]|select(.email)]|length' "$config")" 'only the excepted client is labelled in the config'
    bash "$manager" block-ru status > "$scratch/block-ru-status"
    assert_success 'status lists the exceptions' grep -q -F -e 'Allowed domains: example.ru' "$scratch/block-ru-status"
    bash "$manager" add ruguest > "$scratch/ru-add"
    assert_success 'add prints the note for the user' grep -q -F 'Российские сайты и приложения через этот VPN не открываются' "$scratch/ru-add"
    assert_success 'show prints the note too' bash -c "bash '$manager' show ruguest | grep -q -F 'Russian sites and apps do not open'"
    assert_eq 1 "$(grep -c '^vless://' "$scratch/ru-add")" 'the note leaves one URI line'
    assert_failure 'an excepted client gets no note' bash -c "bash '$manager' show tablet | grep -q -F 'Russian sites and apps'"
    bash "$manager" block-ru allow-client ruguest > /dev/null
    assert_success 'an excepted client can be removed' bash "$manager" remove ruguest
    assert_eq '["tablet"]' "$(jq -c .blockRu.clients "$state")" 'removing a client drops its exception'
    bash "$manager" doctor > "$scratch/doctor-ru" 2>&1 || true
    assert_success 'doctor mentions the block' grep -q -F '[note] Russian destinations are blocked' "$scratch/doctor-ru"
    assert_success 'doctor matches config to state with block-ru' grep -q -F '[ok]   configuration matches installed state' "$scratch/doctor-ru"
    mkdir -p "$root/opt/xray-vps-kit-auto-update/lib"
    printf 'old schema\n' > "$root/opt/xray-vps-kit-auto-update/lib/state-schema.jq"
    bash "$manager" doctor > "$scratch/doctor-ru" 2>&1 || true
    assert_success 'doctor warns about an outdated automatic updater' grep -q -F 'run auto-update.sh enable again' "$scratch/doctor-ru"
    rm -r "$root/opt/xray-vps-kit-auto-update"
    assert_success 'block-ru off commits' bash "$manager" block-ru off
    assert_eq "$config_before" "$(sha256sum < "$config")" 'block-ru off restores the config byte for byte'
    assert_failure 'no note while block-ru is off' bash -c "bash '$manager' show main-user | grep -q -F 'Russian sites and apps'"
    assert_eq '["example.ru"]' "$(jq -c .blockRu.domains "$state")" 'exceptions survive block-ru off'
    bash "$manager" block-ru remove-domain example.ru > /dev/null
    assert_failure 'an absent domain cannot be removed' bash "$manager" block-ru remove-domain example.ru
    bash "$manager" block-ru remove-client tablet > /dev/null
    assert_eq false "$(jq 'has("blockRu")' "$state")" 'an unused setting leaves the state'
    assert_failure 'block-ru needs a known action' bash "$manager" block-ru maybe
    assert_failure 'block-ru on takes no argument' bash "$manager" block-ru on now
    # SNI and target change: probes TLS 1.3 + h2, updates state and config, keeps identities.
    generation=$(jq .generation "$state")
    tablet_before=$(jq -c '.clients[]|select(.name=="tablet")' "$state")
    assert_success 'sni change commits with implicit :443 target' bash "$manager" sni example.org
    assert_eq example.org "$(jq -r .serverName "$state")" 'sni change records serverName in state'
    assert_eq example.org:443 "$(jq -r .target "$state")" 'sni change records implicit target in state'
    assert_eq example.org "$(jq -r '.inbounds[0].streamSettings.realitySettings.serverNames[0]' "$config")" 'sni change updates config serverNames'
    assert_eq example.org:443 "$(jq -r '.inbounds[0].streamSettings.realitySettings.target' "$config")" 'sni change updates config target'
    assert_eq "$((generation + 1))" "$(jq .generation "$state")" 'sni change advances the generation once'
    assert_eq "$tablet_before" "$(jq -c '.clients[]|select(.name=="tablet")' "$state")" 'sni change keeps client identities'
    assert_success 'show prints the new sni' bash -c "bash '$manager' show tablet | grep -q -F 'sni=example.org&'"
    assert_success 'sni change accepts an explicit --target' bash "$manager" sni example.org --target cdn.example.org:8443
    assert_eq example.org "$(jq -r .serverName "$state")" 'explicit target keeps serverName'
    assert_eq cdn.example.org:8443 "$(jq -r .target "$state")" 'explicit target updates target'
    assert_eq cdn.example.org:8443 "$(jq -r '.inbounds[0].streamSettings.realitySettings.target' "$config")" 'explicit target updates config target'
    assert_failure 'same sni and target twice is refused' bash "$manager" sni example.org --target cdn.example.org:8443
    assert_failure 'invalid sni is refused' bash "$manager" sni 'bad/host'
    assert_failure 'invalid target is refused' bash "$manager" sni example.net --target example.net:0
    assert_failure 'missing sni argument is refused' bash "$manager" sni
    assert_failure 'sni with trailing --target without value is refused' bash "$manager" sni example.net --target
    export XVK_TEST_TARGET_OK=false
    assert_failure 'sni with failing TLS target probe is refused' bash "$manager" sni unreachable.example
    export XVK_TEST_TARGET_OK=true
    for loop in 127.0.0.1:443 localhost:443 0.0.0.0:443; do
        assert_failure "target $loop on the listen port is refused" bash "$manager" sni own.example --target "$loop"
    done
    bash "$manager" sni own.example --target 127.0.0.1:443 2> "$scratch/loop-error" || true
    assert_success 'the loop refusal names its reason' grep -q -F 'own Xray listener' "$scratch/loop-error"
    assert_eq cdn.example.org:8443 "$(jq -r .target "$state")" 'refused sni changes leave target alone'
    # shellcheck disable=SC2016
    is_self() { bash -c 'set -euo pipefail; source "$1/lib/common.sh"; xvk_target_is_self "$2" "$3" "$4"' _ "$PROJECT_DIR" "$@"; }
    assert_success 'the public endpoint counts as this server even behind NAT' is_self 198.51.100.7:443 443 198.51.100.7
    assert_failure 'another port on this server is not a loop' is_self 198.51.100.7:8443 443 198.51.100.7
    assert_failure 'another host on the same port is not a loop' is_self 198.51.100.8:443 443 198.51.100.7
    assert_failure 'an unresolvable host is left to the TLS probe' is_self missing.invalid:443 443 198.51.100.7
    assert_success 'a local web server on another port is accepted' bash "$manager" sni own.example --target 127.0.0.1:8443
    assert_eq 127.0.0.1:8443 "$(jq -r '.inbounds[0].streamSettings.realitySettings.target' "$config")" 'the local target reaches the config'
    bash "$manager" doctor > "$scratch/doctor-sni" 2>&1 || true
    assert_success 'doctor verifies state and manifest after sni change' grep -q -F '[ok]   installed state and manifest' "$scratch/doctor-sni"
    assert_success 'doctor matches config to state after sni change' grep -q -F '[ok]   configuration matches installed state' "$scratch/doctor-sni"
fi
if [[ $selected != add-list-show-remove && $selected != concurrent-mutations ]]; then
    before=$(sha256sum "$state")
    assert_failure 'duplicate name is rejected' bash "$manager" add main-user
    assert_failure 'unknown removal is rejected' bash "$manager" remove absent
    assert_eq "$before" "$(sha256sum "$state")" 'duplicate and unknown operations leave state unchanged'
    cp -p "$config" "$scratch/original-config"
    printf '\n' >> "$config"
    status=0
    bash "$manager" add rejected > "$scratch/failed-add.stdout" 2> "$scratch/failed-add.stderr" || status=$?
    assert_failure 'drifted candidate add returns failure' test "$status" -eq 0
    assert_eq '' "$(cat "$scratch/failed-add.stdout")" 'failed add issues no profile'
    assert_failure 'drifted removal cannot report success' bash "$manager" remove main-user
    assert_eq "$before" "$(sha256sum "$state")" 'failed mutations preserve all state bytes'
    cp -p "$scratch/original-config" "$config"
    assert_success 'version has no root-state dependency' bash "$PROJECT_DIR/xray-client" version
    assert_success 'help has no root-state dependency' bash "$PROJECT_DIR/xray-client" help
    assert_failure 'source checkout cannot manage installed state implicitly' bash "$PROJECT_DIR/xray-client" list
fi

if [[ $selected == all || $selected == concurrent-mutations ]]; then
    lock="$root/run/lock/xray-vps-kit.lock"
    generation_before=$(jq -r .generation "$state")
    umask 077
    exec 9>>"$lock"
    flock -x 9
    bash "$manager" add alpha > "$scratch/alpha.log" 2>&1 &
    alpha_pid=$!
    bash "$manager" add beta > "$scratch/beta.log" 2>&1 &
    beta_pid=$!
    sleep 2
    flock -u 9
    exec 9>&-
    alpha_status=0
    wait "$alpha_pid" || alpha_status=$?
    beta_status=0
    wait "$beta_pid" || beta_status=$?
    assert_eq 0 "$alpha_status" 'first queued add succeeds'
    assert_eq 0 "$beta_status" 'second queued add succeeds'
    assert_eq "$((generation_before + 2))" "$(jq -r .generation "$state")" 'both queued adds advance one generation each'
    assert_eq 'alpha,beta' "$(bash "$manager" list | grep -E '^(alpha|beta)$' | LC_ALL=C sort | paste -sd ,)" \
        'both concurrent clients exist'
    assert_success 'concurrent adds leave a readable install' bash "$manager" list

    exec 9>>"$lock"
    flock -x 9
    bash "$manager" add same > "$scratch/same-a.log" 2>&1 &
    same_a=$!
    bash "$manager" add same > "$scratch/same-b.log" 2>&1 &
    same_b=$!
    sleep 2
    flock -u 9
    exec 9>&-
    same_a_status=0
    wait "$same_a" || same_a_status=$?
    same_b_status=0
    wait "$same_b" || same_b_status=$?
    assert_eq 1 "$(( (same_a_status == 0) + (same_b_status == 0) ))" \
        'exactly one of two identical queued adds succeeds'
    assert_eq 1 "$(jq '[.clients[]|select(.name=="same")]|length' "$state")" \
        'the duplicate-name race creates exactly one client'
    assert_success 'the losing add reports a duplicate name' grep -q 'already exists' "$scratch/same-a.log" "$scratch/same-b.log"

    # A held lock must fail cleanly and leave no stage or state change behind.
    before_timeout=$(sha256sum "$state")
    flock "$lock" sleep 8 &
    holder=$!
    sleep 0.5
    timeout_status=0
    env XVK_LOCK_TIMEOUT=2 bash "$manager" add slow > /dev/null 2>&1 || timeout_status=$?
    assert_failure 'a held lock makes the mutation fail instead of racing' test "$timeout_status" -eq 0
    assert_eq "$before_timeout" "$(sha256sum "$state")" 'lock timeout leaves state unchanged'
    assert_eq '' "$(find "$root/etc/xray-vps-kit" -maxdepth 1 -name '.stage.*' -print -quit)" \
        'lock timeout leaves no stage directory'
    wait "$holder" || true
fi
