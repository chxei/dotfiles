# The deployment header starts with the remote and the active commit.
deploy_flatpak() {
    local branch="$1/app/$2/${5:-x86_64}/${4:-stable}" commit
    printf -v commit '%064d' 1
    mkdir -p "$branch/$commit"
    ln -s "$commit" "$branch/active"
    printf '%s\0%s\0' "${3:-flathub}" "$commit" >"$branch/$commit/deploy"
}
