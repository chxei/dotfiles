# Fedora application audit — V1

Approved on 14 December 2026 · [`app-audit` in the capability map](capability-map.md) · Depends on [`app-catalog` V2](SPEC-app-catalog.md) with the [approved catalog changes](SPEC-app-catalog-variants.md)

## Objective

Before restoring my Fedora KDE workstation, I want to see which catalog apps are missing, installed another way, duplicated or visibly broken. For each finding, show the preferred source, the local evidence and anything the audit could not check. The future installer must be able to distinguish confirmed absence from uncertainty without parsing terminal text.

Audit every logical app in [`apps.json`](../apps.json) once, in catalog order. The inventory has 29 defaults, 25 opt-ins and 12 detection-only apps. Show missing defaults separately from absent optional apps. A preferred `file` means detection only, even when a packaged alternative exists. Take all source choices from the catalog. Never recalculate the installation priorities during an audit.

## Commands

Run these commands from the repository root once the audit is implemented. The first prints the full report. The last lists apps with evidence of another installation source.

```bash
bash scripts/app-audit.sh
bash scripts/app-audit.sh --json
bash scripts/app-audit.sh --json | jq -r '.apps[] | select(.findings | index("different-source")) | .id'
```

Resolve the catalog and validator relative to the script. Validate the complete input before probing the host. Write only the requested report to stdout. Send fatal diagnostics to stderr.

| Exit | Meaning |
|---|---|
| `0` | A complete report was produced. Missing apps, duplicates, broken copies and source differences are valid results. |
| `1` | A report was produced with one or more unchecked items. Keep all usable results and explain each gap in the report. |
| `2` | Invalid arguments, unreadable or invalid catalog, missing core tools or a fatal reporting error. No usable report. |

## Reading the report

The terminal report shows the app name and ID, selection group, expected source, observed copies, findings and reasons. Summarize missing defaults, absent opt-ins and absent detection-only entries separately. Count each ID once per finding. The same app can contribute to multiple findings.

In this example, a system Flatpak is installed and a separate AppImage lacks execute permission.

```text
Joplin (joplin) · default · found · duplicate, different-source, broken
  Preferred  system Flathub  net.cozic.joplin_desktop
  Found      system Flathub  net.cozic.joplin_desktop
  Found      data-bin/appimages/joplin.appimage  (not executable)
```

### JSON contract for scripts

Emit one JSON object with an `apps` array. Each row carries the catalog's `id`, `name`, `default` and `preferred`, plus the following fields. Preserve empty arrays. Keep output deterministic for identical observations.

| Field | Meaning |
|---|---|
| `status` | `found` when at least one copy or broken remnant is evident. Otherwise `unknown` if any relevant check is unresolved, or `missing` if all checks confirmed absence. |
| `copies` | One record per distinct observed installation. Each has a `source` object, `match`, an array of associated `paths` and a `problems` array of concrete faults. Use catalog source fields for observed identities. Report RPMs as package names with any known repo, and local files by root and relative path. |
| `copies[].match` | `preferred` for a confirmed match, `other` for a confirmed difference, `unverified` for inconclusive attribution, or `detection-only` for every copy when the preferred type is `file`. |
| `copies[].ref` | For Flatpak copies, the full deployed reference `app/ID/architecture/branch`. Scope and remote remain in `source`. |
| `findings` | Include `duplicate` for two or more distinct copies, `different-source` for any `other` copy, `legacy` for the superseded Czkawka GTK frontend and `broken` for any nonempty `problems`. Keep all applicable findings, even if the preferred copy works. |
| `unchecked` | An array of objects with `source` and `reason` for failed checks, uncertain ownership or unverified matches. A nonempty array makes the report incomplete even when the app is found. |

For example, if the data drive is offline, Joplin with a confirmed Flatpak is `found` with an unchecked AppImage path. Without the Flatpak or RPM it is `unknown`. In neither case can the audit rule out an AppImage.

## One installation per app

Multiple catalog variants are ways to satisfy one selection. Only distinct copies actually found on disk count as duplicates. The audit checks all sources so it can report existing duplicates. It executes no installation method.

**Krokiet satisfies the former Czkawka selection.** Report one `krokiet` row. An installed Cargo crate or the existing `data-bin/linux_krokiet_x86_64` executable satisfies the selection when no fault is evident. If only the old GTK Flatpak exists, show it as legacy Czkawka with `different-source` and flag it for migration review. Never claim Krokiet itself is installed from that evidence. If both exist, report both under the same ID and flag `duplicate`.

The future installer consumes a fresh report by canonical ID. Deduplicate selections before attempting any method and apply these rules per app.

