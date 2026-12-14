#!/usr/bin/env bash
set -uo pipefail

fatal() {
    printf 'app-installer: %s\n' "$*" >&2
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
(( ! apply )) || fatal 'installation is not available yet'

audit_exit=0
report=$(bash scripts/app-audit.sh --json </dev/null) || audit_exit=$?
(( audit_exit == 0 || audit_exit == 1 )) || fatal "audit failed (exit $audit_exit)"
current=$(jq -c . apps.json) && [[ $current == "$catalog" ]] || fatal 'catalog changed'

# Check local prerequisites without invoking managers or refreshing metadata.
available=()
for tool in dnf5 flatpak cargo go npm pipx curl sha256sum rpm; do
    command -v "$tool" >/dev/null && available+=("$tool")
done
printf '%s\n' "$report" |
    jq -rs --argjson selected "$selected" -f scripts/app-installer.jq --args "${available[@]}"
case $? in
    0) exit 0 ;;
    1) exit 1 ;;
    *) fatal 'cannot produce preview' ;;
esac
