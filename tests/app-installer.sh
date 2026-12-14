#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

fail() {
    printf 'FAIL %s\n' "$*" >&2
    cat out err >&2
    exit 1
}

work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
mkdir -p "$work"/{bin,project/scripts,home}
cp scripts/*.jq scripts/app-*.sh "$work/project/scripts/"
cp apps.json "$work/full.json"
cd "$work"
catalog=project/apps.json
for tool in bash dirname jq stat; do
    ln -s "$(command -v "$tool")" "bin/$tool"
done
cat >bin/forbidden <<'SH'
#!/bin/bash
echo "$0 $*" >>"$HOME/unsafe"
exit 2
SH
chmod +x bin/forbidden
for tool in sudo pkexec dnf dnf5 cargo go curl wget npm pipx flock mktemp mount dialog; do
    ln -s forbidden "bin/$tool"
done
cat >bin/flatpak <<'SH'
#!/bin/bash
echo "$0 $*" >>"$HOME/calls"
case "$*" in
    'list --app --system --columns=application,origin') printf '%s' "$SYSTEM" ;;
    'list --app --user --columns=application,origin') printf '%s' "$USER_APPS" ;;
    *) echo "$*" >>"$HOME/unsafe"; exit 2 ;;
esac
SH
chmod +x bin/flatpak
SYSTEM='' USER_APPS=''

preview() {
    local expected=$1 input=$2 actual=0
    shift 2
    : >home/calls
    env -i PATH="$work/bin" HOME="$work/home" SYSTEM="$SYSTEM" USER_APPS="$USER_APPS" \
        bash project/scripts/app-installer.sh "$@" <<<"$input" >out 2>err || actual=$?
    [[ ! -e home/unsafe ]] || fail 'unexpected command'
    (( actual == expected )) || fail "expected exit $expected, got $actual"
    if (( expected == 2 )); then
        [[ ! -s out && -s err ]] || fail 'expected fatal diagnostic only'
    else
        [[ ! -s err ]] || fail 'unexpected diagnostics'
    fi
}

cat >small.json <<'JSON'
{"apps":[
  {"id":"demo","name":"Renamed","default":true,"alternatives":[],
   "preferred":{"type":"flatpak","appId":"org.demo.Test","scope":"system","remote":"flathub"}},
  {"id":"krokiet","name":"Second","default":false,"alternatives":[],
   "preferred":{"type":"flatpak","appId":"org.demo.Example","scope":"user","remote":"example"}},
  {"id":"local","name":"Local","default":false,"alternatives":[],
   "preferred":{"type":"file","root":"home","path":"local"}}
]}
JSON
cp small.json "$catalog"
preview 0 'not input' --defaults
grep -Eq '^Renamed \(demo\).*would install.*system flathub org.demo.Test' out &&
    ! grep -q 'Second' out || fail 'default selection'
SYSTEM=$'org.demo.Test\tflathub'
preview 0 '["czkawka","demo","krokiet","demo"]'
grep -Eq '^Second \(krokiet\).*would install.*user example org.demo.Example' out &&
    grep -Eq '^Renamed \(demo\).*skip.*system flathub org.demo.Test' out || fail 'menu decisions'
[[ $(grep '^[^ ]' out | cut -d' ' -f1) == $'Second\nRenamed' ]] || fail 'order or duplicates'
jq '.apps |= (reverse | map(.default = (.id!="local")))' small.json >"$catalog"
preview 0 '[]' --defaults
[[ $(grep '^[^ ]' out | cut -d' ' -f1) == $'Second\nRenamed' ]] || fail 'catalog order'
preview 0 '[]'
[[ ! -s home/calls && ! -s out ]] || fail 'empty selection'
jq '.apps[].default = false' small.json >"$catalog"
preview 0 '["demo"]' --defaults
[[ ! -s home/calls && ! -s out ]] || fail 'empty defaults'

reject() {
    preview 2 "$@"
    [[ ! -s home/calls ]] || fail 'invalid selection triggered probes'
}

cp small.json "$catalog"
for input in '' '{' 'null' '[false]' '["demo"] []' '["demo","unknown"]' '["demo","local"]'; do
    reject "$input"
    reject "$input" --apply
done
reject '' demo
reject '' --defaults demo
reject '' --apply demo
reject '' --apply --defaults
reject '' --other
mv bin/jq bin/disabled
reject '' --defaults
mv bin/disabled bin/jq
jq 'del(.apps[-1].name)' small.json >"$catalog"
reject '["demo"]'
echo 'Installer preview checks passed'
