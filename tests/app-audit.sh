#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

source tests/flatpak-fixtures.bash

fail() {
    printf 'FAIL %s\n' "$*" >&2
    exit 1
}

work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
mkdir -p "$work/project/scripts" "$work/bin" "$work/home" "$work/system" "$work/user"
cp scripts/validate-apps.jq scripts/app-audit.{sh,jq} scripts/app-roots.sh "$work/project/scripts/"
cp apps.json "$work/full.json"
jq 'INDEX(.apps[]; .id) as $apps | {apps: [$apps.cod, $apps.krokiet]}' apps.json >"$work/local.json"
for tool in bash jq dirname stat; do
    ln -s "$(command -v "$tool")" "$work/bin/$tool"
done
cd "$work"
export HOME="$work/home"
export PROBE_LOG="$work/calls"
catalog=project/apps.json
cat >bin/forbidden <<'SH'
#!/bin/bash
echo "$0 $*" >>"$PROBE_LOG.unsafe"
exit 2
SH
chmod +x bin/forbidden
for tool in sudo pkexec pkcon dnf curl wget git ssh mount pip pipx cargo npx dialog flatpak; do
    ln -s forbidden "bin/$tool"
done
export FLATPAK_SYSTEM_DIR="$work/system" FLATPAK_USER_DIR="$work/user"

audit() {
    local expected=$1 actual=0
    shift
    : >calls
    (cd "${audit_from:-$work}" && PATH="$work/bin" bash "$work/project/scripts/app-audit.sh" "$@") \
        >out 2>err || actual=$?
    [[ ! -e calls.unsafe && ! -e "$HOME/launched" ]] || fail 'unsafe command or app launch'
    if grep -Eq '(^| )(install|remove|upgrade|update|run|exec)( |$)' calls; then
        fail 'unexpected package manager action'
    fi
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
audit 2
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
deploy_flatpak system org.demo.App
deploy_flatpak system org.demo.OtherExtra
ln -s x86_64/stable system/app/org.demo.App/current
audit 0 --json
expect '.apps[0] | .status=="found" and .copies==[
    {source:.preferred,match:"preferred",paths:[],problems:[],ref:"app/org.demo.App/x86_64/stable"}]'
expect '.apps[1].status=="missing"'
deploy_flatpak system org.demo.App flathub beta
deploy_flatpak system org.demo.App flathub stable i386
audit 0 --json
expect '.apps[0] | .findings==["duplicate"] and ([.copies[].ref] | sort)==[
    "app/org.demo.App/i386/stable","app/org.demo.App/x86_64/beta","app/org.demo.App/x86_64/stable"]'
audit 0
grep -Fq 'app/org.demo.App/x86_64/beta' out || fail 'missing branch in terminal report'
mv system/app/org.demo.App/x86_64/beta saved-beta
mv system/app/org.demo.App/i386 saved-arch
deploy_flatpak user org.demo.App
audit 0 --json
expect '.apps[0] | (.copies | length)==2 and .findings==["duplicate","different-source"]'
audit 0
grep -Fq 'Demo (demo)' out && grep -Fq 'duplicate' out && grep -Fq 'Absent opt-ins: 1' out ||
    fail 'terminal report'
mv system/app original-system
audit 0 --json
expect '.apps[0] | .copies[0].source.scope=="user" and .findings==["different-source"]'
deploy_flatpak system org.demo.App other
chmod 000 user
audit 1 --json
expect '.apps[0] | .status=="found" and .findings==["different-source"]
    and .unchecked[0].source.scope=="user" and (.copies|length)==1'
expect '.apps[1].status=="unknown"'
chmod 700 user
deploy_flatpak user org.demo.Other
printf 'invalid' >user/app/org.demo.Other/x86_64/stable/active/deploy
audit 1 --json
expect '.apps[1] | .status=="unknown" and (.unchecked[0].reason | contains("Flatpak"))'
expect '.apps[0] | (.copies|length)==2 and .unchecked==[]'
audit 1
grep -Fq 'Flatpak' out && grep -Fq 'duplicate: 1' out || fail 'incomplete terminal summary'
printf 'flathub\0%064d\0' 2 >user/app/org.demo.Other/x86_64/stable/active/deploy
audit 1 --json
expect '.apps[1].status=="unknown"'
chmod 000 system/app user/app
audit 1 --json
expect 'all(.apps[]; .status=="unknown" and (.unchecked|length)==2)'
chmod 700 system/app user/app
mv user/app saved-user
mv system/app saved-system

