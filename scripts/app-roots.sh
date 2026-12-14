# Resolve manager directories identically for the read-only audit and apply.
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

go_bin() {
    local path=${GOPATH:-${HOME:+$HOME/go}} bin=${GOBIN:-}
    if [[ ! $bin && $path == /* ]]; then bin=${path%%:*}/bin; fi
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