| Observation | Required installer behavior |
|---|---|
| Any existing copy, including a lower-priority variant | Skip installation. Report broken, legacy or duplicate copies for review. Never overwrite or remove them. |
| Unknown, unchecked, missing row or fatal report | Stop for the affected app. A fatal report stops the whole run. |
| Selected, installable app confirmed `missing` | Attempt `preferred` first. Only explicitly approved `fallbacks` may follow, one at a time in priority order. Never execute an `alternatives` entry. |
| Successful attempt | Stop immediately for that app. Verify the result. If verification is inconclusive, report it and stop. |
| Failed attempt | Re-audit before proceeding. Try the next approved variant only if the attempt left no partial installation and the fresh result confirms `missing` with no unchecked evidence. Stop on any residue, uncertainty or exhausted list. |

For example, if Cargo installs Krokiet successfully, skip the GitHub lookup. If Cargo fails cleanly and a fresh audit confirms absence, the installer may resolve and verify the latest stable binary once. A rerun that finds either copy makes zero attempts.

## Evidence rules

Inspect the preferred source, every approved fallback and every detection alternative, even after a match. Restrict discovery to catalog identities and the current user's and system's relevant inventories. A package listing in a remote repository, a similar name or a command on `PATH` alone cannot establish installation.

| Source | Local evidence and comparison |
|---|---|
| DNF | Match the exact installed RPM name, preserving case. Compare a required `repo` against the recorded origin of the installed build only. Accept `updates` for `fedora` and the corresponding RPM Fusion updates channel for the same free or nonfree family. With no required repo, match by package and display any known origin. An unknown required origin leaves the package found with an unverified match. Ignore old transaction records. |
| Flatpak | Inspect active deployments of each exact app ID in the system and user installations. Compare scope and origin with the catalog. Count each scope, architecture and branch separately. Exclude runtimes and the `current` alias. An inaccessible installation or unreadable deployment leaves an unchecked result. |
| npm | Resolve the configured global package directory with offline `npm root --global`, with logging, caching, scripts and update checks disabled. Read only the catalog packages' `package.json` files. Require the full name including scope and inspect the declared `bin` targets. An unavailable root or invalid manifest leaves the check unresolved. |
| pipx | Read `venvs/*/pipx_metadata.json` under `PIPX_HOME`, the legacy `~/.local/pipx` if present, or the user's XDG data directory under `pipx`. Do not invoke pipx, which can create logs. Match the main distribution case-insensitively with runs of hyphens, periods and underscores treated as one hyphen. Inspect the environment's declared commands and count separate environments separately. |
| Cargo, Go | Check Cargo installation records and Go executable build metadata respectively. Match the exact manager and package. Recognize the `bottom` crate even though its command is `btm`. Keep the full Go package path. Resolve `GOBIN`, then the first `GOPATH` entry's `bin`, then `~/go/bin`. Exported values override the corresponding `go env -w` settings. Respect `GOENV`, including `off`. |
| File | Check only the recorded path under `home` (`$HOME`), `opt` (`/opt`) or `data-bin` (`/run/media/chxei/data/bin`). Verify the [data mount](../scripts/fstab-add-data-mountpoint) is available before judging paths under it. A leftover directory alone proves nothing. |
| Download | Look for the recorded RPM or executable target. Show the observed package or path. A standalone Krokiet binary distinct from a Cargo installation matches `other`. Presence alone cannot verify the release or how it arrived. Keep attribution unverified when the source cannot be distinguished from the preferred method. Release lookup, download and integrity verification belong to the installer. |

Flatpak can create a user repository or system cache while listing apps. Read the remote and commit from the local `active/deploy` record instead. Require the commit to match the active directory. Treat unsupported records as unchecked. Read Go's saved settings as literal data to avoid initializing telemetry.

### Copies, faults and incomplete checks

- Count physical installations, keeping all supporting paths. Merge symlinks and hard links to the same file, an RPM and its owned executable, or a managed tool and its linked launcher. Use the owning package as the source when known. Separate standalone files count separately even when their contents match. If ownership is ambiguous, explain the uncertainty instead of asserting a duplicate.
- Report a dangling link, a non-regular or non-executable target, or a script's missing absolute interpreter as broken when the relevant paths are accessible. Inspect launcher metadata without evaluating it. A package record alone gives no guarantee the app can launch.
- Distinguish a confirmed missing path from an inaccessible directory, denied metadata access or an unavailable mount. Treat a failed probe, unavailable inventory or malformed result as unchecked. A missing manager command alone cannot prove an empty inventory. Keep checking independent sources.

