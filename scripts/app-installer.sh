#!/usr/bin/env bash
set -uo pipefail

labels=()
next=0
attempting=0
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
    jq -e --argjson source "$1" --arg prefix "$2/bin/" '
        .copy.source == $source and any(.copy.paths[]; startswith($prefix))
    ' <<<"$evidence" >/dev/null
}

apply_app() {
    local source method package root status=0
    check_app
    if ! jq -e '.missing' <<<"$evidence" >/dev/null; then
        if jq -e '.found' <<<"$evidence" >/dev/null; then
            observation="skip · $observation"
        fi
        printf '%s · %s\n' "$label" "$observation"
        jq -e '.review | not' <<<"$evidence" >/dev/null
        return
    fi
    source=$(jq -c '.preferred' <<<"$app") || fatal 'invalid source'
    method=$(jq -r '.type' <<<"$source") || fatal 'invalid method'
    if [[ $method != cargo ]] || ! command -v cargo >/dev/null; then
        printf '%s · blocked · %s installation unavailable\n' "$label" "$method"
        return 1
    fi
    package=$(jq -r '.package' <<<"$source") || fatal 'invalid package'
    root=${CARGO_INSTALL_ROOT:-${CARGO_HOME:-$HOME/.cargo}}
    if [[ $root != /* || -L $root/bin || -L $root/.crates2.json || -L $root/.crates.toml ]]; then
        printf '%s · blocked · unsafe Cargo root\n' "$label"
        return 1
    fi
    check_catalog
    method="cargo $package"
    printf '  Attempt · %s --locked\n' "$method"
    attempting=1
    cargo install --locked --root "$root" --message-format=json "$package" </dev/null >/dev/null || status=$?
    check_app
    attempting=0
    if (( status == 0 )) && verify_cargo "$source" "$root"; then
        printf '%s · installed · %s\n' "$label" "$observation"
        return 0
    fi
    printf '%s · review · %s exited %d · %s\n' "$label" "$method" "$status" "$observation"
    return 1
}

app_lines=$(jq -c '.[]' <<<"$selected") || fatal 'cannot read selection'
mapfile -t apps <<<"$app_lines"
names=$(jq -r '.[] | "\(.name) (\(.id))"' <<<"$selected") || fatal 'cannot read names'
mapfile -t labels <<<"$names"
trap 'fatal "cancelled"' INT TERM HUP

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
