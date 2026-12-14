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
source scripts/app-roots.sh || fatal 'cannot load manager paths'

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

# `flatpak list` can initialize repositories and caches, and can silently
# return an empty list on access errors. Inspect only active app deployments.
flatpak_origin() {
    local branch=$1 active=$1/active remote commit LC_ALL=C
    [[ -r $branch && -x $branch && ${branch##*/} =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*$ ]] || return 1
    [[ -L $active && -r $active && -x $active && -f $active/deploy && ! -L $active/deploy ]] || return 1
    # The Flatpak deploy GVariant begins with two NUL-terminated strings.
    # Require the recorded commit to identify this very deployment.
    {
        IFS= read -r -d '' -n 256 remote &&
        IFS= read -r -d '' -n 65 commit
    } <"$active/deploy" || return 1
    [[ $remote =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*$ && ${#remote} -lt 256 &&
       $commit =~ ^[0-9a-f]{64}$ && $active -ef ${active%/*}/$commit ]] || return 1
    printf '%s\n' "$remote"
}

# An ID alone marks incomplete evidence without discarding other refs.
flatpak_deployments() {
    local dir=$1 id=${1##*/} arch branch remote seen=0
    if [[ ! -d $dir ]] && confirmed_missing "$dir"; then return 0; fi
    for arch in "$dir"/*; do
        [[ $arch != "$dir/current" ]] || continue
        if [[ ! -d $arch || ! -r $arch || ! -x $arch || ! ${arch##*/} =~ ^[a-zA-Z0-9_]+$ ]]; then
            printf '%s\n' "$id"
            continue
        fi
        for branch in "$arch"/*; do
            seen=1
            if remote=$(flatpak_origin "$branch"); then
                printf '%s\t%s\t%s\n' "$id" "$remote" "app/$id/${arch##*/}/${branch##*/}"
            else
                printf '%s\n' "$id"
            fi
        done
    done
    if (( ! seen )); then printf '%s\n' "$id"; fi
}

flatpak_inventory() {
    local root dir ids id LC_ALL=C
    root=$(flatpak_root "$1") || return 1
    for dir in "$root" "$root/app"; do
        if [[ ! -d $dir ]]; then
            confirmed_missing "$dir"
            return
        fi
        [[ -r $dir && -x $dir ]] || return 1
    done
    ids=$(jq -r '[.apps[] | (.preferred, .fallbacks[]?, .alternatives[])
        | select(.type=="flatpak") | .appId] | unique[]' <<<"$catalog") || return 1
    # probe confines nullglob to this inventory's subshell.
    shopt -s nullglob
    while IFS= read -r id; do
        flatpak_deployments "$root/app/$id"
    done <<<"$ids"
}

# Read the shebang without launching the target or its interpreter.
inspect_interpreter() {
    local header='' interpreter info
    IFS= read -r -n 256 -d '' header <"$1" || :
    [[ $header =~ ^#![[:blank:]]*(/[^[:space:]]+) ]] || return 0
    interpreter=${BASH_REMATCH[1]}
    if ! info=$(LC_ALL=C stat -L -- "$interpreter" 2>&1); then
        if [[ $info == *': No such file or directory' ]]; then
            problem="missing interpreter $interpreter"
        else
            error='cannot inspect interpreter'
        fi
    elif [[ ! -f $interpreter || ! -x $interpreter ]]; then
        problem="interpreter not executable $interpreter"
    fi
}

# Follow links for device/inode identity. Use stat's diagnostic to distinguish
# absence from denied access and I/O errors.
inspect_file() {
    local path=$1 info LC_ALL=C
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
        inspect_interpreter "$path"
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
    local check_go build gobin
    local -A builds=()
    if [[ " $types " == *" go "* ]]; then gobin=$(go_bin) || gobin=''; fi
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
            go) path=$gobin/$(go_command "$relative") ;;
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

# A package can have several executables, or no exposed command at all.
managed_file() {
    local package=$1 path=$2 identity='' problem='' error=''
    if [[ $path ]]; then
        inspect_file "$path"
        [[ $identity || $problem || $error ]] || problem='missing executable'
    fi
    jq -n --arg package "$package" --arg path "$path" --arg identity "$identity" --arg venv "${3:-}" \
        --arg problem "$problem" --arg error "$error" \
        '{$package,$path,$identity,$problem,$error,$venv}'
}

# Resolve npm's configured prefix without logs, cache writes or update checks.
# Inspect only exact catalog packages, including the scope directory.
collect_npm() {
    local root package dir bins bin
    if ! root=$(npm_root); then
        echo '{"npm":null}'
        return
    fi
    jq -r '.apps[] | (.preferred, .fallbacks[]?, .alternatives[])
        | select(.type=="npm") | .package' <<<"$catalog" |
    while IFS= read -r package; do
        dir=$root/$package
        if confirmed_missing "$dir"; then continue; fi
        if [[ ! -f $dir/package.json ]] || ! bins=$(jq -sr --arg package "$package" '
            if length != 1 or .[0].name != $package or (.[0].version | type != "string" or length == 0)
            then error("invalid package") end
            | .[0].bin
            | if . == null then empty elif type == "object" then .[] else . end
            | if type == "string" and (split("/") | length > 0 and
                all(.[]; . != ".." and test("\\A[A-Za-z0-9_.+ -]+\\z")))
              then . else error("invalid executable") end' "$dir/package.json" 2>/dev/null); then
            jq -n --arg package "$package" '{$package,error:"invalid or unreadable npm manifest"}' || return 2
            continue
        fi
        while IFS= read -r bin; do
            managed_file "$package" "${bin:+$dir/${bin#./}}" || return 2
        done <<<"$bins"
    done | jq -s '{npm:.}'
}

# pipx list creates logs and can initialize directories. Read the environment
# records instead, including suffixed installations of the same distribution.
collect_pipx() {
    local root dir metadata records package bin
    root=$(pipx_home) || return 2
    if [[ $root == /* ]] && confirmed_missing "$root"; then
        echo '{"pipx":[]}'
        return
    fi
    if [[ $root != /* || ! -d $root/venvs || ! -r $root/venvs || ! -x $root/venvs ]]; then
        echo '{"pipx":null}'
        return
    fi
    for dir in "$root"/venvs/*; do
        [[ -d $dir || -L $dir ]] || continue
        metadata=$dir/pipx_metadata.json
        if [[ ! -f $metadata ]] || ! records=$(jq -sr --argjson catalog "$catalog" '
            def normalized: ascii_downcase | gsub("[-_.]+"; "-");
            if length != 1 then error("invalid metadata") end
            | .[0].main_package
            | if (.package | test("\\A[A-Za-z0-9](?:[A-Za-z0-9._-]*[A-Za-z0-9])?\\z") | not)
              then error("invalid distribution") end
            | (.package | normalized) as $name
            | ($catalog.apps[] | (.preferred, .fallbacks[]?, .alternatives[])
               | select(.type=="pipx" and (.package | normalized) == $name) | .package) as $package
            | .apps
            | if type != "array" or any(.[]; test("\\A[A-Za-z0-9_][A-Za-z0-9_.+-]*\\z") | not)
              then error("invalid executables") end
            | (if length == 0 then "" else .[] end) | [$package, .] | @tsv' "$metadata" 2>/dev/null); then
            echo '{"error":"invalid or unreadable pipx metadata"}'
            continue
        fi
        while IFS=$'\t' read -r package bin; do
            [[ $package ]] || continue
            managed_file "$package" "${bin:+$dir/bin/$bin}" "$dir" || return 2
        done <<<"$records"
    done | jq -s '{pipx:.}'
}

# Cargo records the names it installed, which can differ from the crate name.
# Reading the registry directly avoids running Cargo and its configuration.
collect_cargo() {
    local root=${CARGO_INSTALL_ROOT:-${CARGO_HOME:-${HOME:+$HOME/.cargo}}} records package bin
    if [[ $root != /* ]]; then
        echo '{"cargo":null}'
        return
    fi
    if confirmed_missing "$root"; then
        echo '{"cargo":[]}'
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
        managed_file "$package" "$root/bin/$bin" || return 2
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
    if [[ " $types " == *" npm "* ]]; then
        collect_npm || return 2
    fi
    if [[ " $types " == *" pipx "* ]]; then
        collect_pipx || return 2
    fi
    if [[ " $types " == *" flatpak "* ]]; then
        probe system flatpak_inventory system || return 2
        probe user flatpak_inventory user || return 2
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
