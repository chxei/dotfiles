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
cp scripts/*.jq scripts/app-*.sh scripts/*.py "$work/project/scripts/"
cp apps.json "$work/full.json"
cp tests/flatpak-fixtures.bash "$work/"
cd "$work"
source ./flatpak-fixtures.bash
catalog=project/apps.json
for tool in bash dirname jq stat mkdir; do
    ln -s "$(command -v "$tool")" "bin/$tool"
done
cat >bin/forbidden <<'SH'
#!/bin/bash
echo "$0 $*" >>"$HOME/unsafe"
exit 2
SH
chmod +x bin/forbidden
for tool in sudo pkexec dnf dnf5 python3 cargo curl wget sha256sum pipx flock mktemp mount dialog; do
    ln -s forbidden "bin/$tool"
done
cat >bin/flatpak <<'SH'
#!/bin/bash
set -eu
echo "$0 $*" >>"$HOME/calls"
source "$HOME/../flatpak-fixtures.bash"
scope=${2#--}
mode=normal
if [[ -e $HOME/flatpak-mode ]]; then mode=$(<"$HOME/flatpak-mode"); fi
case "$*" in
    "remotes --$scope --show-disabled --columns=name,url,options --json")
        [[ -f $HOME/$scope.remotes ]] || exit 1
        cat "$HOME/$scope.remotes"
        if [[ $mode == interrupted ]]; then exit 130; fi
        if [[ $mode == failed-list ]]; then exit 1; fi ;;
    "remote-info --$scope --app --show-ref flathub "*)
        case $mode in
            absent) exit 1 ;;
            runtime) echo "runtime/$6/x86_64/stable" ;;
            lookalike) echo "app/$6.Extra/x86_64/stable" ;;
            wrong-arch) echo "app/$6/aarch64/stable" ;;
            ambiguous) printf 'app/%s/x86_64/stable\napp/%s/x86_64/beta\n' "$6" "$6" ;;
            *)
                echo "app/$6/x86_64/stable"
                if [[ $mode == appeared ]]; then deploy_flatpak "$FLATPAK_USER_DIR" "$6" other; fi
                if [[ $mode == changed ]]; then echo '[]' >"$HOME/$scope.remotes"; fi ;;
        esac ;;
    "install --$scope --app --noninteractive flathub app/"*/x86_64/stable)
        [[ $# == 6 && ( $scope == user || $scope == system ) ]] || exit 2
        remote=$5
        id=${6#app/}
        case $mode in
            cancel) exit 130 ;;
            failed) exit 1 ;;
            empty) exit 0 ;;
            other) remote=other ;;
            wrong-scope) scope=user ;;
            changed-after) echo '[]' >"$HOME/$scope.remotes" ;;
        esac
        branch=stable
        if [[ $mode == wrong-branch ]]; then branch=beta; fi
        deploy_flatpak "$HOME/../$scope" "${id%%/*}" "$remote" "$branch"
        if [[ $mode == partial ]]; then exit 1; fi ;;
    "info --$scope --show-ref --show-origin app/"*)
        if [[ $mode == different-ref ]]; then echo "${5%/*}/beta flathub"
        else echo "$5 flathub"; fi ;;
    *) echo "$*" >>"$HOME/unsafe"; exit 2 ;;
esac
SH
chmod +x bin/flatpak
manager_env=()

preview() {
    local expected=$1 input=$2 actual=0
    shift 2
    : >home/calls
    env -i PATH="$work/bin" HOME="$work/home" FLATPAK_SYSTEM_DIR="$work/system" FLATPAK_USER_DIR="$work/user" \
        "${manager_env[@]}" \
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
# Leave real Flatpak on PATH for an empty-home preview. Invoking its list
# command here would initialize a repository or cache in the fixture.
if command -v flatpak >/dev/null; then
    mkdir empty-home real-bin
    ln -s "$(command -v flatpak)" real-bin/flatpak
    env -i PATH="$work/real-bin:$work/bin" HOME="$work/empty-home" FLATPAK_SYSTEM_DIR="$work/empty-system" \
        bash project/scripts/app-installer.sh --defaults >out 2>err || fail 'empty-home preview'
    [[ ! -e empty-system && -z $(find empty-home -mindepth 1 -print -quit) ]] ||
        fail 'preview initialized Flatpak'
fi
preview 0 'not input' --defaults
grep -Eq '^Renamed \(demo\).*would install.*system flathub org.demo.Test' out &&
    ! grep -q 'Second' out || fail 'default selection'
deploy_flatpak system org.demo.Test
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
# The menu checked the original just before starting Bash. The installer
# must independently reject a different source loaded at process startup.
manager_env=("DOTFILES_REVIEWED_CATALOG=$(jq -c . small.json)")
preview 0 '["demo"]'
jq '.apps[0].preferred.remote="changed"' small.json >"$catalog"
reject '["demo"]'
reject '["demo"]' --apply
grep -q 'catalog changed' err || fail 'menu handoff did not pin the reviewed source'
manager_env=()
cp small.json "$catalog"
for input in '' '{' 'null' '[false]' '["demo"] []' '["demo","unknown"]' '["demo","local"]'; do
    reject "$input"
    reject "$input" --apply
done
reject '' demo
reject '' --defaults demo
reject '' --apply demo
reject '' --other
mv bin/jq bin/disabled
reject '' --defaults
mv bin/disabled bin/jq
jq 'del(.apps[-1].name)' small.json >"$catalog"
reject '["demo"]'

# Exercise real copies and failures in both Flatpak scopes.
cp small.json "$catalog"
deploy_flatpak user org.demo.Test other
preview 1 '["demo"]'
grep -Eq 'skip.*review.*duplicate' out && grep -q 'user other org.demo.Test' out ||
    fail 'duplicate installations require review'
mv system/app initial-system
preview 0 '["demo"]'
grep -Eq 'skip.*different-source' out || fail 'different source alone'
printf 'bad inventory' >user/app/org.demo.Test/x86_64/stable/active/deploy
preview 1 '["demo"]'
grep -Eq 'review' out && grep -q 'cannot verify Flatpak deployment' out ||
    fail 'incomplete inventory'
mv user/app initial-user

# Inject faults only into this copy of the audit, after capturing valid rows.
env -i PATH="$work/bin" HOME="$work/home" FLATPAK_SYSTEM_DIR="$work/system" FLATPAK_USER_DIR="$work/user" \
    bash project/scripts/app-audit.sh --json >valid.json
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
    '.apps[0].copies=[{}]' '.apps[0].unchecked=[{"source":{},"reason":"gap"}]' \
    '.apps[0] |= (.status="found" | .copies=[{source:{type:"flatpak"},match:"preferred",paths:[],problems:[]}])'; do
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

# A source's repository, package and format come entirely from catalog data.
cat >"$catalog" <<'JSON'
{"apps":[
  {"id":"one","name":"First","default":true,"alternatives":[{"type":"cargo","package":"evidence"}],
   "preferred":{"type":"cargo","package":"first"},
   "fallbacks":[{"type":"cargo","package":"second"},
    {"type":"download","provider":"github","format":"binary","repository":"owner/project",
     "asset":"Tool-linux","root":"home","path":"bin/my tool"}]},
  {"id":"two","name":"Second","default":true,"alternatives":[],
   "preferred":{"type":"dnf","package":"Foo","repo":"rpmfusion-free"}},
  {"id":"three","name":"Third","default":true,"alternatives":[],
   "preferred":{"type":"dnf","package":"Bar","repo":"vendor"}},
  {"id":"four","name":"Fourth","default":true,"alternatives":[],
   "preferred":{"type":"dnf","package":"Baz","repo":"fedora"}}
]}
JSON
ln -s "$(command -v cat)" bin/cat
ln -s "$(command -v realpath)" bin/realpath
sed -i "s|/run/media/chxei/data|$work/data|g; s|/opt/|$work/opt/|g; s|/usr/lib/sysimage/libdnf5/nevras.toml|$work/origins|g" project/scripts/app-{audit,installer}.sh
cat >bin/rpm <<'SH'
#!/bin/bash
echo "$0 $*" >>"$HOME/calls"
if [[ $1 == -qa && $2 == --qf ]]; then
    if [[ -e $HOME/change-stage ]]; then
        for payload in "$HOME"/.app-installer.*/asset; do
            if [[ -f $payload && ! -L $payload ]]; then
                case $(<"$HOME/transaction") in
                    tamper) echo changed >"$payload" ;;
                    redirect) mv "$payload" "$HOME/saved"; ln -s "$HOME/saved" "$payload" ;;
                esac
            fi
        done
    fi
    cat "$HOME/../rpms"
elif [[ $1 == -qp && $2 == --qf && $3 == '%{NAME}\t%{ARCH}\t%{NEVRA}\n' && $4 == -- ]]; then
    [[ $5 == "$(<"$HOME/sealed")" && $(<"$5") == "verified RPM" ]] || exit 1
    case $(<"$HOME/transaction") in
        name) printf 'substitute\tx86_64\tsubstitute-1-2.x86_64\n' ;;
        arch) printf 'Example\taarch64\tExample-1-2.aarch64\n' ;;
        plan-mismatch) printf 'Example\tx86_64\tExample-2-2.x86_64\n' ;;
        *) printf 'Example\tx86_64\tExample-1-2.x86_64\n' ;;
    esac
elif [[ $1 == -q && $2 == --qf && $3 == '%{NEVRA}\n' && $4 == -- ]]; then
    while IFS=$'\t' read -r package build; do
        if [[ $package == "$5" ]]; then echo "$build"; fi
    done <"$HOME/../rpms"
elif [[ $1 == -qf && $4 == -- ]]; then
    echo "file $5 is not owned by any package"
    exit 1
else
    echo "$*" >>"$HOME/unsafe"
    exit 2
fi
SH
chmod +x bin/rpm
: >rpms
: >origins
preview 0 '' --defaults
grep -Fq 'cargo first --locked' out && ! grep -q evidence out &&
    grep -Eq 'dnf Foo.*rpmfusion-free or rpmfusion-free-updates.*fedora or updates' out &&
    grep -Eq 'dnf Bar.*vendor.*fedora or updates' out &&
    grep -Eq 'dnf Baz.*fedora or updates' out || fail 'missing source constraints'
[[ $(grep 'Conditional fallback' out) == *'cargo second --locked'*$'\n'*'owner/project Tool-linux → home/bin/my tool'* ]] ||
    fail 'conditional methods out of order'
grep -Eq 'apply.*remote availability.*release verification' out || fail 'deferred checks'
mv bin/cargo bin/disabled
preview 1 '' --defaults
grep -Eq '^First .*blocked.*cargo' out && grep -Eq '^Second .*would install' out ||
    fail 'missing prerequisite'
mv bin/disabled bin/cargo

