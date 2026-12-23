#!/usr/bin/env bash

# Stable, root-relative links follow selection without exposing a second core.
xvk_core_link_target() { printf '%s\n' '../../../opt/xray-vps-kit/current/xray'; }
xvk_block_ping_link_target() { printf '%s\n' '../../../opt/xray-vps-kit/current/block-ping'; }

# Before 0.1.5 the README told operators to put block-ping into PATH by hand. Such a command is
# recognized by a link into the kit clone or by the digest of a published version (add the new
# digest whenever block-ping changes; the update suite checks the current one). It is not
# owned: it counts as absent, and an update replaces it with the managed link. When the
# ownership manifest records the managed link, another kit (awg-vps-kit installs the same tool)
# has put its copy over it: that counts as the link, and the next transaction restores it.
xvk_legacy_block_ping() {
    local root=${1%/} link
    link="$root/usr/local/bin/block-ping"
    if [[ -L $link ]]; then
        [[ $(readlink "$link") == "$root/opt/xray-vps-kit-src/block-ping" ]]
        return
    fi
    [[ -f $link && $(stat -c %u "$link") == "$EUID" ]] || return 1
    case $(sha256sum < "$link") in
        090be45ea534ca8f2e64ad110492414c9c0219123b1bd2dd22e70a361112eb72\ *|\
        5f1c00bd1c3c81e105c946177a8fa8de4dc421734da0eaefedb3d8c34be0720d\ *) return 0 ;;
    esac
    return 1
}

xvk_block_ping_link_recorded() {
    local manifest=${1%/}/etc/xray-vps-kit/ownership.json
    [[ -f $manifest && ! -L $manifest ]] || return 1
    jq -e --arg target "$(xvk_block_ping_link_target)" \
        'any(.links[]?; .path=="usr/local/bin/block-ping" and .target==$target)' "$manifest" > /dev/null 2>&1
}

# Empty output means absent; any existing foreign file/link is an error. Never
# dereference the leaf: stages and retained snapshots may have dangling links.
xvk_owned_link_entry() {
    local root=${1%/} rel=$2 target=$3 label=$4 link
    link="$root/$rel"
    [[ -e $link || -L $link ]] || return 0
    xvk_no_symlink_path "$root/usr/local/bin" || return 1
    if [[ $rel == usr/local/bin/block-ping ]] && xvk_legacy_block_ping "$root"; then
        xvk_block_ping_link_recorded "$root" || return 0
    else
        [[ -L $link && $(readlink "$link") == "$target" && $(stat -c %u "$link") == "$EUID" ]] || {
            xvk_error "Foreign or changed $label command: $link"; return 1;
        }
    fi
    jq -cn --arg path "$rel" --arg target "$target" --argjson uid "$EUID" \
        '{path:$path,target:$target,uid:$uid}'
}

xvk_core_link_entries() {
    local root=${1%/} entries='' xray_entry block_ping_entry
    xray_entry=$(xvk_owned_link_entry "$root" usr/local/bin/xray "$(xvk_core_link_target)" 'Xray') || return 1
    block_ping_entry=$(xvk_owned_link_entry "$root" usr/local/bin/block-ping "$(xvk_block_ping_link_target)" 'block-ping') || return 1
    [[ -z $xray_entry ]] || entries+="$xray_entry"$'\n'
    [[ -z $block_ping_entry ]] || entries+="$block_ping_entry"$'\n'
    if [[ -z $entries ]]; then
        printf '[]\n'
    else
        jq -cs '.' <<< "$entries"
    fi
}

xvk_core_link_create() {
    local root=${1%/} path
    xvk_no_symlink_path "$root/usr/local/bin" || return 1
    for path in "$root/usr/local/bin/xray" "$root/usr/local/bin/block-ping"; do
        [[ ! -e $path && ! -L $path ]] || { xvk_error "Existing command conflicts with install: $path"; return 1; }
    done
    ln -sT -- "$(xvk_core_link_target)" "$root/usr/local/bin/xray" &&
        ln -sT -- "$(xvk_block_ping_link_target)" "$root/usr/local/bin/block-ping"
}

