#!/usr/bin/env bash
set -uo pipefail

labels=()
next=0
attempting=0
cancelled=0
fatal() {
    trap '' INT TERM HUP
    printf 'app-installer: %s\n' "$*" >&2
    if (( attempting )); then
        printf '%s · review · interrupted during %s\n' "${labels[next++]}" "$method"
    fi
    while (( next < ${#labels[@]} )); do
        printf '%s · unprocessed\n' "${labels[next++]}"
    done
    exit 2
}

defaults=0 apply=0
for option in "$@"; do
    case $option in
        --defaults) defaults=1 ;;
        --apply) apply=1 ;;
        *) fatal 'usage: app-installer.sh [--defaults] [--apply]' ;;
    esac
done
command -v jq >/dev/null || fatal 'jq is required'
unset CDPATH
script_dir=$(dirname -- "$0") || fatal 'cannot locate script'
cd -- "$script_dir/.." || fatal 'cannot locate project directory'
source scripts/app-roots.sh || fatal 'cannot load manager paths'

catalog=$(jq -c . apps.json) || fatal 'cannot read apps.json'
if [[ -v DOTFILES_REVIEWED_CATALOG && $catalog != "$DOTFILES_REVIEWED_CATALOG" ]]; then
    fatal 'catalog changed, reopen the menu'
fi
unset DOTFILES_REVIEWED_CATALOG
printf '%s\n' "$catalog" | jq -se -f scripts/validate-apps.jq >/dev/null ||
    fatal 'invalid catalog'

selection() {
    if (( defaults )); then
        printf '%s\n' "$catalog" | jq -c '[.apps[] | select(.default) | .id]'
    else
        [[ ! -t 0 ]] || return 1
        jq -cs 'if length == 1 then .[0] else error("expected one selection") end'
    fi
}

ids=$(selection | jq -ce -f scripts/resolve-app-ids.jq) ||
    fatal 'use --defaults or supply one JSON array on stdin'
selected=$(printf '%s\n' "$catalog" | jq -ce --argjson ids "$ids" '
    INDEX(.apps[]; .id) as $apps
    | $ids | map(. as $id | $apps[$id]
        | if . == null then error("unknown application: \($id)")
          elif .preferred.type == "file" then error("detection only: \($id)")
          else . end)') || fatal 'invalid selection'
[[ $selected != '[]' ]] || exit 0

check_catalog() {
    local current
    current=$(jq -c . apps.json) && [[ $current == "$catalog" ]] || fatal 'catalog changed'
}

audit() {
    local audit_exit=0
    check_catalog
    report=$(bash scripts/app-audit.sh --json </dev/null) || audit_exit=$?
    (( audit_exit == 0 || audit_exit == 1 )) || fatal "audit failed (exit $audit_exit)"
    check_catalog
}

download_tools=(curl sha256sum realpath mktemp stat rm rmdir)
publish_tools=(chmod ln)
dnf_tools=(dnf5 sudo python3 rpm)
bin_tools=(realpath mkdir mktemp stat ln rm rmdir)
blockers='{}'
decisions() {
    local apps=$1 mode=$2
    shift 2
    printf '%s\n' "$report" |
        jq -crs --argjson selected "$apps" --argjson apply "$mode" \
            --arg download_tools "${download_tools[*]}" --arg publish_tools "${publish_tools[*]}" \
            --arg dnf_tools "${dnf_tools[*]}" --arg bin_tools "${bin_tools[*]}" --argjson blockers "$blockers" \
            -f scripts/app-installer.jq --args "$@"
}

# Reject redirected paths and require a writable parent for new directories.
writable_directory() {
    local dir=$1
    command -v realpath >/dev/null || return 1
    [[ $dir == /* && $dir != *[[:cntrl:]]* && $(realpath -m -- "$dir") == "$dir" ]] || return 1
    while [[ ! -e $dir ]]; do
        [[ ! -L $dir ]] || return 1
        dir=${dir%/*}
        [[ $dir ]] || return 1
    done
    [[ -d $dir && -w $dir && -x $dir ]]
}

npm_destination() {
    local root=$1 dir=$1/$2
    [[ $root == /*/lib/node_modules && -w $root && ! -e $dir && ! -L $dir ]] &&
        writable_directory "${dir%/*}" && writable_directory "${root%/lib/node_modules}/bin"
}

pipx_venv() {
    local name
    name=$(jq -nr --arg package "$2" '$package | ascii_downcase | gsub("[-_.]+"; "-")') || return 1
    printf '%s/venvs/%s\n' "$1" "$name"
}

pipx_destination() {
    local venv=$1 bin=$2
    [[ ! -e $venv && ! -L $venv && $bin != "$venv" && $bin != "$venv/"* ]] &&
        writable_directory "${venv%/*}" && writable_directory "$bin"
}

go_destination() {
    local bin=$1 package=$2 target
    # Go treats "..." anywhere in a path as a package pattern.
    [[ $package != *...* ]] && writable_directory "$bin" || return 1
    target=$bin/$(go_command "$package")
    [[ ! -e $target && ! -L $target ]]
}

if (( ! apply )); then
    audit
    available=()
    for tool in flatpak cargo go npm pipx rpmkeys "${bin_tools[@]}" "${dnf_tools[@]}" "${download_tools[@]}" "${publish_tools[@]}"; do
        command -v "$tool" >/dev/null && available+=("$tool")
    done
    npm_path=''
    while IFS=$'\t' read -r id type package; do
        reason=''
        case $type in
            npm)
                if [[ ! $npm_path ]]; then npm_path=$(npm_root) || npm_path=''; fi
                npm_destination "$npm_path" "$package" || reason='unsafe or unwritable npm prefix' ;;
            pipx)
                venv=$(pipx_venv "$(pipx_home)" "$package") || fatal 'cannot locate pipx environment'
                pipx_destination "$venv" "${PIPX_BIN_DIR:-${HOME:+$HOME/.local/bin}}" || reason='unsafe or occupied pipx destination' ;;
            go) go_destination "$(go_bin)" "$package" || reason='unsafe or occupied Go destination' ;;
        esac
        if [[ $reason ]]; then
            blockers=$(jq -c --arg id "$id" --arg reason "$reason" '.[$id]=$reason' <<<"$blockers") ||
                fatal 'cannot check manager destination'
        fi
    done < <(jq -r --argjson selected "$selected" '
        [.apps[] | select(.status=="missing") | .id] as $missing
        | $selected[] | select((.preferred.type | IN("npm","pipx","go")) and (.id | IN($missing[])))
        | [.id,.preferred.type,.preferred.package] | @tsv' <<<"$report")
    decisions "$selected" false "${available[@]}"
    case $? in
        0) exit 0 ;;
        1) exit 1 ;;
        *) fatal 'cannot produce preview' ;;
    esac
