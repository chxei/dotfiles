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

catalog=$(jq -c . apps.json) || fatal 'cannot read apps.json'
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

decisions() {
    local apps=$1 mode=$2
    shift 2
    printf '%s\n' "$report" |
        jq -crs --argjson selected "$apps" --argjson apply "$mode" -f scripts/app-installer.jq --args "$@"
}

if (( ! apply )); then
    audit
    available=()
    for tool in dnf5 flatpak cargo go npm pipx curl sha256sum rpm; do
        command -v "$tool" >/dev/null && available+=("$tool")
    done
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

apply_app() {
    local methods source type result tried=0
    methods=$(jq -c '.preferred, .fallbacks[]?' <<<"$app") || fatal 'invalid sources'
    while IFS= read -r source; do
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
        type=$(jq -r '.type' <<<"$source") || fatal 'invalid method'
        case $type in
            cargo) install_cargo "$source"; result=$? ;;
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