# Reproduce the approved audit on disk with the real audit and local inventories.
cp full.json "$catalog"
cat >bin/mountpoint <<'SH'
#!/bin/bash
echo "$0 $*" >>"$HOME/calls"
[[ $* == "-q -- ${HOME%/*}/data" && -d ${HOME%/*}/data && ! -e $HOME/unmounted ]]
SH
cat >bin/npm <<'SH'
#!/bin/bash
echo "$0 $*" >>"$HOME/calls"
if [[ $* == 'root --global --offline --ignore-scripts --no-update-notifier --logs-max=0 --cache=/dev/null --logs-dir=/dev/null' ]]; then
    echo "$HOME/node_modules"
else
    echo "$*" >>"$HOME/unsafe"
    exit 2
fi
SH
cat >bin/go <<'SH'
#!/bin/bash
base=${0%/bin/go}
echo "$0 $*" >>"$base/home/calls"
if [[ $* == "version -m -json $base/home/go/bin/cod" && $GOPROXY == off ]]; then
    echo '{"Path":"github.com/dim-an/cod"}'
else
    echo "$*" >>"$base/home/unsafe"
    exit 2
fi
SH
chmod +x bin/mountpoint bin/npm bin/go
missing='["anydesk","bottom","goverlay","metadata-cleaner","micro","qalc","shellcheck","zpaq"]'
others='["krokiet","7zz","zoxide","beekeeper-studio","cpu-x","hardware-probe","protonup-qt"]'
jq --argjson missing "$missing" --argjson others "$others" '
    [.apps[] | select(.id | IN($missing[], $others[]) | not) | .preferred]
' full.json >installed
seed_handoff() {
    local package name root path id remote
    mkdir -p data/bin/appimages opt home/.local/bin home/go/bin home/node_modules
    while IFS=$'\t' read -r id remote; do
        deploy_flatpak system "$id" "$remote"
    done < <(jq -r '.[] | select(.type=="flatpak") | [.appId,.remote] | @tsv' installed)
    jq -r '.[] | select(.type=="dnf") | [.package,"\(.package)-1-2.x86_64"] | @tsv' installed >rpms
    printf 'version = "1.0"\n\n[nevras]\n' >origins
    jq -r '.[] | select(.type=="dnf") | "\"\(.package)-1-2.x86_64\" = {from_repo = \"\(.repo // "updates")\"}"' installed >>origins
    for package in '@angular/cli' '@openai/codex'; do
        mkdir -p "home/node_modules/$package"
        printf '{"name":"%s","version":"1"}\n' "$package" >"home/node_modules/$package/package.json"
    done
    cp bin/forbidden home/go/bin/cod
    for name in 7zz zoxide; do cp bin/forbidden "home/.local/bin/$name"; done
    cp bin/forbidden data/bin/linux_krokiet_x86_64
    for name in beekeeper_studio cpux hardware_probe protonupqt; do
        cp bin/forbidden "data/bin/appimages/$name.appimage"
    done
    while IFS=$'\t' read -r root path; do
        [[ $root != data-bin ]] || root=data/bin
        mkdir -p "$root/$(dirname "$path")"
        cp bin/forbidden "$root/$path"
    done < <(jq -r '.[] | select(.type=="file") | [.root,.path] | @tsv' installed)
}
seed_handoff

fixture_state() {
    # The command log and the apply process ID belong to the test harness.
    find project data opt home bin system user -not -path home/calls -not -path home/pid -printf '%p %m %s %l\n' | sort
    find project data opt home bin system user -type f -not -path home/calls -not -path home/pid -exec sha256sum {} + | sort
    sha256sum rpms origins
}

before=$(fixture_state)
env -i PATH="$work/bin" HOME="$work/home" FLATPAK_SYSTEM_DIR="$work/system" FLATPAK_USER_DIR="$work/user" \
    bash project/scripts/app-audit.sh --json >handoff || fail 'incomplete handoff audit'
jq -e --argjson missing "$missing" --argjson others "$others" '
    (.apps | length) == 66 and [.apps[] | select(.status == "missing") | .id] == $missing and
    ([.apps[] | select(.status == "found")] | length) == 58 and
    ([.apps[] | select(.findings == ["different-source"]) | .id] | sort) == ($others | sort)
' handoff >/dev/null || fail 'audit does not match the handoff'
preview 0 '' --defaults
[[ $(grep -c ' · skip · ' out) == 21 && $(grep -c ' · would install · ' out) == 8 ]] ||
    fail 'default handoff counts'
sed -n 's/.*(\([a-z0-9-]*\)) · would install · .*/\1/p' out >proposals
diff -u <(jq -r '.[]' <<<"$missing") proposals || fail 'default handoff identities'
grep -Eq 'qalc\).*dnf qalculate · fedora or updates' out &&
    grep -Eq 'shellcheck\).*dnf ShellCheck · fedora or updates' out &&
    grep -Eq 'krokiet\).*skip.*data-bin/linux_krokiet_x86_64.*different-source' out ||
    fail 'handoff source descriptions'
cp out first
cp home/calls probes
preview 0 '["angular-cli"]' --defaults
cmp first out && cmp probes home/calls || fail 'unstable preview'
preview 0 "$others"
[[ $(grep -c ' · skip · .*different-source' out) == 7 && $(grep -c '^[^ ]' out) == 7 ]] ||
    fail 'expected seven existing copies'
[[ $(fixture_state) == "$before" ]] || fail 'preview changed files'

# Change the local inventories to exercise cases outside the historical snapshot.
mv data/bin/linux_krokiet_x86_64 saved-binary
preview 0 '["czkawka","krokiet"]'
grep -Eq 'would install · cargo krokiet --locked' out &&
    grep -Fq 'GitHub binary qarmin/czkawka linux_krokiet_x86_64 → data-bin/linux_krokiet_x86_64' out &&
    ! grep -q 'com.github.qarmin.czkawka' out || fail 'Krokiet source roles'
deploy_flatpak user com.github.qarmin.czkawka
preview 1 '["krokiet"]'
grep -Eq 'skip.*review.*legacy.*migration' out &&
    ! grep -q 'Conditional fallback' out || fail 'legacy GTK requires migration review'
mv user/app legacy-user
ln -s absent data/bin/linux_krokiet_x86_64
preview 1 '["krokiet","micro"]'
grep -Eq 'skip.*review.*dangling symlink.*broken' out &&
    grep -Eq 'micro\).*would install' out || fail 'broken copy'
mv data saved-data
preview 1 '["krokiet","joplin"]'
grep -Eq 'krokiet\).*review' out && grep -Eq 'joplin\).*skip.*review' out &&
    grep -q 'data mount unavailable' out || fail 'mount unavailable'
preview 0 '["micro"]'
mv saved-data data
: >origins
preview 1 '["discord","qalc"]'
grep -Eq 'discord\).*skip.*review.*unverified' out && grep -q 'installed RPM origin unknown' out &&
    grep -Eq 'qalc\).*would install' out || fail 'unverified RPM'

# Use the real advisory lock with a private home and real, changing audit results.
mv bin/flock disabled-flock
ln -s "$(command -v flock)" bin/flock
cp small.json "$catalog"
mv system/app handoff-system
preview 0 '' --defaults
deploy_flatpak system org.demo.Test

apply_selection() {
    local root="$work/home/cargo root"
    env -i CARGO_INSTALL_ROOT="$root" PATH="$work/bin" HOME="$work/home" \
        FLATPAK_SYSTEM_DIR="$work/system" FLATPAK_USER_DIR="$work/user" \
        "${manager_env[@]}" \
        bash -c 'echo $$ >"home/pid"; exec bash project/scripts/app-installer.sh --apply "$@"' bash "$@"
}

apply_check() {
    local expected=$1 input=$2 actual=0
    shift 2
    : >home/calls
    apply_selection "$@" <<<"$input" >out 2>err || actual=$?
    [[ ! -e home/unsafe ]] || fail 'unexpected command during apply'
    (( actual == expected )) || fail "apply expected $expected, got $actual"
    if (( actual == 2 )); then [[ -s err ]] || fail 'missing fatal diagnostic'; fi
}

apply_check 0 '' --defaults
grep -Eq '^Renamed .*skip.*org.demo.Test' out || fail 'stale preview'
apply_check 1 '["krokiet","demo"]'
grep -Eq '^Second .*blocked.*flatpak' out && grep -Eq '^Renamed .*skip' out || fail 'independent checks'

mv project/scripts/app-audit.sh project/scripts/real-audit.sh
cat >project/scripts/app-audit.sh <<'SH'
echo audit >>"$HOME/calls"
case $(<../mode) in
    race)
        count=$(<../count)
        echo $((count + 1)) >../count
        if (( count == 3 )); then cp ../bin/forbidden "$HOME/competing"; fi ;;
    hold) echo ready >../ready; read -r -t 8 <../gate || exit 2 ;;
    fatal) [[ ! -f ../once ]] || exit 2; : >../once ;;
    cancel) kill -TERM "$(<"$HOME/pid")" ;;
    change) printf '%s\n' "$(<../change)" >apps.json ;;
esac
exec bash scripts/real-audit.sh "$@"
SH
echo fatal >mode
apply_check 2 '["demo","krokiet"]'
grep -Eq '^Renamed .*skip' out && grep -Eq '^Second .*unprocessed' out ||
    fail 'partial run summary'
echo cancel >mode
apply_check 2 '["demo","krokiet"]'
[[ $(grep -c 'unprocessed' out) == 2 ]] && grep -q 'cancel' err || fail 'cancellation'
echo change >mode
jq '.apps[0].fallbacks = [{"type":"cargo","package":"new"}]' small.json >change
apply_check 2 '' --defaults
grep -q 'catalog changed' err || fail 'changed fallback'
cp small.json "$catalog"
echo hold >mode
mkfifo gate
exec 7<>gate
apply_selection --defaults >held.out 2>held.err &
first_run=$!
for ((i=0; i<200; i++)); do
    [[ ! -s ready ]] || break
    sleep 0.02
done
[[ -s ready ]] || fail 'first run did not start'
apply_check 2 '' --defaults
[[ ! -s home/calls ]] && grep -q 'lock' err || fail 'overlapping audits'
echo resume >&7
wait "$first_run" || fail 'first run failed'
exec 7>&-
echo normal >mode
apply_check 0 '' --defaults

# Only the fake Cargo command can write under this private installation root.
mv bin/cargo disabled-cargo
mv bin/sha256sum disabled-sha
ln -s "$(command -v sha256sum)" bin/sha256sum
cat >bin/cargo <<'SH'
#!/bin/bash
set -eu
root="$HOME/cargo root"
if [[ $# != 6 || $1 != install || $2 != --locked || $3 != --root || $4 != "$root" ||
      $5 != --message-format=json ]]; then
    echo "$*" >>"$HOME/unsafe"
    exit 2
fi
crate=$6
echo "cargo $crate" >>"$HOME/calls"
case $crate in
    bottom) bin=btm ;;
    krokiet) bin=krokiet ;;
    first|second|third) bin=$crate ;;
    *) echo "$*" >>"$HOME/unsafe"; exit 2 ;;
esac
mode=$(<"$HOME/cargo-mode")
case $mode in
    ordered) if [[ $crate != third ]]; then mode=build; fi ;;
    wrong) crate=third; bin=third ;;
    stale) bin=old-btm ;;
    unchecked) echo 'bad' >"$root/.crates2.json"; mode=build ;;
    appeared) cp "$HOME/../bin/forbidden" "$HOME/competing"; mode=build ;;
esac
case $mode in
    unknown) exit 101 ;;
    cancelled) exit 130 ;;
    signal) kill -TERM "$(<"$HOME/pid")"; exit 101 ;;
    corrupt) echo 'not a Cargo message'; exit 101 ;;
    build|residue|record|interrupted|ambiguous)
        echo '{"reason":"compiler-message","message":{"level":"error","code":{"code":"E0308"}}}'
        echo '{"reason":"build-finished","success":false}'
        case $mode in
            residue) echo partial >"$root/bin/.partial" ;;
            record) echo changed >>"$root/.crates.toml" ;;
            interrupted) exit 130 ;;
            ambiguous) echo '{"reason":"build-finished","success":true}' ;;
        esac
        exit 101 ;;
esac
if [[ $mode != stale && ( -e $root/bin/$bin || -L $root/bin/$bin ) ]]; then
    echo 'binary already exists' >&2
    exit 101
fi
if [[ $mode == empty ]]; then exit 0; fi
jq --arg crate "$crate" --arg bin "$bin" \
    '.installs["\($crate) 1.0.0 (registry+https://github.com/rust-lang/crates.io-index)"] = {bins:[$bin]}' \
    "$root/.crates2.json" >"$HOME/new-records"
cat "$HOME/new-records" >"$root/.crates2.json"
if [[ $mode != broken && $mode != stale ]]; then
    cp "$HOME/../bin/forbidden" "$root/bin/$bin"
fi
if [[ $mode == contradictory ]]; then
    echo '{"reason":"build-finished","success":false}'
else
    echo '{"reason":"build-finished","success":true}'
fi
SH
chmod +x bin/cargo
ln -s "$(command -v cp)" bin/cp
root="$work/home/cargo root"
mkdir -p "$root/bin"
echo '{"installs":{}}' >"$root/.crates2.json"
echo success >home/cargo-mode
jq '.apps |= map(select(.id=="bottom" or .id=="krokiet" or .id=="anydesk"))' full.json >"$catalog"
mv data/bin/linux_krokiet_x86_64 dangling
mv system/app second-system
apply_check 1 '["anydesk","bottom","czkawka","krokiet"]'
grep -Eq '^AnyDesk .*blocked' out && grep -Eq '^Bottom .*installed.*cargo bottom.*bin/btm' out &&
    grep -Eq '^Krokiet .*installed.*cargo krokiet' out || fail 'Cargo identities'
