#!/usr/bin/env bash
case "${1:-all}" in
    all|legacy-core-command|manual-block-ping|coherent-upgrade-and-rollback|bad-bundle-and-stale-rollback|candidate-cleanup-guards) selected=${1:-all} ;;
    *) printf 'Unknown update case\n' >&2; exit 1 ;;
esac
# shellcheck source=tests/helpers/sandbox.sh
source "$TESTS_DIR/helpers/sandbox.sh"
# shellcheck source=tests/helpers/legacy-core-runtime.sh
source "$TESTS_DIR/helpers/legacy-core-runtime.sh"
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
xvk_test_probe_path "$scratch"
archive=$(bash "$TESTS_DIR/download-core.sh" --arch amd64)

make_fixture_kit() {
    local destination=$1
    mkdir -p "$destination"
    cp "$PROJECT_DIR/VERSION" "$PROJECT_DIR/xray-client" "$PROJECT_DIR/block-ping" "$destination/"
    cp -a "$PROJECT_DIR/lib" "$PROJECT_DIR/releases" "$PROJECT_DIR/templates" "$destination/"
    [[ ! -f $PROJECT_DIR/update.sh ]] || cp "$PROJECT_DIR/update.sh" "$destination/"
    printf '0.2.0\n' > "$destination/VERSION"
}

capture_status() {
    local output=$1 status=0
    shift
    "$@" > "$output" 2>&1 || status=$?
    printf '%s\n' "$status"
}

state_identity_view() {
    jq -c 'del(.generation,.installed,.lastSuccessfulSnapshot)' "$1"
}

install_test_root() {
    local root=$1
    mkdir -p "$root"
    xvk_test_install "$root" "$archive" > /dev/null
}

if [[ $selected == all || $selected == legacy-core-command ]]; then
    root=$(mktemp -d "$scratch/legacy.XXXXXXXX")
    install_test_root "$root"
    manifest="$root/etc/xray-vps-kit/ownership.json"
    make_legacy_core_runtime "$root"
    assert_success 'genuine legacy manager mutates clients before migration' bash "$root/usr/local/bin/xray-client" add before-migration
    fixture="$scratch/legacy-upgrade-kit"
    make_fixture_kit "$fixture"
    initial_bundle=$(readlink "$root/opt/xray-vps-kit/current")
    assert_success 'update migrates an existing install without an xray command' \
        bash "$fixture/update.sh" --root "$root" --archive "$archive"
    assert_success 'migrated xray command executes the selected core' env PATH="$root/usr/local/bin:$PATH" xray version
    assert_success 'migrated block-ping command runs via PATH' env PATH="$root/usr/local/bin:$PATH" block-ping help
    assert_success 'migration records ownership of the command link' jq -e '.links[0].path=="usr/local/bin/xray"' "$manifest"
    assert_success 'migration records ownership of the block-ping link' jq -e '.links[1].path=="usr/local/bin/block-ping"' "$manifest"
    assert_success 'rollback to pre-command snapshot succeeds' bash "$fixture/update.sh" --rollback --root "$root"
    assert_failure 'rollback to legacy snapshot removes the command link' test -L "$root/usr/local/bin/xray"
    assert_failure 'rollback to legacy snapshot removes the block-ping link' test -L "$root/usr/local/bin/block-ping"
    assert_eq "$initial_bundle" "$(readlink "$root/opt/xray-vps-kit/current")" 'legacy rollback restores the previous core selection'
    assert_success 'legacy manifest remains readable after rollback' bash "$root/usr/local/bin/xray-client" list
    assert_success 'genuine legacy manager adds clients after migration and rollback' bash "$root/usr/local/bin/xray-client" add after-rollback
    assert_success 'genuine legacy manager removes clients after rollback' bash "$root/usr/local/bin/xray-client" remove after-rollback
    assert_success 'uninstall cleans legacy runtime and compatible reverse snapshots' bash "$PROJECT_DIR/uninstall.sh" --root "$root" --yes
fi