fi

check_app() {
    audit
    evidence=$(decisions "[$app]" true) || fatal 'cannot read audit evidence'
    observation=$(jq -r '.text, (.gaps[]? | "  " + .)' <<<"$evidence") || fatal 'invalid evidence'
}

verify_cargo() {
    # The audit checks the recorded executables. Also tie that evidence to
    # the exact attempted crate and root, including crates with renamed bins.
    local source=$1 root=$2
    shift 2
    jq -e --argjson source "$source" --arg prefix "$root/bin/" '
        [.copy.paths[]? | select(startswith($prefix))] as $bins
        | .copy.source == $source and $bins != [] and ($bins - $ARGS.positional) == $bins
    ' --args "$@" <<<"$evidence" >/dev/null
}

# An audit cannot see an unrecorded executable. Include dotfiles, installation
# records and link identities, excluding unrelated registry and build caches.
cargo_state() (
    local root=$1 file
    local -a files=()
    [[ $root == /* && ! -L $root/bin && ! -L $root/.crates2.json && ! -L $root/.crates.toml ]] ||
        return 1
    if [[ -e $root/bin ]]; then
        [[ -d $root/bin && -r $root/bin && -x $root/bin && -w $root/bin ]] || return 1
    fi
    shopt -s nullglob dotglob
    for file in "$root"/.crates2.json "$root"/.crates.toml "$root"/bin/*; do
        [[ -e $file || -L $file ]] || continue
        [[ -f $file ]] || return 1
        files+=("$file")
    done
    if (( ${#files[@]} )); then
        stat -c '%d:%i:%f:%y:%z:%N' -- "${files[@]}" || return 1
        sha256sum -- "${files[@]}" || return 1
    fi
)

# jq -e returns 0 for a completed build, 1 for a confirmed compiler error
# and a different status for incomplete or conflicting messages. Cargo's
# own exit 101 alone also covers registry and trust errors.
cargo_build_result() {
    jq -es '
        select(.[-1].reason == "build-finished" and
            all(.[:-1][]; .reason | IN("compiler-artifact","compiler-message","build-script-executed")))
        | [.[] | select(.reason == "compiler-message" and .message.level == "error")] as $errors
        | if .[-1].success == true and $errors == [] then true
          elif .[-1].success == false and any($errors[]; .message.code.code // "" | test("^E[0-9]{4}$"))
          then false else empty end
    ' >/dev/null
}

# Return 0 for verified success, 1 to stop for review, and 3 only when
# this attempt failed cleanly and the post-install audit confirmed absence.
install_cargo() {
    local source=$1 method package root status before after reason
    local -a outcome existing
    if ! command -v cargo >/dev/null; then
        printf '%s · blocked · cargo unavailable\n' "$label"
        return 1
    fi
    package=$(jq -r '.package' <<<"$source") || fatal 'invalid package'
    root=${CARGO_INSTALL_ROOT:-${CARGO_HOME:-$HOME/.cargo}}
    if ! before=$(cargo_state "$root"); then
        printf '%s · blocked · cannot safely check Cargo installation files\n' "$label"
        return 1
    fi
    existing=("$root"/bin/*)
    check_catalog
    method="cargo $package"
    printf '  Attempt · %s --locked\n' "$method"
    attempting=1
    cargo install --locked --root "$root" --message-format=json "$package" </dev/null | cargo_build_result
    outcome=("${PIPESTATUS[@]}")
    status=${outcome[0]}
    check_app
    (( ! cancelled && status < 128 )) || fatal 'cancelled or interrupted'
    attempting=0
    if (( status == 0 )); then
        if (( outcome[1] == 0 )) && verify_cargo "$source" "$root" "${existing[@]}"; then
            printf '%s · installed · %s\n' "$label" "$observation"
            return 0
        fi
        reason='installation could not be verified'
    elif ! after=$(cargo_state "$root"); then
        reason='cannot recheck installation files'
    elif [[ $before != "$after" ]]; then
        reason='installation files changed'
    elif (( status == 101 && outcome[1] == 1 )) && jq -e '.missing' <<<"$evidence" >/dev/null; then
        printf '  %s · clean build failure · unchanged installation files · %s\n' "$method" "$observation"
        return 3
    else
        reason='clean failure not confirmed'
    fi
    printf '%s · review · %s exited %d · %s · %s\n' "$label" "$method" "$status" "$reason" "$observation"
    return 1
}

github_get() {
    local code status=0
    code=$(curl -q --fail --silent --show-error --location --proto '=https' --proto-redir '=https' \
        --header "Accept: $1" --write-out '%{response_code}' --output "$2" "$3" </dev/null) || status=$?
    (( ! cancelled && status < 128 )) || fatal 'download interrupted'
    [[ $status == 0 && $code == 200 ]]
}

file_digest() {
    local sum
    [[ -f $1 && -s $1 && ! -L $1 ]] && sum=$(sha256sum <"$1") || return 1
    printf '%s' "${sum%% *}"
}

fetch_asset() {
    local api="https://api.github.com/repos/$repository/releases" metadata tag id
    reason='latest release unavailable'
    github_get application/vnd.github+json "$stage/latest" "$api/latest" || return 1
    reason='invalid release or asset metadata'
    metadata=$(jq -esr --arg asset "$asset" -f scripts/github-asset.jq "$stage/latest") || return 1
    IFS=$'\t' read -r tag id digest <<<"$metadata"
    reason='asset unavailable'
    github_get application/octet-stream "$stage/asset" "$api/assets/$id" || return 1
    reason='SHA-256 verification failed'
    [[ $(file_digest "$stage/asset") == "$digest" ]] || return 1
    printf '  Release %s · asset %s · SHA-256 verified %s\n' "$tag" "$id" "$digest"
}

safe_parent() {
    [[ $root != data-bin ]] || mountpoint -q -- "$data" || return 1
    [[ -d $parent && -w $parent && -x $parent && $(realpath -e -- "$parent") == "$parent" ]]
}

# Pin only an empty, private directory created under the intended parent.
# No writer or cleanup trap may run until the opened directory is verified.
pin_private_stage() {
    if [[ $stage_name != "$1"/.app-installer.???????? || ! -d $stage_name || -L $stage_name ]] ||
        ! exec {stage_fd}<"$stage_name"; then
        fatal 'cannot open private staging directory'
    fi
    stage=/proc/self/fd/$stage_fd
    [[ $stage_name -ef $stage && ! -L $stage_name && -O $stage && $(stat -Lc %a -- "$stage") == 700 ]] &&
        (shopt -s nullglob dotglob; set -- "$stage"/*; (( $# == 0 ))) ||
        fatal 'unsafe staging directory'
}

discard_stage() {
    rm -f -- "$stage/latest" "$stage/asset" "$stage/member" &&
        [[ $stage_name -ef $stage && ! -L $stage_name ]] && rmdir -- "$stage_name"
}

publish_payload() {
    if [[ $format == archive ]]; then
        reason='unsafe or invalid archive'
        payload=$stage/member
        python3 -ISB scripts/extract-app.py "$stage/asset" "${target##*/}" "$payload" || return 1
        digest=$(file_digest "$payload") || return 1
    fi
    check_app
    reason='installation evidence changed during staging'
    jq -e '.missing == true' <<<"$evidence" >/dev/null || return 1
    reason='staged executable changed'
    [[ $(file_digest "$payload") == "$digest" ]] && chmod 0755 -- "$payload" || return 1
    check_catalog
    reason='unsafe or changed destination'
    safe_parent && [[ $parent -ef $pinned && ! -e $target && ! -L $target ]] || return 1
    (( ! cancelled )) || fatal 'download interrupted'
    reason='cannot publish without replacement'
    # An ordinary hard link on the same filesystem is atomic and fails if the
    # final name exists. -T also refuses a link to a directory that raced us.
    ln -T -- "$payload" "$pinned/${target##*/}"
}

verify_download() {
    reason='installed executable could not be verified'
    safe_parent && [[ $parent -ef $pinned && $target -ef $payload && -x $target &&
        $(file_digest "$target") == "$digest" ]] || return 1
    printf '  Verified executable and SHA-256 · %s\n' "$target"
    # A preferred download remains unverified by the independent offline
    # audit. Only a fully checked fallback can have a healthy file match.
    reason='audit did not confirm the installed target'
    jq -e --arg root "$root" --arg path "$path" --arg target "$target" '
        .copy.source == {type:"file", $root, $path} and (.copy.paths | index($target) != null)
    ' <<<"$evidence" >/dev/null
}

require_tools() {
    local tool
    for tool in "$@"; do
        if ! command -v "$tool" >/dev/null; then
            printf '%s · blocked · missing %s\n' "$label" "$tool"
            return 1
        fi
    done
}

install_download() {
    local source=$1 info format repository asset root path parent target method
    local data=/run/media/chxei/data dir_fd pinned stage digest reason payload
    local stage_name stage_fd outcome=blocked
    local -a tools=("${download_tools[@]}")
    info=$(jq -r '[.format,.repository,.asset,.root // "rpm",.path // .package] | @tsv' <<<"$source") || fatal 'invalid download'
    IFS=$'\t' read -r format repository asset root path <<<"$info"
    case $format in
        binary|appimage) tools+=("${publish_tools[@]}") ;;
        archive) tools+=("${publish_tools[@]}" python3) ;;
        rpm) tools+=("${dnf_tools[@]}" rpmkeys) ;;
        *) printf '%s · blocked · %s download unavailable\n' "$label" "$format"; return 1 ;;
    esac
    require_tools "${tools[@]}" || return 1
    case $root in
        home) target=$HOME/$path ;;
        opt) target=/opt/$path ;;
        data-bin) target=$data/bin/$path ;;
        rpm) target="RPM $path" ;;
        *) fatal 'invalid download root' ;;
    esac
    parent=${target%/*}
    if [[ $format == rpm ]]; then parent=$HOME; fi
    if ! safe_parent || [[ $format != rpm && ( -e $target || -L $target ) ]] || ! exec {dir_fd}<"$parent"; then
        printf '%s · blocked · unsafe or unavailable target %s\n' "$label" "$target"
        return 1
    fi
    # Keep staging and publication bound to the directory we inspected, even
    # if an ancestor gets renamed or redirected during the download.
    pinned=/proc/self/fd/$dir_fd
    method="download $repository $asset"
    attempting=1
    if ! safe_parent || [[ ! $parent -ef $pinned ]] ||
        ! stage_name=$(mktemp -d -- "$pinned/.app-installer.XXXXXXXX"); then
        exec {dir_fd}<&-
        attempting=0
        printf '%s · blocked · cannot stage at %s\n' "$label" "$parent"
        return 1
    fi
    pin_private_stage "$pinned"
    trap discard_stage EXIT
    (( ! cancelled )) || fatal 'download interrupted'
    printf '  Attempt · %s → %s\n' "$method" "$target"
    payload=$stage/asset
    if ! fetch_asset; then
        check_app
    elif [[ $format == rpm ]]; then
        check_app
        reason='installation evidence changed during staging'
        if jq -e '.missing == true' <<<"$evidence" >/dev/null; then
            run_dnf "$source" "$payload" "$digest"
        fi
    else
        if publish_payload; then outcome=review; fi
        check_app
        if [[ $outcome == review ]] && verify_download; then outcome=installed; fi
    fi
    discard_stage || fatal 'cannot remove private staging files'
    trap - EXIT
    exec {stage_fd}<&- {dir_fd}<&-
    (( ! cancelled )) || fatal 'download interrupted'
    attempting=0
    if [[ $outcome == installed ]]; then
        printf '%s · installed · %s\n' "$label" "$observation"
        return 0
    fi
    printf '%s · %s · %s · %s\n' "$label" "$outcome" "$reason" "$observation"
    return 1
}

install_dnf() {
    local method outcome=blocked reason
    require_tools "${dnf_tools[@]}" || return 1
    method=$(jq -r '"dnf " + .package' <<<"$1") || fatal 'invalid package'
    attempting=1
    printf '  Attempt · %s\n' "$method"
    run_dnf "$1"
    attempting=0
    printf '%s · %s · %s · %s\n' "$label" "$outcome" "$reason" "$observation"
    [[ $outcome == installed ]]
}

# Both repository installs and staged RPMs must pass the same confirmation
# and installed-build checks. The caller owns staging and final reporting.
run_dnf() {
    local package pid input output build repo actual status=0 approved=0
    package=$(jq -r '.package' <<<"$1") || fatal 'invalid package'
    check_catalog
    (( ! cancelled )) || fatal 'cancelled'
    coproc DNF { LC_ALL=C exec python3 -ISB scripts/dnf-transaction.py "$@"; }
    pid=$DNF_PID input=${DNF[1]} output=${DNF[0]}
    if IFS=$'\t' read -r build repo <&"$output"; then
        check_app
        if (( ! cancelled )) && jq -e '.missing == true' <<<"$evidence" >/dev/null; then
            printf '  Resolved · %s (%s)\n' "$build" "$repo"
            printf 'install\n' >&"$input" && approved=1
        fi
    fi
    exec {input}>&-
    wait "$pid" || status=$?
    check_app
    (( ! cancelled && status < 128 )) || fatal 'cancelled or interrupted'
    reason="dnf $package"
    if (( ! approved )); then
        return
    fi
    outcome=review
    reason="dnf $package exited $status · installation could not be verified"
    if (( status == 0 )) && actual=$(rpm -q --qf '%{NEVRA}\n' -- "$package") &&
        [[ $actual == "$build" ]] && jq -e --arg package "$package" --arg repo "$repo" '
            .rpm == {type:"dnf",$package,$repo}' <<<"$evidence" >/dev/null; then
        reason="Verified RPM build $build ($repo)"
        if jq -e '.review == false' <<<"$evidence" >/dev/null; then outcome=installed; fi
    fi
}

trusted_flatpak_remote() {
    local scope=$1 remote=$2 repo keys entries section='' line commits=0 summaries=0 status=0
    repo=$(flatpak_root "$scope") || return 1
    repo+=/repo
    keys=$repo/$remote.trustedkeys.gpg
    [[ $repo == /* && -f $repo/config && -r $repo/config && -f $keys && -s $keys && -r $keys ]] || return 1
    entries=$(LC_ALL=C flatpak remotes "--$scope" --show-disabled --columns=name,url,options --json </dev/null) || status=$?
    (( ! cancelled && status < 128 )) || fatal 'cancelled or interrupted'
    (( status == 0 )) || return 1
    jq -se --arg remote "$remote" '
        length == 1 and (.[0] | type == "array") and
        ([.[0][] | select(.name == $remote)] |
         length == 1 and .[0].url == "https://dl.flathub.org/repo/" and .[0].options == "")
    ' <<<"$entries" >/dev/null || return 1

    # Flatpak reports disabled remotes and no-gpg-verify in options, but
    # omits the independent OSTree summary signature setting.
    while read -r line || [[ $line ]]; do
        if [[ $line == '['* ]]; then section=$line; continue; fi
        [[ $section == "[remote \"$remote\"]" ]] || continue
        case $line in
            gpg-verify=true) ((commits++)) ;;
            gpg-verify-summary=true) ((summaries++)) ;;
            gpg-verify*) return 1 ;;
        esac
    done <"$repo/config"
    (( commits == 1 && summaries == 1 ))
}

install_flatpak() {
    local source=$1 fields scope remote id ref branch installed method status=0 info_status=0
    require_tools flatpak || return 1
    fields=$(jq -r '[.scope,.remote,.appId] | @tsv' <<<"$source") || fatal 'invalid Flatpak source'
    IFS=$'\t' read -r scope remote id <<<"$fields"
    method="flatpak $scope $remote $id"
    if ! trusted_flatpak_remote "$scope" "$remote"; then
        printf '%s · blocked · %s · remote unavailable or untrusted\n' "$label" "$method"
        return 1
    fi
    attempting=1
    printf '  Attempt · %s\n' "$method"
    ref=$(LC_ALL=C flatpak remote-info "--$scope" --app --show-ref "$remote" "$id" </dev/null) || status=$?
    check_app
    (( ! cancelled && status < 128 )) || fatal 'cancelled or interrupted'
    branch=${ref##*/}
    if (( status )) || [[ $ref != "app/$id/x86_64/$branch" || ! $branch =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*$ ]]; then
        attempting=0
        printf '%s · blocked · %s · exact app unavailable · %s\n' "$label" "$method" "$observation"
        return 1
    fi
    if ! jq -e '.missing == true' <<<"$evidence" >/dev/null || ! trusted_flatpak_remote "$scope" "$remote"; then
        attempting=0
        printf '%s · blocked · %s · installation or remote changed · %s\n' "$label" "$method" "$observation"
        return 1
    fi
    check_catalog
    (( ! cancelled )) || fatal 'cancelled'
    flatpak install "--$scope" --app --noninteractive "$remote" "$ref" </dev/null >&2 || status=$?
    check_app
    (( ! cancelled && status < 128 )) || fatal 'cancelled or interrupted'
    if (( status == 0 )) && jq -e --argjson source "$source" --arg ref "$ref" \
        '.copy.source == $source and .copy.ref == $ref' <<<"$evidence" >/dev/null &&
        trusted_flatpak_remote "$scope" "$remote"; then
        installed=$(flatpak info "--$scope" --show-ref --show-origin "$ref" </dev/null) || info_status=$?
        (( ! cancelled && info_status < 128 )) || fatal 'cancelled or interrupted'
        if (( info_status == 0 )) && [[ $installed == "$ref $remote" ]]; then
            attempting=0
            printf '%s · installed · %s · %s\n' "$label" "$observation" "$ref"
            return 0
        fi
    fi
    attempting=0
    printf '%s · review · %s exited %d · installation could not be verified · %s\n' \
        "$label" "$method" "$status" "$observation"
    return 1
}