## Tech stack, project structure and style

Target Fedora 45 KDE on x86-64 with Bash 5, jq 1.8 and local read-only inventory tools. No build step or network access is required.

| Path | Role |
|---|---|
| [`apps.json`](../apps.json), [`scripts/validate-apps.jq`](../scripts/validate-apps.jq) | Existing catalog and validation contract. |
| `scripts/app-audit.sh` | Command for both report formats, using one set of observations. |
| `scripts/app-audit.jq` | Match observations, merge copies and render the terminal and JSON reports. |
| `tests/app-audit.sh` | Offline Bash tests with temporary inventories and file trees. |

Follow [the catalog tests](../tests/app-catalog.sh). Use four-space Bash indentation, descriptive lower-case function names, quoted paths and jq for JSON. Keep validation output out of the report.

```bash
validate_catalog() {
    jq -e -s -f scripts/validate-apps.jq apps.json >/dev/null
}
```

## Testing strategy and success criteria

Use isolated fixtures as an ordinary user. Include successful, empty and unavailable evidence for each source type. Run these checks from the repository root after implementation.

```bash
jq -e -s -f scripts/validate-apps.jq apps.json
bash tests/app-catalog.sh
bash -n scripts/app-audit.sh
bash -n tests/app-audit.sh
bash tests/app-audit.sh
```

1. **Coverage.** The revised catalog yields 66 distinct rows and the three expected group counts. Reordering the catalog changes only row order. A smaller valid fixture works. Invalid input exits 2 before any probe.
2. **Source differences.** A Foliate RPM alone is found with `different-source`. A user-only Joplin Flatpak differs from system Flathub. Test a wrong remote, a wrong required RPM repo, an unknown origin and an old build from another repo.
3. **Duplicates.** A Flatpak plus a separate AppImage for Joplin or LosslessCut produces one row and two copies. Two distinct Mornye files, one non-executable, produce both `duplicate` and `broken`. An RPM owning `/opt/viewer/viewer` and a pipx tool linked from `~/.local/bin` each count once.
4. **Identity.** A Krokiet binary alone satisfies the former Czkawka selection. Test Cargo alone, legacy GTK alone, both frontends, neither and an inaccessible data drive. Expect one row in each case. Test `qalculate`, `ShellCheck`, Cargo's `bottom`, scoped npm names, normalized pipx names and exact Go paths. A packaged alternative cannot make a detection-only app installable.
5. **Failures.** Simulate pipx launchers with missing Python interpreters, a dangling symlink, an inaccessible directory, a failed manager and an unmounted drive. Verify the distinction between broken, missing and unknown, including the two Joplin cases above. Exercise all four download formats without fetching anything.
6. **Repeatability and safety.** Compare terminal and JSON results and all three exit codes. Run twice from different working directories with a temporary home, controlled tool paths and no network. Fail on unexpected writes, app launches or installer calls. Verify unchanged catalog, checkout and fixture contents.
7. **Fedora packages.** Verify that two unrelated packages from `updates` satisfy a `fedora` source. Check only the requested RPM. An installed dependency alone cannot satisfy the selection.

### Verification scope

The offline suite exercises the full catalog with empty and mixed inventories, reversed row order, missing commands and failed probes. It compares terminal rows with JSON, checks group totals and compares repeat runs byte for byte. It also checks fixture metadata and file hashes and traps unexpected network, installer, privilege and application commands on a restricted path.

The live catalog uses npm for Angular CLI and Codex CLI. It lists pipx itself as a Fedora package. The pipx application tests use synthetic environments, so no live Python tool needs to be installed. The audit inspects executable paths and absolute interpreter paths. It cannot determine whether imports resolve or a program runs successfully.

## Boundaries

- **Always** validate first, treat catalog values as data, preserve evidence and explain uncertainty. Use only local queries that leave the workstation unchanged.
- **Ask first** before adding a runtime dependency, widening discovery beyond catalog identities or changing the catalog or the installer-facing contract.
- **Never** use privilege escalation, refresh repositories, enable sources, mount drives, execute audited apps, source launchers, write selections or run setup and restore scripts.

## Out of scope

- Installation previews, repository trust checks, downloads and installation belong to `app-installer`. Interactive choices belong to `restore-menu`.
- Defer discovery of uncataloged software, system-wide Java diagnostics, runtime repairs and duplicate cleanup. Each needs evidence or permissions beyond this read-only audit.
- Defer app launch tests, feature compatibility decisions and version upgrades. Local presence cannot establish compatibility or currency.

## Open questions

None. Approval includes the report fields, exit codes and installer handoff.
