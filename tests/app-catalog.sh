#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

validate() {
    jq -e -s -f scripts/validate-apps.jq "$@" >/dev/null
}

fail() {
    printf 'FAIL %s\n' "$*" >&2
    exit 1
}

# Exercise the schema independently of the workstation's inventory.
sample='{"apps":[{"id":"demo","name":"Demo","default":true,
  "preferred":{"type":"dnf","package":"demo"},"alternatives":[]}]}'

reject() {
    local expected=$1 mutation=$2 input message
    input=$(jq -c "$mutation" <<<"${3:-$sample}")
    if message=$(validate 2>&1 <<<"$input"); then
        fail "accepted $mutation"
    fi
    [[ $message == *"$expected"* ]] || fail "$mutation gave $message"
}

validate apps.json
validate <<<"$sample"
jq '.apps |= reverse' apps.json | validate
jq -e '
  INDEX(.apps[]; .id) as $apps
  | ($apps.foliate.preferred == {type:"flatpak", remote:"flathub", scope:"system",
                                 appId:"com.github.johnfactotum.Foliate"})
    and ($apps.joplin.preferred == {type:"flatpak", remote:"flathub", scope:"system",
                                    appId:"net.cozic.joplin_desktop"})
    and ($apps.foliate.alternatives | contains([{type:"dnf", package:"foliate"}]))
    and ($apps.joplin.alternatives | contains([{type:"dnf", package:"joplin"},
           {type:"file", root:"data-bin", path:"appimages/joplin.appimage"}]))
    and all(.apps[] | (.preferred, .alternatives[]); .repo != "taw/joplin")
' apps.json >/dev/null || fail "Foliate or Joplin sources"

reject 'document' 'empty'
reject 'document' '., .'
reject 'apps' '.apps = {}'
reject 'unknown' '.script = "run-me"'
reject 'id' '.apps[0].id = "Not-valid"'
reject 'name' '.apps[0].name = " "'
reject 'default' '.apps[0].default = "off"'
reject 'alternatives' 'del(.apps[0].alternatives)'
reject 'preferred' 'del(.apps[0].preferred)'
reject 'apps[0]: preferred' '.apps[0].preferred = 1'
reject 'name' '.apps[0].name = "multi\nline"'
reject 'type' '.apps[0].preferred.type = "script"'
reject 'unknown' '.apps[0].preferred.script = "run-me"'
reject 'package' '.apps[0].preferred.package = "--allowerasing"'
reject 'package' '.apps[0].preferred.package = "one two"'
reject 'repo' '.apps[0].preferred.repo = "--bad"'
reject 'appId' '.apps[0].preferred = {type:"flatpak", appId:"short", scope:"user", remote:"flathub"}'
reject 'scope' '.apps[0].preferred = {type:"flatpak", appId:"org.demo.App", scope:"other", remote:"flathub"}'
reject 'duplicate id' '.apps += .apps'
reject 'duplicate source' '.apps += [(.apps[0] | .id = "other")]'
reject 'duplicate source' '.apps[0].alternatives = [.apps[0].preferred]'
reject 'path' '.apps[0].alternatives = [{type:"file", root:"home", path:"../demo"}]'
reject 'default' '.apps[0].preferred = {type:"file", root:"opt", path:"demo"}'

download=$(jq -c '.apps[0].preferred = {
  type:"download", version:"1.0", url:"https://example.org/v1.0/demo",
  sha256:("a" * 64), format:"binary", root:"home", path:".local/bin/demo"
}' <<<"$sample")
validate <<<"$download"
jq '.apps[0].preferred.format = "archive"' <<<"$download" | validate
jq '.apps[0].preferred |= (del(.root,.path) + {format:"rpm", package:"demo"})' <<<"$download" | validate
jq '.apps[0].preferred |= (.format = "appimage" | .url += ".AppImage" | .path += ".appimage")' \
    <<<"$download" | validate
jq '.apps[0].preferred.repo = "owner/project"' <<<"$sample" | validate

reject 'version' '.apps[0].preferred.version = "latest"' "$download"
reject 'url' '.apps[0].preferred.url = "http://example.org/demo"' "$download"
reject 'url' '.apps[0].preferred.url = "https://user:password@example.org/demo"' "$download"
reject 'sha256' 'del(.apps[0].preferred.sha256)' "$download"
reject 'sha256' '.apps[0].preferred.sha256 = ("x" * 64)' "$download"
reject 'sha256' '.apps[0].preferred.sha256 = ("a" * 63)' "$download"
reject 'format' '.apps[0].preferred.format = "script"' "$download"
reject 'appimage' '.apps[0].preferred.url += ".ApPiMaGe?download=1"' "$download"
reject 'appimage' '.apps[0].preferred.path += ".APPIMAGE"' "$download"
reject 'root' '.apps[0].preferred.root = "tmp"' "$download"
reject 'path' '.apps[0].preferred.path = "/tmp/demo"' "$download"
reject 'path' '.apps[0].preferred.path = "bin/../demo"' "$download"
reject 'package' '.apps[0].preferred.format = "rpm"' "$download"
reject 'repo' '.apps[0].preferred.repo = "owner/../../other"'

echo 'Catalog checks passed'