if [[ $selected == all || $selected == manual-block-ping ]]; then
    # README before 0.1.5 had operators copy or link block-ping by hand; that must not stop updates.
    fixture="$scratch/manual-block-ping-kit"
    make_fixture_kit "$fixture"
    for kind in copy link foreign; do
        root=$(mktemp -d "$scratch/manual-$kind.XXXXXXXX")
        install_test_root "$root"
        make_legacy_core_runtime "$root"
        command="$root/usr/local/bin/block-ping"
        case $kind in
            copy) install -m 755 "$PROJECT_DIR/block-ping" "$command" ;;
            link) ln -s "$root/opt/xray-vps-kit-src/block-ping" "$command" ;;
            foreign) printf '#!/bin/sh\n' > "$command"; chmod 755 "$command" ;;
        esac
        if [[ $kind == foreign ]]; then
            assert_failure 'an unknown block-ping command still refuses the update' \
                bash "$fixture/update.sh" --root "$root" --archive "$archive"
            assert_eq '#!/bin/sh' "$(cat "$command")" 'the unknown command is left alone'
            continue
        fi
        assert_eq 10 "$(capture_status "$scratch/manual-check" bash "$fixture/update.sh" --check --root "$root" --archive "$archive")" \
            "update --check accepts a manual block-ping $kind"
        assert_success "update replaces a manual block-ping $kind" bash "$fixture/update.sh" --root "$root" --archive "$archive"
        assert_eq '../../../opt/xray-vps-kit/current/block-ping' "$(readlink "$command")" "the $kind became the managed link"
        assert_success "the manager works after replacing the $kind" bash "$root/usr/local/bin/xray-client" add after-update
        assert_success "uninstall works after replacing the $kind" bash "$PROJECT_DIR/uninstall.sh" --root "$root" --yes
    done
    root=$(mktemp -d "$scratch/manual-uninstall.XXXXXXXX")
    install_test_root "$root"
    # awg-vps-kit installs the same tool and overwrites the managed link with its copy.
    make_legacy_core_runtime "$root"
    command="$root/usr/local/bin/block-ping"
    bash "$fixture/update.sh" --root "$root" --archive "$archive" > /dev/null
    overwrite_block_ping() { rm "$command"; install -m 755 "$PROJECT_DIR/block-ping" "$command"; }
    # shellcheck disable=SC2016
    ownership_verifies() {
        bash -c 'for module in common state release render ownership; do source "$1/lib/$module.sh"; done
            xvk_ownership_verify "$2" "$2"' _ "$PROJECT_DIR" "$root"
    }
    overwrite_block_ping
    assert_success 'a copy over the managed link is not drift' ownership_verifies
    assert_success 'clients can be added with a copy over the managed link' bash "$root/usr/local/bin/xray-client" add after-overwrite
    assert_eq '../../../opt/xray-vps-kit/current/block-ping' "$(readlink "$command")" 'the client change restores the managed link'
    assert_success 'ownership verifies after the link is restored' ownership_verifies
    overwrite_block_ping
    printf '\n' >> "$command"
    assert_failure 'an unknown file over the managed link is still drift' ownership_verifies
    overwrite_block_ping
    printf '9.9.9\n' > "$fixture/VERSION"
    assert_success 'update proceeds with a copy over the managed link' bash "$fixture/update.sh" --root "$root" --archive "$archive"
    assert_eq '../../../opt/xray-vps-kit/current/block-ping' "$(readlink "$command")" 'the update restores the managed link'
    overwrite_block_ping
    assert_success 'rollback proceeds with a copy over the managed link' bash "$fixture/update.sh" --root "$root" --rollback
    assert_success 'ownership verifies after the rollback' ownership_verifies
    overwrite_block_ping
    assert_success 'uninstall accepts a copy over the managed link' bash "$PROJECT_DIR/uninstall.sh" --root "$root" --yes
    assert_failure 'uninstall removes the copy' test -e "$command"

    root=$(mktemp -d "$scratch/manual-uninstall.XXXXXXXX")
    install_test_root "$root"
    make_legacy_core_runtime "$root"
    install -m 755 "$PROJECT_DIR/block-ping" "$root/usr/local/bin/block-ping"
    assert_success 'uninstall accepts a manual block-ping copy' bash "$PROJECT_DIR/uninstall.sh" --root "$root" --yes
    assert_failure 'uninstall removes the manual copy, so a reinstall is not refused' test -e "$root/usr/local/bin/block-ping"