# Compare npm's published commands with the installed manifest. A string bin
# uses the unscoped package basename, even for a scoped package.
npm_manifest() {
    jq -cseS --arg package "$1" '
        select(length == 1) | .[0] | select(.name == $package)
        | select(.version | test("\\A[0-9]+\\.[0-9]+\\.[0-9]+([-+][A-Za-z0-9.+-]+)?\\z"))
        | {version, bin}
        | if (.bin | type) == "string" then .bin = {($package | split("/") | last): .bin} end
        | select(.bin | type == "object" and length > 0)
        | .bin |= map_values(ltrimstr("./"))
        | select(all(.bin | to_entries[];
            (.key | test("\\A[A-Za-z0-9_][A-Za-z0-9_.+-]*\\z")) and
            (.value | split("/") | length > 0 and all(.[]; . != "." and . != ".." and test("\\A[A-Za-z0-9_.+ -]+\\z")))))
    '
}

verify_npm() {
    local command path target
    [[ $(npm_root) == "$root" && $(realpath -e -- "$prefix/bin") == "$prefix/bin" &&
        -f $dir/package.json && ! -L $dir/package.json &&
        $(npm_manifest "$package" <"$dir/package.json") == "$manifest" ]] || return 1
    jq -e --argjson source "$source" --argjson manifest "$manifest" --arg dir "$dir" '
        .copy.source == $source and ([$manifest.bin[] | $dir + "/" + .] - .copy.paths == [])
    ' <<<"$evidence" >/dev/null || return 1
    while IFS=$'\t' read -r command path; do
        target=$dir/$path
        [[ -f $target && -x $target && $(realpath -e -- "$target") == "$target" &&
           $prefix/bin/$command -ef $target ]] || return 1
    done <<<"$commands"
}