[[ $(grep -E '^(audit|cargo )' home/calls) == $'audit\naudit\ncargo bottom\naudit\naudit\ncargo krokiet\naudit' ]] ||
    fail 'fresh audit before and after each Cargo attempt'
apply_check 0 '["bottom","krokiet"]'
[[ $(grep -c ' · skip · ' out) == 2 ]] && ! grep -q '^cargo ' home/calls || fail 'Cargo rerun'
mv "$root/bin/btm" "$root/bin/other"
mv "$root/bin/krokiet" saved-krokiet
echo '{"installs":{}}' >"$root/.crates2.json"
for mode in empty broken; do
    echo "$mode" >home/cargo-mode
    apply_check 1 '["bottom"]'
    grep -Eq '^Bottom .*review' out || fail 'command success without verification'
done
grep -q 'missing executable' out || fail 'missing recorded executable'
echo '{"installs":{}}' >"$root/.crates2.json"
echo unrelated >"$root/bin/btm"
apply_check 1 '["bottom"]'
[[ $(<"$root/bin/btm") == unrelated && $(grep -c '^audit' home/calls) == 2 ]] ||
    fail 'unrelated executable collision'
mv "$root/bin/btm" "$root/bin/old-btm"
chmod +x "$root/bin/old-btm"
for mode in unknown corrupt ambiguous residue record; do
    echo "$mode" >home/cargo-mode
    apply_check 1 '["bottom"]'
    grep -Eq '^Bottom .*review.*confirmed missing' out && [[ $(grep -c '^audit' home/calls) == 2 ]] ||
        fail "inconclusive failure: $mode"
    if [[ $mode == record || $mode == residue ]]; then
        grep -q 'installation files changed' out || fail 'unexplained Cargo residue'
    fi
done
[[ -s $root/bin/.partial && -s $root/.crates.toml ]] || fail 'residue was removed'
echo build >home/cargo-mode
apply_check 1 '["bottom"]'
grep -Eq '^Bottom .*failed.*clean.*no .*remaining' out || fail 'clean failure exhausted'
for mode in cancelled signal interrupted; do
    echo "$mode" >home/cargo-mode
    apply_check 2 '["bottom","krokiet"]'
    grep -Eq '^Bottom .*review' out && grep -Eq '^Krokiet .*unprocessed' out &&
        [[ $(grep -c '^audit' home/calls) == 2 ]] || fail "cancellation: $mode"
done

deploy_flatpak user com.github.qarmin.czkawka
apply_check 1 '["krokiet"]'
grep -q 'migration review' out && ! grep -q '^cargo ' home/calls || fail 'GTK suppresses apply'
mv user/app second-legacy

# A renamed app with two fallback methods, a file and a forbidden crate.
cat >"$catalog" <<'JSON'
{"apps":[{"id":"demo","name":"Demo","default":true,
  "preferred":{"type":"cargo","package":"first"},
  "fallbacks":[{"type":"cargo","package":"second"},{"type":"cargo","package":"third"}],
  "alternatives":[{"type":"cargo","package":"evidence"},{"type":"file","root":"home","path":"competing"}]}]}
JSON
echo ordered >home/cargo-mode
apply_check 0 '' --defaults
expected=$'audit\ncargo first\naudit\naudit\ncargo second\naudit\naudit\ncargo third\naudit'
[[ $(<home/calls) == "$expected" ]] || fail 'method and audit order'
[[ $(grep -c '^Demo ' out) == 1 && $(grep -c 'clean build failure' out) == 2 ]] &&
    grep -Eq '^Demo .*installed.*cargo third.*different-source' out || fail 'verified fallback'
apply_check 0 '' --defaults
[[ $(<home/calls) == audit ]] && grep -Eq 'skip.*cargo third' out || fail 'fallback rerun'
mv "$root/bin/third" saved-third
echo '{"installs":{}}' >"$root/.crates2.json"
echo build >home/cargo-mode
apply_check 1 '' --defaults
[[ $(<home/calls) == "$expected" ]] && grep -Eq '^Demo .*failed.*no .*remaining' out ||
    fail 'ordered exhaustion'
for mode in empty unknown corrupt ambiguous record residue wrong appeared unchecked stale contradictory; do
    echo "$mode" >home/cargo-mode
    apply_check 1 '' --defaults
    [[ $(<home/calls) == $'audit\ncargo first\naudit' ]] && grep -Eq '^Demo .*review' out ||
        fail "unjustified retry: $mode"
    echo '{"installs":{}}' >"$root/.crates2.json"
    if [[ -e home/competing ]]; then mv home/competing saved-competing; fi
    if [[ -e $root/bin/first ]]; then mv "$root/bin/first" saved-first; fi
done
mv bin/cargo absent-cargo
apply_check 1 '' --defaults
[[ $(<home/calls) == audit ]] && grep -q 'blocked' out || fail 'missing manager triggered retry'
mv absent-cargo bin/cargo
echo race >mode
echo 1 >count
echo build >home/cargo-mode
apply_check 1 '' --defaults
[[ $(<home/calls) == $'audit\ncargo first\naudit\naudit' ]] && grep -q 'home/competing' out ||
    fail 'new copy appeared between attempts'

# Only this fake HTTPS client is reachable from the disposable checkout.
echo normal >mode
mv bin/curl disabled-curl
mv bin/mktemp disabled-mktemp
for tool in mktemp rm rmdir chmod ln mv; do
    ln -s "$(command -v "$tool")" "bin/$tool"
