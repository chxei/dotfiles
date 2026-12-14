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
jq -e '
  INDEX(.apps[]; .id) as $apps
  | ($apps.foliate.preferred == {type:"flatpak", remote:"flathub", scope:"system",
                                 appId:"com.github.johnfactotum.Foliate"})
    and ($apps.joplin.preferred == {type:"flatpak", remote:"flathub", scope:"system",
                                    appId:"net.cozic.joplin_desktop"})
    and ($apps.foliate.alternatives | contains([{type:"dnf", package:"foliate"}]))
    and ($apps.joplin.alternatives | contains([{type:"dnf", package:"joplin"},
           {type:"file", root:"data-bin", path:"appimages/joplin.appimage"}]))
    and all(.apps[] | (.preferred, .fallbacks[]?, .alternatives[]); .repo != "taw/joplin")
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
  type:"download", provider:"github", repository:"owner/project", asset:"demo_linux_x86_64",
  format:"binary", root:"home", path:".local/bin/demo"
}' <<<"$sample")
validate <<<"$download"
jq '.apps[0].preferred.format = "archive"' <<<"$download" | validate
jq '.apps[0].preferred |= (del(.root,.path) + {format:"rpm", package:"demo"})' <<<"$download" | validate
jq '.apps[0].preferred |= (.format = "appimage" | .asset += ".AppImage" | .path += ".appimage")' \
    <<<"$download" | validate
jq '.apps[0].preferred.repo = "owner/project"' <<<"$sample" | validate

reject 'unknown fields version' '.apps[0].preferred.version = "latest"' "$download"
reject 'unknown fields tag' '.apps[0].preferred.tag = "v1"' "$download"
reject 'unknown fields url' '.apps[0].preferred.url = "https://example.org/demo"' "$download"
reject 'unknown fields sha256' '.apps[0].preferred.sha256 = ("a" * 64)' "$download"
reject 'provider' '.apps[0].preferred.provider = "unknown"' "$download"
reject 'repository' 'del(.apps[0].preferred.repository)' "$download"
reject 'repository' '.apps[0].preferred.repository = "owner/project/releases/tag/v1"' "$download"
reject 'repository' '.apps[0].preferred.repository = "../project"' "$download"
reject 'asset' 'del(.apps[0].preferred.asset)' "$download"
reject 'asset' '.apps[0].preferred.asset = "../demo"' "$download"
reject 'asset' '.apps[0].preferred.asset = "demo*"' "$download"
reject 'format' '.apps[0].preferred.format = "script"' "$download"
reject 'appimage' '.apps[0].preferred.asset += ".ApPiMaGe"' "$download"
reject 'appimage' '.apps[0].preferred.path += ".APPIMAGE"' "$download"
reject 'root' '.apps[0].preferred.root = "tmp"' "$download"
reject 'path' '.apps[0].preferred.path = "/tmp/demo"' "$download"
reject 'path' '.apps[0].preferred.path = "bin/../demo"' "$download"
reject 'package' '.apps[0].preferred.format = "rpm"' "$download"
reject 'repo' '.apps[0].preferred.repo = "owner/../../other"'

# Fallbacks are installable sources. Alternatives only identify existing copies.
jq '.apps[0].fallbacks = []' <<<"$sample" | validate
variants=$(jq -c '.apps[0] |= (.fallbacks = [{type:"cargo", package:"demo"}, .preferred]
    | .preferred = {type:"dnf", package:"demo"})' <<<"$download")
validate <<<"$variants"
reject 'fallbacks must be an array' '.apps[0].fallbacks = null'
reject 'fallbacks must be an array' '.apps[0].fallbacks = false'
reject 'fallbacks must be an array' '.apps[0].fallbacks = {}'
reject 'apps[0]: fallbacks[1]: invalid asset' '.apps[0].fallbacks[1].asset = ""' "$variants"
reject 'fallbacks[0]: file' '.apps[0].fallbacks = [{type:"file", root:"opt", path:"demo"}]'
reject 'detection-only' '.apps[0] |= (.default = false
    | .preferred = {type:"file", root:"home", path:"demo"})' "$variants"
reject 'duplicate source' '.apps[0].fallbacks = [.apps[0].preferred]'
reject 'duplicate source' '.apps[0].fallbacks += [.apps[0].fallbacks[0]]' "$variants"
reject 'duplicate source' '.apps[0].fallbacks[1] |=
    (del(.root,.path) + {format:"rpm", package:"demo"})' "$variants"
reject 'duplicate source' '.apps += [{id:"other", name:"Other", default:false,
    preferred:{type:"dnf", package:"other"},
    alternatives:[{type:"file", root:"home", path:".local/bin/demo"}]}]' "$variants"