# Only the installed NEVRA can identify a package's current repository.
cat >bin/rpm <<'SH'
#!/bin/bash
echo "$*" >>"$PROBE_LOG"
if [[ $1 == -qf && $2 == --qf && $3 == '%{NAME}\n' && $4 == -- ]]; then
    case $OWNER in
        none) echo "file $5 is not owned by any package"; exit 1 ;;
        unknown) exit 1 ;;
        *) echo "$OWNER"; exit 0 ;;
    esac
fi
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
deploy_flatpak system org.demo.Foliate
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

# Fedora Updates counts as Fedora for any catalog ID.
RPMS=$'java-latest-openjdk-jmods\tjava-latest-openjdk-jmods-1:27-1.x86_64\nqalculate\tqalculate-1-2.x86_64'
ORIGINS='"java-latest-openjdk-jmods-1:27-1.x86_64" = {from_repo = "updates"}
"qalculate-1-2.x86_64" = {from_repo = "updates"}'
cat >"$catalog" <<'JSON'
{"apps":[
  {"id":"jdk-latest","name":"Fedora OpenJDK","default":false,
   "preferred":{"type":"dnf","package":"java-latest-openjdk-jmods","repo":"fedora"},"alternatives":[]},
  {"id":"qalc","name":"Calculator","default":false,
   "preferred":{"type":"dnf","package":"qalculate","repo":"fedora"},"alternatives":[]}
]}
JSON
audit 0 --json
expect 'all(.apps[]; .status=="found" and .findings==[] and .unchecked==[]
    and (.copies|length)==1 and .copies[0].match=="preferred" and .copies[0].source.repo=="updates")'