done
cat >bin/curl <<'SH'
#!/bin/bash
set -eu
work=${HOME%/*}
base="https://api.github.com/repos/$(<"$work/repository")/releases"
case ${!#} in
    "$base/latest") name=latest; accept=application/vnd.github+json ;;
    "$base/assets/421") name=asset; accept=application/octet-stream ;;
    *) echo "$*" >>"$HOME/unsafe"; exit 2 ;;
esac
echo "fetch $name" >>"$HOME/calls"
[[ $# == 16 && $* == "-q --fail --silent --show-error --location --proto =https --proto-redir =https --header Accept: $accept --write-out %{response_code} --output "* &&
    $(stat -Lc %a -- "${15%/*}") == 700 ]] ||
    { echo "$*" >>"$HOME/unsafe"; exit 2; }
cat "$work/$name" >"${15}"
if [[ $name == asset ]]; then
    case $(<"$work/http-mode") in
        downgrade) exit 1 ;;
        certificate) exit 60 ;;
        redirect) printf 302; exit 0 ;;
        partial) printf 206; exit 0 ;;
        cancel) kill -TERM "$(<"$HOME/pid")" ;;
        appeared) cp "$work/bin/forbidden" "$HOME/another" ;;
        rpm-appeared) printf 'Example\tExample-1-2.x86_64\n' >>"$work/rpms" ;;
        moved) mv "$HOME/tools" "$HOME/moved"; ln -s elsewhere "$HOME/tools" ;;
        symlink) ln -s elsewhere "$HOME/tools/demo.AppImage" ;;
        unmount) : >"$HOME/unmounted" ;;
        change) printf '%s\n' "$(<"$work/change")" >apps.json ;;
    esac
fi
printf 200
SH
chmod +x bin/curl

release_fixture() {
    local digest
    digest=$(sha256sum <asset)
    jq -n --arg name "$1" --arg sha "${digest%% *}" '{
        draft:false, prerelease:false, published_at:"2026-12-01T12:00:00Z", tag_name:"v2.1",
        assets:[{name:$name, id:421, state:"uploaded", digest:("sha256:" + $sha),
                 browser_download_url:"https://ignored.invalid/ignored"}]
    }' >latest
}

jq '.apps |= map(select(.id=="krokiet"))' full.json >"$catalog"
echo qarmin/czkawka >repository
echo normal >http-mode
cp bin/forbidden asset
release_fixture linux_krokiet_x86_64
cp latest valid-release
target=data/bin/linux_krokiet_x86_64
for mutation in '.draft=true' '.prerelease=true' 'del(.prerelease)' '.published_at=null' \
    '.published_at="bad"' 'del(.tag_name)' '.assets=[]' '.assets+=.assets' \
    '.assets[0].name |= ascii_upcase' '.assets[0].state="new"' '.assets[0].id=-1' \
    '.assets[0].id=0' '.assets[0].id="421"' '.assets[0].id=1.5' \
    'del(.assets[0].digest)' '.assets[0].digest="sha256:bad"' '., .'; do
    jq "$mutation" valid-release >latest
    apply_check 1 '' --defaults
    [[ $(grep '^fetch' home/calls) == 'fetch latest' && ! -e $target ]] ||
        fail "untrusted release: $mutation"
done
cp valid-release latest
echo corrupted >asset
apply_check 1 '' --defaults
[[ $(grep -c '^fetch' home/calls) == 2 && ! -e $target ]] && grep -q 'SHA-256' out ||
    fail 'published corrupt binary'
cp bin/forbidden asset
apply_check 0 '["czkawka","krokiet"]'
[[ $(grep -E '^(cargo |audit|fetch )' home/calls) == $'audit\ncargo krokiet\naudit\naudit\nfetch latest\nfetch asset\naudit\naudit' ]] ||
    fail 'Krokiet call order'
cmp asset "$target" && [[ -x $target && ! -L $target ]] &&
    grep -q 'v2.1.*421.*SHA-256' out && grep -Eq '^Krokiet .*installed.*linux_krokiet_x86_64.*different-source' out ||
    fail 'verified Krokiet fallback'
apply_check 0 '' --defaults
! grep -Eq '^(cargo |fetch )' home/calls || fail 'existing Krokiet triggered an attempt'

no_stage() {
    [[ -z $(find data home opt -name '.app-installer.*' -print -quit) ]] || fail 'staging leak'
}

no_stage
mv "$target" saved-target
echo unmount >http-mode
apply_check 1 '' --defaults
[[ ! -e $target ]] && grep -q 'data mount unavailable' out || fail 'lost mount'
no_stage
apply_check 1 '' --defaults
! grep -Eq '^(cargo |fetch )' home/calls || fail 'unmounted root caused network access'
mv home/unmounted saved-unmounted

# A preferred download retains the offline audit's uncertainty even after
# successful digest verification. It must never invoke a later fallback.
cat >"$catalog" <<'JSON'
{"apps":[{"id":"demo","name":"Demo","default":true,
  "preferred":{"type":"download","provider":"github","format":"appimage",
      "asset":"Demo.AppImage","repository":"test/other","root":"home","path":"tools/demo.AppImage"},
  "fallbacks":[{"type":"download","provider":"github","format":"binary",
      "asset":"Ignored","repository":"test/fallback","root":"home","path":"other"}],
  "alternatives":[{"type":"file","root":"home","path":"another"}]}]}
JSON
cp "$catalog" appimage.json
echo test/other >repository
release_fixture Demo.AppImage
mkdir home/elsewhere
ln -s elsewhere home/tools
apply_check 1 '' --defaults
! grep -q '^fetch ' home/calls || fail 'symlinked parent'
mv home/tools saved-link
mkdir home/tools
target=home/tools/demo.AppImage
for mode in downgrade certificate redirect partial cancel change appeared symlink moved; do
    echo "$mode" >http-mode
    case $mode in
        cancel|change) apply_check 2 '' --defaults ;;
        *) apply_check 1 '' --defaults ;;
    esac
    no_stage
    [[ $(grep -c '^fetch' home/calls) == 2 && ! -e $target ]] || fail "publication after $mode"
    if [[ $mode == appeared ]]; then mv home/another saved-another; fi
    if [[ $mode == symlink ]]; then
        [[ -L $target ]] || fail 'replaced dangling symlink'
        mv "$target" saved-symlink
    fi
    if [[ $mode == moved ]]; then
        [[ ! -e home/moved/demo.AppImage && ! -e home/elsewhere/demo.AppImage ]] ||
            fail 'published through a moved directory'
        mv home/tools saved-redirect
        mv home/moved home/tools
    fi
    cp appimage.json "$catalog"
done
echo normal >http-mode
mv bin/chmod disabled-chmod
apply_check 1 '' --defaults
! grep -q '^fetch' home/calls || fail 'download started without publication prerequisites'
mv disabled-chmod bin/chmod

# Race the actual no-replace operation after all earlier path checks.
mv bin/ln bin/real-ln
cat >bin/ln <<'SH'
#!/bin/bash
echo occupied >"${!#}"
exec "$HOME/../bin/real-ln" "$@"
SH
chmod +x bin/ln
apply_check 1 '' --defaults
[[ $(<"$target") == occupied ]] || fail 'overwrote a competing file'
no_stage
mv "$target" saved-occupied
mv bin/real-ln bin/ln
apply_check 1 '' --defaults
cmp asset "$target" && [[ $(stat -c %a "$target") == 755 ]] &&
    grep -q 'Verified executable' out && grep -q 'download origin unverified' out ||
    fail 'preferred AppImage origin or permissions'
no_stage
apply_check 1 '' --defaults
! grep -q '^fetch' home/calls || fail 'existing AppImage fetched again'

# Every archive has a valid outer digest. The installer must inspect even
# siblings of the chosen executable without extracting or running them.
cat >"$catalog" <<'JSON'
{"apps":[{"id":"bundle","name":"Bundle","default":true,
  "preferred":{"type":"download","provider":"github","format":"archive",
      "asset":"app.tar.gz","repository":"test/other","root":"opt","path":"bin/app tool"},
  "alternatives":[]}]}
JSON
mkdir -p opt/bin
target='opt/bin/app tool'
mv bin/python3 blocked-python
preview 1 '' --defaults
grep -Eq 'blocked.*missing python3' out || fail 'missing archive tool'
apply_check 1 '' --defaults
! grep -q '^fetch' home/calls || fail 'missing archive tool triggered download'
ln -s "$(command -v python3)" bin/archive-reader
cat >bin/python3 <<'SH'
#!/bin/bash
echo extract >>"$HOME/calls"
"$HOME/../bin/archive-reader" "$@" || exit 1
if [[ -e $HOME/race ]]; then echo occupied >"$HOME/../opt/bin/app tool"; fi
SH
chmod +x bin/python3
python3 -ISB - <<'PY'
import io
import stat
import tarfile
import zipfile
from pathlib import Path

payload = Path("bin/forbidden").read_bytes()
for case, sibling, kind in [
    ("good", "package/setup.sh", tarfile.REGTYPE),
    ("missing", "package/other", tarfile.REGTYPE),
    ("ambiguous", "second/app tool", tarfile.REGTYPE),
    ("duplicate", "package/./app tool", tarfile.REGTYPE),
    ("absolute", "/tmp/member", tarfile.REGTYPE),
    ("traversal", "package/../file", tarfile.REGTYPE),
    ("link", "package/file", tarfile.SYMTYPE),
    ("hardlink", "package/file", tarfile.LNKTYPE),
    ("pipe", "other", tarfile.FIFOTYPE),
]:
    with tarfile.open(case + ".tar.gz", "w:gz") as bundle:
        if case != "missing":
            executable = tarfile.TarInfo("package/app tool")
            executable.size = len(payload)
            bundle.addfile(executable, io.BytesIO(payload))
        other = tarfile.TarInfo(sibling)
        other.type = kind
        if other.isreg():
            other.size = len(payload)
        else:
            other.linkname = "package/app tool"
        bundle.addfile(other, io.BytesIO(payload))
for case in ["good", "link"]:
    with zipfile.ZipFile(case + ".zip", "w") as bundle:
        bundle.mkdir("package/")
        bundle.writestr("package/app tool", payload)
        if case == "link":
            link = zipfile.ZipInfo("symlink")
            link.external_attr = stat.S_IFLNK << 16
            bundle.writestr(link, "package/app tool")
PY
cp good.tar.gz asset
release_fixture app.tar.gz
printf 'unexpected bytes' >>asset
apply_check 1 '' --defaults
[[ ! -e $target ]] && ! grep -q '^extract' home/calls || fail 'extracted unverified bytes'
no_stage
cp good.tar.gz asset
: >home/race
apply_check 1 '' --defaults
[[ $(<"$target") == occupied ]] && grep -q 'evidence changed' out ||
    fail 'destination appeared during extraction'
no_stage
mv "$target" saved-archive-race
mv home/race saved-marker
for archive in missing ambiguous duplicate absolute traversal link hardlink pipe; do
    cp "$archive.tar.gz" asset
    release_fixture app.tar.gz
    apply_check 1 '' --defaults
    grep -q 'SHA-256 verified' out && grep -q 'unsafe or invalid archive' out &&
        [[ ! -e $target ]] || fail "accepted $archive archive"
    no_stage
done
for archive in good.tar.gz link.zip good.zip; do
    cp "$archive" asset
    name=app.${archive#*.}
    jq --arg name "$name" '.apps[0].preferred.asset=$name' "$catalog" >updated
    mv updated "$catalog"
    release_fixture "$name"
    apply_check 1 '' --defaults
    no_stage
    if [[ $archive == link.zip ]]; then
        [[ ! -e $target ]] && grep -q 'unsafe or invalid archive' out || fail 'ZIP symlink'
        continue
    fi
    cmp bin/forbidden "$target" && [[ -x $target && ! -e opt/bin/setup.sh && ! -e opt/bin/package ]] &&
        grep -q 'download origin unverified' out || fail "archive contents: $archive"
    mv "$target" "saved-$archive"
done

# DNF5 and sudo are both fixtures. The only real RPM inventory belongs to
# this disposable project, including the records the audit reads after apply.
mv bin/python3 archive-python
ln -s "$(command -v python3)" bin/python3
mv bin/dnf5 blocked-dnf5
mv bin/sudo blocked-sudo
cat >bin/dnf5 <<'SH'
#!/bin/bash
set -eu
echo "config $*" >>"$HOME/calls"
[[ $* == '--no-plugins --cacheonly --dump-repo-config='* ]] ||
    { echo "$*" >>"$HOME/unsafe"; exit 2; }
cat "$HOME/config"
IFS=, read -ra requested <<<"${3#*=}"
for repo in "${requested[@]}"; do
    if [[ -f $HOME/$repo.config ]]; then cat "$HOME/$repo.config"; fi
done
SH
cat >bin/sudo <<'SH'
#!/bin/bash
set -eu
echo "resolve $*" >>"$HOME/calls"
[[ $* == 'LC_ALL=C DNF5_FORCE_INTERACTIVE=1 DNF5_FORCE_COLUMNS=512 dnf5 --no-plugins --quiet '* ]] ||
    { echo "$*" >>"$HOME/unsafe"; exit 2; }
package=${!#}
repo=$(<"$HOME/repo")
if [[ $repo == auto ]]; then
    for arg in "$@"; do
        if [[ $arg == --from-repo=* ]]; then repo=${arg#*=}; repo=${repo%%,*}; fi
    done
fi
mode=$(<"$HOME/transaction")
if [[ $package == file://* ]]; then
    file=$(<"$HOME/sealed")
    sha=$(sha256sum <"$file")
    [[ $package == "file://$file?${sha%% *}.rpm" && $(<"$file") == 'verified RPM' ]] ||
        { echo 'wrong RPM' >>"$HOME/unsafe"; exit 2; }
    package=Example
    repo=@commandline
fi
dependency=updates
case $mode in
    substitute) package=provider ;;
    wrongcase) package=${package,,} ;;
    outside) repo=outside ;;
    dependency) dependency=outside ;;
    cross-family) dependency=rpmfusion-nonfree ;;
    same-family) dependency=rpmfusion-free ;;
    appeared) printf 'ShellCheck\tShellCheck-1-2.x86_64\n' >>"$HOME/../rpms" ;;
    rpm-race) printf 'Example\tExample-1-2.x86_64\n' >>"$HOME/../rpms" ;;
    fedora-target) repo=fedora ;;
    local-dependency) dependency=@commandline ;;
    changed) : >"$HOME/config" ;;
    cancel) kill -TERM "$(<"$HOME/pid")" ;;
    key) printf 'Import key? [y/N]: '; read -r reply && echo key >>"$HOME/unsafe"; exit 1 ;;
    interrupt) exit 130 ;;
    deny) exit 1 ;;
esac
printf 'Package     Arch   Version Repository   Size\nInstalling:\n %s x86_64 0:1-2 %s 1.0 MiB\n' "$package" "$repo"
echo 'Installing dependencies:'
echo " library noarch 1:2-3 $dependency 25.3 KiB"
case $mode in
    remove|upgrade|downgrade) echo "$mode:"; echo ' data noarch 0:2-3 fedora 42.2 KiB' ;;
esac
printf '\nTransaction Summary:\n Installing:  2 packages\n\n\033[?25hIs this ok [y/N]: ' >&2
read -r reply && [[ $reply == y ]] || exit 1
echo "commit $package" >>"$HOME/calls"
if read -r extra; then echo "extra approval" >>"$HOME/unsafe"; exit 2; fi
case $mode in
    failed) exit 1 ;;
    wrong-origin) repo=outside ;;
    empty) exit 0 ;;
esac
build=$package-1-2.x86_64
if [[ $mode == wrong-build ]]; then build=$package-2-2.x86_64; fi
printf '%s\t%s\n' "$package" "$build" >>"$HOME/../rpms"
printf '"%s" = {from_repo = "%s"}\n' "$build" "$repo" >>"$HOME/../origins"
if [[ $mode == with-library ]]; then
    printf 'library\tlibrary-1:2-3.noarch\n' >>"$HOME/../rpms"
    echo '"library-1:2-3.noarch" = {from_repo = "updates"}' >>"$HOME/../origins"
fi
if [[ $mode == partial ]]; then exit 1; fi
SH
chmod +x bin/dnf5 bin/sudo
repo_config() {
    printf '======== "%s" repository configuration: ========\n' "$1"
    printf 'baseurl = %s\nmetalink = %s\nmirrorlist\n' "${3:-}" "$2"
    printf 'enabled = 1\ngpgcheck = 1\npkg_gpgcheck = 1\nsslverify = 1\n'
}
{
    repo_config fedora 'https://mirrors.fedoraproject.org/metalink?repo=fedora-45&arch=x86_64'
    repo_config updates 'https://mirrors.fedoraproject.org/metalink?repo=updates-released-f45&arch=x86_64'
} >fedora-config
cp fedora-config home/config
reset_rpms() {
    : >rpms
    printf 'version = "1.0"\n\n[nevras]\n' >origins
    echo normal >home/transaction
    echo updates >home/repo
}
reset_rpms
jq '.apps |= map(select(.id | IN("qalc","shellcheck","jdk-latest","keepassxc")))' full.json >"$catalog"
apply_check 0 '["qalc","shellcheck"]'
[[ $(grep '^commit' home/calls) == $'commit qalculate\ncommit ShellCheck' ]] &&
    grep -Eq '^Qalculate! CLI .*installed.*qalculate.*updates' out || fail 'Fedora targets'
options='--setopt=color=never --setopt=assumeyes=0 --setopt=defaultyes=0 --setopt=tsflags= --setopt=*.gpgkey= --setopt=*.auto_import_local_keys=0 --setopt=*.pkg_gpgcheck=1 --setopt=*.sslverify=1 --setopt=*.skip_if_unavailable=0'
dnf_request='resolve LC_ALL=C DNF5_FORCE_INTERACTIVE=1 DNF5_FORCE_COLUMNS=512 dnf5 --no-plugins --quiet'
fedora_request="$dnf_request --repo=fedora,updates $options install --no-allow-downgrade --"
[[ $(grep '^resolve' home/calls) == "$fedora_request qalculate"$'\n'"$fedora_request ShellCheck" ]] ||
    fail 'unrestricted Fedora transaction'
apply_check 0 '["qalc","shellcheck"]'
! grep -Eq '^(config|resolve|commit)' home/calls || fail 'RPM rerun'
reset_rpms
echo fedora >home/repo
apply_check 0 '["keepassxc","jdk-latest"]'
[[ $(grep '^resolve' home/calls) == "$fedora_request keepassxc"$'\n'"$fedora_request java-latest-openjdk-jmods" ]] ||
    fail 'host KeePassXC or JMODs'
reset_rpms
printf 'java-latest-openjdk-devel\tjava-latest-openjdk-devel-1-2.x86_64\n' >rpms
apply_check 0 '["jdk-latest"]'
[[ $(grep '^resolve' home/calls) == "$fedora_request java-latest-openjdk-jmods" ]] ||
    fail 'JMODs with development tools'
printf 'qalculate\tqalculate-1-2.x86_64\n' >>rpms
echo '"qalculate-1-2.x86_64" = {from_repo = "outside"}' >>origins
apply_check 0 '["jdk-latest","qalc"]'
! grep -Eq '^(config|resolve|commit)' home/calls && grep -Eq 'skip.*qalculate.*outside' out ||
    fail 'JMODs or name-only match'
reset_rpms
mv bin/sudo absent-sudo
preview 1 '["qalc"]'
grep -q 'blocked · missing sudo' out || fail 'missing sudo in preview'
apply_check 1 '["qalc"]'
! grep -q '^config' home/calls || fail 'missing sudo triggered DNF'
mv absent-sudo bin/sudo
for change in '/"updates"/,$d' 's/enabled = 1/enabled = 0/' 's/^gpgcheck = 1/gpgcheck = 0/' \
    's/pkg_gpgcheck = 1/pkg_gpgcheck = 0/' 's/sslverify = 1/sslverify = 0/' \
    's/fedoraproject.org/fake.invalid/' 's|^baseurl = $|baseurl = https://fake.invalid|'; do
    sed "$change" fedora-config >home/config
    apply_check 1 '["qalc"]'
    ! grep -q '^resolve' home/calls || fail "accepted repo configuration $change"
done
for mode in substitute wrongcase outside dependency deny remove upgrade downgrade key appeared changed cancel interrupt; do
    reset_rpms
    cp fedora-config home/config
    echo "$mode" >home/transaction
    if [[ $mode == cancel || $mode == interrupt ]]; then
        apply_check 2 '["shellcheck","qalc"]'
        grep -q 'qalc).*unprocessed' out || fail "continued after $mode"
    else
        apply_check 1 '["shellcheck"]'
        grep -q 'blocked' out || fail "missing blocked outcome for $mode"
    fi
    [[ $(grep '^resolve' home/calls) == "$fedora_request ShellCheck" ]] &&
        ! grep -q '^commit' home/calls || fail "unsafe DNF approval or retry for $mode"
done
for mode in failed empty wrong-origin wrong-build; do
    reset_rpms
    echo "$mode" >home/transaction
    apply_check 1 '["shellcheck"]'
    [[ $(grep '^commit' home/calls) == 'commit ShellCheck' ]] &&
        grep -Eq 'shellcheck\).*review' out || fail "unverified transaction $mode"
done
reset_rpms
jq '.apps |= map(select(.id | IN("pipewire-codec-aptx","discord","glow","vscode","antigravity","chatgpt")))' full.json >"$catalog"
for family in free nonfree; do
    repo_config "rpmfusion-$family" "https://mirrors.rpmfusion.org/metalink?repo=$family-fedora-45&arch=x86_64" >"home/rpmfusion-$family.config"
    repo_config "rpmfusion-$family-updates" "https://mirrors.rpmfusion.org/metalink?repo=$family-fedora-updates-released-45&arch=x86_64" >"home/rpmfusion-$family-updates.config"
done
repo_config charm '' 'https://repo.charm.sh/yum/' >home/charm.config
repo_config code '' 'https://packages.microsoft.com/yumrepos/vscode' >home/code.config
repo_config openai-chatgpt '' 'https://persistent.oaistatic.com/codex-app-prod/linux/rpm/x86_64' >home/openai-chatgpt.config
repo_config antigravity-rpm '' 'https://us-central1-yum.pkg.dev/projects/antigravity-auto-updater-dev/antigravity-rpm' >home/antigravity-rpm.config
restricted_request() {
    echo "$dnf_request --repo=fedora,updates,$1 $options install --no-allow-downgrade --from-repo=$1 -- $2"
}
free=rpmfusion-free,rpmfusion-free-updates
nonfree=rpmfusion-nonfree,rpmfusion-nonfree-updates
echo auto >home/repo
apply_check 0 '["pipewire-codec-aptx","discord","glow","vscode","chatgpt","antigravity"]'
{
    restricted_request "$free" pipewire-codec-aptx
    restricted_request "$nonfree" discord
    restricted_request charm glow
    restricted_request code code
    restricted_request openai-chatgpt chatgpt
    restricted_request antigravity-rpm antigravity
} >requests
diff -u requests <(grep '^resolve' home/calls) || fail 'repository selection or dependency scope'
[[ $(grep -c '^commit' home/calls) == 6 ]] || fail 'separate transactions'
reset_rpms
echo rpmfusion-free-updates >home/repo
echo same-family >home/transaction
apply_check 0 '["pipewire-codec-aptx"]'
grep -q 'installed.*rpmfusion-free-updates' out || fail 'matching free updates'
echo rpmfusion-nonfree-updates >home/repo
echo normal >home/transaction
apply_check 0 '["discord"]'
grep -q 'installed.*rpmfusion-nonfree-updates' out || fail 'matching nonfree updates'
reset_rpms
for repo in rpmfusion-nonfree rpmfusion-nonfree-updates updates; do
    echo "$repo" >home/repo
    apply_check 1 '["pipewire-codec-aptx"]'
    [[ $(grep '^resolve' home/calls) == "$(restricted_request "$free" pipewire-codec-aptx)" ]] &&
        ! grep -q '^commit' home/calls || fail "wrong Fusion target $repo"
done
echo rpmfusion-free >home/repo
echo cross-family >home/transaction
apply_check 1 '["pipewire-codec-aptx"]'
! grep -q '^commit' home/calls || fail 'cross-family dependency'
echo normal >home/transaction
echo charm >home/repo
apply_check 1 '["vscode"]'
! grep -q '^commit' home/calls || fail 'vendor substitution'
echo code >home/repo
echo wrong-origin >home/transaction
apply_check 1 '["vscode"]'
grep -Eq 'review.*outside' out && [[ $(grep -c '^resolve' home/calls) == 1 ]] ||
    fail 'post-install vendor mismatch'
reset_rpms
sed -i 's/^gpgcheck = 1/gpgcheck = 0/' home/antigravity-rpm.config
sed -i 's/microsoft.com/fake.invalid/' home/code.config
sed -i 's/enabled = 1/enabled = 0/' home/charm.config
sed -i 's/nonfree-fedora/free-fedora/' home/rpmfusion-nonfree.config
sed -i 's|^baseurl = $|baseurl = https://fake.invalid|' home/rpmfusion-free-updates.config
apply_check 1 '["antigravity","vscode","glow","discord","pipewire-codec-aptx"]'
[[ $(grep -c 'blocked' out) == 5 ]] && ! grep -q '^resolve' home/calls || fail 'unsafe third-party repo'
jq '.apps |= [.[0]] | .apps[0].preferred.repo="someone/project"' "$catalog" >updated
mv updated "$catalog"
apply_check 1 '' --defaults
! grep -Eq '^(config|resolve|commit)' home/calls && grep -q 'blocked' out || fail 'unapproved COPR'

cat >"$catalog" <<'JSON'
{"apps":[{"id":"sample","name":"Sample","default":true,"alternatives":[],
  "preferred":{"type":"download","provider":"github","format":"rpm",
     "repository":"test/other","asset":"example.rpm","package":"Example"},
  "fallbacks":[{"type":"cargo","package":"second"}]}]}
JSON
echo test/other >repository
echo 'verified RPM' >asset
release_fixture example.rpm
reset_rpms
preview 1 '' --defaults
grep -q 'blocked · missing rpmkeys' out || fail 'missing RPM verifier'
apply_check 1 '' --defaults
! grep -Eq '^(fetch|resolve|cargo)' home/calls || fail 'missing RPM verifier triggered a transaction'
cat >bin/rpmkeys <<'SH'
#!/bin/bash
set -eu
echo "signature $*" >>"$HOME/calls"
[[ $# == 5 && $1 == --define && $2 == '_pkgverify_level all' && $3 == --checksig &&
    $4 == -- && $5 =~ ^/proc/[0-9]+/fd/[0-9]+$ && $(<"$5") == 'verified RPM' ]] ||
    { echo "$*" >>"$HOME/unsafe"; exit 2; }
echo "$5" >"$HOME/sealed"
if { echo tampered >>"$5"; } 2>/dev/null; then echo 'mutable RPM' >>"$HOME/unsafe"; exit 2; fi
case $(<"$HOME/transaction") in
    bad-signature) echo "$5: digests SIGNATURES NOT OK"; exit 1 ;;
    replaced) echo changed >"$HOME"/.app-installer.*/asset ;;
esac
echo "$5: digests signatures OK"
SH
chmod +x bin/rpmkeys
preview 0 '' --defaults
grep -q 'GitHub rpm.*example.rpm.*Example.*fedora or updates' out &&
    ! grep -Eq '^(signature|fetch|resolve|config)' home/calls || fail 'RPM preview'
echo corrupt >asset
apply_check 1 '' --defaults
! grep -Eq '^(signature|resolve|cargo)' home/calls || fail 'unverified RPM reached tools'
echo 'verified RPM' >asset
echo rpm-appeared >http-mode
apply_check 1 '' --defaults
! grep -Eq '^(resolve|cargo)' home/calls || fail 'RPM appeared during download'
echo normal >http-mode
: >home/change-stage
for mode in tamper redirect; do
    reset_rpms
    echo "$mode" >home/transaction
    apply_check 1 '' --defaults
    grep -q 'SHA-256 verified' out && ! grep -Eq '^(signature|resolve|cargo)' home/calls ||
        fail "accepted changed staging file before sealing: $mode"
    no_stage
done
mv home/change-stage saved-change-stage
for mode in name arch bad-signature plan-mismatch dependency local-dependency fedora-target rpm-race; do
    reset_rpms
    echo "$mode" >home/transaction
    apply_check 1 '' --defaults
    [[ $(grep -c '^signature' home/calls) == 1 ]] && ! grep -Eq '^(commit|cargo)' home/calls ||
        fail "unsafe local RPM transaction for $mode"
    case $mode in
        name|arch|bad-signature) ! grep -q '^resolve' home/calls || fail "DNF received $mode RPM" ;;
        *) [[ $(grep -c '^resolve' home/calls) == 1 ]] || fail "unexpected attempts for $mode" ;;
    esac
    no_stage
