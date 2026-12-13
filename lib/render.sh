#!/usr/bin/env bash

xvk_url_component() { jq -nr --arg value "$1" '$value | @uri'; }

xvk_render_uri() {
    local state=$1 name=$2 fp=${3:-chrome}
    xvk_validate_name "$name" && xvk_validate_fp "$fp" && xvk_state_validate "$state" || return 1
    jq -er --arg name "$name" --arg fp "$fp" '
        . as $state | .clients[] | select(.name==$name) |
        "vless://" + .uuid + "@" + (if ($state.endpoint|contains(":")) then "[" + $state.endpoint + "]" else $state.endpoint end) + ":" + ($state.port|tostring) +
        "?encryption=none&type=tcp&security=reality&flow=xtls-rprx-vision&sni=" + ($state.serverName|@uri) +
        "&fp=" + $fp + "&pbk=" + ($state.publicKey|@uri) + "&sid=" + (.shortId|@uri) + "#" + (.name|@uri)
    ' "$state"
}

# Client profile for other apps, from the same state as the URI. Formats: uri, singbox (one
# outbound object), clash (a Clash Meta proxies list). Output contains the client's secrets.
xvk_render_profile() {
    local state=$1 name=$2 fp=${3:-chrome} format=${4:-uri}
    case $format in
        uri) xvk_render_uri "$state" "$name" "$fp"; return ;;
        singbox|clash)
            xvk_validate_name "$name" && xvk_validate_fp "$fp" && xvk_state_validate "$state" || return 1
            ;;
        *) xvk_error 'Unknown profile format (uri, singbox, clash)'; return 1 ;;
    esac
    if [[ $format == singbox ]]; then
        jq -er --arg name "$name" --arg fp "$fp" '
            . as $state | .clients[] | select(.name==$name) |
            {type:"vless",tag:.name,server:$state.endpoint,server_port:$state.port,uuid:.uuid,
             flow:"xtls-rprx-vision",
             tls:{enabled:true,server_name:$state.serverName,utls:{enabled:true,fingerprint:$fp},
                  reality:{enabled:true,public_key:$state.publicKey,short_id:.shortId}}}
        ' "$state"
    else
        jq -er --arg name "$name" --arg fp "$fp" '
            . as $state | .clients[] | select(.name==$name) |
            "proxies:\n  - name: \(.name|@json)\n    type: vless\n    server: \($state.endpoint|@json)\n    port: \($state.port)\n" +
            "    uuid: \(.uuid|@json)\n    network: tcp\n    udp: true\n    tls: true\n    flow: xtls-rprx-vision\n" +
            "    servername: \($state.serverName|@json)\n    client-fingerprint: \($fp|@json)\n    reality-opts:\n" +
            "      public-key: \($state.publicKey|@json)\n      short-id: \(.shortId|@json)"
        ' "$state"
    fi
}

# With blockRu enabled (xray-client block-ru) Russian destinations are refused twice: by name in
# the routing rules (sniffing supplies the name when a client sends only an address), and by the
# address really dialed in the finalRules of the outbound. geoip must not be a routing rule: for
# a sniffed connection Xray would judge the address the claimed name resolves to, not the real
# one. For the same reason domainStrategy is AsIs then and finalRules repeat the private ranges.
# A state without the setting renders exactly the config of earlier kit versions.
xvk_render_server() {
    local state=$1
    xvk_state_validate "$state" || return 1
    jq '["0.0.0.0/8","10.0.0.0/8","100.64.0.0/10","127.0.0.0/8",
        "169.254.0.0/16","172.16.0.0/12","192.168.0.0/16","224.0.0.0/4","240.0.0.0/4",
        "::/128","::1/128","fc00::/7","fe80::/10","fec0::/10","ff00::/8"] as $private |
    (if (.blockRu.enabled // false) then .blockRu else null end) as $ru |
    # Neutral labels instead of client names: Xray may write them to its log.
    (if $ru then $ru.clients | to_entries | map({key:.value,value:"block-ru-exempt-\(.key)"}) | from_entries
        else {} end) as $exempt |
    def refuse($ip): {action:"block",ip:$ip,delay:0,logLevel:"none"};
    {
        log: {access:"none",loglevel:"warning"},
        inbounds: [{
            tag:"vless-in", listen:"0.0.0.0", port:.port, protocol:"vless",
            settings: {clients:[.clients[] | {id:.uuid,flow:"xtls-rprx-vision"}
                + (if $exempt[.name] then {email:$exempt[.name]} else {} end)],decryption:"none"},
            streamSettings: {network:"raw",security:"reality",realitySettings:{
                show:false,target:.target,xver:0,serverNames:[.serverName],
                privateKey:.privateKey,
                # Pinned REALITY requires a nonempty shortIds array even when
                # VLESS has no identities. Empty SID creates no VLESS user.
                shortIds:(if (.clients|length)==0 then [""] else [.clients[].shortId] end)
            }},
            sniffing:(if $ru then {enabled:true,destOverride:["http","tls","quic"],routeOnly:true} else {enabled:false} end)
        }],
        outbounds: ([
            {tag:"direct",protocol:"freedom",settings:({domainStrategy:"UseIP"}
                + (if $ru then {finalRules:[refuse($private),refuse(["geoip:ru"])]} else {} end))},
            {tag:"blocked",protocol:"blackhole",settings:{}}
        ] + (if $ru then [{tag:"direct-ru",protocol:"freedom",
            settings:{domainStrategy:"UseIP",finalRules:[refuse($private)]}}] else [] end)),
        routing: {domainStrategy:(if $ru then "AsIs" else "IPOnDemand" end),rules:([{
            type:"field",inboundTag:["vless-in"],outboundTag:"blocked",ip:$private
        }] + (if $ru then
            (if ($exempt|length) > 0 then [{type:"field",inboundTag:["vless-in"],outboundTag:"direct-ru",user:[$exempt[]]}] else [] end)
            + (if ($ru.domains|length) > 0 then [{type:"field",inboundTag:["vless-in"],outboundTag:"direct-ru",
                domain:[$ru.domains[] | "domain:" + .]}] else [] end)
            # The national zones: .ru .su, then the punycode of .рф .рус .москва .дети
            + [{type:"field",inboundTag:["vless-in"],outboundTag:"blocked",
                domain:["domain:ru","domain:su","domain:xn--p1ai","domain:xn--p1acf","domain:xn--80adxhks",
                    "domain:xn--d1acj3b","domain:moscow","domain:tatar","geosite:category-ru"]}]
            else [] end))}
    }' "$state"
}