fi

if [[ $selected == all || $selected == coherent-upgrade-and-rollback ]]; then
    root=$(mktemp -d "$scratch/upgrade.XXXXXXXX")
    install_test_root "$root"
    fixture="$scratch/kit-0.2.0"
    make_fixture_kit "$fixture"
    state="$root/etc/xray-vps-kit/state.json"
    config="$root/etc/xray-vps-kit/config.json"
    manager="$root/usr/local/bin/xray-client"
    before_state=$(sha256sum "$state")
    before_config=$(sha256sum "$config")
    cp -p "$config" "$scratch/initial-config"

    status=$(capture_status "$scratch/check-current.log" \
        bash "$PROJECT_DIR/update.sh" --check --root "$root" --archive "$archive")
    assert_eq 0 "$status" 'check returns 0 for the installed bundle'
    assert_eq "$before_state" "$(sha256sum "$state")" 'no-op check leaves state unchanged'
    assert_eq "$before_config" "$(sha256sum "$config")" 'no-op check leaves config unchanged'

    status=$(capture_status "$scratch/check-update.log" \
        bash "$fixture/update.sh" --check --root "$root" --archive "$archive")
    assert_eq 10 "$status" 'check returns 10 when a valid newer bundle is available'
    assert_eq "$before_state" "$(sha256sum "$state")" 'available check leaves state unchanged'
    assert_eq "$before_config" "$(sha256sum "$config")" 'available check leaves config unchanged'

    initial_identity=$(state_identity_view "$state")
    initial_uri="$scratch/initial-uri"
    bash "$manager" show main-user | grep '^vless://' > "$initial_uri"
    initial_bundle=$(readlink "$root/opt/xray-vps-kit/current")
    assert_success 'update switches to a self-contained candidate bundle' \
        bash "$fixture/update.sh" --root "$root" --archive "$archive"
    assert_eq '0.2.0' "$(jq -r '.installed.kitVersion' "$state")" 'updated kit version is recorded'
    assert_eq 2 "$(jq -r '.generation' "$state")" 'successful update advances state generation once'
    assert_eq "$initial_identity" "$(state_identity_view "$state")" 'update preserves endpoint, keys and client identities'
    assert_success 'unchanged identities produce byte-identical generated config' cmp -s "$config" "$scratch/initial-config"
    assert_failure 'updated current symlink differs from original bundle' test "$(readlink "$root/opt/xray-vps-kit/current")" = "$initial_bundle"
    bash "$manager" show main-user | grep '^vless://' > "$scratch/updated-uri"
    assert_success 'client profile bytes survive update' cmp -s "$initial_uri" "$scratch/updated-uri"
    assert_success 'installed manager version is self-contained' bash "$manager" version
    assert_eq "$(readlink -f "$root/opt/xray-vps-kit/current/xray")" "$(readlink -f "$root/usr/local/bin/xray")" 'xray command follows the updated bundle'
    assert_success 'updated xray command works through PATH' env PATH="$root/usr/local/bin:$PATH" xray version

    moved_fixture="$scratch/kit-0.2.0-moved"
    mv "$fixture" "$moved_fixture"
    assert_success 'installed manager runs after source checkout moves away' bash "$manager" version
    assert_success 'rollback restores prior bundle, state and config' \
        bash "$moved_fixture/update.sh" --rollback --root "$root"
    assert_eq "$initial_bundle" "$(readlink "$root/opt/xray-vps-kit/current")" 'rollback restores previous bundle selection'
    assert_eq "$(readlink -f "$root/opt/xray-vps-kit/current/xray")" "$(readlink -f "$root/usr/local/bin/xray")" 'xray command follows rollback selection'
    assert_eq "$(cat "$PROJECT_DIR/VERSION")" "$(jq -r '.installed.kitVersion' "$state")" 'rollback restores prior installed metadata'
    assert_eq "$initial_identity" "$(state_identity_view "$state")" 'rollback restores matching client state'
    bash "$manager" show main-user | grep '^vless://' > "$scratch/rolled-back-uri"
    assert_success 'rollback preserves the exact client profile' cmp -s "$initial_uri" "$scratch/rolled-back-uri"