done
for mode in wrong-build wrong-origin partial replaced; do
    reset_rpms
    echo "$mode" >home/transaction
    apply_check 1 '' --defaults
    [[ $(grep '^commit' home/calls) == 'commit Example' && $(grep -c '^fetch' home/calls) == 2 ]] &&
        grep -q 'Sample .*review' out && ! grep -q '^cargo' home/calls || fail "local RPM result for $mode"
    if [[ $mode == replaced ]]; then
        grep -q 'Verified RPM.*Example-1-2.x86_64' out && grep -q 'download origin unverified' out ||
            fail 'missing artifact or audit evidence'
    else
        ! grep -q 'Verified RPM' out || fail "reported success for $mode"
    fi
    no_stage
done
local_request="$dnf_request --repo=fedora,updates $options --setopt=localpkg_gpgcheck=1 install --no-allow-downgrade --"
[[ $(grep '^resolve' home/calls) == "$local_request file://$(<home/sealed)?"*.rpm ]] ||
    fail 'local RPM dependency or signature policy'
apply_check 1 '' --defaults
! grep -Eq '^(fetch|signature|resolve|cargo)' home/calls && grep -q 'skip.*unverified' out || fail 'RPM rerun'
reset_rpms
jq '.apps[0] |= (.fallbacks=[.preferred] | .preferred={type:"cargo",package:"first"})' "$catalog" >updated
mv updated "$catalog"
echo build >home/cargo-mode
apply_check 0 '' --defaults
[[ $(grep -E '^(cargo|fetch|commit)' home/calls) == $'cargo first\nfetch latest\nfetch asset\ncommit Example' ]] &&
    grep -q 'installed.*Example.*@commandline.*different-source' out || fail 'approved local RPM fallback'
