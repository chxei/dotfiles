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

# Ask the local toolchain for embedded build info only. Without a user config
# directory Go cannot create telemetry files or use the user's telemetry state.
go_package() {
    HOME= XDG_CONFIG_HOME= TEST_TELEMETRY_DIR= GOENV=off GOWORK=off GOFLAGS= \
        GOTOOLCHAIN=local GOPROXY=off go version -m -json "$1" 2>/dev/null |
        jq -esr 'select(length == 1) | .[0].Path | strings | select(test("^\\S+$"))' 2>/dev/null
}

collect_files() {
    local root relative path identity problem error check_rpm owner mounted='' data=/run/media/chxei/data
    local check_go build gopath=${GOPATH:-${HOME:+$HOME/go}} gobin=${GOBIN:-}
    local -A builds=()
    if [[ ! $gobin && $gopath == /* ]]; then gobin=${gopath%%:*}/bin; fi
    jq -r '.apps[] | [.preferred, .fallbacks[]?, .alternatives[]]
        | any(.[]; .type=="dnf" or .format=="rpm") as $rpm
        | any(.[]; .type=="go") as $go
        | .[] | (if .root then [.root,.path,$rpm,$go]
                 elif .type=="go" then ["go",.package,false,true] else empty end)
        | @tsv' <<<"$catalog" |
    while IFS=$'\t' read -r root relative check_rpm check_go; do
        case $root in
            home) path=${HOME:-}/$relative ;;
            opt) path=/opt/$relative ;;
            go) path=$gobin/${relative##*/} ;;
            data-bin)
                path=$data/bin/$relative
                if [[ ! $mounted ]]; then
                    if mountpoint -q -- "$data" 2>/dev/null; then mounted=yes; else mounted=no; fi
                fi ;;
        esac
        identity='' problem='' error='' owner='' build=''
        if [[ $root == data-bin && $mounted != yes ]]; then
            error='data mount unavailable'
        elif [[ $root == home && ${HOME:-} != /* ]]; then
            error='home unavailable'
        elif [[ $root == go && $gobin != /* ]]; then
            error='Go bin directory unavailable'
        elif [[ $root == go ]] && ! command -v go >/dev/null; then
            build='?'
        else
            inspect_file "$path"
            if [[ $check_rpm == true && $identity ]]; then
                owner=$(rpm_owner "$path") || owner='?'
            fi
            if [[ $check_go == true && $identity && -f $path ]]; then
                if [[ ! ${builds[$identity]+set} ]]; then
                    builds[$identity]=$(go_package "$path") || builds[$identity]='?'
                fi
                build=${builds[$identity]}
            fi
        fi
        jq -n --arg key "$root/$relative" --arg path "$path" --arg identity "$identity" \
            --arg problem "$problem" --arg error "$error" \
            --arg owner "$owner" --arg build "$build" \
            '{key:$key, value:{$path,$identity,$problem,$error,$owner,$build}}' || return 2
    done | jq -s '{files:from_entries}'
}

# Cargo records the names it installed, which can differ from the crate name.
# Reading the registry directly avoids running Cargo and its configuration.
collect_cargo() {
    local root=${CARGO_INSTALL_ROOT:-${CARGO_HOME:-${HOME:+$HOME/.cargo}}} info records
    local package bin path identity problem error
    if [[ $root != /* ]]; then
        echo '{"cargo":null}'
        return
    fi
    if ! info=$(LC_ALL=C stat -L -- "$root" 2>&1); then
        if [[ $info == *': No such file or directory' && ! -L $root ]]; then
            echo '{"cargo":[]}'
        else
            echo '{"cargo":null}'
        fi
        return
    fi
    if [[ ! -f $root/.crates2.json ]] || ! records=$(jq -sr --argjson catalog "$catalog" '
        [$catalog.apps[] | (.preferred, .fallbacks[]?, .alternatives[])
         | select(.type=="cargo") | .package] as $wanted
        | if length != 1 or (.[0].installs | type) != "object" then error("invalid registry") end
        | .[0].installs | to_entries[]
        | (.key | split(" ")) as $key
        | if ($key|length) < 3 or ($key[0]|test("^[a-zA-Z0-9_-]+$")|not) then error("invalid crate") end
        | select($key[0] | IN($wanted[]))
        | .value.bins
        | if type != "array" or length == 0 then error("missing executables") end
        | .[] | if test("\\A[A-Za-z0-9_][A-Za-z0-9_.+-]*\\z") then [$key[0], .] | @tsv
                else error("invalid executable name") end' "$root/.crates2.json" 2>/dev/null); then
        echo '{"cargo":null}'
        return
    fi
    while IFS=$'\t' read -r package bin; do
        [[ $package ]] || continue
        path=$root/bin/$bin
        inspect_file "$path"
        [[ $identity || $problem || $error ]] || problem='missing executable'
        jq -n --arg package "$package" --arg path "$path" --arg identity "$identity" \
            --arg problem "$problem" --arg error "$error" \
            '{$package,$path,$identity,$problem,$error}' || return 2
    done <<<"$records" | jq -s '{cargo:.}'
}

collect() {
    printf '%s\n' "$catalog"
    if [[ " $types " == *" file "* || " $types " == *" go "* ]]; then
        collect_files || return 2
    fi
    if [[ " $types " == *" cargo "* ]]; then
        collect_cargo || return 2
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