install_npm() {
    local source=$1 root=$2 package prefix dir method metadata manifest commands command path version status=0
    require_tools npm realpath || return 1
    package=$(jq -r '.package' <<<"$source") || fatal 'invalid npm package'
    prefix=${root%/lib/node_modules}
    dir=$root/$package
    method="npm install --global $package"
    if [[ $(npm_root) != "$root" ]] || ! npm_destination "$root" "$package"; then
        printf '%s · blocked · unsafe, changed or unwritable npm prefix %s\n' "$label" "$prefix"
        return 1
    fi
    attempting=1
    printf '  Attempt · %s · %s\n' "$method" "$prefix"
    metadata=$(NODE_OPTIONS= npm view --global --json --ignore-scripts --no-update-notifier -- \
        "$package" name version bin </dev/null) || status=$?
    check_app
    (( ! cancelled && status < 128 )) || fatal 'cancelled or interrupted'
    if (( status )) || ! manifest=$(npm_manifest "$package" <<<"$metadata") ||
        ! jq -e '.missing == true' <<<"$evidence" >/dev/null || [[ $(npm_root) != "$root" ]] ||
        ! npm_destination "$root" "$package"; then
        attempting=0
        printf '%s · blocked · cannot confirm npm package or prefix · %s\n' "$label" "$observation"
        return 1
    fi
    version=$(jq -er '.version' <<<"$manifest") || fatal 'invalid npm version'
    commands=$(jq -er '.bin | to_entries[] | [.key,.value] | @tsv' <<<"$manifest") || fatal 'invalid npm commands'
    while IFS=$'\t' read -r command path; do
        if [[ -e $prefix/bin/$command || -L $prefix/bin/$command ]]; then
            attempting=0
            printf '%s · blocked · occupied launcher %s/bin/%s\n' "$label" "$prefix" "$command"
            return 1
        fi
    done <<<"$commands"
    check_catalog
    (( ! cancelled )) || fatal 'cancelled'
    NODE_OPTIONS= npm install --global --prefix "$prefix" --no-force --ignore-scripts --bin-links \
        --no-audit --no-fund --no-update-notifier -- "$package@$version" </dev/null >&2 || status=$?
    check_app
    (( ! cancelled && status < 128 )) || fatal 'cancelled or interrupted'
    attempting=0
    if (( status == 0 )) && verify_npm; then
        printf '%s · installed · %s · version %s\n' "$label" "$observation" "$version"
        return 0
    fi
    printf '%s · review · %s exited %d · installation could not be verified · %s\n' \
        "$label" "$method" "$status" "$observation"
    return 1
}