no_stage

# Each installation owns its own remote settings and Flatpak inventory.
reset_flatpaks() {
    local scope
    echo normal >home/flatpak-mode
    for scope in system user; do
        mkdir -p "$scope/repo"
        printf '[remote "flathub"]\nurl=https://dl.flathub.org/repo/\ngpg-verify=true\ngpg-verify-summary=true\n' >"$scope/repo/config"
        echo fixture >"$scope/repo/flathub.trustedkeys.gpg"
        echo '[{"name":"flathub","url":"https://dl.flathub.org/repo/","options":""}]' >"home/$scope.remotes"
        rm -rf -- "$work/$scope/app"
    done
}
reset_flatpaks
reset_rpms
jq '.apps |= map(select(.id | IN("foliate","joplin")))' full.json >"$catalog"
apply_check 0 '' --defaults
flatpak_system="$work/bin/flatpak install --system --app --noninteractive flathub"
[[ $(grep 'flatpak install' home/calls) == "$flatpak_system app/com.github.johnfactotum.Foliate/x86_64/stable"$'\n'"$flatpak_system app/net.cozic.joplin_desktop/x86_64/stable" ]] &&
    [[ $(grep -c 'installed · found system flathub' out) == 2 ]] || fail 'system Flatpak identities'
apply_check 0 '' --defaults
! grep -Eq 'flatpak (remotes|remote-info|install)|^resolve' home/calls || fail 'Flatpak rerun'
reset_flatpaks
printf 'foliate\tfoliate-1-2.x86_64\njoplin\tjoplin-1-2.x86_64\n' >rpms
apply_check 0 '' --defaults
[[ $(grep -c 'skip.*different-source' out) == 2 ]] &&
    ! grep -Eq 'flatpak (remotes|remote-info|install)|^resolve' home/calls || fail 'alternative RPMs'
reset_rpms
cp bin/forbidden data/bin/appimages/joplin.appimage
deploy_flatpak user com.github.johnfactotum.Foliate other
apply_check 0 '' --defaults
grep -q 'skip.*user other.*Foliate' out && grep -q 'skip.*joplin.appimage' out &&
    ! grep -Eq 'flatpak (remotes|remote-info|install)|^resolve' home/calls || fail 'user copy or AppImage'
mv user/app user-foliate
mv data/bin/appimages/joplin.appimage saved-joplin

# An unreadable user installation and multiple branches both forbid apply.
deploy_flatpak user com.github.johnfactotum.Foliate
chmod 000 user
preview 1 '["foliate"]'
grep -q 'Flatpak inventory unavailable' out || fail 'user inventory silently treated as empty'
apply_check 1 '["foliate"]'
chmod 700 user
! grep -Eq 'flatpak (remotes|remote-info|install)' home/calls || fail 'ignored inaccessible user scope'
deploy_flatpak user com.github.johnfactotum.Foliate flathub beta
apply_check 1 '["foliate"]'
grep -q 'beta.*stable.*duplicate' out && ! grep -Eq 'flatpak (remotes|remote-info|install)' home/calls ||
    fail 'different branches coalesced'
reset_flatpaks

# The catalog supplies both scope and ID. Never take trust from the other scope.
jq '.apps |= map(select(.id!="local")) | .apps[1].preferred.remote="flathub"
    | .apps[0].fallbacks=[{"type":"cargo","package":"first"}]' small.json >"$catalog"
echo '[]' >home/system.remotes
apply_check 0 '["krokiet"]'
[[ $(grep 'flatpak install' home/calls) == "$work/bin/flatpak install --user --app --noninteractive flathub app/org.demo.Example/x86_64/stable" ]] &&
    grep -q 'installed.*user flathub org.demo.Example' out || fail 'user Flatpak'
apply_check 1 '["demo"]'
! grep -Eq 'flatpak (remote-info|install)|^cargo' home/calls || fail 'borrowed user remote'
for mode in disabled unsigned endpoint unknown duplicate failed-list invalid commit summary keyring; do
    reset_flatpaks
    echo "$mode" >home/flatpak-mode
    case $mode in
        disabled) sed -i 's/"options":""/"options":"disabled"/' home/system.remotes ;;
        unsigned) sed -i 's/"options":""/"options":"no-gpg-verify"/' home/system.remotes ;;
        endpoint) sed -i 's/dl.flathub.org/other.invalid/' home/system.remotes ;;
        unknown) sed -i 's/"flathub"/"unrelated"/' home/system.remotes ;;
        duplicate) jq '.+.' home/system.remotes >updated; mv updated home/system.remotes ;;
        invalid) echo 'bad' >home/system.remotes ;;
        commit) sed -i 's/gpg-verify=true/gpg-verify=false/' system/repo/config ;;
        summary) sed -i 's/gpg-verify-summary=true/gpg-verify-summary=false/' system/repo/config ;;
        keyring) : >system/repo/flathub.trustedkeys.gpg ;;
    esac
    apply_check 1 '["demo"]'
    grep -q 'blocked.*remote' out && ! grep -Eq 'flatpak (remote-info|install)|^cargo' home/calls ||
        fail "untrusted Flatpak remote: $mode"
done
for mode in absent runtime lookalike wrong-arch ambiguous appeared changed; do
    reset_flatpaks
    echo "$mode" >home/flatpak-mode
    apply_check 1 '["demo"]'
    [[ $(grep -c 'flatpak remote-info' home/calls) == 1 ]] &&
        ! grep -Eq 'flatpak install|^cargo' home/calls || fail "Flatpak proposal: $mode"
done
for mode in failed empty other wrong-scope wrong-branch different-ref partial changed-after; do
    reset_flatpaks
    echo "$mode" >home/flatpak-mode
    apply_check 1 '["demo"]'
    [[ $(grep -c 'flatpak install' home/calls) == 1 ]] && ! grep -q '^cargo' home/calls &&
        grep -q 'Renamed .*review' out || fail "Flatpak verification: $mode"
done
for mode in cancel interrupted; do
    reset_flatpaks
    echo "$mode" >home/flatpak-mode
    apply_check 2 '["demo","krokiet"]'
    grep -q 'Second .*unprocessed' out && ! grep -q '^cargo' home/calls || fail "Flatpak cancellation: $mode"
done

# DNF resolved library as a dependency. Its new RPM must suppress the
# following selection, even though both apps were missing at preview.
reset_rpms
cat >"$catalog" <<'JSON'
{"apps":[
  {"id":"parent","name":"Parent","default":true,"preferred":{"type":"dnf","package":"parent"},"alternatives":[]},
  {"id":"child","name":"Child","default":true,"preferred":{"type":"dnf","package":"library"},"alternatives":[]}
]}
JSON
echo with-library >home/transaction
preview 0 '' --defaults
[[ $(grep -c 'would install' out) == 2 ]] || fail 'dependency preview'
apply_check 0 '' --defaults
[[ $(grep '^resolve' home/calls) == "$fedora_request parent" ]] &&
    grep -q '^Child .*skip.*library.*updates' out || fail 'requested a dependency twice'

# Rebuild the original handoff independently of all the fault injections.
mv home previous-home
mv data previous-data
mv opt previous-opt
mkdir -p 'home/cargo root/bin'
echo '{"installs":{}}' >'home/cargo root/.crates2.json'
echo success >home/cargo-mode
cp fedora-config home/config
reset_rpms
reset_flatpaks
seed_handoff
cp full.json "$catalog"
jq -e '
    [.apps[] | select(.default) | .preferred] as $defaults
    | ($defaults | length) == 29 and
      ([.apps[] | select(.default == false and .preferred.type != "file")] | length) == 25 and
      ([.apps[] | select(.preferred.type == "file")] | length) == 12 and
      ([$defaults[] | select(.type=="dnf")] | length) == 15 and
      ([$defaults[] | select(.type=="flatpak" and .scope=="system" and .remote=="flathub")] | length) == 12 and
      ([$defaults[] | select(.type=="cargo")] | length) == 2
' "$catalog" >/dev/null || fail 'catalog selection counts and default sources'
preview 0 '' --defaults
cmp first out || fail 'recreated handoff differs from preview'
no_attempts() {
    ! grep -Eq '^(cargo |config |resolve |commit |fetch |signature |pipx |npm (view|install))|go install |flatpak (remotes|remote-info|install)' home/calls &&
        ! grep -q 'Attempt ·' out
}

# Menu order comes from stdin even when the full catalog order and labels
# change. Defaults still follow catalog order, including the renamed row.
menu=$(jq -c '[.apps[] | select(.preferred.type!="file") | .id] + ["czkawka","krokiet"]' full.json)
jq '.apps |= reverse | (.apps[] | select(.id=="qalc").name) = "Renamed calculator"' full.json >"$catalog"
before=$(fixture_state)
reject "$(jq -c '[.apps[].id]' full.json)" --apply
preview 0 "$menu"
[[ $(grep -c ' · skip · ' out) == 46 && $(grep -c ' · would install · ' out) == 8 ]] &&
    grep -Fq 'Renamed calculator (qalc) · would install · dnf qalculate' out && no_attempts ||
    fail 'full menu preview'
sed -nE 's/.*\(([a-z0-9-]+)\) · (skip|would install) · .*/\1/p' out >menu-ids
diff -u <(jq -r '.apps[] | select(.preferred.type!="file") | .id' full.json) menu-ids ||
    fail 'menu order or alias resolution'
preview 0 "$menu" --defaults
sed -nE 's/.*\(([a-z0-9-]+)\) · (skip|would install) · .*/\1/p' out >default-ids
diff -u <(jq -r '.apps[] | select(.default) | .id' "$catalog") default-ids &&
    no_attempts && [[ $(fixture_state) == "$before" ]] || fail 'reordered defaults or preview writes'
cp full.json "$catalog"

apply_check 0 "$others"
[[ $(grep -c ' · skip · .*different-source' out) == 7 ]] && no_attempts ||
    fail 'existing different-source apps must suppress every method'

apply_check 0 '' --defaults
[[ $(grep -c ' · skip · ' out) == 21 && $(grep -c ' · installed · ' out) == 8 &&
    $(grep -c '^[^ ]' out) == 29 && $(grep -c 'Attempt ·' out) == 8 ]] || fail 'handoff apply counts'
sed -n 's/.*(\([a-z0-9-]*\)) · installed · .*/\1/p' out >verified
diff -u proposals verified || fail 'installed IDs differ from the preview'
cat >expected-transactions <<EOF
$flatpak_system app/com.anydesk.Anydesk/x86_64/stable
cargo bottom
$fedora_request goverlay
$flatpak_system app/io.gitlab.metadatacleaner.metadatacleaner/x86_64/stable
$fedora_request micro
$fedora_request qalculate
$fedora_request ShellCheck
$fedora_request zpaq
EOF
diff -u expected-transactions <(grep -E '^resolve |^cargo |flatpak install |^fetch ' home/calls) ||
    fail 'unexpected handoff transaction or source'
[[ $(grep -c '^commit ' home/calls) == 5 && $(grep -c 'installed · Verified RPM build .*updates' out) == 5 &&
    $(grep -c 'installed · found system flathub' out) == 2 ]] &&
    grep -q 'installed · found cargo bottom .*bin/btm' out || fail 'handoff verification evidence'

before=$(fixture_state)
apply_check 0 '' --defaults
[[ $(grep -c ' · skip · ' out) == 29 && $(grep -c '^[^ ]' out) == 29 ]] && no_attempts ||
    fail 'second apply requested transactions'
[[ $(fixture_state) == "$before" ]] || fail 'rerun changed the installed inventory or project'
opt_ins=$(jq -c '[.apps[] | select(.default == false and .preferred.type != "file") | .id]' full.json)
apply_check 0 "$opt_ins"
[[ $(grep -c ' · skip · ' out) == 25 && $(grep -c '^[^ ]' out) == 25 && ! -s err ]] &&
    no_attempts && [[ $(fixture_state) == "$before" ]] || fail 'existing opt-ins changed the inventory'