ORIGINS=${ORIGINS//updates/vendor}
audit 0 --json
expect 'all(.apps[]; .findings==["different-source"] and .copies[0].match=="other")'
RPMS=$'java-latest-openjdk-devel\tjava-latest-openjdk-devel-1:27-1.x86_64'
audit 0 --json
expect 'all(.apps[]; .status=="missing")'

# Redirect only the disposable checkout's fixed roots to the fixture trees.
sed -i "s|/run/media/chxei/data|$work/data|g; s|/opt/|$work/opt/|g" project/scripts/app-audit.sh
mkdir -p data/bin opt/viewer "$HOME/locked"
ln -s "$(command -v realpath)" bin/realpath
cat >bin/mountpoint <<'SH'
#!/bin/bash
echo "$*" >>"$PROBE_LOG"
[[ $1 == -q && ${!#} == "${HOME%/*}/data" ]] || exit 2
exit "$MOUNT_EXIT"
SH
chmod +x bin/mountpoint
export MOUNT_EXIT=1
cat >"$catalog" <<'JSON'
{"apps":[
  {"id":"joplin","name":"Joplin","default":true,
   "preferred":{"type":"flatpak","appId":"net.cozic.joplin_desktop","remote":"flathub","scope":"system"},
   "alternatives":[{"type":"file","root":"data-bin","path":"Joplin.AppImage"}]},
  {"id":"mornye","name":"Mornye","default":false,
   "preferred":{"type":"file","root":"data-bin","path":"mornye"},
   "alternatives":[{"type":"file","root":"data-bin","path":"old copy"}]},
  {"id":"tools","name":"Tools","default":false,
   "preferred":{"type":"file","root":"home","path":"tool"},
   "alternatives":[{"type":"file","root":"home","path":"link"},{"type":"file","root":"home","path":"hard"}]}
]}
JSON
# Any accidental launch would leave evidence.
printf '#!/bin/bash\n: >"%s/launched"\n' "$HOME" >"$HOME/tool"
chmod +x "$HOME/tool"
ln -s tool "$HOME/link"
ln "$HOME/tool" "$HOME/hard"
cp "$HOME/tool" data/bin/Joplin.AppImage
cp "$HOME/tool" data/bin/mornye
cp data/bin/mornye 'data/bin/old copy'
chmod -x 'data/bin/old copy'
audit 1 --json
expect '.apps[0] | .status=="unknown" and (.unchecked[0].reason|contains("mount")) and .copies==[]'
expect '.apps[2] | .findings==[] and (.copies|length)==1 and (.copies[0].paths|length)==3'
deploy_flatpak system net.cozic.joplin_desktop
audit 1 --json
expect '.apps[0] | .status=="found" and (.unchecked|length)==1 and (.copies|length)==1'
MOUNT_EXIT=0
audit 0 --json
expect '.apps[0].findings==["duplicate","different-source"]'
expect '.apps[1] | .findings==["duplicate","broken"] and all(.copies[]; .match=="detection-only")
    and any(.copies[]; .problems==["not executable"])'
audit 0
grep -Fq 'data-bin/old copy' out && grep -Fq 'not executable' out || fail 'file fault in terminal'

# An absent target, broken link, non-regular file and inaccessible parent differ.
mv "$HOME/tool" "$HOME/locked/tool"
mv "$HOME/hard" "$HOME/locked/hard"
mkdir "$HOME/hard"
audit 0 --json
expect '.apps[2] | (.copies|length)==2 and ([.copies[].problems[]]|sort)==["dangling symlink","not a regular file"]'
printf '#!%s/no-python -s\n' "$HOME" >"$HOME/tool"
chmod +x "$HOME/tool"
audit 0 --json
expect '.apps[2] | any(.copies[].problems[]; contains("missing interpreter"))'
cat >"$catalog" <<'JSON'
{"apps":[{"id":"locked","name":"Locked","default":false,
  "preferred":{"type":"file","root":"home","path":"locked/missing"},"alternatives":[]}]}
JSON
chmod 000 "$HOME/locked"
audit 1 --json
chmod 700 "$HOME/locked"
expect '.apps[0] | .status=="unknown" and (.unchecked|length)==1'
audit 0 --json
expect '.apps[0].status=="missing"'
[[ ! -e "$HOME/launched" ]] || fail 'executed an audited app'

# A package record and the executable it owns describe a single installation.
cat >"$catalog" <<'JSON'
{"apps":[{"id":"viewer","name":"Viewer","default":false,
  "preferred":{"type":"file","root":"opt","path":"viewer/viewer"},
  "alternatives":[{"type":"dnf","package":"viewer"}]}]}
JSON
cp "$catalog" viewer.json
cp data/bin/mornye opt/viewer/viewer
RPMS=$'viewer\tviewer-1-1.x86_64'
ORIGINS='"viewer-1-1.x86_64" = {from_repo = "@commandline"}'
export OWNER=viewer
audit 0 --json
expect '.apps[0] | .findings==[] and (.copies|length)==1 and .copies[0].source.package=="viewer"
    and .copies[0].match=="detection-only" and (.copies[0].paths[0]|endswith("/opt/viewer/viewer"))'
OWNER=unknown
audit 1 --json
expect '.apps[0] | .findings==[] and .status=="found" and (.unchecked[0].reason|contains("ownership"))'
OWNER=none
audit 0 --json
expect '.apps[0].findings==["duplicate"]'

# Download checks use only local evidence, including RPM-only catalogs.
cat >"$catalog" <<'JSON'
{"apps":[{"id":"rpm","name":"RPM","default":false,"alternatives":[],
  "preferred":{"type":"download","format":"rpm","provider":"github","repository":"test/rpm",
               "asset":"app.rpm","package":"viewer"}}]}
JSON
audit 1 --json
expect '.apps[0] | .status=="found" and .copies[0].source.type=="dnf"
    and .copies[0].match=="unverified" and (.unchecked[0].reason|contains("download"))'
RPMS=''
audit 0 --json
expect '.apps[0].status=="missing"'
cat >"$catalog" <<'JSON'
{"apps":[
  {"id":"losslesscut","name":"LosslessCut","default":false,
   "preferred":{"type":"flatpak","appId":"no.mifi.losslesscut","scope":"system","remote":"flathub"},
   "alternatives":[{"type":"download","format":"appimage","provider":"github","repository":"test/cut",
     "asset":"cut.AppImage","root":"data-bin","path":"cut.AppImage"}]},
  {"id":"archive","name":"Archive","default":true,"alternatives":[],
   "preferred":{"type":"download","format":"archive","provider":"github","repository":"test/archive",
     "asset":"app.tar.gz","root":"home","path":"app/bin/tool"}},
  {"id":"binary","name":"Binary","default":true,"alternatives":[],
   "preferred":{"type":"dnf","package":"demo"},
   "fallbacks":[{"type":"download","format":"binary","provider":"github","repository":"test/binary",
     "asset":"demo","root":"data-bin","path":"demo"}]}
]}
JSON
deploy_flatpak system no.mifi.losslesscut
cp data/bin/mornye data/bin/cut.AppImage
cp data/bin/mornye data/bin/demo
mkdir -p "$HOME/app/bin"
audit 0 --json
expect '.apps[0].findings==["duplicate","different-source"] and .apps[1].status=="missing"'
expect '.apps[2] | .findings==["different-source"] and .copies[0].source=={type:"file",root:"data-bin",path:"demo"}'
cp data/bin/mornye "$HOME/app/bin/tool"
audit 1 --json
expect '.apps[1] | .status=="found" and .copies[0].match=="unverified" and (.unchecked|length)==1'
[[ ! -e "$HOME/launched" ]] || fail 'executed a download'

# Cargo's installation record binds each crate to its actual executable names.
unset CARGO_HOME CARGO_INSTALL_ROOT
mkdir -p "$HOME/.cargo/bin"
crates=$HOME/.cargo/.crates2.json
cat >"$catalog" <<'JSON'
{"apps":[
  {"id":"krokiet","name":"Krokiet","default":true,
   "preferred":{"type":"cargo","package":"krokiet"},
   "fallbacks":[{"type":"download","format":"binary","provider":"github","repository":"qarmin/czkawka",
      "asset":"linux_krokiet_x86_64","root":"data-bin","path":"linux_krokiet_x86_64"}],
   "alternatives":[{"type":"flatpak","scope":"system","remote":"flathub","appId":"com.github.qarmin.czkawka"}]},
  {"id":"bottom","name":"Bottom","default":true,"alternatives":[],
   "preferred":{"type":"cargo","package":"bottom"}}
]}
JSON
mv system/app saved-flatpaks
echo '{"installs":{}}' >"$crates"
audit 0 --json
expect 'all(.apps[]; .status=="missing")'
MOUNT_EXIT=1
audit 1 --json
expect '.apps[0].status=="unknown" and .apps[1].status=="missing"'
MOUNT_EXIT=0
legacy=com.github.qarmin.czkawka
deploy_flatpak system "$legacy"
audit 0 --json
expect '.apps[0] | .findings==["different-source","legacy"] and (.copies|length)==1'
mv system/app saved-legacy
binary=data/bin/linux_krokiet_x86_64
cp data/bin/mornye "$binary"
audit 0 --json
expect '.apps[0] | .status=="found" and .findings==["different-source"] and (.copies|length)==1'
echo '{"installs":{"bottom-other 1.0.0 (registry+demo)":{"bins":["btm"]}}}' >"$crates"
cp data/bin/mornye "$HOME/.cargo/bin/btm"
audit 0 --json
expect '.apps[1].status=="missing"'
cat >"$crates" <<'JSON'
{"installs":{"bottom 1.0.0 (registry+demo)":{"bins":["btm"]},
             "krokiet 1.0.0 (registry+demo)":{"bins":["krokiet"]}}}
JSON
mv "$binary" "$HOME/.cargo/bin/krokiet"
audit 0 --json
expect 'all(.apps[]; .status=="found" and .findings==[] and .copies[0].match=="preferred")
    and (.apps[1].copies[0].paths[0]|endswith("/btm"))'
ln -s "$HOME/.cargo/bin/krokiet" "$binary"
audit 0 --json
expect '.apps[0] | .findings==[] and (.copies|length)==1 and .copies[0].source.type=="cargo"
    and (.copies[0].paths|length)==2'
mv "$binary" data/bin/linked
cp "$HOME/.cargo/bin/krokiet" "$binary"
mv saved-legacy system/app
audit 0 --json
expect '.apps[0] | .findings==["duplicate","different-source","legacy"] and (.copies|length)==3'
mv "$HOME/.cargo/bin/btm" "$HOME/.cargo/bin/btm-old"
audit 0 --json
expect '.apps[1] | .status=="found" and .findings==["broken"]'
for corrupt in '' 'invalid' '{"installs":{"bottom 1.0.0 (registry+demo)":{"bins":["../btm"]}}}'; do
    printf '%s' "$corrupt" >"$crates"
    audit 1 --json
    expect '.apps[0].status=="found" and (.apps[0].unchecked|length)==1 and .apps[1].status=="unknown"'
done
mv "$crates" "$crates.bak"
audit 1 --json
expect '.apps[1].status=="unknown"'
[[ ! -e "$HOME/launched" ]] || fail 'executed a Cargo tool'

# A matching name alone is insufficient. Check the exact embedded Go package.
unset GOBIN GOPATH GOENV XDG_CONFIG_HOME
cat >bin/go <<'SH'
#!/bin/bash
echo "$*" >>"$PROBE_LOG"
[[ $1 == version && $2 == -m && $3 == -json && -f $4 && $# == 4 ]] || exit 2
[[ $GOTOOLCHAIN == local && $GOPROXY == off && $GOENV == off && -z $HOME && -z $XDG_CONFIG_HOME ]] || exit 2
printf '%s\n' "$GO_BUILD"
exit "$GO_EXIT"
SH
chmod +x bin/go
export GO_BUILD='{"Path":"example.org/other/cod"}' GO_EXIT=0
mkdir -p "$HOME/go/bin" "$HOME/.local/bin"
cat >"$catalog" <<'JSON'
{"apps":[{"id":"cod","name":"cod","default":false,
  "preferred":{"type":"go","package":"github.com/dim-an/cod"},
  "alternatives":[{"type":"file","root":"home","path":".local/bin/cod"}]}]}
JSON
audit 0 --json
expect '.apps[0].status=="missing"'
cp data/bin/mornye "$HOME/go/bin/cod"
audit 0 --json
expect '.apps[0].status=="missing"'
GO_BUILD='{"Path":"github.com/dim-an/cod"}'
mkdir -p "$HOME/.config/go" "$HOME/custom go/bin"
mv "$HOME/go/bin/cod" "$HOME/custom go/bin/cod"
printf 'GOBIN=%s\n' "$HOME/custom go/bin" >"$HOME/.config/go/env"
audit 0 --json
expect '.apps[0].copies[0].paths[0] | endswith("custom go/bin/cod")'
GOPATH="$HOME/override" audit 0 --json
expect '.apps[0].status=="found"'
GOENV=off audit 0 --json
expect '.apps[0].status=="missing"'
GOBIN="$HOME/override" audit 0 --json
expect '.apps[0].status=="missing"'
printf 'GOPATH=%s:%s\n' "$HOME/custom go" "$HOME/ignored" >"$HOME/.config/go/env"
audit 0 --json
expect '.apps[0].status=="found"'
GOPATH="$HOME/override" audit 0 --json
expect '.apps[0].status=="missing"'
chmod 000 "$HOME/.config/go/env"
audit 1 --json
expect '.apps[0].status=="unknown"'
chmod 600 "$HOME/.config/go/env"
mv "$HOME/.config/go/env" saved-go-env
mv "$HOME/custom go/bin/cod" "$HOME/go/bin/cod"
ln -s "$HOME/go/bin/cod" "$HOME/.local/bin/cod"
audit 0 --json
expect '.apps[0] | .findings==[] and (.copies|length)==1 and .copies[0].source==.preferred
    and .copies[0].match=="preferred" and (.copies[0].paths|length)==2'
mv "$HOME/.local/bin/cod" "$HOME/.local/bin/symlink"
cp "$HOME/go/bin/cod" "$HOME/.local/bin/cod"
audit 0 --json
expect '.apps[0] | .findings==["duplicate"] and (.copies|length)==2'
mv "$HOME/go/bin/cod" "$HOME/go/bin/old"
audit 0 --json
expect '.apps[0] | .copies[0].match=="preferred" and .findings==[]'
GO_BUILD='{"Path":"github.com/dim-an/cod-extra"}'
audit 0 --json
expect '.apps[0] | .copies[0].source.type=="file" and .findings==["different-source"]'
GO_BUILD='{}'
audit 1 --json
expect '.apps[0] | .status=="found" and .copies[0].match=="unverified" and .unchecked[0].source.type=="go"'
GO_EXIT=1
audit 1 --json
expect '.apps[0] | .status=="found" and .unchecked!=[]'
export GOBIN=$HOME/.local/bin
mv bin/go bin/disabled
audit 1 --json
expect '.apps[0].unchecked!=[]'
mv "$HOME/.local/bin/cod" "$HOME/.local/bin/saved"
audit 1 --json
expect '.apps[0].status=="unknown"'
mv "$HOME/.local/bin/saved" "$HOME/.local/bin/cod"
mv bin/disabled bin/go
GO_EXIT=0
GO_BUILD='{"Path":"github.com/dim-an/cod"}'
audit 0 --json
expect '.apps[0] | (.copies|length)==1 and (.copies[0].paths|length)==1'
[[ ! -e "$HOME/launched" ]] || fail 'executed a Go tool'

# Inspect all local source types together and check for changes to the inputs.
fixture_state() {
    find project home opt data bin system user -printf '%p %m %y %T@ %s %l\n' | sort
    find project home opt data bin system user -type f -exec sha256sum {} + | sort
}
jq -s '{apps: map(.apps) | add}' local.json viewer.json >"$catalog"
mv system/app saved-legacy
echo '{"installs":{"krokiet 1.0.0 (registry+demo)":{"bins":["krokiet"]}}}' >"$crates"
RPMS=$'viewer\tviewer-1-1.x86_64'
OWNER=viewer
before=$(fixture_state)
audit 0 --json
expect '[.apps[].copies|length]==[1,2,1]'
[[ $(grep -c '^version -m ' calls) == 1 ]] || fail 'read Go metadata more than once'
[[ $(fixture_state) == "$before" ]] || fail 'changed a local inventory or application file'

# Use only npm's global root. A scoped name, its lookalikes and a linked
# launcher must not be mistaken for three different installations.
cat >bin/npm <<'SH'
#!/bin/bash
echo "npm $*" >>"$PROBE_LOG"
[[ $* == 'root --global --offline --ignore-scripts --no-update-notifier --logs-max=0 --cache=/dev/null --logs-dir=/dev/null' ]] || exit 2
echo "$NPM_ROOT"
exit "$NPM_EXIT"
SH
chmod +x bin/npm
export NPM_ROOT="$HOME/global packages/node_modules" NPM_EXIT=0
mkdir -p "$NPM_ROOT"/{cli,@other/cli,@demo/cli-extra}
echo '{"name":"@other/cli","version":"1"}' >"$NPM_ROOT/@other/cli/package.json"
cat >"$catalog" <<'JSON'
{"apps":[
  {"id":"cli","name":"CLI","default":false,"preferred":{"type":"npm","package":"@demo/cli"},
   "alternatives":[{"type":"file","root":"home","path":".local/bin/run-demo"}]},
  {"id":"other","name":"Other","default":true,"preferred":{"type":"npm","package":"@other/cli"},
   "alternatives":[]}
]}
JSON
audit 0 --json
expect '.apps[0].status=="missing" and .apps[1].copies==[
    {source:.apps[1].preferred,match:"preferred",paths:[],problems:[]}]'
[[ $(grep -c '^npm ' calls) == 1 ]] || fail 'queried npm more than once'
package=$NPM_ROOT/@demo/cli
mkdir -p "$package/bin"
cp data/bin/mornye "$package/bin/run.js"
ln -s "$package/bin/run.js" "$HOME/.local/bin/run-demo"
echo '{"name":"@demo/cli","version":"1","bin":{"run-demo":"./bin/run.js"}}' >"$package/package.json"
audit 0 --json
expect '.apps[0] | .findings==[] and (.copies|length)==1 and .copies[0].source==.preferred
    and (.copies[0].paths|length)==2'
for corrupt in 'bad' '{"name":"@other/cli","version":"1"}' '{"name":"@demo/cli","version":"1","bin":"../outside"}'; do
    echo "$corrupt" >"$package/package.json"
    audit 1 --json
    expect '.apps[0].status=="found" and .apps[0].unchecked[0].source.type=="npm"
        and .apps[1].status=="found" and .apps[1].unchecked==[]'
done
mv "$HOME/.local/bin/run-demo" "$HOME/saved-demo"
audit 1 --json
expect '.apps[0].status=="unknown"'
echo '{"name":"@demo/cli","version":"1","bin":"bin/absent"}' >"$package/package.json"
audit 0 --json
expect '.apps[0] | .status=="found" and .findings==["broken"]'
NPM_EXIT=1
audit 1 --json
expect 'all(.apps[]; .status=="unknown")'
NPM_EXIT=0

# Read pipx metadata directly. Running pipx itself can create logs or directories.
unset PIPX_HOME XDG_DATA_HOME
cat >"$catalog" <<'JSON'
{"apps":[
  {"id":"python-tool","name":"Demo tool","default":false,
   "preferred":{"type":"pipx","package":"Demo_Tool"},
   "alternatives":[{"type":"file","root":"home","path":".local/bin/demo"}]},
  {"id":"node-tool","name":"Node tool","default":false,
   "preferred":{"type":"npm","package":"demo-tool"},"alternatives":[]}
]}
JSON
audit 0 --json
expect 'all(.apps[]; .status=="missing")'
venvs=$HOME/.local/share/pipx/venvs
env_dir=$venvs/demo-tool
mkdir -p "$env_dir/bin"
metadata=$env_dir/pipx_metadata.json
echo '{"main_package":{"package":"demo-tool-extra","apps":["demo"]}}' >"$metadata"
audit 0 --json
expect 'all(.apps[]; .status=="missing")'
echo '{"main_package":{"package":"demo..-tool","apps":["demo","helper"]}}' >"$metadata"
printf '#!%s/bin/python\n' "$env_dir" >"$env_dir/bin/demo"
chmod +x "$env_dir/bin/demo"
cp data/bin/mornye "$env_dir/bin/helper"
ln -s "$env_dir/bin/demo" "$HOME/.local/bin/demo"
before=$(fixture_state)
audit 0 --json
[[ $(fixture_state) == "$before" ]] || fail 'changed the broken pipx environment'
expect '.apps[0] | .status=="found" and .findings==["broken"] and (.copies|length)==1
    and .copies[0].source==.preferred and .copies[0].match=="preferred"
    and (.copies[0].paths|length)==3 and (.copies[0].problems[0]|startswith("missing interpreter "))'
expect '.apps[1].status=="missing"'
cp data/bin/mornye "$env_dir/bin/python"
audit 0 --json
expect '.apps[0] | .findings==[] and (.copies|length)==1'
cp -r "$env_dir" "$venvs/demo-tool-suffix"
audit 0 --json
expect '.apps[0] | .findings==["duplicate"] and (.copies|length)==2'
for corrupt in 'bad' '{}' '{"main_package":{"package":"demo-tool","apps":["../run"]}}'; do
    echo "$corrupt" >"$metadata"
    audit 1 --json
    expect '.apps[0].status=="found" and .apps[0].unchecked[0].source.type=="pipx"
        and any(.apps[0].copies[]; .match=="preferred") and .apps[1].status=="missing"'
done
mv "$venvs/demo-tool-suffix" "$HOME/saved-env"
mv "$HOME/.local/bin/demo" "$HOME/saved-link"
audit 1 --json
expect '.apps[0].status=="unknown"'
export PIPX_HOME="$HOME/another home"
mkdir -p "$PIPX_HOME/venvs"
audit 0 --json
expect '.apps[0].status=="missing"'
chmod 000 "$PIPX_HOME/venvs"
audit 1 --json
chmod 700 "$PIPX_HOME/venvs"
expect '.apps[0].status=="unknown"'
[[ ! -e "$HOME/launched" ]] || fail 'executed a managed tool'

# Check both renderings against the same observations, including the order of
# every ID and finding. Keep unchecked apps out of the three absence counts.
check_reports() {
    local before
    before=$(fixture_state)
    audit "$1" --json
    cp out report.json
    audit_from=$work/project audit "$1"
    jq -r '.apps[] | ["\(.name) (\(.id))",
        (if .default then "default" elif .preferred.type=="file" then "detection-only" else "opt-in" end),
        .status, .findings[]] | join(" · ")' report.json >headers
    diff -u headers <(grep '^[^ ].* · ' out) || fail 'terminal rows differ from JSON'
    grep -Fxq "Missing defaults: $2" out && grep -Fxq "Absent opt-ins: $3" out &&
        grep -Fxq "Absent detection-only: $4" out || fail 'wrong absence totals'
    grep -Fxq "Apps with unchecked sources: $(jq '[.apps[] | select(.unchecked!=[])] | length' report.json)" out ||
        fail 'wrong count of unchecked apps'
    [[ $(fixture_state) == "$before" ]] || fail 'audit modified its inputs'
}

# Start with an empty home and empty inventories, even on a populated host.
unset PIPX_HOME GOBIN GOPATH
mv home previous-home
mv data previous-data
mv opt previous-opt
mkdir -p home data/bin opt/node_modules
NPM_ROOT=$work/opt/node_modules
RPMS='' ORIGINS=''
cp full.json "$catalog"
check_reports 0 29 25 12
jq -e --slurpfile catalog full.json '
    [.apps[].id]==[$catalog[0].apps[].id] and ([.apps[].id]|unique|length)==66
    and all(.apps[]; .status=="missing" and .findings==[] and .copies==[] and .unchecked==[])
' report.json >/dev/null || fail 'empty inventory coverage'

mv saved-legacy system/app
deploy_flatpak system net.cozic.joplin_desktop
deploy_flatpak system org.freefilesync.FreeFileSync
deploy_flatpak user net.cozic.joplin_desktop
RPMS=$'foliate\tfoliate-1-1.x86_64'
mkdir -p data/bin/appimages "$NPM_ROOT/@angular/cli"
echo '{"name":"@angular/cli","version":"1","bin":{"ng":"ng.js"}}' >"$NPM_ROOT/@angular/cli/package.json"
cp previous-data/bin/mornye "$NPM_ROOT/@angular/cli/ng.js"
for name in joplin.appimage mornye.appimage Mornye-v5.5.1-linux-x86_64.appimage; do
    cp previous-data/bin/mornye "data/bin/appimages/$name"
done
chmod -x data/bin/appimages/Mornye-*
check_reports 0 26 24 10
for summary in 'duplicate: 2' 'different-source: 3' 'broken: 1' 'legacy: 1'; do
    grep -Fxq "$summary" out || fail "$summary"
done
cp out report.txt
audit 0
cmp report.txt out
audit_from=$work/project audit 0 --json
cmp report.json out
expect 'INDEX(.apps[]; .id) | .freefilesync.copies[0].match=="detection-only"
    and .freefilesync.findings==[] and (.joplin.copies|length)==3
    and .mornye.findings==["duplicate","broken"] and .foliate.findings==["different-source"]'
jq '.apps |= reverse' full.json >"$catalog"
audit 0 --json
jq -es '.[0] == (.[1] | .apps |= reverse)' report.json out >/dev/null || fail 'reordered catalog'

# A failed npm probe and missing Go tool leave exactly three optional checks
# unresolved. Unrelated evidence must be unchanged.
cp full.json "$catalog"
mv bin/go bin/disabled
NPM_EXIT=1
check_reports 1 26 22 10
jq -e '([.apps[] | select(.status=="unknown") | .id] | sort) == ["angular-cli","cod","codex-cli"]
    and any(.apps[]; .id=="joplin" and (.copies|length)==3)' report.json >/dev/null ||
    fail 'partial report after failed probes'
for tool in npm rpm mountpoint; do
    mv "bin/$tool" "disabled-$tool"
done
chmod 000 system user
audit 1 --json
chmod 700 system user
expect '(.apps|length)==66 and all(.apps[] | select(.preferred.type=="npm" or .preferred.type=="flatpak");
    .status=="unknown" and .unchecked!=[])'

echo 'Audit checks passed'