pipx_commands() {
    # The audit has already matched main_package and checked every command
    # and interpreter. Only accept paths in the new, unsuffixed environment.
    [[ -f $venv/pipx_metadata.json && ! -L $venv/pipx_metadata.json &&
       $(pipx_home) == "$root" && $(realpath -e -- "$venv/bin") == "$venv/bin" ]] || return 1
    jq -er --argjson source "$source" --arg prefix "$venv/bin/" '
        select(.copy.source == $source)
        | .copy.paths[] | select(startswith($prefix)) | ltrimstr($prefix)
        | select(test("\\A[A-Za-z0-9_][A-Za-z0-9_.+-]*\\z"))
    ' <<<"$evidence"
}

same_bin_stage() {
    [[ $bin -ef $pinned && $stage_name -ef $stage && $(realpath -e -- "$stage_name") == "$stage_name" ]]
}

publish_pipx() {
    local commands command target published=1
    commands=$(pipx_commands) || return 1
    same_bin_stage || return 1
    # Check the whole set before publishing any link. ln -T also refuses a
    # launcher that appeared between this check and publication.
    while IFS= read -r command; do
        target=$venv/bin/$command
        [[ -f $target && -x $target && ! -L $target && $stage/$command -ef $target ]] || return 1
        if [[ -e $pinned/$command || -L $pinned/$command ]]; then
            reason="occupied launcher $bin/$command"
            return 1
        fi
    done <<<"$commands"
    check_catalog
    while IFS= read -r command; do
        (( ! cancelled )) || fatal 'cancelled'
        if ! ln -sT -- "$venv/bin/$command" "$pinned/$command"; then
            reason="could not publish $bin/$command"
            published=0
            break
        fi
    done <<<"$commands"
    check_app
    (( published )) && [[ $bin -ef $pinned && $(pipx_commands) == "$commands" ]] || return 1
    while IFS= read -r command; do
        [[ $bin/$command -ef $venv/bin/$command ]] || return 1
    done <<<"$commands"
}

