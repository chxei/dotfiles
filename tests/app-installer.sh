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

# Exercise real copies and failures in both Flatpak scopes.
cp small.json "$catalog"
USER_APPS=$'org.demo.Test\tother'
preview 1 '["demo"]'
grep -Eq 'skip.*review.*duplicate' out && grep -q 'user other org.demo.Test' out ||
    fail 'duplicate installations require review'
SYSTEM=''
preview 0 '["demo"]'
grep -Eq 'skip.*different-source' out || fail 'different source alone'
USER_APPS='bad inventory'
preview 1 '["demo"]'
grep -Eq 'review' out && grep -q 'malformed Flatpak inventory' out ||
    fail 'incomplete inventory'
USER_APPS=''

# Inject faults only into this copy of the audit, after capturing valid rows.
env -i PATH="$work/bin" HOME="$work/home" bash project/scripts/app-audit.sh --json >valid.json
mv project/scripts/app-audit.sh real-audit
cat >project/scripts/app-audit.sh <<'SH'
[[ $# == 1 && $1 == --json ]] || exit 2
if [[ -f ../change ]]; then printf '%s\n' "$(<../change)" >apps.json; fi
printf '%s\n' "$(<../report)"
exit "$(<../status)"
SH
echo 0 >status
for bad in '' 'bad' '{"apps":null}' '{"apps":[]} {}'; do
    echo "$bad" >report
    preview 2 '["demo"]'
done
cp valid.json report
for status in 2 42; do
    echo "$status" >status
    preview 2 '["demo"]'
done
echo 1 >status
for mutation in 'del(.apps[0])' '.apps += [.apps[0]]' '.apps[0].name="wrong"' \
    '.apps[0].default=false' '.apps[0].preferred.remote="changed"' 'del(.apps[0].copies)' \
    '.apps[0].status="unknown"' '.apps[0].findings=["broken"]' '.apps[0].unchecked=null' \
    '.apps[0].copies=[{}]' '.apps[0].unchecked=[{"source":{},"reason":"gap"}]'; do
    jq "$mutation" valid.json >report
    preview 1 '["demo","krokiet"]'
    grep -Eq '^Renamed .*review' out && grep -Eq '^Second .*would install' out ||
        fail "inconsistent evidence: $mutation"
    preview 0 '["krokiet"]'
done
jq '.apps[0].alternatives = [{"type":"dnf","package":"test"}]' small.json >change
cp valid.json report
preview 2 '["demo"]'
grep -q 'catalog changed' err || fail 'catalog drift'
mv real-audit project/scripts/app-audit.sh
echo 'Installer preview checks passed'
