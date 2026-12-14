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
for tool in bash dirname jq mv; do
    ln -s "$(command -v "$tool")" "bin/$tool"
done
cat >bin/forbidden <<'SH'
#!/bin/bash
printf '%s\n' "$0 $*" >>"$HOME/forbidden"
exit 2
SH
chmod +x bin/forbidden
for target in bin/{sudo,pkexec,curl,wget,dnf,dnf5,flatpak,rpm,cargo,go,npm,pipx} \
    project/{apps,setup}.sh project/scripts/{app-audit,restore,appsSetup,preSetup,miscSetup,postSetup}.sh; do
    ln -s "$work/bin/forbidden" "$target"
done

cat >bin/dialog <<'SH'
#!/bin/bash
set -eu
[[ ! ${DIALOGOPTS:-} ]] || exit 99
if [[ " $* " == *' --yesno '* ]]; then
    [[ $(<"$HOME/calls") == 0 && ! -s $HOME/prompt ]] || exit 98
    printf '%s\n' "$@" >"$HOME/prompt"
    case $CONFIRM in
        no) exit "${DIALOG_CANCEL:-1}" ;;
        esc) exit "${DIALOG_ESC:-255}" ;;
        error) exit "${DIALOG_ERROR:-255}" ;;
        interrupt) kill -TERM "$$" ;;
        changed) jq '(.apps[] | select(.id=="krokiet").fallbacks) = []' ../full.json >apps.json ;;
        removed) mv apps.json ../withdrawn ;;
        install) ;;
        *) exit 97 ;;
    esac
    exit "${DIALOG_OK:-0}"
fi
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
case $WIDGET in
    cancel) exit "${DIALOG_CANCEL:-1}" ;;
    esc) exit "${DIALOG_ESC:-255}" ;;
    error) exit "${DIALOG_ERROR:-255}" ;;
    interrupt) kill -TERM "$$" ;;
    changed) jq '(.apps[] | select(.id=="krokiet").fallbacks) = []' ../full.json >apps.json ;;
    warning) echo 'widget diagnostic' >&2 ;;
esac
exit "${DIALOG_OK:-0}"
SH
chmod +x bin/dialog

