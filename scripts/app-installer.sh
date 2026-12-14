#!/usr/bin/env bash
set -uo pipefail

labels=()
next=0
fatal() {
    trap '' INT TERM HUP
    printf 'app-installer: %s\n' "$*" >&2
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

apply_app() {
    check_app
    if jq -e '.missing' <<<"$evidence" >/dev/null; then
        method=$(jq -r '.preferred.type' <<<"$app") || fatal 'invalid source'
        printf '%s · blocked · %s installation unavailable\n' "$label" "$method"
        return 1
    fi
    printf '%s · %s\n' "$label" "$observation"
    jq -e '.review | not' <<<"$evidence" >/dev/null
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