# Both ends were ownership-validated before transaction writes. Still refuse a
# changed destination here rather than overwriting/removing a replacement.
xvk_core_link_sync() {
    local source=${1%/} destination=${2%/} wanted_xray wanted_bp current_xray current_bp
    wanted_xray=$(xvk_owned_link_entry "$source" usr/local/bin/xray "$(xvk_core_link_target)" 'Xray') || return 1
    wanted_bp=$(xvk_owned_link_entry "$source" usr/local/bin/block-ping "$(xvk_block_ping_link_target)" 'block-ping') || return 1
    current_xray=$(xvk_owned_link_entry "$destination" usr/local/bin/xray "$(xvk_core_link_target)" 'Xray') || return 1
    current_bp=$(xvk_owned_link_entry "$destination" usr/local/bin/block-ping "$(xvk_block_ping_link_target)" 'block-ping') || return 1
    if [[ -n $wanted_xray && -z $current_xray ]]; then
        xvk_no_symlink_path "$destination/usr/local/bin" &&
            ln -sT -- "$(xvk_core_link_target)" "$destination/usr/local/bin/xray" || return 1
    elif [[ -z $wanted_xray && -n $current_xray ]]; then
        rm -- "$destination/usr/local/bin/xray" || return 1
    fi
    if [[ -n $wanted_bp ]] && { [[ -z $current_bp ]] || xvk_legacy_block_ping "$destination"; }; then
        if xvk_legacy_block_ping "$destination"; then rm -- "$destination/usr/local/bin/block-ping" || return 1; fi
        xvk_no_symlink_path "$destination/usr/local/bin" &&
            ln -sT -- "$(xvk_block_ping_link_target)" "$destination/usr/local/bin/block-ping" || return 1
    elif [[ -z $wanted_bp && -n $current_bp ]]; then
        rm -- "$destination/usr/local/bin/block-ping" || return 1
    fi
}

xvk_core_link_remove() {
    local root=${1%/} current_xray current_bp
    current_xray=$(xvk_owned_link_entry "$root" usr/local/bin/xray "$(xvk_core_link_target)" 'Xray') || return 1
    current_bp=$(xvk_owned_link_entry "$root" usr/local/bin/block-ping "$(xvk_block_ping_link_target)" 'block-ping') || return 1
    [[ -z $current_xray ]] || rm -- "$root/usr/local/bin/xray" || return 1
    if [[ -n $current_bp ]] || xvk_legacy_block_ping "$root"; then rm -- "$root/usr/local/bin/block-ping"; fi
}

xvk_owned_file_paths() {
    printf '%s\n' etc/xray-vps-kit/state.json etc/xray-vps-kit/config.json \
        etc/systemd/system/xray-vps-kit.service usr/local/bin/xray-client
}

xvk_owned_relative_path() {
    case $1 in
        etc/xray-vps-kit/state.json|etc/xray-vps-kit/config.json|etc/systemd/system/xray-vps-kit.service|usr/local/bin/xray-client) return 0 ;;
    esac
    [[ $1 =~ ^opt/xray-vps-kit/releases/[A-Za-z0-9._-]+/([A-Za-z0-9_-]+/)*[A-Za-z0-9._-]+$ && $1 != *..* ]]
}

