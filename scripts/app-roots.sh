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