# A user prefix with a space and two scopes providing different commands.
mv bin/npm audit-npm
cat >bin/npm <<'SH'
#!/bin/bash
set -eu
prefix="$HOME/npm prefix"
mode=$(<"$HOME/npm-mode")
echo "npm $*" >>"$HOME/calls"
if [[ $* == 'root --global --offline --ignore-scripts --no-update-notifier --logs-max=0 --cache=/dev/null --logs-dir=/dev/null' ]]; then
    if [[ -e $HOME/new-prefix ]]; then prefix="$HOME/other"; fi
    echo "$prefix/lib/node_modules"
    exit 0
fi
[[ ${NODE_OPTIONS:-} == '' ]] || exit 2
case $1 in
    view)
        [[ $# == 10 && $* == "view --global --json --ignore-scripts --no-update-notifier -- $7 name version bin" ]] ||
            { echo "$*" >>"$HOME/unsafe"; exit 2; }
        package=$7 ;;
    install)
        [[ $# == 12 && $* == "install --global --prefix $prefix --no-force --ignore-scripts --bin-links --no-audit --no-fund --no-update-notifier -- "* &&
            ${12} == *@1.2.3 ]] || { echo "$*" >>"$HOME/unsafe"; exit 2; }
        package=${12%@1.2.3} ;;
    *) echo "$*" >>"$HOME/unsafe"; exit 2 ;;
esac
case $package in
    @angular/cli) command=ng ;;
    @openai/codex) command=codex ;;
    @demo/cli) command=sample ;;
    *) echo "$*" >>"$HOME/unsafe"; exit 2 ;;
esac
dir="$prefix/lib/node_modules/$package"
launcher=$prefix/bin/$command
if [[ $1 == view ]]; then
    case $mode in
        different) package=@other/cli ;;
        changed) : >"$HOME/new-prefix" ;;
        appeared) echo occupied >"$launcher" ;;
        string) printf '{"name":"%s","version":"1.2.3","bin":"bin/run.js"}\n' "$package"; exit 0 ;;
        escape) command=../outside ;;
        absent) exit 1 ;;
    esac
    printf '{"name":"%s","version":"1.2.3","bin":{"%s":"bin/run.js"}}\n' "$package" "$command"
    exit 0
fi
[[ ! -e $launcher && ! -L $launcher && ! -e $dir && ! -L $dir ]] ||
    { echo 'npm collision' >>"$HOME/unsafe"; exit 2; }
case $mode in
    wrong) package=@other/cli ;;
    failed) exit 1 ;;
    cancel) exit 130 ;;
    empty) exit 0 ;;
    moved) : >"$HOME/new-prefix" ;;
    string) command=cli; launcher=$prefix/bin/cli ;;
esac
mkdir -p "$dir/bin"
printf '{"name":"%s","version":"1.2.3","bin":{"%s":"./bin/run.js"}}\n' "$package" "$command" >"$dir/package.json"
cp "$HOME/../bin/forbidden" "$dir/bin/run.js"
case $mode in
    mismatch) printf '{"name":"%s","version":"1.2.4","bin":{"%s":"bin/run.js"}}\n' "$package" "$command" >"$dir/package.json" ;;
    broken) chmod -x "$dir/bin/run.js" ;;
    missing) exit 0 ;;
    unrelated) ln -s "$HOME/../bin/forbidden" "$launcher"; exit 0 ;;
esac
ln -s "$dir/bin/run.js" "$launcher"
if [[ $mode == partial ]]; then exit 1; fi
SH
chmod +x bin/npm
npm_prefix="$work/home/npm prefix"
modules=$npm_prefix/lib/node_modules
mkdir -p "$modules/@other/cli" "$npm_prefix/bin" home/other/lib/node_modules home/other/bin
echo '{"name":"@other/cli","version":"1"}' >"$modules/@other/cli/package.json"
echo normal >home/npm-mode
jq '.apps |= map(select(.preferred.type=="npm"))' full.json >"$catalog"
apply_check 0 '["angular-cli","codex-cli"]'
[[ $(grep -c '^npm install ' home/calls) == 2 ]] &&
    grep -q 'installed.*npm @angular/cli' out && grep -q 'installed.*npm @openai/codex' out &&
    [[ $npm_prefix/bin/ng -ef $modules/@angular/cli/bin/run.js &&
       $npm_prefix/bin/codex -ef $modules/@openai/codex/bin/run.js ]] || fail 'scoped npm commands'
apply_check 0 '["angular-cli","codex-cli"]'
! grep -Eq '^npm (view|install)' home/calls || fail 'npm rerun'

cat >"$catalog" <<'JSON'
{"apps":[{"id":"scoped","name":"Scoped","default":true,
 "preferred":{"type":"npm","package":"@demo/cli"},
 "fallbacks":[{"type":"cargo","package":"first"}],"alternatives":[]}]}
JSON
preview 0 '' --defaults
grep -q 'would install · npm install --global @demo/cli' out &&
    ! grep -Eq '^npm (view|install)' home/calls || fail 'npm preview'
chmod a-w "$modules"
trap 'chmod u+w "$modules"; rm -rf -- "$work"' EXIT
preview 1 '' --defaults
grep -q 'blocked.*npm prefix' out || fail 'unwritable npm preview'
apply_check 1 '' --defaults
! grep -Eq '^npm (view|install)|^cargo ' home/calls || fail 'unwritable npm prefix'
chmod u+w "$modules"
trap 'rm -rf -- "$work"' EXIT
ln -s "$work/home/other" "$modules/@demo"
apply_check 1 '' --defaults
! grep -Eq '^npm (view|install)|^cargo ' home/calls || fail 'npm scope redirection'
mv "$modules/@demo" saved-scope
launcher="$npm_prefix/bin/sample"
for mode in occupied dangling different escape changed appeared absent; do
    echo "$mode" >home/npm-mode
    case $mode in
        occupied) echo occupied >"$launcher" ;;
        dangling) ln -s missing "$launcher" ;;
    esac
    apply_check 1 '' --defaults
    grep -q 'Scoped .*blocked' out && ! grep -Eq '^npm install|^cargo ' home/calls ||
        fail "unsafe npm request: $mode"
    case $mode in
        occupied|appeared) [[ $(<"$launcher") == occupied ]] || fail 'changed launcher' ;;
        dangling) [[ -L $launcher ]] || fail 'replaced dangling link' ;;
    esac
    if [[ -e $launcher || -L $launcher ]]; then mv "$launcher" "saved-$mode-launcher"; fi
    if [[ -e home/new-prefix ]]; then mv home/new-prefix previous-prefix; fi
done
for mode in wrong mismatch broken missing unrelated failed empty moved partial cancel; do
    echo "$mode" >home/npm-mode
    if [[ $mode == cancel ]]; then apply_check 2 '' --defaults; else apply_check 1 '' --defaults; fi
    grep -q 'Scoped .*review' out && [[ $(grep -c '^npm install ' home/calls) == 1 ]] &&
        ! grep -q '^cargo ' home/calls || fail "npm confirmation: $mode"
    if [[ -e $modules/@demo ]]; then mv "$modules/@demo" "saved-$mode-scope"; fi
    if [[ -L $launcher ]]; then mv "$launcher" "saved-$mode-npm"; fi
    if [[ -e home/new-prefix ]]; then mv home/new-prefix previous-prefix; fi
done
echo string >home/npm-mode
apply_check 0 '' --defaults
[[ $npm_prefix/bin/cli -ef $modules/@demo/cli/bin/run.js ]] || fail 'npm string bin'

# pipx supplies the command names only when it creates the environment.
mv bin/pipx blocked-pipx
cat >bin/pipx <<'SH'
#!/bin/bash
set -eu
echo "pipx $*" >>"$HOME/calls"
[[ $# == 2 && $1 == install && $2 == Demo_Tool && $PIPX_HOME == "$(<"$HOME/expected-home")" &&
   $PIPX_BIN_DIR == "$(<"$HOME/expected-bin")"/.app-installer.* &&
   $(stat -c %a "$PIPX_BIN_DIR") == 700 ]] || { echo "pipx $*" >>"$HOME/unsafe"; exit 2; }
mode=$(<"$HOME/pipx-mode")
venv=$PIPX_HOME/venvs/demo-tool
name=DEMO..-Tool
case $mode in
    failed) exit 1 ;;
    cancel) exit 130 ;;
    empty) exit 0 ;;
    dependency) name=other ;;
    environment) venv=$PIPX_HOME/venvs/somewhere-else ;;
    wrong-root) venv=$HOME/wrong-root/venvs/demo-tool ;;
esac
mkdir -p "$venv/bin"
printf '{"main_package":{"package":"%s","apps":["demo","helper"],"apps_of_dependencies":["demo-tool"]}}\n' \
    "$name" >"$venv/pipx_metadata.json"
for command in demo helper; do
    cp "$HOME/../bin/forbidden" "$venv/bin/$command"
    ln -s "$venv/bin/$command" "$PIPX_BIN_DIR/$command"
done
case $mode in
    broken|nonexec)
        printf '#!%s/bin/python\n' "$venv" >"$venv/bin/demo"
        if [[ $mode == nonexec ]]; then : >"$venv/bin/python"; fi ;;
    missing) mv "$venv/bin/helper" "$venv/hidden" ;;
    unlinked) mv "$PIPX_BIN_DIR/helper" "$venv/hidden" ;;
    wrong-link) mv "$PIPX_BIN_DIR/helper" "$venv/hidden"; ln -s "$venv/bin/demo" "$PIPX_BIN_DIR/helper" ;;
    partial) exit 1 ;;
    no-apps) echo '{"main_package":{"package":"demo-tool","apps":[]}}' >"$venv/pipx_metadata.json" ;;
esac
SH
chmod +x bin/pipx
cat >"$catalog" <<'JSON'
{"apps":[{"id":"tool","name":"Python Tool","default":true,
 "preferred":{"type":"pipx","package":"Demo_Tool"},
 "fallbacks":[{"type":"cargo","package":"first"}],"alternatives":[]}]}
JSON
pipx_fixture() {
    local home=$1 bin=$2
    echo "$home" >home/expected-home
    echo "$bin" >home/expected-bin
    echo normal >home/pipx-mode
    venv=$home/venvs/demo-tool
    launcher=$bin/demo
}
pipx_fixture "$work/home/.local/share/pipx" "$work/home/.local/bin"
preview 0 '' --defaults
grep -q 'would install · pipx install Demo_Tool' out && ! grep -q '^pipx ' home/calls ||
    fail 'pipx preview'
apply_check 0 '' --defaults
[[ $(grep '^pipx ' home/calls) == 'pipx install Demo_Tool' &&
   $launcher -ef $venv/bin/demo && home/.local/bin/helper -ef $venv/bin/helper ]] &&
    grep -q 'installed.*pipx Demo_Tool' out || fail 'pipx commands or normalization'
apply_check 0 '' --defaults
! grep -Eq '^(pipx|cargo) ' home/calls || fail 'pipx rerun'

# The legacy directory wins over XDG, and an explicit home wins over both.
custom_bin="$work/home/custom bin"
manager_env=("XDG_DATA_HOME=$work/home/xdg" "PIPX_BIN_DIR=$custom_bin")
pipx_fixture "$work/home/xdg/pipx" "$custom_bin"
apply_check 0 '' --defaults
[[ $launcher -ef $venv/bin/demo ]] || fail 'pipx XDG home'
mkdir -p home/.local/pipx/venvs
manager_env[1]="PIPX_BIN_DIR=$work/home/legacy-bin"
pipx_fixture "$work/home/.local/pipx" "$work/home/legacy-bin"
apply_check 0 '' --defaults
[[ $launcher -ef $venv/bin/demo ]] || fail 'pipx legacy home'
manager_env+=("PIPX_HOME=$work/home/explicit home")
manager_env[1]="PIPX_BIN_DIR=$work/home/explicit-bin"
pipx_fixture "$work/home/explicit home" "$work/home/explicit-bin"
apply_check 0 '' --defaults
[[ $launcher -ef $venv/bin/demo ]] || fail 'explicit pipx home'

