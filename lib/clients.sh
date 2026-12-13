#!/usr/bin/env bash
# Client lifecycle. Mutations build the next state generation, render and
# validate the server config, then commit exclusively through the transaction
# engine; reads never write and never allocate a second credential database.

xvk_client_root_from_bundle() {
    local bundle=${1:-}
    case $bundle in
        */opt/xray-vps-kit/releases/*) printf '%s\n' "${bundle%/opt/xray-vps-kit/releases/*}" ;;
        *) return 1 ;;
    esac
}

xvk_client_require_install() {
    local root=${1%/} cfg
    cfg="${root%/}/etc/xray-vps-kit"
    [[ -f $cfg/state.json && -f $cfg/config.json && -f $cfg/ownership.json ]] || {
        xvk_error 'Kit is not installed at this location'; return 1;
    }
    xvk_state_validate "$cfg/state.json" || { xvk_error 'Installed state is invalid'; return 1; }
}

xvk_client_list() {
    local root=${1%/} cfg
    cfg="${root%/}/etc/xray-vps-kit"
    xvk_client_require_install "$root" || return 1
    jq -r '.clients[].name' "$cfg/state.json"
}

xvk_client_list_json() {
    local root=${1%/} cfg
    cfg="${root%/}/etc/xray-vps-kit"
    xvk_client_require_install "$root" || return 1
    jq -c '[.clients[] | {name}]' "$cfg/state.json"
}

xvk_client_mutate() {
    local root=${1%/} operation=${2:-} name=${3:-} extra=${4:-} lock
    lock="${root%/}/run/lock/xray-vps-kit.lock"
    # State is read, checked and rendered only after the shared lock is held, so
    # concurrent mutations queue instead of racing on a stale generation. One
    # mutation can take several seconds on a slow host, so wait longer than the
    # generic short-operation default before giving up.
    XVK_LOCK_TIMEOUT=${XVK_LOCK_TIMEOUT:-60} xvk_with_lock "$lock" xvk_client_mutate_locked "$root" "$operation" "$name" "$extra"
}

xvk_client_mutate_locked() (
    set -euo pipefail
    local root=${1%/} operation=${2:-} name=${3:-} extra=${4:-}
    local cfg stage='' client bundle core firewall old_firewall added6=false
    cfg="${root%/}/etc/xray-vps-kit"
    # Reads the dynamically scoped locals at EXIT; only the exact stage path
    # this invocation created is ever removed.
    trap 'if [[ -n ${stage:-} && $stage == "$cfg"/.stage.* ]]; then rm -rf -- "$stage"; fi' EXIT
    xvk_client_require_install "$root" || exit 1
    case $operation in ipv6on|ipv6off|endpoint|sni|block-ru-*) ;; *) xvk_validate_name "$name" || { xvk_error 'Invalid client name'; exit 1; } ;; esac
    case $operation in
        ipv6on)
            if [[ $(jq -r '.ipv6 // false' "$cfg/state.json") == true ]]; then xvk_error 'IPv6 is already enabled'; exit 1; fi
            [[ -n $root ]] || xvk_ipv6_available || exit 1 ;;
        ipv6off)
            if [[ $(jq -r '.ipv6 // false' "$cfg/state.json") != true ]]; then xvk_error 'IPv6 is already disabled'; exit 1; fi ;;
        endpoint)
            # name carries the new address here; the server config does not contain it.
            xvk_validate_endpoint "$name" || { xvk_error 'Invalid endpoint (IPv4, IPv6 or DNS name)'; exit 1; }
            [[ $(jq -r .endpoint "$cfg/state.json") != "$name" ]] || { xvk_error 'Endpoint is already set to this address'; exit 1; } ;;
        sni)
            # name carries the SNI hostname and extra carries the HOST:PORT target.
            xvk_validate_host "$name" || { xvk_error 'Invalid SNI hostname'; exit 1; }
            xvk_validate_target "$extra" || { xvk_error 'Invalid target (HOST:PORT)'; exit 1; }
            if [[ $(jq -r .serverName "$cfg/state.json") == "$name" && $(jq -r .target "$cfg/state.json") == "$extra" ]]; then
                xvk_error 'SNI and target are already set to these values'; exit 1
            fi
            if xvk_target_is_self "$extra" "$(jq -r .port "$cfg/state.json")" "$(jq -r .endpoint "$cfg/state.json")"; then
                xvk_error "Target $extra is this server's own Xray listener (a loop); for your own site pass --target with the local web server, for example 127.0.0.1:8443"; exit 1
            fi
            xvk_probe_target "$extra" "$name" || exit 1 ;;
        block-ru-*) xvk_block_ru_check "$cfg/state.json" "$operation" "$name" || exit 1 ;;
        add)
            if jq -e --arg name "$name" 'any(.clients[]; .name==$name)' "$cfg/state.json" > /dev/null; then
                xvk_error 'Client name already exists'; exit 1
            fi ;;
        remove)
            if ! jq -e --arg name "$name" 'any(.clients[]; .name==$name)' "$cfg/state.json" > /dev/null; then
                xvk_error 'No such client'; exit 1
            fi ;;
        *) xvk_error 'Unsupported client operation'; exit 1 ;;
    esac
    xvk_require_commands jq openssl flock || exit 1
    bundle=$(readlink "$root/opt/xray-vps-kit/current") || exit 1
    [[ $bundle =~ ^releases/[A-Za-z0-9._-]+$ && $bundle != *..* ]] || {
        xvk_error 'Installed bundle is inconsistent'; exit 1;
    }
    core="${root%/}/opt/xray-vps-kit/$bundle/xray"
    [[ -x $core ]] || { xvk_error 'Installed core is missing'; exit 1; }
    if [[ $operation == block-ru-on && ! ( -f ${core%/*}/geoip.dat && -f ${core%/*}/geosite.dat ) ]]; then
        xvk_error 'The installed Xray-core bundle has no geodata; run update.sh first'; exit 1
    fi
    stage=$(mktemp -d "$cfg/.stage.XXXXXXXX") || exit 1
    chmod 700 "$stage" || exit 1
    umask 077
    mkdir -p "$stage/etc/xray-vps-kit" "$stage/etc/systemd/system" \
        "$stage/usr/local/bin" "$stage/opt/xray-vps-kit" || exit 1
    case $operation in
        add)
            client=$(xvk_new_identity "$core" "$name" "$cfg/state.json") || exit 1
            jq --argjson client "$client" '.generation+=1 | .clients += [$client]' \
                "$cfg/state.json" > "$stage/etc/xray-vps-kit/state.json" || exit 1 ;;
        remove)
            jq --arg name "$name" '.generation+=1 | .clients |= map(select(.name!=$name))
                | if has("blockRu") then .blockRu.clients -= [$name] else . end' \
                "$cfg/state.json" > "$stage/etc/xray-vps-kit/state.json" || exit 1 ;;
        ipv6on)
            jq '.generation+=1 | .ipv6=true' "$cfg/state.json" > "$stage/etc/xray-vps-kit/state.json" || exit 1 ;;
        endpoint)
            jq --arg endpoint "$name" '.generation+=1 | .endpoint=$endpoint' "$cfg/state.json" > "$stage/etc/xray-vps-kit/state.json" || exit 1 ;;
        sni)
            jq --arg sni "$name" --arg target "$extra" '.generation+=1 | .serverName=$sni | .target=$target' \
                "$cfg/state.json" > "$stage/etc/xray-vps-kit/state.json" || exit 1 ;;
        block-ru-*)
            jq --arg operation "${operation#block-ru-}" --arg value "$name" '.generation+=1
                | .blockRu = ((.blockRu // {enabled:false,domains:[],clients:[]})
                    | if $operation == "on" then .enabled=true
                      elif $operation == "off" then .enabled=false
                      elif $operation == "allow-domain" then .domains += [$value]
                      elif $operation == "remove-domain" then .domains -= [$value]
                      elif $operation == "allow-client" then .clients += [$value]
                      else .clients -= [$value] end)
                # Nothing left to remember: back to the plain state.
                | if .blockRu == {enabled:false,domains:[],clients:[]} then del(.blockRu) else . end' \
                "$cfg/state.json" > "$stage/etc/xray-vps-kit/state.json" || exit 1 ;;
        ipv6off)
            jq '.generation+=1 | del(.ipv6)' "$cfg/state.json" > "$stage/etc/xray-vps-kit/state.json" || exit 1 ;;
    esac
    chmod 600 "$stage/etc/xray-vps-kit/state.json" || exit 1
    xvk_render_server "$stage/etc/xray-vps-kit/state.json" > "$stage/etc/xray-vps-kit/config.json" || exit 1
    chmod 640 "$stage/etc/xray-vps-kit/config.json" || exit 1
    # The unprivileged service user reads the config through its group; a freshly rendered
    # file would otherwise be root:root and the next restart could not open it.
    chgrp --reference="$cfg/config.json" "$stage/etc/xray-vps-kit/config.json" || exit 1
    "$core" run -test -config "$stage/etc/xray-vps-kit/config.json" > /dev/null 2>&1 || {
        xvk_error 'Candidate core rejected generated config'; exit 1;
    }
    cp -p "$root/etc/systemd/system/xray-vps-kit.service" "$stage/etc/systemd/system/xray-vps-kit.service" || exit 1
    cp -p "$root/usr/local/bin/xray-client" "$stage/usr/local/bin/xray-client" || exit 1
    ln -s -- "$bundle" "$stage/opt/xray-vps-kit/current" || exit 1
    xvk_core_link_sync "$root" "$stage" || exit 1
    firewall=$(jq -c .firewallRule "$cfg/ownership.json") || exit 1
    old_firewall=$firewall
    if [[ $operation == ipv6on && -z $root ]]; then
        # The IPv6 allow rule goes in first so the listener never runs unreachable; it is taken
        # out again if the transaction fails. The first output line says whether it was added.
        firewall=$(xvk_firewall_open_ipv6 "$(jq -r .port "$cfg/state.json")" "$firewall") || exit 1
        added6=${firewall%%$'\n'*}
        firewall=${firewall#*$'\n'}
        [[ $added6 == added ]] && added6=true || added6=false
    fi
    xvk_ownership_manifest "$stage" "$root" "$firewall" > "$stage/etc/xray-vps-kit/ownership.json" || exit 1
    chmod 600 "$stage/etc/xray-vps-kit/ownership.json" || exit 1
    if ! xvk_transaction_apply "$root" "$stage" xvk_service_hook; then
        if [[ $added6 == true ]]; then
            xvk_firewall_remove "$firewall" 6 > /dev/null 2>&1 || xvk_error 'IPv6 firewall rule left behind; remove it with ufw'
        fi
        exit 1
    fi
    if [[ $operation == ipv6off && -z $root ]]; then
        xvk_firewall_remove "$old_firewall" 6 || xvk_error 'IPv6 listener disabled; the owned IPv6 firewall rule could not be removed safely'
    fi
)

# xray-client ipv6 on|off: switch the listener between IPv4-only and dual stack.
xvk_client_ipv6() {
    local root=${1%/} mode=${2:-}
    case $mode in on) mode=ipv6on ;; off) mode=ipv6off ;; *) xvk_error 'Use: xray-client ipv6 on|off'; return 1 ;; esac
    xvk_client_mutate "$root" "$mode" ''
}

# xray-client endpoint ADDR: change the address written into client profiles (IPv4, IPv6 or DNS
# name) after the server got a new IP. The listener and the rendered server config do not change.
xvk_client_endpoint() {
    local root=${1%/} address=${2:-}
    [[ -n $address ]] || { xvk_error 'Use: xray-client endpoint ADDR'; return 1; }
    xvk_client_mutate "$root" endpoint "$address"
}

# xray-client sni DNS [--target HOST:PORT]: change the REALITY SNI and target. Probes TLS 1.3 + h2,
# updates state/config, and restarts the service; clients must re-import profiles when SNI changes.
xvk_client_sni() {
    local root=${1%/} sni=${2:-} target=${3:-}
    [[ -n $sni ]] || { xvk_error 'Use: xray-client sni DNS [--target HOST:PORT]'; return 1; }
    [[ -n $target ]] || target="$sni:443"
    xvk_client_mutate "$root" sni "$sni" "$target"
}

# Refuses a block-ru change that is invalid or would change nothing.
xvk_block_ru_check() {
    local state=$1 operation=$2 value=$3 enabled
    enabled=$(jq -r '.blockRu.enabled // false' "$state") || return 1
    case $operation in
        block-ru-on) [[ $enabled != true ]] || { xvk_error 'Russian destinations are already blocked'; return 1; } ;;
        block-ru-off) [[ $enabled == true ]] || { xvk_error 'Russian destinations are not blocked'; return 1; } ;;
        block-ru-allow-domain)
            if [[ $value =~ ^[0-9.]+$ ]] || ! xvk_validate_host "$value"; then
                xvk_error 'Invalid domain (write names such as .рф in punycode: xn--...)'; return 1
            fi
            ! jq -e --arg value "$value" '.blockRu.domains // [] | index($value)' "$state" > /dev/null || {
                xvk_error 'This domain is already allowed'; return 1;
            } ;;
        block-ru-remove-domain)
            jq -e --arg value "$value" '.blockRu.domains // [] | index($value)' "$state" > /dev/null || {
                xvk_error 'This domain is not in the list of allowed domains'; return 1;
            } ;;
        block-ru-allow-client)
            jq -e --arg value "$value" 'any(.clients[]; .name==$value)' "$state" > /dev/null || { xvk_error 'No such client'; return 1; }
            ! jq -e --arg value "$value" '.blockRu.clients // [] | index($value)' "$state" > /dev/null || {
                xvk_error 'This client is already allowed'; return 1;
            } ;;
        block-ru-remove-client)
            jq -e --arg value "$value" '.blockRu.clients // [] | index($value)' "$state" > /dev/null || {
                xvk_error 'This client is not in the list of allowed clients'; return 1;
            } ;;
        *) xvk_error 'Unsupported block-ru operation'; return 1 ;;
    esac
}

# The optional daily core update runs its own copy of the kit libraries, which update.sh does not
# refresh. A copy older than block-ru would reject the new state and stop updating the core.
xvk_block_ru_auto_update_outdated() {
    local schema="${1%/}/opt/xray-vps-kit-auto-update/lib/state-schema.jq"
    [[ -f $schema ]] && ! grep -q blockRu "$schema"
}

xvk_block_ru_status() {
    local root=${1%/} cfg
    cfg="${root%/}/etc/xray-vps-kit"
    xvk_client_require_install "$root" || return 1
    jq -r '(.blockRu // {enabled:false,domains:[],clients:[]})
        | "Russian destinations: " + (if .enabled then "blocked" else "allowed (block-ru is off)" end),
          "Allowed domains: " + (if .domains == [] then "none" else .domains | join(", ") end),
          "Allowed clients: " + (if .clients == [] then "none" else .clients | join(", ") end)' "$cfg/state.json"
}

# xray-client block-ru ...: refuse Russian destinations, so that Russian sites and apps of clients
# without split routing do not see this server's address. Exceptions survive "off".
xvk_client_block_ru() {
    local root=${1%/} action=${2:-} value=${3:-}
    case $action in
        status) xvk_block_ru_status "$root" ;;
        on|off) xvk_client_mutate "$root" "block-ru-$action" '' || return 1 ;;
        allow-domain|remove-domain) xvk_client_mutate "$root" "block-ru-$action" "${value,,}" || return 1 ;;
        allow-client|remove-client) xvk_client_mutate "$root" "block-ru-$action" "$value" || return 1 ;;
        *) return 1 ;;
    esac
    if [[ $action != status ]]; then
        xvk_block_ru_status "$root" || return 1
        if xvk_block_ru_auto_update_outdated "$root"; then
            xvk_error 'Automatic core updates run an older copy of the kit and will fail with this setting; run auto-update.sh enable again'
        fi
    fi
}

# Undo a change that was killed half way (power loss, SIGKILL): restores the snapshot
# taken before it started. Does nothing when no change is pending.
xvk_client_recover() {
    local root=${1%/} status=0
    xvk_client_require_install "$root" || return 1
    XVK_LOCK_TIMEOUT=${XVK_LOCK_TIMEOUT:-60} xvk_with_lock "$root/run/lock/xray-vps-kit.lock"         xvk_transaction_recover "$root" xvk_service_hook || status=$?
    case $status in
        0) printf 'No interrupted change found.
' ;;
        10) printf 'An interrupted change was rolled back; the previous files and selection are restored.
'; status=0 ;;
    esac
    return "$status"
}

xvk_client_add() {
    local root=${1%/} name=${2:-} cfg
    cfg="${root%/}/etc/xray-vps-kit"
    xvk_client_mutate "$root" add "$name" || return 1
    xvk_render_uri "$cfg/state.json" "$name"
}

xvk_client_remove() {
    local root=${1%/} name=${2:-}
    xvk_client_mutate "$root" remove "$name"
}