fi

if [[ $selected == all || $selected == bad-bundle-and-stale-rollback ]]; then
    root=$(mktemp -d "$scratch/failure.XXXXXXXX")
    install_test_root "$root"
    fixture="$scratch/bad-kit"
    make_fixture_kit "$fixture"
    state="$root/etc/xray-vps-kit/state.json"
    current="$root/opt/xray-vps-kit/current"
    before_bundle=$(readlink "$current")
    before_state=$(sha256sum "$state")
    before_config=$(sha256sum "$root/etc/xray-vps-kit/config.json")
    cp -p "$root/etc/xray-vps-kit/ownership.json" "$scratch/original-ownership"

    cp "$archive" "$scratch/corrupt.zip"
    printf 'tamper' >> "$scratch/corrupt.zip"
    status=$(capture_status "$scratch/corrupt.log" \
        bash "$fixture/update.sh" --check --root "$root" --archive "$scratch/corrupt.zip")
    assert_eq 1 "$status" 'corrupt pinned archive returns update error'
    assert_eq "$before_bundle" "$(readlink "$current")" 'corrupt archive leaves bundle selected'
    assert_eq "$before_state" "$(sha256sum "$state")" 'corrupt archive leaves state unchanged'

    cp -p "$fixture/xray-client" "$scratch/valid-xray-client"
    printf 'if then invalid shell syntax\n' > "$fixture/xray-client"
    assert_failure 'invalid candidate manager is rejected before switch' \
        bash "$fixture/update.sh" --root "$root" --archive "$archive"
    assert_eq "$before_bundle" "$(readlink "$current")" 'invalid manager leaves old bundle selected'
    assert_eq "$before_state" "$(sha256sum "$state")" 'invalid manager leaves state unchanged'
    assert_eq "$before_config" "$(sha256sum "$root/etc/xray-vps-kit/config.json")" 'invalid manager leaves config unchanged'
    cp -p "$scratch/valid-xray-client" "$fixture/xray-client"

    python3 "$TESTS_DIR/helpers/fake-rejecting-core-archive.py" "$scratch/rejecting-core.zip"
    fake_sha=$(sha256sum "$scratch/rejecting-core.zip")
    fake_sha=${fake_sha%% *}
    jq --arg sha "$fake_sha" '.assets.amd64.sha256=$sha' \
        "$fixture/releases/xray.lock.json" > "$scratch/fake-lock.json"
    chmod 644 "$scratch/fake-lock.json"
    cp "$scratch/fake-lock.json" "$fixture/releases/xray.lock.json"
    assert_failure 'candidate core rejecting preserved config is refused' \
        bash "$fixture/update.sh" --root "$root" --archive "$scratch/rejecting-core.zip"
    assert_eq "$before_bundle" "$(readlink "$current")" 'rejected config candidate leaves old bundle selected'
    assert_eq "$before_state" "$(sha256sum "$state")" 'rejected config candidate leaves state unchanged'
    assert_eq "$before_config" "$(sha256sum "$root/etc/xray-vps-kit/config.json")" 'rejected config candidate leaves config unchanged'
    cp "$PROJECT_DIR/releases/xray.lock.json" "$fixture/releases/xray.lock.json"

    # A caller-supplied hook injects a failure after selection so transaction
    # recovery must restore the installed manager and core together.
    status=0
    (
        for module in common state release render ownership transaction bundle service update-options update-lifecycle; do
            # shellcheck source=/dev/null
            source "$fixture/lib/$module.sh"
        done
        # Invoked indirectly by the transaction engine.
        # shellcheck disable=SC2317,SC2329
        failing_activation_hook() {
            local action=$1
            [[ $action != activate ]] || return 1
            xvk_service_hook "$@"
        }
        # shellcheck disable=SC2030,SC2031
        export XVK_ROOT="$root" XVK_ARCHIVE="$archive" XVK_ARCH=amd64
        xvk_with_lock "$root/run/lock/xray-vps-kit.lock" \
            xvk_update_locked "$fixture" "$root" apply failing_activation_hook
    ) || status=$?
    assert_failure 'activation failure returns nonzero' test "$status" -eq 0
    assert_eq "$before_bundle" "$(readlink "$current")" 'failed activation restores old bundle selection'
    assert_eq "$(readlink -f "$root/opt/xray-vps-kit/current/xray")" "$(readlink -f "$root/usr/local/bin/xray")" 'failed activation restores the command target'
    assert_eq "$before_state" "$(sha256sum "$state")" 'failed activation restores exact old state'
    assert_eq "$before_config" "$(sha256sum "$root/etc/xray-vps-kit/config.json")" 'failed activation restores exact old config'
    assert_success 'failed activation leaves old ownership coherent' \
        bash "$root/usr/local/bin/xray-client" version

    # A later committed revocation advances state and replaces the update
    # snapshot with one matching the current bundle; rollback must refuse it.
    assert_success 'candidate update succeeds before stale rollback case' \
        bash "$fixture/update.sh" --root "$root" --archive "$archive"
    assert_success 'client revocation commits after update' bash "$root/usr/local/bin/xray-client" remove main-user
    assert_failure 'rollback is refused after client-state generation changes' \
        bash "$fixture/update.sh" --rollback --root "$root"
    assert_eq 0 "$(jq '.clients|length' "$state")" 'stale rollback does not resurrect the revoked client'
    assert_eq '0.2.0' "$(jq -r '.installed.kitVersion' "$state")" 'stale rollback keeps the newer bundle installed'
