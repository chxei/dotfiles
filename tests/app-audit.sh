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

# Only the installed NEVRA can identify a package's current repository.
cat >bin/rpm <<'SH'
#!/bin/bash
echo "$*" >>calls
[[ $1 == -qa && $2 == --qf && $3 == '%{NAME}\t%{NEVRA}\n' ]] || exit 2
printf '%s' "$RPMS"
exit "$RPM_EXIT"
SH
cat >bin/cat <<'SH'
#!/bin/bash
[[ $1 == /usr/lib/sysimage/libdnf5/nevras.toml ]] || exit 2
printf 'version = "1.0"\n\n[nevras]\n%s\n' "$ORIGINS"
exit "$ORIGIN_EXIT"
SH
chmod +x bin/rpm bin/cat
export RPM_EXIT=0 ORIGIN_EXIT=0
export RPMS=$'qalculate\tqalculate-1-2.x86_64\nShellCheck\tShellCheck-2-3.x86_64\nsteam\tsteam-5-1.i686\nfoliate\tfoliate-9-5.x86_64'
# A real RPM inventory includes key records without an architecture suffix.
RPMS+=$'\ngpg-pubkey\tgpg-pubkey-0123abcd-12345678'
export ORIGINS='"qalculate-1-2.x86_64" = {from_repo = "updates"}
"steam-5-1.i686" = {from_repo = "rpmfusion-nonfree-updates"}
"steam-2-1.i686" = {from_repo = "rpmfusion-free"}'
SYSTEM='' USER_APPS=''
cat >"$catalog" <<'JSON'
{"apps":[
  {"id":"qalc","name":"Calculator","default":true,
   "preferred":{"type":"dnf","package":"qalculate"},"alternatives":[]},
  {"id":"shellcheck","name":"ShellCheck","default":true,
   "preferred":{"type":"dnf","package":"ShellCheck"},"alternatives":[]},
  {"id":"steam","name":"Steam","default":true,
   "preferred":{"type":"dnf","package":"steam","repo":"rpmfusion-nonfree"},"alternatives":[]},
  {"id":"foliate","name":"Foliate","default":true,
   "preferred":{"type":"flatpak","scope":"system","remote":"flathub","appId":"org.demo.Foliate"},
   "alternatives":[{"type":"dnf","package":"foliate"}]}
]}
JSON
audit 0 --json
expect '.apps[0].copies[0].source.repo=="updates" and .apps[1].copies[0].match=="preferred"'
expect '.apps[2] | .findings==[] and .copies[0].source.repo=="rpmfusion-nonfree-updates"'
expect '.apps[3] | .status=="found" and .findings==["different-source"]'
SYSTEM=$'org.demo.Foliate\tflathub'
ORIGINS='"steam-5-1.i686" = {from_repo = "rpmfusion-free-updates"}'
audit 0 --json
expect '.apps[2].findings==["different-source"] and .apps[3].findings==["duplicate","different-source"]'
ORIGINS='"steam-2-1.i686" = {from_repo = "rpmfusion-nonfree"}'
audit 1 --json
expect '.apps[2] | .status=="found" and .copies[0].match=="unverified" and (.unchecked|length)==1'
ORIGIN_EXIT=1
audit 1 --json
expect '.apps[0].unchecked==[] and .apps[2].copies[0].match=="unverified"'
ORIGIN_EXIT=0
RPM_EXIT=1
audit 1 --json
expect '.apps[0].status=="unknown" and .apps[3].status=="found" and (.apps[3].copies|length)==1'
RPM_EXIT=0
RPMS='malformed'
audit 1 --json
expect '.apps[0] | .status=="unknown" and (.unchecked[0].reason|contains("malformed"))'
RPMS=$'shellcheck\tshellcheck-1-1.x86_64\nqalculate-extra\tqalculate-extra-1-1.x86_64'
audit 0 --json
expect 'all(.apps[0:3][]; .status=="missing")'

cat >"$catalog" <<'JSON'
{"apps":[{"id":"jdk-latest","name":"Fedora OpenJDK","default":false,
  "preferred":{"type":"dnf","package":"java-latest-openjdk-jmods","repo":"fedora"},
  "alternatives":[]}]}
JSON
runtime=$'java-latest-openjdk\tjava-latest-openjdk-1:27-1.x86_64'
devel=$'java-latest-openjdk-devel\tjava-latest-openjdk-devel-1:27-1.x86_64'
jmods=$'java-latest-openjdk-jmods\tjava-latest-openjdk-jmods-1:27-1.x86_64'
official='"java-latest-openjdk-1:27-1.x86_64" = {from_repo = "fedora"}
"java-latest-openjdk-devel-1:27-1.x86_64" = {from_repo = "updates"}
"java-latest-openjdk-jmods-1:27-1.x86_64" = {from_repo = "updates"}'
ORIGINS=$official
for RPMS in '' "$runtime" $'graalvm\tgraalvm-1-1.x86_64\njdk-11\tjdk-11-11-1.x86_64' "$runtime"$'\n'"$devel"; do
    audit 0 --json
    expect '.apps[0] | .status=="missing" and .preferred.package=="java-latest-openjdk-jmods"'
done
audit 0
grep -Fq 'java-latest-openjdk-jmods' out && grep -Fq 'Absent opt-ins: 1' out ||
    fail 'missing JMOD package'
RPMS="$jmods"$'\n'"$runtime"
audit 0 --json
expect '.apps[0] | .status=="found" and .findings==["broken"]
    and (.copies[0].problems[0] | contains("java-latest-openjdk-devel"))'
RPMS+=$'\n'"$devel"
audit 0 --json
expect '.apps[0] | .status=="found" and .findings==[] and (.copies|length)==1
    and .copies[0].match=="preferred" and .copies[0].source.repo=="updates"'
ORIGINS=$(printf '%s\n' "$official" | grep -v 'openjdk-devel')
audit 1 --json
expect '.apps[0] | .copies[0].match=="unverified" and .unchecked[0].source.package=="java-latest-openjdk-devel"'
ORIGINS=$(printf '%s\n' "$official" | sed 's/"fedora"/"vendor"/')
audit 0 --json
expect '.apps[0] | .copies[0].match=="other" and .findings==["different-source"]'
RPMS=$(printf '%s\n' "$RPMS" | sed '/openjdk-devel/s/27-1/27-2/')
ORIGINS=$(printf '%s\n' "$official" | sed '/openjdk-devel/s/27-1/27-2/')
audit 0 --json
expect '.apps[0] | .findings==["broken"] and (.copies[0].problems[0] | contains("mismatch"))'
audit 0
grep -Fq 'build mismatch for java-latest-openjdk-devel' out &&
    grep -Fq 'broken: 1' out || fail 'terminal build mismatch'

# Ambiguous or incomplete dependency evidence must not hide installed JMODs.
RPMS+=$'\n'"$devel"
ORIGINS+=$'\n''"java-latest-openjdk-devel-1:27-1.x86_64" = {from_repo = "fedora"}'
audit 1 --json
expect '.apps[0] | .status=="found" and .copies[0].match=="unverified"
    and (.unchecked[0].reason | contains("multiple builds"))'
RPMS="$jmods"$'\nmalformed'
ORIGINS=$official
audit 1 --json
expect '.apps[0] | .status=="found" and .findings==[] and (.unchecked|length)>0'

echo 'Audit checks passed'
