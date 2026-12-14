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
  [.apps[] | (.preferred, .fallbacks[]?, .alternatives[])
    | if .root then "file" elif .format=="rpm" then "dnf" else .type end] | unique | join(" ")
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

# Use stat's diagnostic to distinguish absence from denied access and I/O errors.
# Follow links for device/inode identity. Never run a target or its interpreter.
inspect_file() {
    local path=$1 info header='' interpreter LC_ALL=C
    identity='' problem='' error=''
    if ! info=$(LC_ALL=C stat -Lc '%d:%i' -- "$path" 2>&1); then
        if [[ $info != *': No such file or directory' ]]; then
            error='cannot inspect path'
        elif [[ -L $path ]]; then
            problem='dangling symlink'
        fi
        return 0
    fi
    identity=$info
    if [[ ! -f $path ]]; then
        problem='not a regular file'
    elif [[ ! -x $path ]]; then
        problem='not executable'
    elif [[ ! -r $path ]]; then
        error='cannot read executable header'
    else
        IFS= read -r -n 256 -d '' header <"$path" || :
        if [[ $header =~ ^#![[:blank:]]*(/[^[:space:]]+) ]]; then
            interpreter=${BASH_REMATCH[1]}
            if ! info=$(LC_ALL=C stat -L -- "$interpreter" 2>&1); then
                if [[ $info == *': No such file or directory' ]]; then
                    problem="missing interpreter $interpreter"
                else
                    error='cannot inspect interpreter'
                fi
            fi
        fi
    fi
}

# Only query ownership when the same app has an RPM candidate.
rpm_owner() {
    local target result
    target=$(realpath -e -- "$1" 2>/dev/null) || return 1
    if result=$(LC_ALL=C rpm -qf --qf '%{NAME}\n' -- "$target" 2>/dev/null); then
        [[ $result =~ ^[A-Za-z0-9_.+-]+$ ]] || return 1
        printf '%s' "$result"
    else
        [[ $result == "file $target is not owned by any package" ]]
    fi
}

collect_files() {
    local root relative path identity problem error check_rpm owner mounted='' data=/run/media/chxei/data
    jq -r '.apps[] | [.preferred, .fallbacks[]?, .alternatives[]]
        | any(.[]; .type=="dnf" or .format=="rpm") as $rpm
        | .[] | select(.root) | [.root,.path,$rpm] | @tsv' <<<"$catalog" |
    while IFS=$'\t' read -r root relative check_rpm; do
        case $root in
            home) path=${HOME:-}/$relative ;;
            opt) path=/opt/$relative ;;
            data-bin)
                path=$data/bin/$relative
                if [[ ! $mounted ]]; then
                    if mountpoint -q -- "$data" 2>/dev/null; then mounted=yes; else mounted=no; fi
                fi ;;
        esac
        identity='' problem='' error='' owner=''
        if [[ $root == data-bin && $mounted != yes ]]; then
            error='data mount unavailable'
        elif [[ $root == home && ${HOME:-} != /* ]]; then
            error='home unavailable'
        else
            inspect_file "$path"
            if [[ $check_rpm == true && $identity ]]; then
                owner=$(rpm_owner "$path") || owner='?'
            fi
        fi
        jq -n --arg key "$root/$relative" --arg path "$path" --arg identity "$identity" \
            --arg problem "$problem" --arg error "$error" \
            --arg owner "$owner" '{key:$key, value:{$path,$identity,$problem,$error,$owner}}' || return 2
    done | jq -s '{files:from_entries}'
}

collect() {
    printf '%s\n' "$catalog"
    if [[ " $types " == *" file "* ]]; then
        collect_files || return 2
    fi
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