xvk_ownership_manifest() (
    set -euo pipefail
    local root=${1%/} bundle_root=${2%/} state bundle bundle_link rel base file mode entries hash links firewall=${3:-null}
    jq -e ' .==null or (type=="object" and (keys==["backend","marker","port"]) and .backend=="ufw" and (.marker|test("^xray-vps-kit-[a-f0-9]{16}$")) and (.port|type=="number" and floor==. and .>=1 and .<=65535))' <<< "$firewall" > /dev/null || exit 1
    state="$root/etc/xray-vps-kit/state.json"
    xvk_state_validate "$state" || exit 1
    bundle=$(jq -r .installed.bundleId "$state") || exit 1
    bundle_link="$root/opt/xray-vps-kit/current"
    [[ -L $bundle_link && $(stat -c %u "$bundle_link") == "$EUID" && $(readlink "$bundle_link") == "releases/$bundle" ]] || exit 1
    xvk_no_symlink_path "$root/opt/xray-vps-kit" || exit 1
    base="$bundle_root/opt/xray-vps-kit/releases/$bundle"
    [[ -d $base && -f $base/xray ]] && xvk_no_symlink_path "$base" || exit 1
    [[ -z $(find "$base" -type l -print -quit) ]] || exit 1
    links=$(xvk_core_link_entries "$root") || exit 1
    umask 077
    entries=$(mktemp) || exit 1
    trap 'rm -f -- "$entries"' EXIT
    while IFS= read -r rel; do
        xvk_owned_relative_path "$rel" || exit 1
        case $rel in opt/*) file="$bundle_root/$rel" ;; *) file="$root/$rel" ;; esac
        xvk_regular_file "$file" || exit 1
        [[ $(stat -c %u "$file") == "$EUID" && $(stat -c %h "$file") == 1 ]] || exit 1
        mode=$(stat -c %a "$file") || exit 1
        case "$rel:$mode" in
            etc/xray-vps-kit/state.json:600|etc/xray-vps-kit/config.json:640|etc/systemd/system/xray-vps-kit.service:644|usr/local/bin/xray-client:755|opt/*:644|opt/*:755) ;;
            *) exit 1 ;;
        esac
        hash=$(sha256sum "$file" | cut -d ' ' -f 1) || exit 1
        [[ $hash =~ ^[a-f0-9]{64}$ ]] || exit 1
        jq -cn --arg path "$rel" --arg hash "$hash" \
            --arg mode "$mode" --argjson uid "$(stat -c %u "$file")" --argjson gid "$(stat -c %g "$file")" \
            '{path:$path,sha256:$hash,mode:$mode,uid:$uid,gid:$gid}' >> "$entries" || exit 1
    done < <({ xvk_owned_file_paths; find "$base" -type f -printf "opt/xray-vps-kit/releases/$bundle/%P\n"; } | LC_ALL=C sort)
    jq -s --arg bundle "$bundle" --argjson firewall "$firewall" --argjson links "$links" \
        '{schemaVersion:1,bundleId:$bundle,files:.,firewallRule:$firewall} +
        (if ($links|length)>0 then {links:$links} else {} end)' "$entries"
)

xvk_ownership_verify() (
    set -euo pipefail
    local root=${1%/} bundle_root=${2%/} manifest actual
    manifest="$root/etc/xray-vps-kit/ownership.json"
    xvk_private_file "$manifest" || { xvk_error 'Unsafe ownership manifest'; exit 1; }
    actual=$(xvk_ownership_manifest "$root" "$bundle_root" "$(jq -c .firewallRule "$manifest")") || { xvk_error 'Owned resource mismatch'; exit 1; }
    # Compare whole normalized documents: no unknown fields, resource adoption,
    # changed modes/groups, missing files or forged broad parent permissions.
    jq -e -s --argjson actual "$actual" 'length==1 and .[0]==$actual' "$manifest" > /dev/null 2>&1 || {
        xvk_error 'Ownership manifest does not match resources'; exit 1;
    }
    # Generated config drift is an error even if a user also edited its hash.
    xvk_render_server "$root/etc/xray-vps-kit/state.json" | cmp -s - "$root/etc/xray-vps-kit/config.json" || {
        xvk_error 'Generated configuration drift'; exit 1;
    }
)

xvk_preserved_verify() (
    local root=${1%/} manifest path expected file record
    manifest="$root/etc/xray-vps-kit/ownership.json"
    xvk_private_file "$manifest" && xvk_state_validate "$root/etc/xray-vps-kit/state.json" || exit 1
    jq -e --arg bundle "$(jq -r .installed.bundleId "$root/etc/xray-vps-kit/state.json")" \
        --arg target "$(xvk_core_link_target)" --arg bp_target "$(xvk_block_ping_link_target)" --argjson uid "$EUID" \
        'type=="object" and ((keys==["bundleId","files","firewallRule","schemaVersion"]) or
        (keys==["bundleId","files","firewallRule","links","schemaVersion"] and
        (.links==[{path:"usr/local/bin/xray",target:$target,uid:$uid}] or
         .links==[{path:"usr/local/bin/xray",target:$target,uid:$uid},{path:"usr/local/bin/block-ping",target:$bp_target,uid:$uid}]))) and
        .schemaVersion==1 and .bundleId==$bundle and
        (.files|type=="array" and length>=5 and all(.[]; type=="object" and (keys==["gid","mode","path","sha256","uid"]) and (.sha256|test("^[a-f0-9]{64}$"))))' "$manifest" > /dev/null || exit 1
    while IFS= read -r path; do xvk_owned_relative_path "$path" || exit 1; done < <(jq -r '.files[].path' "$manifest")
    for path in etc/xray-vps-kit/state.json etc/xray-vps-kit/config.json; do
        file="$root/$path"
        xvk_regular_file "$file" || exit 1
        record=$(jq -ce --arg path "$path" '[.files[]|select(.path==$path)] | select(length==1) | .[0]' "$manifest") || exit 1
        expected=$(jq -cn --arg path "$path" --arg hash "$(sha256sum "$file" | cut -d ' ' -f 1)" \
            --arg mode "$(stat -c %a "$file")" --argjson uid "$(stat -c %u "$file")" --argjson gid "$(stat -c %g "$file")" \
            '{path:$path,sha256:$hash,mode:$mode,uid:$uid,gid:$gid}') || exit 1
        [[ $record == "$expected" ]] || exit 1
    done
    xvk_render_server "$root/etc/xray-vps-kit/state.json" | cmp -s - "$root/etc/xray-vps-kit/config.json"
)
