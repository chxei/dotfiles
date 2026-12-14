#!/usr/bin/env bash
set -uo pipefail

fatal() {
    printf 'app-audit: %s\n' "$*" >&2
    exit 2
}

mode=text
if (( $# )); then
    [[ $# == 1 && $1 == --json ]] || fatal 'usage: app-audit.sh [--json]'
    mode=json
fi
command -v jq >/dev/null || fatal 'jq is required'
unset CDPATH
script_dir=$(dirname -- "$0") || fatal 'cannot locate script'
cd -- "$script_dir/.." || fatal 'cannot locate project directory'

# Validate the same snapshot that the report will consume.
catalog=$(jq -c . apps.json) || fatal 'cannot read apps.json'
printf '%s\n' "$catalog" | jq -se -f scripts/validate-apps.jq >/dev/null ||
    fatal 'invalid catalog'
types=$(printf '%s\n' "$catalog" | jq -r '
  [.apps[] | (.preferred, .fallbacks[]?, .alternatives[]) | .type] | unique | join(" ")
') || fatal 'cannot read sources'

# Keep empty output distinct from a failed command, including partial output.
probe() {
    local key=$1 data
    shift
    if data=$("$@" 2>/dev/null); then
        printf '%s' "$data" | jq -Rs --arg key "$key" '{($key): .}'
    else
        jq -n --arg key "$key" '{($key): null}'
    fi
}

collect() {
    printf '%s\n' "$catalog"
    if [[ " $types " == *" flatpak "* ]]; then
        probe system flatpak list --app --system --columns=application,origin || return 2
        probe user flatpak list --app --user --columns=application,origin || return 2
    fi
    if [[ " $types " == *" dnf "* ]]; then
        probe rpm rpm -qa --qf '%{NAME}\t%{NEVRA}\n' || return 2
        probe origins cat /usr/lib/sysimage/libdnf5/nevras.toml || return 2
    fi
}

collect | jq -rs --arg mode "$mode" -f scripts/app-audit.jq
case $? in
    0) exit 0 ;;
    1) exit 1 ;; # A usable report containing unchecked sources.
    *) fatal 'cannot produce the report' ;;
esac