fi

if [[ $selected == all || $selected == coherent-upgrade-and-rollback ]]; then
    # The installed bundle already holds the pinned core, so an update without --archive
    # must not download it again: a curl that always fails proves nothing is fetched.
    root=$(mktemp -d "$scratch/reuse.XXXXXXXX")
    install_test_root "$root"
    mkdir "$scratch/no-curl"
    printf '#!/bin/sh\nexit 22\n' > "$scratch/no-curl/curl"
    chmod +x "$scratch/no-curl/curl"
    status=$(capture_status "$scratch/reuse.log" env PATH="$scratch/no-curl:$PATH" bash "$PROJECT_DIR/update.sh" --root "$root")
    assert_eq 0 "$status" 'update with the already installed core needs no download'
    assert_success 'reuse reports nothing to update' grep -q 'Nothing to update' "$scratch/reuse.log"
    fixture="$scratch/reuse-kit"
    make_fixture_kit "$fixture"
    status=$(capture_status "$scratch/reuse-upgrade.log" env PATH="$scratch/no-curl:$PATH" bash "$fixture/update.sh" --root "$root")
    assert_eq 0 "$status" 'kit-only upgrade reuses the installed core without a download'
    assert_eq '0.2.0' "$(jq -r '.installed.kitVersion' "$root/etc/xray-vps-kit/state.json")" 'kit-only upgrade is recorded'
    assert_success 'reused core still runs' "$root/opt/xray-vps-kit/current/xray" version
fi

