#!/usr/bin/env bash
set -uo pipefail

fatal() {
    printf 'restore-menu: %s\n' "$*" >&2
    exit 2
}

(( $# == 0 )) || fatal 'usage: restore-menu.sh'
[[ -t 0 && -t 1 ]] || fatal 'an interactive terminal is required'
for tool in jq dialog; do
    command -v "$tool" >/dev/null || fatal "$tool is required"
done
unset CDPATH
script_dir=$(dirname -- "$0") || fatal 'cannot locate script'
cd -- "$script_dir/.." || fatal 'cannot locate project directory'
[[ -r scripts/app-installer.sh ]] || fatal 'cannot read app-installer.sh'

catalog=$(jq -c . apps.json) || fatal 'cannot read apps.json'
jq -se -f scripts/validate-apps.jq <<<"$catalog" >/dev/null || fatal 'invalid catalog'
visible=$(jq -c '[.apps[] | select(.preferred.type != "file")]' <<<"$catalog") ||
    fatal 'cannot list applications'
rows=$(jq -r '.[] | .id, "[\(.preferred.type)] \(.name)", (if .default then "on" else "off" end)' \
    <<<"$visible") || fatal 'cannot build checklist'
[[ $rows ]] || exit 0
mapfile -t choices <<<"$rows"

# Keep the screen on the original terminal and collect only the result descriptor.
{
    tags=$(dialog --output-fd 3 --separate-output --no-collapse --no-nl-expand \
        --title 'Restore applications' --ok-label Preview --cancel-label Cancel \
        --checklist 'Space toggles an app. Choose Preview to check your selection.' 0 0 0 \
        "${choices[@]}" 3>&1 >&4 | jq -Rnc '[inputs]') || fatal 'checklist failed'
} 4>&1

# Each displayed ID is unique, so any duplicate or unknown tag shortens the result.
selection=$(jq -ce --argjson tags "$tags" '
    [.[] | .id | select(IN($tags[]))]
    | select(length == ($tags | length))' <<<"$visible") || fatal 'invalid selection'
[[ $selection != '[]' ]] || exit 0

current=$(jq -c . apps.json) && [[ $current == "$catalog" ]] ||
    fatal 'catalog changed or unreadable, reopen the menu'
printf '%s\n' "$selection" | bash scripts/app-installer.sh
status=$?
case $status in
    0|1) exit "$status" ;;
    *) fatal "preview failed (exit $status)" ;;
esac
