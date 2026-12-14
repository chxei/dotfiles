# Fedora application restore menu checklist

Approved on 14 December 2026 · [Plan](plan.md) · [Approved specification](../spec/SPEC-restore-menu.md) · [Installer contract](../spec/SPEC-app-installer.md#commands-and-selection)

Run the [offline checks](plan.md#verification) after each task. Record results at each checkpoint. Use a recording installer in an isolated project for every preview and apply.

## Task 1. Preview a selection

**Dependencies** — None. **Scope** — S. **Files** — `scripts/restore-menu.sh`, `tests/restore-menu.sh`.

- [x] Accept no arguments, require an interactive terminal, locate the project from any working directory and validate the full catalog. Show one keyboard-scrollable checklist with visible IDs, names, preferred types, Space instructions, **Preview** and **Cancel**.
- [x] Collect only distinct displayed IDs, order them by catalog and recheck the catalog before preview. Send one JSON array on stdin with no arguments. Show both installer streams, preserve exits 0 and 1 and stop on errors. Keep apply unavailable.
- [x] **Verify** the 66-record fixture gives 54 rows, 29 checked and 25 unchecked, with one Krokiet and zero detection-only rows. From another directory, test untouched defaults and only `["bottom","jdk-latest"]`. Reverse tag order, then reorder the catalog and rename apps using quotes, spaces, shell expressions and leading dashes. Expect literal labels and catalog order.

**14 December 2026.** Both syntax checks, the offline menu suite and whitespace checks passed. The recorder received 29 default IDs with no arguments. Reversed input returned `["bottom","jdk-latest"]` in catalog order, and reversing the catalog reversed that result. A real 80×24 `dialog` session with the recorder showed the labels literally. Toggling the first row off sent 28 IDs. No live installer ran.

## Task 2. Handle invalid or cancelled input

**Dependencies** — 1. **Scope** — S. **Files** — `scripts/restore-menu.sh`, `tests/restore-menu.sh`.

- [x] Discard output from Cancel or Esc. Distinguish both from a widget error. Report an accepted empty selection or no installable rows, then finish without preview or confirmation.
- [x] Reject the entire selection on bad tags. Stop on a missing tool, terminal failure, invalid or changed catalog, fatal preview or unexpected status. Keep diagnostics separate from selected IDs.
- [x] **Verify** zero installer calls for early exits, including mixed valid and invalid tags, duplicates, hidden IDs and catalog changes while choosing. Simulate conflicting dialog environment settings, interruption and EOF. Confirm preview exits 2 and unexpected exits stop with status 2 and no follow-up call.

### Review after Tasks 1–2

- [x] Compare the preview calls, streams and exits with the [selection requirements](../spec/SPEC-restore-menu.md#choose-applications). Confirm no writes to the catalog, no saved selections and zero apply calls.
- [x] The user approved the preview on 14 December 2026.

**14 December 2026.** The offline menu suite and both syntax checks passed. The recorder saw at most one call per run, always without flags. Preview statuses 0 and 1 passed through. Fatal and unexpected statuses returned 2. The tests checked separate output streams, unchanged catalog bytes and no new files in the project or home. A fallback change during selection stopped the handoff.

Real `dialog` 1.3-20250116 at 80×24 with a recording installer confirmed that Cancel and Esc made zero calls despite conflicting environment overrides. An empty selection also made zero calls. An undersized terminal produced an error. With `TERM=dumb`, the widget accepted Enter without displaying the choices properly. The menu now rejects that terminal before opening the checklist. No live installer, audit, package transaction or setup script ran.

## Task 3. Confirm installation

**Dependencies** — 2 and preview review. **Scope** — S. **Files** — `scripts/restore-menu.sh`, `tests/restore-menu.sh`.

- [x] Leave the report readable until the user continues. After preview 0 or 1, show the [confirmation prompt](../spec/SPEC-restore-menu.md#preview-and-confirmation) with **No** focused. Explain fresh checks and warn about review findings on 1. No or Esc returns the preview status.
- [x] When the user chooses **Install**, compare the catalog again. Only if it still matches, send the identical JSON array with `--apply` as the only argument. Preserve installer output, errors and partial results. Never retry.
- [x] **Verify** recorded arguments, stdin and order for both preview statuses, declined and confirmed runs, apply exits 0, 1, 2 and unexpected exits. Expect zero apply calls if the catalog disappears, a fallback changes during confirmation, the prompt fails or input is interrupted.

**14 December 2026.** The offline suite, both Bash syntax checks and whitespace checks passed. Preview exits 0 and 1 each reached confirmation. No and Esc preserved the preview status. The recorder received `["bottom","jdk-latest"]` twice on confirmation, first without flags and then with only `--apply`. Apply exits 0, 1 and 2 passed through. Exit 42 became 2 without a retry. Input loss, an interrupted or failed dialog, a changed fallback and a missing catalog all prevented apply.

## Task 4. Exercise the terminal flow

**Dependencies** — 3. **Scope** — S. **Files** — `tests/restore-menu.sh`, `scripts/restore-menu.sh` if adjustments are needed.

- [x] Exercise real `dialog` at 80×24 against the recording installer. Reach the final row, toggle with Space, preview more than a screen of output and read it before continuing. Confirm Enter on **No** declines, Esc works at both widgets and explicit **Install** reaches the recorder exactly once for apply.
- [x] Repeat from a different directory and start a second session. Confirm fresh defaults, preserved diagnostics and unchanged project inputs. Trap direct audit, manager, network, elevation and legacy script calls.
- [x] **Verify** the [five acceptance groups](../spec/SPEC-restore-menu.md#testing-strategy-and-success-criteria). Record terminal observations separately from simulated responses and identify any behavior that could not be exercised.

**Keyboard checks on 14 December 2026.** Five sessions used real `dialog` in an 80×24 pseudo-terminal from outside the test checkout. End reached `zoxide` and Space added it to the 29 defaults. The full 40-line report appeared before the pause. Enter on **No** preserved preview status 1. Esc at the checklist made no calls and Esc at confirmation stopped after preview. Explicit **Install** sent one `--apply` request with the exact preview IDs for both the 30-app selection and the original 29 defaults in a fresh session.

### Final review

- [x] Record the offline results, the keyboard checks and the limits of simulated installation.
- [x] The user approved Restore Menu V1 as complete on 14 December 2026.

**14 December 2026.** The [offline suite](../tests/restore-menu.sh), both Bash syntax checks and `git diff --check` passed. All five acceptance groups passed against the recording installer. Diagnostics remained separate, project checksums stayed unchanged and no selections were saved. No forbidden commands ran. Live inventory checks, authentication, downloads and installations were outside this menu test.
