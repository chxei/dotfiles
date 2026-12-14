#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

fail() {
    printf 'FAIL %s\n' "$*" >&2
    exit 1
}

work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
mkdir -p "$work/project/scripts" "$work/bin" "$work/home"
cp scripts/validate-apps.jq scripts/app-audit.{sh,jq} "$work/project/scripts/"
for tool in bash jq dirname; do
    ln -s "$(command -v "$tool")" "$work/bin/$tool"
done
cd "$work"
export HOME="$work/home"
catalog=project/apps.json
cat >bin/flatpak <<'SH'
#!/bin/bash
echo "$*" >>calls
[[ $1 == list && $2 == --app && $4 == --columns=application,origin ]] || exit 2
case $3 in
    --system) printf '%s' "$SYSTEM" ;;
    --user) printf '%s' "$USER_APPS"; exit "$USER_EXIT" ;;
    *) exit 2 ;;
esac
SH
chmod +x bin/flatpak
export SYSTEM='' USER_APPS='' USER_EXIT=0

audit() {
    local expected=$1 actual=0
    shift
    : >calls
    PATH="$work/bin" bash project/scripts/app-audit.sh "$@" >out 2>err || actual=$?
    if (( actual != expected )); then
        cat out err >&2
        fail "expected exit $expected, got $actual"
    fi
    if (( expected == 2 )); then
        [[ ! -s out && -s err && ! -s calls ]] || fail 'fatal input triggered a probe or report'
    else
        [[ -s out && ! -s err ]] || fail 'unexpected output streams'
    fi
}

expect() {
    jq -e "$1" out >/dev/null || { cat out >&2; fail "$1"; }
}

echo '{"apps":[{}]}' >"$catalog"
audit 2 --json
cat >"$catalog" <<'JSON'
{"apps":[
  {"id":"demo","name":"Demo","default":true,"alternatives":[],
   "preferred":{"type":"flatpak","appId":"org.demo.App","remote":"flathub","scope":"system"}},
  {"id":"another","name":"Another","default":false,"alternatives":[],
   "preferred":{"type":"flatpak","appId":"org.demo.Other","remote":"flathub","scope":"system"}}
]}
JSON
audit 2 --apply
audit 2 --json --json
mv bin/jq bin/disabled
audit 2 --json
mv bin/disabled bin/jq
audit 0 --json
expect '[.apps[].id] == ["demo","another"] and all(.apps[];
    .status=="missing" and .copies==[] and .unchecked==[] and .findings==[])'
SYSTEM=$'org.demo.App\tflathub\norg.demo.OtherExtra\tflathub\n'
audit 0 --json
expect '.apps[0] | .status=="found" and .copies==[
    {source:.preferred,match:"preferred",paths:[],problems:[]}]'
expect '.apps[1].status=="missing"'
USER_APPS=$'org.demo.App\tflathub'
audit 0 --json
expect '.apps[0] | (.copies | length)==2 and .findings==["duplicate","different-source"]'
audit 0
grep -Fq 'Demo (demo)' out && grep -Fq 'duplicate' out && grep -Fq 'Absent opt-ins: 1' out ||
    fail 'terminal report'
SYSTEM=''
audit 0 --json
expect '.apps[0] | .copies[0].source.scope=="user" and .findings==["different-source"]'
SYSTEM=$'org.demo.App\tother'
USER_EXIT=1
audit 1 --json
expect '.apps[0] | .status=="found" and .findings==["different-source"]
    and .unchecked[0].source.scope=="user" and (.copies|length)==1'
expect '.apps[1].status=="unknown"'
USER_EXIT=0
USER_APPS=$'malformed\norg.demo.App\tflathub'
audit 1 --json
expect '.apps[1] | .status=="unknown" and (.unchecked[0].reason | contains("malformed"))'
expect '.apps[0] | (.copies|length)==2 and (.unchecked|length)==1'
audit 1
grep -Fq 'malformed Flatpak inventory' out && grep -Fq 'duplicate: 1' out ||
    fail 'incomplete terminal summary'
mv bin/flatpak bin/disabled
audit 1 --json
expect 'all(.apps[]; .status=="unknown" and (.unchecked|length)==2)'
mv bin/disabled bin/flatpak

echo 'Audit checks passed'