discard_bin_stage() {
    same_bin_stage && rm -f -- "$stage"/* && same_bin_stage && rmdir -- "$stage_name"
}

open_bin_stage() {
    check_catalog
    if ! mkdir -p -- "$bin" || ! exec {bin_fd}<"$bin"; then
        printf '%s · blocked · cannot open command directory %s\n' "$label" "$bin"
        return 1
    fi
    pinned=/proc/self/fd/$bin_fd
    attempting=1
    if ! stage_name=$(mktemp -d -- "$bin/.app-installer.XXXXXXXX"); then
        exec {bin_fd}<&-
        attempting=0
        printf '%s · blocked · cannot stage commands in %s\n' "$label" "$bin"
        return 1
    fi
    pin_private_stage "$bin"
    same_bin_stage || fatal 'command staging directory changed'
    trap discard_bin_stage EXIT
    check_catalog
    (( ! cancelled )) || fatal 'cancelled'
}

close_bin_stage() {
    discard_bin_stage || fatal 'cannot remove private command staging files'
    trap - EXIT
    exec {stage_fd}<&- {bin_fd}<&-
    (( ! cancelled )) || fatal 'cancelled'
    attempting=0
}

install_pipx() {
    local source=$1 root=$2 bin=${PIPX_BIN_DIR:-$HOME/.local/bin} package venv method
    local bin_fd pinned stage_name stage_fd stage status=0 verified=0
    local reason='cannot verify environment or commands'
    require_tools pipx "${bin_tools[@]}" || return 1
    package=$(jq -er '.package' <<<"$source") || fatal 'invalid pipx package'
    venv=$(pipx_venv "$root" "$package") || fatal 'cannot locate pipx environment'
    method="pipx install $package"
    if [[ $(pipx_home) != "$root" ]] || ! pipx_destination "$venv" "$bin"; then
        printf '%s · blocked · unsafe or occupied pipx destination %s · %s\n' "$label" "$venv" "$bin"
        return 1
    fi
    # pipx may replace dangling links. Stage its launchers separately from
    # the environment, which stays at the exact root used by the audit.
    open_bin_stage || return 1
    printf '  Attempt · %s · %s\n' "$method" "$venv"
    PIPX_HOME=$root PIPX_BIN_DIR=$stage_name pipx install "$package" </dev/null >&2 || status=$?
    check_app
    (( ! cancelled && status < 128 )) || fatal 'cancelled or interrupted'
    if (( status == 0 )) && publish_pipx; then verified=1; fi
    close_bin_stage
    if (( verified )); then
        printf '%s · installed · %s · launchers in %s\n' "$label" "$observation" "$bin"
        return 0
    fi
    printf '%s · review · %s exited %d · %s · %s\n' "$label" "$method" "$status" "$reason" "$observation"
    return 1
}

publish_go() {
    local build linked=0
    reason='installation evidence changed during build'
    jq -e '.missing == true' <<<"$evidence" >/dev/null || return 1
    reason='cannot verify staged Go executable'
    [[ -f $stage/$command && ! -L $stage/$command && -x $stage/$command ]] &&
        build=$(go_package "$stage/$command") && [[ $build == "$package" ]] || return 1
    check_catalog
    reason='unsafe or occupied Go destination'
    same_bin_stage && [[ $(go_bin) == "$bin" ]] && go_destination "$bin" "$package" || return 1
    (( ! cancelled )) || fatal 'cancelled'
    # Go can overwrite an existing executable. Only publish the verified
    # build with an atomic, no-replacement link in the audited directory.
    ln -T -- "$stage/$command" "$pinned/$command" && linked=1
    check_app
    (( linked )) || return 1
    reason='cannot confirm installed Go executable'
    same_bin_stage && [[ $target -ef $stage/$command && ! -L $target ]] &&
        jq -e --argjson source "$source" --arg target "$target" '
            .copy.source == $source and (.copy.paths | index($target) != null)
        ' <<<"$evidence" >/dev/null
}

install_go() {
    local source=$1 package bin command target method reason='Go build failed'
    local bin_fd pinned stage_name stage_fd stage status=0 verified=0
    require_tools go "${bin_tools[@]}" || return 1
    package=$(jq -er '.package' <<<"$source") || fatal 'invalid Go package'
    bin=$(go_bin) || bin=''
    command=$(go_command "$package") || fatal 'invalid Go executable name'
    target=$bin/$command
    method="go install $package@latest"
    if ! go_destination "$bin" "$package"; then
        printf '%s · blocked · unsafe or occupied Go destination %s\n' "$label" "$target"
        return 1
    fi
    open_bin_stage || return 1
    printf '  Attempt · %s → %s\n' "$method" "$target"
    GOBIN=$stage_name GOENV=off GOWORK=off GOFLAGS= GOTOOLCHAIN=local \
        go install "$package@latest" </dev/null >&2 || status=$?
    check_app
    (( ! cancelled && status < 128 )) || fatal 'cancelled or interrupted'
    if (( status == 0 )) && publish_go; then verified=1; fi
    close_bin_stage
    if (( verified )); then
        printf '%s · installed · %s\n' "$label" "$observation"
        return 0
    fi
    printf '%s · review · %s exited %d · %s · %s\n' "$label" "$method" "$status" "$reason" "$observation"
    return 1
}

apply_app() {
    local methods source type result manager_root tried=0
    methods=$(jq -c '.preferred, .fallbacks[]?' <<<"$app") || fatal 'invalid sources'
    while IFS= read -r source; do
        type=$(jq -r '.type' <<<"$source") || fatal 'invalid method'
        case $type in
            npm) manager_root=$(npm_root) || manager_root='' ;;
            pipx) manager_root=$(pipx_home) || fatal 'cannot locate pipx home' ;;
        esac
        check_app
        if ! jq -e '.missing == true' <<<"$evidence" >/dev/null; then
            if (( tried )); then
                printf '%s · review · evidence changed before fallback · %s\n' "$label" "$observation"
                return 1
            fi
            if jq -e '.found' <<<"$evidence" >/dev/null; then
                observation="skip · $observation"
            fi
            printf '%s · %s\n' "$label" "$observation"
            jq -e '.review | not' <<<"$evidence" >/dev/null
            return
        fi
        case $type in
            npm) install_npm "$source" "$manager_root"; result=$? ;;
            pipx) install_pipx "$source" "$manager_root"; result=$? ;;
            go) install_go "$source"; result=$? ;;
            cargo) install_cargo "$source"; result=$? ;;
            dnf) install_dnf "$source"; result=$? ;;
            flatpak) install_flatpak "$source"; result=$? ;;
            download) install_download "$source"; result=$? ;;
            *) printf '%s · blocked · %s installation unavailable\n' "$label" "$type"; return 1 ;;
        esac
        (( result == 3 )) || return "$result"
        tried=1
    done <<<"$methods"
    printf '%s · failed · clean failure · no methods remaining\n' "$label"
    return 1
}

app_lines=$(jq -c '.[]' <<<"$selected") || fatal 'cannot read selection'
mapfile -t apps <<<"$app_lines"
names=$(jq -r '.[] | "\(.name) (\(.id))"' <<<"$selected") || fatal 'cannot read names'
mapfile -t labels <<<"$names"
trap 'if (( attempting )); then cancelled=1; else fatal "cancelled"; fi' INT TERM HUP

# Lock the user's existing home directory across checkouts. No lock file to
# replace or unlink. The descriptor stays open through the last verification.
[[ ${HOME:-} == /* && -d $HOME ]] || fatal 'home unavailable'
exec {lock_fd}<"$HOME" || fatal 'cannot open home for locking'
flock -n "$lock_fd" || fatal 'cannot acquire exclusive installer lock'

result=0
while (( next < ${#apps[@]} )); do
    app=${apps[next]} label=${labels[next]}
    apply_app || result=1
    ((next++))
done
exit "$result"
