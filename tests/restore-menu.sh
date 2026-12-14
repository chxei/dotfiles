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
cp scripts/validate-apps.jq scripts/restore-menu.sh "$work/project/scripts/"
cp apps.json "$work/full.json"
cd "$work"
cp full.json project/apps.json
for tool in bash dirname jq; do
    ln -s "$(command -v "$tool")" "bin/$tool"
done

cat >bin/dialog <<'SH'
#!/bin/bash
set -eu
printf '%s\n' "$@" >>"$HOME/dialog"
while [[ $1 != --checklist ]]; do
    if [[ $1 == --output-fd ]]; then fd=$2; fi
    shift
done
shift 5
while (( $# )); do
    printf '%s\t%s\t%s\n' "$1" "$2" "$3" >>"$HOME/rows"
    if [[ $ANSWER == defaults && $3 == on ]]; then printf '%s\n' "$1" >&"$fd"; fi
    shift 3
done
if [[ $ANSWER != defaults ]]; then printf '%s' "$ANSWER" >&"$fd"; fi
SH
chmod +x bin/dialog

cat >project/scripts/app-installer.sh <<'SH'
printf '%s\n' "$#" "$@" >>"$HOME/calls"
while IFS= read -r line; do printf '%s\n' "$line" >>"$HOME/input"; done
printf 'preview report\n'
printf 'installer diagnostic\n' >&2
exit "$PREVIEW"
SH

# Give the menu a terminal even when the test suite runs without one.
run_menu() {
    local expected=$1 answer=$2 actual=0
    shift 2
    : >home/dialog
    : >home/rows
    : >home/calls
    : >home/input
    env -i HOME="$work/home" PATH="$work/bin" TERM=xterm ANSWER="$answer" PREVIEW="${preview:-0}" \
        "$(command -v python3)" - "$@" >out 2>err <<'PY' || actual=$?
import os, subprocess, sys, tty

master, slave = os.openpty()
tty.setraw(slave)
result = subprocess.run(["bash", "project/scripts/restore-menu.sh", *sys.argv[1:]],
                        stdin=slave, stdout=slave, timeout=10)
os.set_blocking(master, False)
try:
    sys.stdout.buffer.write(os.read(master, 65536))
except BlockingIOError:
    pass
sys.exit(result.returncode)
PY
    [[ $actual == "$expected" ]] || fail "expected exit $expected, got $actual"
}

check_preview() {
    [[ $(<home/calls) == 0 ]] || fail 'expected one installer call with no arguments'
    [[ $(<home/input) == "$1" ]] || fail "installer received $(<home/input)"
    [[ $(<out) == 'preview report' && $(<err) == 'installer diagnostic' ]] || fail 'preview streams'
}

run_menu 0 defaults
check_preview "$(jq -c '[.apps[] | select(.default) | .id]' full.json)"
jq -r '.apps[] | select(.preferred.type != "file") |
    [.id, "[\(.preferred.type)] \(.name)", if .default then "on" else "off" end] | @tsv' full.json >expected
diff -u expected home/rows || fail 'catalog rows'
[[ $(wc -l <home/rows) == 54 && $(grep -c $'\ton$' home/rows) == 29 &&
    $(grep -c $'\toff$' home/rows) == 25 && $(grep -c $'^krokiet\t' home/rows) == 1 ]] || fail 'inventory'
for item in --separate-output Preview Cancel Space; do
    grep -qF -- "$item" home/dialog || fail "missing $item"
done

preview=1 run_menu 1 $'jdk-latest\nbottom\n'
check_preview '["bottom","jdk-latest"]'

label=$'--file $(: >injected) "quotes"  \'apostrophe\' \\n'
jq --arg name "$label" '(.apps[] | select(.id=="bottom").name) = $name | .apps |= reverse' full.json >project/apps.json
run_menu 0 $'bottom\njdk-latest\n'
check_preview '["jdk-latest","bottom"]'
grep -Fxq -- "[cargo] $label" home/dialog || fail 'literal label'
[[ ! -e project/injected && ! -e injected ]] || fail 'label evaluated'
echo 'Restore menu preview tests passed'