for mode in failed empty partial dependency environment wrong-root broken nonexec missing unlinked wrong-link no-apps cancel \
    occupied dangling redirected taken; do
    location="$work/home/case-$mode"
    mkdir -p "$location/bin"
    manager_env=("PIPX_HOME=$location/work" "PIPX_BIN_DIR=$location/bin")
    pipx_fixture "$location/work" "$location/bin"
    echo "$mode" >home/pipx-mode
    case $mode in
        occupied) echo occupied >"$location/bin/helper" ;;
        dangling) ln -s missing "$location/bin/helper" ;;
        redirected) mv "$location/bin" "$location/elsewhere"; ln -s elsewhere "$location/bin" ;;
        taken)
            mkdir -p "$venv"
            echo '{"main_package":{"package":"other","apps":[]}}' >"$venv/pipx_metadata.json" ;;
    esac
    if [[ $mode == redirected || $mode == taken ]]; then
        preview 1 '' --defaults
        grep -q 'blocked.*pipx destination' out || fail "pipx preview: $mode"
        apply_check 1 '' --defaults
        ! grep -Eq '^(pipx |cargo )' home/calls || fail "unsafe pipx destination: $mode"
        continue
    fi
    if [[ $mode == cancel ]]; then apply_check 2 '' --defaults; else apply_check 1 '' --defaults; fi
    grep -q 'Python Tool .*review' out && ! grep -q '^cargo ' home/calls &&
        [[ $(grep -c '^pipx ' home/calls) == 1 && ! -e $launcher && ! -L $launcher ]] ||
        fail "unsafe pipx result: $mode"
    [[ -z $(find "$location" -name '.app-installer.*' -print -quit) ]] || fail "pipx staging leak: $mode"
    case $mode in
        broken) grep -q 'missing interpreter' out || fail 'broken Python interpreter' ;;
        nonexec) grep -q 'interpreter not executable' out || fail 'non-executable Python interpreter' ;;
        occupied)
            [[ $(<"$location/bin/helper") == occupied ]] && grep -q 'occupied launcher .*bin/helper' out ||
                fail 'pipx launcher conflict'
            apply_check 0 '' --defaults
            grep -q 'skip.*pipx Demo_Tool' out && ! grep -q '^pipx ' home/calls ||
                fail 'retried a retained pipx environment' ;;
        dangling) [[ $(readlink "$location/bin/helper") == missing ]] || fail 'replaced dangling pipx command' ;;
    esac
done

location="$work/home/pipx-race"
manager_env=("PIPX_HOME=$location/work" "PIPX_BIN_DIR=$location/bin")
pipx_fixture "$location/work" "$location/bin"
mv bin/pipx absent-pipx
preview 1 '' --defaults
grep -q 'missing pipx' out || fail 'missing pipx manager in preview'
apply_check 1 '' --defaults
! grep -Eq '^(resolve |cargo |pipx )' home/calls && [[ ! -e $location ]] || fail 'bootstrapped pipx'
mv absent-pipx bin/pipx
mv bin/ln real-link
cat >bin/ln <<'SH'
#!/bin/bash
if [[ $1 == -sT && ${!#} == */helper ]]; then echo competing >"${!#}"; fi
exec "$HOME/../real-link" "$@"
SH
chmod +x bin/ln
apply_check 1 '' --defaults
[[ $(<"$location/bin/helper") == competing && $launcher -ef $venv/bin/demo ]] &&
    grep -q 'Python Tool .*review' out && ! grep -q '^cargo ' home/calls ||
    fail 'pipx publication race or partial retry'
mv real-link bin/ln

# If the new stage is redirected before it is opened, neither the installer
# nor cleanup may touch the directory at the other end of the link.
location="$work/home/pipx-swapped-stage"
manager_env=("PIPX_HOME=$location/work" "PIPX_BIN_DIR=$location/bin")
pipx_fixture "$location/work" "$location/bin"
mkdir -m 700 home/unrelated
echo protected >home/unrelated/keep
mv bin/mktemp real-mktemp
cat >bin/mktemp <<'SH'
#!/bin/bash
set -eu
dir=$("$HOME/../real-mktemp" "$@")
rmdir -- "$dir"
ln -s "$HOME/unrelated" "$dir"
echo "$dir"
SH
chmod +x bin/mktemp
apply_check 2 '' --defaults
grep -q 'private staging directory' err &&
    [[ -f home/unrelated/keep && $(<home/unrelated/keep) == protected && ! -e $venv ]] &&
    ! grep -Eq '^(pipx |cargo )' home/calls || fail 'used redirected pipx stage'

jq '.apps[] |= (del(.fallbacks) | .alternatives = [])' appimage.json >"$catalog"
mkdir -p home/tools
echo test/other >repository
echo protected >home/unrelated/latest
apply_check 2 '' --defaults
grep -q 'private staging directory' err &&
    [[ -f home/unrelated/latest && $(<home/unrelated/latest) == protected && ! -e home/tools/demo.AppImage ]] &&
    ! grep -q '^fetch ' home/calls || fail 'used redirected download stage'
mv real-mktemp bin/mktemp

# The manager is itself an ordinary DNF selection in the approved catalog.
manager_env=()
reset_rpms
jq '.apps |= map(select(.id=="pipx"))' full.json >"$catalog"
apply_check 0 '["pipx"]'
[[ $(grep '^resolve' home/calls) == "$fedora_request pipx" ]] &&
    grep -q 'installed.*dnf pipx' out && ! grep -q '^pipx ' home/calls || fail 'pipx itself must use DNF'

# Go writes only into private GOBIN. Read the embedded identity without
# ever running the resulting tool, including when a different tool exists.
mv bin/go audit-go
cat >bin/go <<'SH'
#!/bin/bash
set -eu
home=${0%/bin/go}/home
echo "go $*" >>"$home/calls"
package=$(<"$home/go-package")
bin=$(<"$home/go-bin")
mode=$(<"$home/go-mode")
if [[ $# == 4 && $1 == version && $2 == -m && $3 == -json && $GOPROXY == off && $GOTOOLCHAIN == local ]]; then
    [[ -f $4 ]] || exit 1
    identity=''
    while IFS= read -r line; do identity=$line; done <"$4"
    if [[ $mode == changed && $4 == "$bin/tool" ]]; then identity=other.example/tool; fi
    printf '{"Path":"%s"}\n' "$identity"
    exit 0
fi
[[ $# == 2 && $1 == install && $2 == "$package@latest" && $GOTOOLCHAIN == local &&
   $GOBIN == "$bin"/.app-installer.* && $(stat -c %a "$GOBIN") == 700 && $HOME == "$home" ]] ||
    { echo "$*" >>"$home/unsafe"; exit 2; }
case $mode in
    fail) exit 1 ;;
    cancel) exit 130 ;;
    empty) exit 0 ;;
    wrong) package=other.example/tool ;;
    appeared) echo other.example/tool >"$home/competitor"; chmod +x "$home/competitor" ;;
    occupied) echo competing >"$bin/tool" ;;
    moved-bin) echo "GOBIN=$home/elsewhere" >"$home/go-env" ;;
    link) ln -s "$home/../bin/forbidden" "$GOBIN/tool"; exit 0 ;;
esac
cp "$home/../bin/forbidden" "$GOBIN/tool"
echo "$package" >>"$GOBIN/tool"
if [[ $mode == nonexec ]]; then chmod -x "$GOBIN/tool"; fi
if [[ $mode == partial ]]; then exit 1; fi
SH
chmod +x bin/go
go_fixture() {
    local bin=$1 package=${2:-example.org/project/cmd/tool}
    echo "$bin" >home/go-bin
    echo "$package" >home/go-package
    echo normal >home/go-mode
    jq -n --arg package "$package" '{apps:[{id:"sample",name:"Renamed tool",default:true,
        preferred:{type:"go",$package},fallbacks:[{type:"cargo",package:"first"}],
        alternatives:[{type:"file",root:"home",path:"competitor"}]}]}' >"$catalog"
}
for location in explicit gopath default persistent; do
    case $location in
        explicit) bin="$work/home/go tools"; manager_env=("GOBIN=$bin" "GOPATH=$work/home/ignored") ;;
        gopath) bin="$work/home/first/bin"; manager_env=("GOPATH=$work/home/first:$work/home/second") ;;
        default) bin="$work/home/go/bin"; manager_env=() ;;
        persistent)
            bin="$work/home/persistent go"
            printf 'GOBIN=%s\n' "$bin" >home/go-env
            manager_env=("GOENV=$work/home/go-env") ;;
    esac
    if [[ $location == gopath ]]; then go_fixture "$bin" example.org/tool/v2; else go_fixture "$bin"; fi
    package=$(<home/go-package)
    preview 0 '' --defaults
    grep -Fq "would install · go install $package@latest" out && ! grep -q '^go install' home/calls ||
        fail 'Go preview'
    apply_check 0 '' --defaults
    [[ -x $bin/tool && $(tail -n 1 "$bin/tool") == "$package" && $(grep '^go install' home/calls) == "go install $package@latest" ]] &&
        grep -Fq "installed · found go $package [$bin/tool]" out || fail "Go verification: $location"
    apply_check 0 '' --defaults
    grep -q 'skip .*found go ' out && ! grep -Eq '^(go install|cargo )' home/calls || fail 'Go rerun'
done
for mode in lookalike dangling redirected wildcard unavailable fail cancel empty wrong nonexec link partial occupied race changed moved-bin appeared; do
    bin="$work/home/go-$mode"
    manager_env=("GOBIN=$bin")
    go_fixture "$bin"
    case $mode in
        moved-bin)
            printf 'GOBIN=%s\n' "$bin" >home/go-env
            manager_env=("GOENV=$work/home/go-env") ;;
        lookalike)
            mkdir "$bin"
            echo other.example/tool >"$bin/tool"
            chmod +x "$bin/tool" ;;
        dangling) mkdir "$bin"; ln -s missing "$bin/tool" ;;
        redirected) mkdir "$bin-real"; ln -s "$bin-real" "$bin" ;;
        wildcard) go_fixture "$bin" example.org/project/tool... ;;
        unavailable) mv bin/go absent-go ;;
        race)
            mv bin/ln actual-link
            cat >bin/ln <<'SH'
#!/bin/bash
if [[ $1 == -T && ${!#} == */tool ]]; then echo competing >"${!#}"; fi
exec "$HOME/../actual-link" "$@"
SH
            chmod +x bin/ln ;;
    esac
    echo "$mode" >home/go-mode
    case $mode in
        lookalike|dangling|redirected|wildcard|unavailable)
            preview 1 '' --defaults
            apply_check 1 '' --defaults
            ! grep -Eq '^(go install|cargo )' home/calls || fail "Go transaction despite $mode"
            case $mode in
                lookalike)
                    grep -q 'occupied Go destination' out && [[ $(<"$bin/tool") == other.example/tool ]] ||
                        fail 'replaced unrelated executable' ;;
                dangling) [[ $(readlink "$bin/tool") == missing ]] || fail 'replaced dangling Go link' ;;
                unavailable) mv absent-go bin/go; [[ ! -e $bin ]] || fail 'bootstrapped Go' ;;
            esac
            continue ;;
    esac
    if [[ $mode == cancel ]]; then apply_check 2 '' --defaults; else apply_check 1 '' --defaults; fi
    [[ $(grep -c '^go install ' home/calls) == 1 && -z $(find "$bin" -name '.app-installer.*' -print -quit) ]] &&
        grep -q 'Renamed tool .*review' out && ! grep -q '^cargo ' home/calls || fail "Go retry or staging leak: $mode"
    case $mode in
        occupied|race)
            [[ $(<"$bin/tool") == competing ]] || fail 'overwrote competing Go file'
            if [[ $mode == race ]]; then mv actual-link bin/ln; fi ;;
        changed) [[ -x $bin/tool ]] && grep -q 'cannot confirm installed Go executable' out || fail 'Go post-install audit' ;;
        *) [[ ! -e $bin/tool && ! -L $bin/tool ]] || fail "published unsafe Go output: $mode" ;;
    esac
done
apply_check 0 '' --defaults
grep -q 'skip.*different-source' out && ! grep -q '^go install' home/calls || fail 'existing Go alternative'
echo 'Installer checks passed'