if [[ $selected == all || $selected == candidate-cleanup-guards ]]; then
    # A failed rollback can leave current pointing at the uncommitted candidate.
    # That bundle is then the only runnable core and must never be cleaned up.
    root=$(mktemp -d "$scratch/cleanup.XXXXXXXX")
    install_test_root "$root"
    fixture="$scratch/cleanup-kit"
    make_fixture_kit "$fixture"
    current="$root/opt/xray-vps-kit/current"
    before_bundle=$(readlink "$current")
    status=0
    (
        for module in common state release render ownership transaction snapshot bundle service update-options update-lifecycle; do
            # shellcheck source=/dev/null
            source "$fixture/lib/$module.sh"
        done
        # shellcheck disable=SC2317,SC2329
        failing_activation_hook() {
            local action=$1 dir=${3%/}
            if [[ $action == activate ]]; then
                # Simulate damage discovered during failed activation: the rollback
                # snapshot no longer verifies, so the selection stays on the
                # uncommitted candidate instead of being restored.
                find "$dir/etc/xray-vps-kit/backups" -name state.json -type f -exec sh -c 'printf tamper >> "$1"' _ {} \;
                return 1
            fi
            xvk_service_hook "$@"
        }
        # shellcheck disable=SC2030,SC2031
        export XVK_ROOT="$root" XVK_ARCHIVE="$archive" XVK_ARCH=amd64
        xvk_with_lock "$root/run/lock/xray-vps-kit.lock" \
            xvk_update_locked "$fixture" "$root" apply failing_activation_hook
    ) > "$scratch/failed-rollback.log" 2>&1 || status=$?
    assert_failure 'failed activation with failed rollback reports failure' test "$status" -eq 0
    candidate=$(readlink "$current")
    assert_success 'failed rollback leaves the candidate selected for recovery' \
        test "$candidate" != "$before_bundle"
    assert_success 'the selected candidate core still exists' \
        test -x "$root/opt/xray-vps-kit/$candidate/xray"
    assert_success 'the selected candidate bundle directory was retained' \
        test -d "$root/opt/xray-vps-kit/$candidate"
    assert_success 'cleanup reports that the candidate was not deleted' \
        grep -qi retained "$scratch/failed-rollback.log"

    # A normal failed activation with a working rollback must still delete the
    # unselected candidate instead of leaking it.
    root=$(mktemp -d "$scratch/cleanup-rollback.XXXXXXXX")
    install_test_root "$root"
    fixture="$scratch/cleanup-rollback-kit"
    make_fixture_kit "$fixture"
    current="$root/opt/xray-vps-kit/current"
    before_bundle=$(readlink "$current")
    status=0
    (
        for module in common state release render ownership transaction snapshot bundle service update-options update-lifecycle; do
            # shellcheck source=/dev/null
            source "$fixture/lib/$module.sh"
        done
        # shellcheck disable=SC2317,SC2329
        failing_activation_hook() {
            local action=$1
            [[ $action != activate ]] || return 1
            xvk_service_hook "$@"
        }
        # shellcheck disable=SC2030,SC2031
        export XVK_ROOT="$root" XVK_ARCHIVE="$archive" XVK_ARCH=amd64
        xvk_with_lock "$root/run/lock/xray-vps-kit.lock" \
            xvk_update_locked "$fixture" "$root" apply failing_activation_hook
    ) > "$scratch/normal-rollback.log" 2>&1 || status=$?
    assert_failure 'failed activation with a working rollback reports failure' test "$status" -eq 0
    assert_eq "$before_bundle" "$(readlink "$current")" 'working rollback restores the previous selection'
    assert_eq 1 "$(find "$root/opt/xray-vps-kit/releases" -mindepth 1 -maxdepth 1 -type d | wc -l)" \
        'working rollback deletes the unselected candidate bundle'

    # Direct guards: ambiguous selection, wrong digest and unrelated selection.
    # shellcheck source=lib/common.sh
    source "$fixture/lib/common.sh"
    # shellcheck source=lib/release.sh
    source "$fixture/lib/release.sh"
    # shellcheck source=lib/bundle.sh
    source "$fixture/lib/bundle.sh"
    retained="$root/opt/xray-vps-kit/$before_bundle"
    held="$root/opt/xray-vps-kit/releases/extra-candidate"
    cp -a "$retained" "$held"
    held_digest=$(xvk_bundle_content_digest "$held")
    ln -sfn 'releases/../etc' "$current"
    assert_failure 'ambiguous selection retains the uncommitted bundle' \
        xvk_bundle_remove_unselected "$root" "$held" "$held_digest"
    assert_success 'ambiguous selection left the bundle on disk' test -d "$held"
    ln -sfn "$before_bundle" "$current"
    assert_failure 'a digest mismatch refuses to delete the bundle' \
        xvk_bundle_remove_unselected "$root" "$held" "$(printf 'a%.0s' {1..64})"
    assert_success 'digest mismatch left the bundle on disk' test -d "$held"
    assert_failure 'the selected bundle is never deleted as a candidate' \
        xvk_bundle_remove_unselected "$root" "$retained" "$(xvk_bundle_content_digest "$retained")"
    assert_success 'the selected bundle survived candidate cleanup' test -d "$retained"
    assert_success 'an unselected bundle with a matching digest is deleted' \
        xvk_bundle_remove_unselected "$root" "$held" "$held_digest"
    assert_failure 'deleted candidate bundle is gone' test -d "$held"
fi
