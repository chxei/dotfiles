# Fedora application restore menu implementation plan

Plan approved on 14 December 2026 · [Restore menu V1 complete and approved](todo.md#final-review) · [Approved specification](../spec/SPEC-restore-menu.md) · [Reviewed installer V1](installer-v1/todo.md#final-review)

## User flow

Run `bash scripts/restore-menu.sh` as the desktop user. Adjust the preselected apps, choose **Preview** and read the installer’s report in the terminal. Press Enter when ready for the confirmation dialog. **No** has focus. Choosing **Install** asks the installer to check the same selection again and install eligible apps.

The menu owns the interaction and the selection for this session. The [catalog](../apps.json) supplies identities and defaults. The [installer](../spec/SPEC-app-installer.md#commands-and-selection) owns all probes, decisions, requests for privileges and installations. Keep the menu independent of `setup.sh` and `scripts/restore.sh`.

## Design

- **Read once for display.** Reject arguments and check the terminal and required tools. Resolve paths from the script, read the whole catalog into memory and validate that snapshot with [the existing validator](../scripts/validate-apps.jq). Build the visible rows from apps whose preferred type differs from `file`. Use the ID as the visible tag, the name and preferred type as the label, and the default flag as the initial check state.
- **Separate the screen from the answer.** Pass quoted Bash array elements to `dialog`. Protect labels that begin with option syntax. Collect unquoted tags one per line with `--separate-output` on a dedicated output descriptor. Leave keyboard input and diagnostics separate. Check the dialog status before using any output.
- **Keep one selection.** Reject malformed, repeated or undisplayed tags as a group. Use jq to emit the matching IDs in catalog order. Retain that JSON array in memory. Immediately before each installer call, reread the catalog using the same compact JSON representation as the [installer](../scripts/app-installer.sh). Stop with a reopen message if it changed or cannot be read.
- **Preserve the installer interface.** Supply the array on stdin for both calls, even for untouched defaults. Preview takes no flags. Only explicit confirmation adds `--apply`. Stream stdout and stderr directly and use the installer’s exit status. Keep the terminal available for reading the preview and for any installer prompts.

## Outcomes and safeguards

| Event | Menu response |
|---|---|
| Checklist Cancel or Esc | Exit 0 and discard any returned tags. |
| No visible rows or accepted empty selection | Show “No applications selected.” Exit 0 without calling the installer. |
| Preview exits 0 or 1 | Wait for the reader, then offer **Install** and **No**. On 1, explain that some apps need review and other eligible apps can proceed. |
| No, Enter on No or Esc at confirmation | Return the preview status. |
| Explicit Install | Recheck the catalog and hand off once. Preserve results, diagnostics and apply status 0, 1 or 2. |
| Fatal preview, unexpected status, unusable input or another menu error | Explain the problem on stderr, exit 2 and make no further calls. |

By default, `dialog` uses the same shell status for Esc and internal errors. Assign distinct widget outcomes using its environment variables and isolate the widgets from inherited `DIALOGOPTS` and exit overrides. Test that failures cannot look like confirmation or change the default button. Interrupted input must never start apply. Once apply starts, let the installer report partial progress without retrying.

## Order and review points

| Tasks | Outcome to review |
|---|---|
| [1. Preview a selection](todo.md#task-1-preview-a-selection) → [2. Handle invalid or cancelled input](todo.md#task-2-handle-invalid-or-cancelled-input) | Inspect the checklist, the exact JSON sent and all early exits. Review this working preview before enabling apply. |
| [3. Confirm installation](todo.md#task-3-confirm-installation) → [4. Exercise the terminal flow](todo.md#task-4-exercise-the-terminal-flow) | Compare preview and apply calls. Demonstrate safe defaults, keyboard navigation and cancellation with a simulated installer. |

Each task extends the same Bash entry point and offline suite. Complete them in order. The first checkpoint leaves a usable preview command and no route to installation.

## Verification

The [offline suite](../tests/restore-menu.sh) follows the [existing test pattern](../tests/app-installer.sh) with a temporary project, isolated home and restricted command path. It copies the real catalog and validator and substitutes a recording installer. The suite uses Python 3’s standard library to drive a pseudo-terminal with simulated dialog responses and then real `dialog` at 80×24. The [menu](../scripts/restore-menu.sh) itself uses Bash, jq and `dialog`.

Run from the repository root after each increment. No build step is required.

```bash
bash -n scripts/restore-menu.sh
bash -n tests/restore-menu.sh
bash tests/restore-menu.sh
git diff --check
```

Record the observed calls and outcomes in the checklist. Keep all apply calls simulated. Test without a live audit, network access, elevation, package changes or legacy setup commands.

## Scope and open questions

No open product decisions. The [approved boundaries](../spec/SPEC-restore-menu.md#boundaries) exclude saved choices, changes to catalog defaults, bootstrap and legacy setup integration. Review any proposed dependency or upstream interface change first.
