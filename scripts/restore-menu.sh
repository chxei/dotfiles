#!/usr/bin/env bash
set -uo pipefail

fatal() {
    printf 'restore-menu: %s\n' "$*" >&2
    exit 2
}
trap 'fatal "interrupted"' HUP INT TERM

no_selection() {
    printf 'No applications selected.\n'
    exit 0
}

widget() (
    # Esc and internal errors normally both exit 255. Reserve separate outcomes
    # for the buttons so even terminal setup failures cannot look like Cancel.
    unset DIALOGOPTS DIALOG_TTY DIALOG_OK DIALOG_HELP DIALOG_ITEM_HELP DIALOG_EXTRA DIALOG_TIMEOUT
    export DIALOG_CANCEL=10 DIALOG_ESC=11 DIALOG_ERROR=12
    exec dialog "$@"
)

(( $# == 0 )) || fatal 'usage: restore-menu.sh'
[[ -t 0 && -t 1 && -n ${TERM:-} && $TERM != dumb ]] ||
    fatal 'an interactive terminal with screen support is required'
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
[[ $rows ]] || no_selection
mapfile -t choices <<<"$rows"

# Keep the screen on the original terminal and collect only the result descriptor.
{
    tags=$(widget --output-fd 3 --separate-output --no-collapse --no-nl-expand \
        --title 'Restore applications' --ok-label Preview --cancel-label Cancel \
        --checklist 'Space toggles an app. Choose Preview to check your selection.' 0 0 0 \
        "${choices[@]}" 3>&1 >&4 | jq -Rnc '[inputs]')
} 4>&1
case $? in
    0) ;;
    10|11) exit 0 ;;
    *) fatal 'checklist failed' ;;
esac

# Each displayed ID is unique, so any duplicate or unknown tag shortens the result.
selection=$(jq -ce --argjson tags "$tags" '
    [.[] | .id | select(IN($tags[]))]
    | select(length == ($tags | length))' <<<"$visible") || fatal 'invalid selection'
[[ $selection != '[]' ]] || no_selection

run_installer() {
    local current
    current=$(jq -c . apps.json) && [[ $current == "$catalog" ]] ||
        fatal 'catalog changed or unreadable, reopen the menu'
    # Bind the installer's own read to the snapshot shown in the checklist.
    printf '%s\n' "$selection" | DOTFILES_REVIEWED_CATALOG="$catalog" bash scripts/app-installer.sh "$@"
}

run_installer
preview=$?
prompt='Install eligible applications from this selection?'
case $preview in
    0) ;;
    1) prompt+=$'\n\nSome selections need review. Other eligible apps can still be installed.' ;;
    *) fatal "preview failed (exit $preview)" ;;
esac
prompt+=$'\n\nThe installer will check eligibility again.'

printf '\nPress Enter to continue to the installation prompt.\n'
IFS= read -r _ || fatal 'terminal input ended before confirmation'
widget --defaultno --yes-label Install --no-label No --yesno "$prompt" 0 0
case $? in
    0) ;;
    10|11) exit "$preview" ;;
    *) fatal 'confirmation failed' ;;
esac

run_installer --apply
status=$?
case $status in
    0|1|2) exit "$status" ;;
    *) fatal "unexpected installer exit $status" ;;
esac
