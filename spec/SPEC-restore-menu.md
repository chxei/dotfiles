# Fedora application restore menu — V1

Approved on 14 December 2026 · [`restore-menu` in the capability map](capability-map.md) · Depends on [`app-catalog` V2](SPEC-app-catalog.md) and [`app-installer` V1](SPEC-app-installer.md)

## Objective

When rebuilding my Fedora KDE workstation, I want to start with my usual apps checked, adjust the list for this machine and review what would happen. I can finish after the preview or explicitly request installation in the same session. My choices leave the next session's defaults unchanged.

## Command

After implementation, run this command as the desktop user in an interactive terminal. It accepts no arguments. Resolve project files relative to the script so it works from another directory too.

```bash
bash scripts/restore-menu.sh
```

Use a standalone entry point. The legacy [setup script](../setup.sh) installs prerequisites before showing a menu and [restore script](../scripts/restore.sh) combines application choices with system changes. Leave both paths untouched.

## Choose applications

Validate the complete [catalog](../apps.json) with the [existing validator](../scripts/validate-apps.jq) before opening the checklist. Keep that catalog in memory for the session.

- Show one scrollable `dialog` checklist in catalog order. Use each app's stable ID as its tag and show the name and preferred source type. Keep the ID visible so similar names are distinguishable.
- Check exactly the apps with `default: true`. Leave opt-ins unchecked. Omit every app with `preferred.type == "file"`. Show Krokiet once. Fallbacks and detection alternatives never become separate choices.
- Explain that Space toggles a row and **Preview** checks the selection. Include **Cancel**. Keep every row reachable by keyboard in an 80×24 terminal.
- Checking an app requests consideration for installation. Unchecking an app never removes it. Leave installed status, eligibility and source details to the installer preview.

For example, after turning off Bottom and adding the optional JDK, part of the checklist would read

```text
[ ] bottom       Bottom                              cargo
[X] joplin       Joplin                              flatpak
[X] krokiet      Krokiet                             cargo
[X] jdk-latest   Latest Fedora OpenJDK with JMODs    dnf

                  < Preview >     < Cancel >
```

Cancel or Esc discards the selection. An accepted empty selection or a catalog with no installable rows displays “No applications selected.” All three paths finish without invoking the installer or offering installation.

## Preview and confirmation

1. Accept only distinct tags from the displayed checklist. Reject the entire response if any tag is malformed, unknown or hidden. Build one JSON array of the checked IDs in catalog order. Keep it in memory for both calls.
2. Feed that array to [the installer](SPEC-app-installer.md#commands-and-selection) on standard input with no flags. Even an unchanged checklist sends its exact IDs. Reserve `--defaults` for direct installer use. Never pass positional IDs or substitute defaults for empty or failed input.
3. Show the complete preview on the terminal. Keep diagnostics separate on stderr. Allow time to read and scroll through the report before opening confirmation. Preserve the installer's explanations and use its exit status for control flow. Never parse its terminal text.
4. After preview exit `0` or `1`, ask **Install eligible applications from this selection?** in the same session. Offer **Install** and **No**, with **No** focused. Explain that eligibility will be checked again. On exit `1`, also warn that some selections need review and independent eligible apps can still proceed.
5. Only explicit **Install** sends the same array once more with `--apply`. The installer performs fresh checks and owns all transactions. Show its results and diagnostics directly. No automatic retry.

Compare the current catalog with the original before each handoff. Pass the original compact JSON in `DOTFILES_REVIEWED_CATALOG` for that installer process so the installer can compare its own snapshot as well. If the catalog changed or became unreadable, stop and ask the user to reopen the menu. Never silently rebuild the selection against new defaults or sources.

| Outcome | Menu exit and behavior |
|---|---|
| Cancel or Esc at the checklist, or nothing selected | `0` with no preview or apply |
| No, Enter on the default No, or Esc at confirmation | Return the preview status (`0` or `1`) without applying |
| Explicit Install | Return the installer's apply status (`0`, `1` or `2`) |
| Fatal preview, unexpected installer status, invalid input, missing tool, unusable terminal or dialog failure | `2` with an explanation on stderr and no further action |

An interruption or loss of terminal input must never count as confirmation. If installation has started, preserve the installer's partial results and cancellation reporting.

## Tech stack, project structure and style

Target Fedora 45 KDE with Bash 5, jq 1.8 and `dialog`. No build step. Keep the menu in `scripts/restore-menu.sh` and offline tests in `tests/restore-menu.sh`. Follow the [installer's Bash conventions](../scripts/app-installer.sh) with four-space indentation, lower-case function names, quoted arrays for dialog arguments and jq for JSON.

Keep dialog output separate from diagnostics and installer input. For example, the two handoffs below occur on opposite sides of confirmation.

```bash
# Preview the checked IDs.
printf '%s\n' "$selection" | DOTFILES_REVIEWED_CATALOG="$catalog" bash scripts/app-installer.sh

# Only after an explicit Install and a fresh catalog comparison.
printf '%s\n' "$selection" | DOTFILES_REVIEWED_CATALOG="$catalog" bash scripts/app-installer.sh --apply
```

## Testing strategy and success criteria

Run after implementation. Use a temporary checkout and home with simulated dialog responses and a recording installer. Capture arguments, standard input, output streams, call order and exit codes. Exercise real keyboard behavior in a terminal with a simulated installer.

```bash
bash -n scripts/restore-menu.sh
bash -n tests/restore-menu.sh
bash tests/restore-menu.sh
```

1. **Checklist.** The current 66 records yield 54 rows, 29 checked and 25 unchecked. All 12 detection-only records are absent. Repeat with a reordered, renamed catalog and names containing quotes, spaces and shell syntax. Verify literal labels, stable IDs and no command execution.
2. **Selection.** From outside the checkout, select only Bottom and the optional JDK. Expect exactly `["bottom","jdk-latest"]` on stdin for preview and confirmed apply, with only `--apply` added on the second call. Repeat with untouched defaults. Verify a new session always starts from the catalog.
3. **Consent.** Exercise cancel, Esc, empty selection, an empty checklist, default No, explicit Install and interruption. Check that a long preview is readable before confirmation. Only explicit Install after a usable preview reaches apply, at most once.
4. **Failures.** Exercise installer exits `0`, `1`, `2` and unexpected exits, missing tools, invalid catalog, bad tags, dialog errors and catalog changes before preview or apply. Verify the exit table, warning on preview exit `1` and preservation of diagnostics.
5. **Isolation.** Confirm unchanged catalog and legacy files, no saved selections and no direct audit, package manager, network, privilege or setup calls from the menu. Simulate every apply.

## Boundaries

- **Always** validate the catalog, preserve the reviewed IDs and use the [installer's result contract](SPEC-app-installer.md#preview-and-results).
- **Ask first** before changing an upstream interface, adding dependencies, saving choices or connecting the menu to the existing setup flow.
- **Never** evaluate catalog text as shell code, write to `apps.json` or `appsList.json`, bypass confirmation, or install prerequisites from the menu.

## Out of scope

- Saved profiles and changes to defaults require a separate decision about persistence.
- Backup, desktop settings, drivers and system provisioning belong to the wider setup workflow. V1 covers application selection only.
- Source selection, duplicate handling, downloads and installation checks stay with the catalog, audit and installer. Cleanup, repairs and migration remain separate decisions.