# Compare complete identities rather than relying on a package count.
check_defaults() {
    local actual
    actual=$(jq -r '.apps | sort_by(.id)[] | select(.default)
      | [.id, .preferred.type, (.preferred.package // .preferred.appId)] | join(" ")' "$1") || return 1
    diff -u - <(printf '%s\n' "$actual") <<'EXPECTED'
anydesk flatpak com.anydesk.Anydesk
bottom cargo bottom
cameractrls flatpak hu.irl.cameractrls
conky dnf conky
curtail flatpak com.github.huluti.Curtail
discord dnf discord
flatseal flatpak com.github.tchx84.Flatseal
foliate flatpak com.github.johnfactotum.Foliate
glow dnf glow
goverlay dnf goverlay
joplin flatpak net.cozic.joplin_desktop
keepassxc dnf keepassxc
krokiet cargo krokiet
mangohud dnf mangohud
metadata-cleaner flatpak io.gitlab.metadatacleaner.metadatacleaner
micro dnf micro
microcode-ctl dnf microcode_ctl
onlyoffice flatpak org.onlyoffice.desktopeditors
pinta flatpak com.github.PintaProject.Pinta
pipewire-codec-aptx dnf pipewire-codec-aptx
qalc dnf qalculate
shellcheck dnf ShellCheck
steam dnf steam
strawberry dnf strawberry
stremio flatpak com.stremio.Stremio
telegram flatpak org.telegram.desktop
tidal-hifi flatpak com.mastermindzh.tidal-hifi
virtualbox dnf VirtualBox
zpaq dnf zpaq
EXPECTED
}

check_defaults apps.json || fail "unexpected default inventory"
if check_defaults <(jq --argjson sample "$sample" '
    (.apps[] | select(.id == "anydesk")).default = false | .apps += $sample.apps
' apps.json) >/dev/null; then
    fail "default substitution went undetected"
fi
jq -e '
  INDEX(.apps[]; .id) as $apps
  | $apps.glow.preferred.repo == "charm"
    and $apps.steam.preferred.repo == "rpmfusion-nonfree"
    and $apps.discord.preferred.repo == "rpmfusion-nonfree"
    and $apps.virtualbox.preferred.repo == "rpmfusion-free"
    and $apps["pipewire-codec-aptx"].preferred.repo == "rpmfusion-free"
    and all(.apps[] | select(.default) | .preferred;
      if .type == "flatpak" then .scope == "system" and .remote == "flathub"
      else (.repo // "" | contains("/") | not) end)
' apps.json >/dev/null || fail "default repository requirements"
reject 'package' '.apps[0].preferred = {type:"cargo", package:"--list"}'

jq -e '
  INDEX(.apps[]; .id) as $apps
  | ($apps | has("czkawka") | not)
    and $apps.krokiet.preferred == {type:"cargo", package:"krokiet"}
    and $apps.krokiet.fallbacks == [{
      type:"download", format:"binary", provider:"github",
      repository:"qarmin/czkawka", asset:"linux_krokiet_x86_64",
      root:"data-bin", path:"linux_krokiet_x86_64"
    }]
    and $apps.krokiet.alternatives == [{
      type:"flatpak", appId:"com.github.qarmin.czkawka", remote:"flathub", scope:"system"
    }]
    and all(.apps[] | select(.id != "krokiet"); (.fallbacks // []) == [])
' apps.json >/dev/null || fail "Krokiet source roles"

for selection in '["czkawka"]' '["krokiet"]' '["czkawka","krokiet"]'; do
    [[ $(jq -c -f scripts/resolve-app-ids.jq <<<"$selection") == '["krokiet"]' ]] ||
        fail "could not resolve $selection"
done
selection='["steam","krokiet","joplin","czkawka","steam"]'
[[ $(jq -c -f scripts/resolve-app-ids.jq <<<"$selection") == '["steam","krokiet","joplin"]' ]] ||
    fail "selection order or duplicates"
for invalid in '"czkawka"' '[null]' '["--all"]'; do
    if jq -f scripts/resolve-app-ids.jq <<<"$invalid" >/dev/null 2>&1; then
        fail "accepted invalid selection $invalid"
    fi
done

desktop_apps='authenticator beekeeper-studio cpu-x datagrip flatsweep
freefilesync gear-lever gpu-screen-recorder hardware-probe helium intellij-idea
losslesscut mornye opera postman protonup-qt rapidraw stremio-service
tagger thorium ungoogled-chromium warehouse z-library zoom'
developer_apps='7zz adb angular-cli antigravity chatgpt cod codex-cli cursor-agent
graalvm jdk-11 jdk-latest pipx poetry tidal-dl vscode zoxide'
jq -e --arg ids "$desktop_apps $developer_apps" '
  ([.apps[] | select(.default == false) | .id] | sort) == ([$ids | scan("\\S+")] | sort)
  and ([.apps[] | select(.default == false and .preferred.type != "file")] | length == 27)
  and ([.apps[] | select(.preferred.type == "file")] | length == 13)
' apps.json >/dev/null || fail "unexpected optional inventory"

jq -e '
  INDEX(.apps[]; .id) as $apps
  | $apps["cpu-x"].preferred.package == "cpu-x"
    and $apps["hardware-probe"].preferred.package == "hw-probe"
    and $apps["beekeeper-studio"].preferred.appId == "io.beekeeperstudio.Studio"
    and $apps["protonup-qt"].preferred.appId == "net.davidotek.pupgui2"
    and $apps.losslesscut.preferred.appId == "no.mifi.losslesscut"
    and any($apps.losslesscut.alternatives[]; .path == "appimages/losslesscut.appimage")
    and $apps.helium.preferred.type == "file"
    and $apps.mornye.preferred.type == "file"
    and all("freefilesync","postman","zoom","ungoogled-chromium","datagrip","intellij-idea";
      $apps[.].preferred.type == "file")
    and all(.apps[] | .preferred | select(.type == "flatpak");
      .scope == "system" and .remote == "flathub")
' apps.json >/dev/null || fail "optional desktop apps"

jq '.apps[0].alternatives = [
  {type:"npm", package:"demo"}, {type:"pipx", package:"demo"},
  {type:"cargo", package:"demo"}, {type:"go", package:"example.org/team/demo"}
]' <<<"$sample" | validate
reject 'package' '.apps[0].preferred = {type:"npm", package:"--global"}'
reject 'package' '.apps[0].preferred = {type:"npm", package:"foo/bar"}'
reject 'package' '.apps[0].preferred = {type:"pipx", package:"demo; echo test"}'
reject 'package' '.apps[0].preferred = {type:"go", package:"example.org/../other"}'
reject 'unknown' '.apps[0].preferred = {type:"go", package:"example.org/test", script:"hook"}'
reject 'duplicate source' '.apps[0].alternatives = [
  {type:"pipx", package:"my_tool"}, {type:"pipx", package:"My-Tool"}]'

jq -e '
  INDEX(.apps[]; .id) as $apps
  | $apps["7zz"].preferred.package == "7zip-standalone-all"
    and $apps.adb.preferred.package == "android-tools"
    and $apps["angular-cli"].preferred == {type:"npm", package:"@angular/cli"}
    and $apps["codex-cli"].preferred == {type:"npm", package:"@openai/codex"}
    and $apps.cod.preferred == {type:"go", package:"github.com/dim-an/cod"}
    and $apps["tidal-dl"].preferred == {type:"pipx", package:"tidal-dl"}
    and $apps["jdk-latest"].preferred == {type:"dnf", package:"java-latest-openjdk-jmods", repo:"fedora"}
    and all("graalvm","jdk-11"; $apps[.].preferred.type == "file")
    and $apps.graalvm.preferred.path != $apps["jdk-11"].preferred.path
' apps.json >/dev/null || fail "developer tools"

jdk=$(jq -c '{apps: [.apps[] | select(.id == "jdk-latest")]}' apps.json)
jq '.apps[0].fallbacks = []' <<<"$jdk" | validate
reject 'jdk-latest' '.apps[0].preferred.repo = "vendor"' "$jdk"
reject 'jdk-latest' 'del(.apps[0].preferred.repo)' "$jdk"
reject 'jdk-latest' '.apps[0].preferred.package = "java-latest-openjdk-devel"' "$jdk"
reject 'jdk-latest' '.apps[0].preferred = {type:"cargo", package:"jdk"}' "$jdk"
reject 'jdk-latest' '.apps[0].fallbacks = [{type:"dnf", package:"java-25-openjdk-devel"}]' "$jdk"
reject 'detection-only' '.apps[0].id = "jdk-11"' "$jdk"
reject 'detection-only' '.apps[0].id = "graalvm"' "$jdk"

# Reproduce a fresh checkout without package managers, a populated home or mounted data.
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
mkdir "$work/home" "$work/bin" "$work/scripts"
ln -s "$(command -v jq)" "$work/bin/jq"
cp apps.json "$work/"
cp scripts/validate-apps.jq "$work/scripts/"
jq '.apps |= reverse' apps.json >"$work/reversed.json"
jq '.apps[0].alternatives += [.apps[0].preferred]' apps.json >"$work/invalid.json"
listing='.apps[] | select(.default) | [.id, .preferred.type] | @tsv'
jq -r "$listing" apps.json >"$work/expected"
(
    cd "$work"
    export HOME="$PWD/home" PATH="$PWD/bin"
    validate apps.json
    validate reversed.json
    if validate invalid.json 2>error; then
        fail "duplicate in isolated catalog"
    fi
    [[ $(<error) == *"duplicate source"* ]] || fail "unexpected isolated error"
    jq -r "$listing" apps.json >actual
    jq -e -s '(.[0].apps | INDEX(.id)) == (.[1].apps | INDEX(.id))' apps.json reversed.json >/dev/null
)
cmp "$work/expected" "$work/actual"
cmp apps.json "$work/apps.json"
cmp scripts/validate-apps.jq "$work/scripts/validate-apps.jq"
check_defaults "$work/reversed.json"

echo 'Catalog checks passed'