cat >project/scripts/app-installer.sh <<'SH'
[[ ${DOTFILES_REVIEWED_CATALOG:-} == "$(jq -c . apps.json)" ]] || exit 96
printf '%s\n' "$#" "$@" >>"$HOME/calls"
while IFS= read -r line; do printf '%s\n' "$line" >>"$HOME/input"; done
if (( $# )); then
    printf 'apply results\n'
    printf 'apply diagnostic\n' >&2
    exit "$APPLY"
fi
if [[ ${LONG_PREVIEW:-} ]]; then
    for row in {1..40}; do printf 'Preview row %d\n' "$row"; done
fi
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
    : >home/prompt
    cp project/apps.json before.json
    env -i HOME="$work/home" PATH="$work/bin" TERM="${terminal-xterm}" ANSWER="$answer" PREVIEW="${preview:-0}" \
        CONFIRM="${confirm:-no}" APPLY="${apply:-0}" \
        WIDGET="${widget:-ok}" DIALOGOPTS='--no-cancel' DIALOG_OK=1 DIALOG_ERROR=0 DIALOG_ESC=0 DIALOG_CANCEL=0 \
        "$(command -v python3)" - "$@" >out 2>err <<'PY' || actual=$?
import os, subprocess, sys, tty

master, slave = os.openpty()
if os.environ["CONFIRM"] == "eof":
    os.write(master, b"\x04")
else:
    tty.setraw(slave)
    os.write(master, b"\n")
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
    if [[ ${widget:-} != changed && ${confirm:-} != changed && ${confirm:-} != removed ]]; then
        cmp -s before.json project/apps.json || fail 'catalog was modified'
    fi
    if [[ ${confirm:-} != install ]]; then
        [[ ! -s home/calls || $(<home/calls) == 0 ]] || fail 'unexpected apply or repeated preview'
    fi
}

check_preview() {
    [[ -s home/calls ]] || fail 'missing preview'
    [[ $(<home/input) == "$1" ]] || fail "installer received $(<home/input)"
    [[ $(<out) == 'preview report'*'Press Enter'* && $(<err) == 'installer diagnostic' ]] || fail 'preview streams'
    [[ $(<home/prompt) == *'Install eligible applications from this selection?'* ]] || fail 'missing confirmation'
    grep -Fxq -- --defaultno home/prompt || fail 'No must have focus'
    grep -Fxq Install home/prompt || fail 'Install button'
    grep -Fxq No home/prompt || fail 'No button'
}

touch home/{calls,dialog,input,rows,prompt}
initial_files=$(find project home | sort)
sha256sum project/*.* project/scripts/* >initial.sha256
run_menu 0 defaults
check_preview "$(jq -c '[.apps[] | select(.default) | .id]' full.json)"
[[ $(<home/prompt) != *'need review'* ]] || fail 'unexpected warning'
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
[[ $(<home/prompt) == *'need review'* && $(<home/prompt) == *'eligible'* ]] || fail 'missing review warning'

label=$'--file $(: >injected) "quotes"  \'apostrophe\' \\n'
jq --arg name "$label" '(.apps[] | select(.id=="bottom").name) = $name | .apps |= reverse' full.json >project/apps.json
run_menu 0 $'bottom\njdk-latest\n'
check_preview '["jdk-latest","bottom"]'
grep -Fxq -- "[cargo] $label" home/dialog || fail 'literal label'
[[ ! -e project/injected && ! -e injected ]] || fail 'label evaluated'
cp full.json project/apps.json

no_preview() {
    run_menu "$@"
    [[ ! -s home/calls && ! -s home/input && ! -s home/prompt ]] || fail 'unexpected installer call or prompt'
    if [[ $1 == 2 && ! -s err ]]; then fail 'missing error diagnostic'; fi
}

for widget in cancel esc; do
    no_preview 0 $'bottom\n'
    [[ ! -s out && ! -s err ]] || fail "$widget should discard the response"
done
for widget in error interrupt; do
    no_preview 2 $'bottom\n'
done
unset widget
no_preview 0 ''
[[ $(<out) == 'No applications selected.' ]] || fail 'empty selection'
jq '.apps |= map(select(.preferred.type=="file"))' full.json >project/apps.json
no_preview 0 ''
[[ $(<out) == 'No applications selected.' && ! -s home/dialog ]] || fail 'no installable rows'
cp full.json project/apps.json

for bad in bottom missing-app datagrip czkawka 'two tags' '--apply' '' 'bottom '; do
    no_preview 2 $'bottom\n'"$bad"$'\n'
done
widget=warning run_menu 0 bottom
[[ $(<home/input) == '["bottom"]' && $(<err) == $'widget diagnostic\ninstaller diagnostic' ]] ||
    fail 'dialog diagnostic reached the selection'
widget=changed no_preview 2 bottom
grep -q 'reopen' err || fail 'changed catalog'
cp full.json project/apps.json

for preview in 2 42; do
    run_menu 2 bottom
    [[ ! -s home/prompt && $(<home/calls) == 0 && $(<home/input) == '["bottom"]' && $(<out) == 'preview report' &&
        $(<err) == *'installer diagnostic'* ]] || fail "fatal preview $preview"
done
unset preview

for preview in 0 1; do
    confirm=esc run_menu "$preview" bottom
    check_preview '["bottom"]'
    for apply in 0 1 2 42; do
        expected_status=$apply
        if (( apply > 2 )); then expected_status=2; fi
        confirm=install run_menu "$expected_status" $'jdk-latest\nbottom\n'
        [[ $(<home/calls) == $'0\n1\n--apply' ]] || fail 'installer arguments or order'
        [[ $(<home/input) == $'["bottom","jdk-latest"]\n["bottom","jdk-latest"]' ]] || fail 'changed selection'
        [[ $(<out) == 'preview report'*'apply results' &&
           $(<err) == 'installer diagnostic'*'apply diagnostic'* ]] || fail 'lost apply output'
    done
done
unset preview apply
for confirm in eof error interrupt changed removed; do
    run_menu 2 bottom
    [[ $(<home/calls) == 0 && $(<err) == *'restore-menu:'* ]] || fail "$confirm at confirmation"
    case $confirm in
        eof) [[ ! -s home/prompt ]] || fail 'continued after EOF' ;;
        changed|removed)
            grep -q 'reopen' err || fail 'missing catalog warning'
            cp full.json project/apps.json ;;
    esac
done
unset confirm

no_preview 2 bottom --apply
no_preview 2 bottom bottom
[[ ! -s home/dialog ]] || fail 'checklist opened with arguments'
terminal=dumb no_preview 2 bottom
terminal='' no_preview 2 bottom
[[ ! -s home/dialog ]] || fail 'checklist opened without a usable terminal'
for tool in dialog jq; do
    mv "bin/$tool" disabled
    no_preview 2 bottom
    mv disabled "bin/$tool"
done
jq '(.apps[] | select(.id=="datagrip").default) = true' full.json >project/apps.json
no_preview 2 bottom
[[ ! -s home/dialog ]] || fail 'invalid hidden record went unchecked'
cp full.json project/apps.json
status=0
bash project/scripts/restore-menu.sh </dev/null >out 2>err || status=$?
[[ $status == 2 && $(<err) == *terminal* ]] || fail 'noninteractive input'

# Exercise real key bindings without giving the menu a live installer.
mv bin/dialog simulated-dialog
ln -s "$(command -v dialog)" bin/dialog
env -i HOME="$work/home" PATH="$work/bin" TERM=xterm-256color LC_ALL=C.UTF-8 LONG_PREVIEW=1 \
    DIALOGOPTS='--no-cancel --visit-items' DIALOG_CANCEL=0 DIALOG_ESC=0 DIALOG_OK=1 \
    "$(command -v python3)" - <<'PY'
import json, os, re, select, subprocess, termios, time
from pathlib import Path

apps = json.loads(Path('full.json').read_text())['apps']
defaults = [app['id'] for app in apps if app['default']]
last = [app['id'] for app in apps if app['preferred']['type'] != 'file'][-1]
calls, inputs = Path('home/calls'), Path('home/input')

def session(action, preview=0, toggle_last=False):
    calls.write_text('')
    inputs.write_text('')
    master, slave = os.openpty()
    termios.tcsetwinsize(slave, (24, 80))
    proc = subprocess.Popen(['bash', 'project/scripts/restore-menu.sh'],
                            env=dict(os.environ, PREVIEW=str(preview), APPLY='0'),
                            stdin=slave, stdout=slave, stderr=subprocess.PIPE)

    def wait_for(*texts):
        # Wait for rendered text, independent of timing and terminal colors.
        data = b''
        deadline = time.monotonic() + 5
        while select.select([master], [], [], max(0, deadline - time.monotonic()))[0]:
            data += os.read(master, 8192)
            screen = re.sub(rb'\x1b(?:\[[0-?]*[ -/]*[@-~]|\([A-Z0-9]|[=>])', b'', data)
            if all(text in screen for text in texts):
                return screen
        raise AssertionError((action, texts, screen if data else b''))

    try:
        wait_for(b'Cancel')
        if action == 'cancel':
            os.write(master, b'\x1b')
        else:
            selected = defaults
            if toggle_last:
                os.write(master, b'\x1bOF')  # xterm End
                wait_for(last.encode())
                os.write(master, b' ')
                selected = [item for item in defaults if item != last] if last in defaults else defaults + [last]
            os.write(master, b'\r')
            report = wait_for(b'Press Enter')
            assert report.count(b'Preview row ') == 40 and b'Install eligible' not in report
            assert calls.read_text() == '0\n'
            os.write(master, b'\r')
            prompt = wait_for(b'No', b'Install eligible', b'eligibility')
            assert (b'need review' in prompt) == (preview == 1)
            os.write(master, {'decline': b'\r', 'escape': b'\x1b', 'install': b'\t\r'}[action])

        assert proc.wait(timeout=5) == (0 if action == 'install' else preview)
        if action == 'cancel':
            assert not calls.read_bytes() and not inputs.read_bytes()
            return
        install = action == 'install'
        assert calls.read_text() == ('0\n1\n--apply\n' if install else '0\n')
        assert [json.loads(line) for line in inputs.read_text().splitlines()] == [selected] * (2 if install else 1)
        assert proc.stderr.read() == b'installer diagnostic\n' + (b'apply diagnostic\n' if install else b'')
    finally:
        if proc.poll() is None:
            proc.kill()
            proc.wait()
        os.close(slave)
        os.close(master)

session('cancel')
session('install', preview=1, toggle_last=True)
session('decline', preview=1)
session('escape')
session('install')
PY

[[ ! -e home/forbidden ]] || fail "unexpected command: $(<home/forbidden)"
sha256sum --check --quiet initial.sha256 || fail 'project inputs changed'
[[ $(find project home | sort) == "$initial_files" ]] || fail 'unexpected files left in project or home'

echo 'Restore menu preview, confirmation and cancellation tests passed'
