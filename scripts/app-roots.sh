# Resolve manager directories identically for the read-only audit and apply.
confirmed_missing() {
    local info
    ! info=$(LC_ALL=C stat -L -- "$1" 2>&1) &&
        [[ $info == *': No such file or directory' && ! -L $1 ]]
}

flatpak_root() {
    local root=${FLATPAK_SYSTEM_DIR:-/var/lib/flatpak} data
    if [[ $1 == user ]]; then
        data=${XDG_DATA_HOME:-${HOME:+$HOME/.local/share}}
        root=${FLATPAK_USER_DIR:-${data:+$data/flatpak}}
    fi
    [[ $root == /* && $root != *[[:cntrl:]]* ]] || return 1
    printf '%s\n' "$root"
}

npm_root() {
    local root
    root=$(NODE_OPTIONS= NODE_DISABLE_COMPILE_CACHE=1 npm root --global --offline --ignore-scripts \
        --no-update-notifier --logs-max=0 --cache=/dev/null --logs-dir=/dev/null </dev/null 2>/dev/null) ||
        return "$?"
    [[ $root == /* && $root != *[[:cntrl:]]* && -d $root && -x $root ]] || return 1
    printf '%s\n' "$root"
}

pipx_home() {
    local root=${PIPX_HOME:-}
    if [[ ! $root ]]; then
        if [[ ${HOME:-} == /* && -d $HOME/.local/pipx ]]; then
            root=$HOME/.local/pipx
        else
            root=${XDG_DATA_HOME:-${HOME:+$HOME/.local/share}}
            root=${root:+$root/pipx}
        fi
    fi
    printf '%s\n' "$root"
}

# Populate go_bin's saved_bin and saved_path from literal KEY=value lines.
# Running go env to read them can initialize telemetry.
read_go_paths() {
    local base=${XDG_CONFIG_HOME:-${HOME:+$HOME/.config}}
    local config=${GOENV:-${base:+$base/go/env}} line
    [[ $config != off ]] || return 0
    [[ $config == /* ]] || return 1
    if confirmed_missing "$config"; then return 0; fi
    [[ -f $config && -r $config ]] || return 1
    while IFS= read -r line || [[ $line ]]; do
        case $line in
            GOBIN=*) saved_bin=${line#*=} ;;
            GOPATH=*) saved_path=${line#*=} ;;
        esac
    done <"$config" || return 1
}

go_bin() {
    local saved_bin='' saved_path='' bin path
    # An exported value overrides only its own key. A saved GOBIN still
    # takes precedence over an exported GOPATH.
    if [[ ! ${GOBIN:-} ]]; then read_go_paths || return 1; fi
    bin=${GOBIN:-$saved_bin}
    if [[ ! $bin ]]; then
        path=${GOPATH:-${saved_path:-${HOME:+$HOME/go}}}
        [[ $path == /* ]] || return 1
        bin=${path%%:*}/bin
    fi
    [[ $bin == /* && $bin != *[[:cntrl:]]* ]] || return 1
    printf '%s\n' "$bin"
}

# In module mode Go drops a trailing major version (tool/v2 -> tool).
go_command() {
    local path=$1
    if [[ ${path##*/} =~ ^v([2-9]|[1-9][0-9]+)$ ]]; then path=${path%/*}; fi
    printf '%s\n' "${path##*/}"
}

# Inspect embedded build info locally, without creating telemetry files or
# consulting the user's Go configuration. Never launch the executable.
go_package() {
    HOME= XDG_CONFIG_HOME= TEST_TELEMETRY_DIR= GOENV=off GOWORK=off GOFLAGS= \
        GOTOOLCHAIN=local GOPROXY=off go version -m -json "$1" 2>/dev/null |
        jq -esr 'select(length == 1) | .[0].Path | strings | select(test("\\A\\S+\\z"))' 2>/dev/null
}
