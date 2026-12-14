# Fedora application installer — V1

Approved on 14 December 2026 · [`app-installer` in the approved map](capability-map.md) · Depends on [`app-catalog` V2](SPEC-app-catalog.md), its [approved variants](SPEC-app-catalog-variants.md) and [`app-audit` V1](SPEC-app-audit.md)

## Objective

When rebuilding my Fedora KDE workstation, I want to preview a selection, install only apps confirmed missing and see what changed. A rerun must leave existing copies alone, regardless of source. A failed method must never lead to a second copy.

The installer owns preview, package transactions, verified downloads and post-install checks. The catalog decides which sources are acceptable. The audit supplies local evidence. Use the observations in the [installer handoff](../tasks/audit-v1/todo.md#installer-handoff) only as a test fixture.

## Commands and selection

Run from the repository root after implementation. The first command previews the catalog defaults. The second installs only the defaults confirmed missing.

```bash
bash scripts/app-installer.sh --defaults
bash scripts/app-installer.sh --apply --defaults
```

- Accept only `--defaults` and `--apply`. Reject positional arguments, including app IDs. Preview unless `--apply` is present.
- With `--defaults`, select every entry marked `default: true` in catalog order. Ignore standard input for selection.
- Without `--defaults`, the future restore menu supplies one JSON array of selected IDs over standard input. Use exactly that selection, including any opt-ins. An empty array selects nothing. Reject missing or malformed input without falling back to defaults or prompting for IDs.
- Resolve paths relative to the script. Validate the complete catalog before any probe. Pass the ID array through [the existing resolver](../scripts/resolve-app-ids.jq) to map `czkawka` to `krokiet` and retain each canonical ID's first occurrence. Check membership and installability against the validated catalog.
- Reject invalid options, unknown IDs and any preferred `file` before acting on **any** ID. An empty defaults list selects nothing. Keep the same catalog throughout a run. Stop if it changes.
- For menu calls, compare the loaded snapshot with `DOTFILES_REVIEWED_CATALOG` before probing anything. Reject a mismatch with exit 2. Direct calls continue to load and validate the catalog independently.

### Preview and results

Use the same eligibility rules in both modes. Preview reads a fresh local audit. Show each selected name and ID, the decision and reason, observed copies and problems, and the exact proposed source for a missing app. Show required repositories, Flatpak scope and remote, or download repository, asset and destination. Label fallbacks as conditional and keep them in order.

Preview makes no changes, requests no privileges and uses no network. No transaction simulation, metadata refresh, release lookup, staging or selection file. Show known local blockers and identify checks deferred to apply, including remote availability and release verification. A preview never authorizes a later attempt.

```text
krokiet     skip           found data-bin/linux_krokiet_x86_64 · different-source
bottom      would install  cargo bottom --locked
jdk-latest  would install  dnf java-latest-openjdk-jmods · fedora or updates
joplin      review         cannot check AppImage · data mount unavailable
```

During apply, show each attempted source in order, its outcome and the verification evidence. Report the actual source even when a fallback succeeds. Summarize one final outcome per selected ID on stdout. Keep diagnostics on stderr. Preserve earlier results and identify unprocessed IDs if the run stops.

| Exit | Meaning |
|---|---|
| `0` | Each selection would install, was verified installed or was skipped with an existing, fully checked copy and no review finding. A source difference alone is fine. |
| `1` | At least one selection needs review, was blocked or failed. Continue with independent selections when safe. |
| `2` | Invalid invocation or catalog, missing core tools, unusable audit or another fatal run error. Stop the whole run. |

## One installation per selection

Consume [the audit JSON contract](SPEC-app-audit.md#json-contract-for-scripts) by canonical ID. Run `bash scripts/app-audit.sh --json` directly and check its exit status before reading the report. Audit exits 0 and 1 carry usable rows. An unrelated unchecked app must not block a fully checked selection. Fatal exit 2, unexpected exits or an unreadable report stop the run. Never parse terminal output or accept a previous report as authorization.

Process one ID at a time. Serialize competing apply runs. In apply mode, get fresh evidence immediately before each attempt. Repeat the check before committing a staged download. Recheck the destination and refuse collisions, including a file or link that appeared after preview. A previous transaction may have installed another selection as a dependency.

| Fresh observation for this ID | Decision |
|---|---|
| Any copy or remnant, including an alternative, another scope or a lower-priority source | Skip all methods. Show the evidence. Flag broken, duplicate, legacy, unverified or unchecked results for review. A legacy GTK copy alone requires migration review and does not prove Krokiet is installed. |
| Unknown status, unchecked evidence, missing or ambiguous row, or inconsistent fields | Stop for this ID and explain the gap. Never infer absence. |
| Exactly one consistent `missing` row with empty `copies`, `findings` and `unchecked` | Eligible for the next permitted attempt. Start with `preferred`. |

The only possible sequence is `preferred` followed by `fallbacks` in stored order, each at most once. Omission means no fallbacks. **Never execute `alternatives` or a `file` source.** Do not prefetch, probe remote fallbacks or start parallel methods.

### Attempt outcomes and post-install checks

Re-audit after each attempted installation, including failures. Apply the [approved stopping rules](SPEC-app-audit.md#one-installation-per-app) to the result and the transaction evidence together.

| Outcome | Required action |
|---|---|
| Command reports success | End the sequence immediately. Verify the attempted source as described below. Missing or inconclusive confirmation means review, with zero further attempts. |
| Confirmed clean failure | Advance exactly one position **only** if the fresh audit also confirms fully checked absence. If no fallback remains, report failure. |
| Any partial change, unexpected copy, unknown transaction state or incomplete check | Stop for review even if the command failed or the audit still says `missing`. Preserve the evidence. |
| Trust, release resolution or integrity check fails | Block the app. Never retry through another method to bypass the check. Cancellation stops the run. |

A clean failure needs positive evidence that the method failed before installing anything or rolled back completely. For example, a build failed before copying any executables or updating installation records. A nonzero exit and an empty audit alone cannot rule out a newly installed dependency, half-written launcher or unfinished transaction. A missing prerequisite or denied authorization is a blocker. Never clean up an installation to qualify for a retry.

For verified success require one newly observed, problem-free copy of the **attempted** target, a complete check for this ID and matching transaction evidence. Compare exact package and permitted origin, Flatpak ID/scope/remote, manager and package identity, or the verified download's installed target. A dependency, a similarly named executable or exit zero alone is insufficient. Never launch the app.

The audit compares against `preferred`. A correct fallback can therefore be `other` with `different-source`. Confirm it against that fallback's actual fields. For a preferred download the offline audit can report `unverified` with `download origin unverified`. Show the installer’s digest and target checks separately, retain the unchecked finding and stop for review. Never convert uncertain evidence into permission to retry.

## Source policy and package managers

Use [catalog priority](SPEC-app-catalog.md#installation-source-priority) for defaults and opt-ins alike. The reviewed order is system Flathub, Fedora DNF, RPM Fusion or a signed official vendor repository, an upstream-supported package manager, a verified upstream RPM/archive/binary, then an approved AppImage or COPR as a last resort. Catalog order breaks ties. Do not rerank at runtime. An outage, failure or remote listing cannot establish compatibility or qualify a new source.

Dispatch by source fields, never app ID, display name or catalog position. The examples below are inventory checks. They must work through the same rules as unrelated entries.

| Method | Apply contract |
|---|---|
| Flatpak | Install the exact application ID from the configured, trusted remote in the declared scope. Use `--app` and explicit `--system` or `--user`. All current preferences are system Flathub. Never substitute a runtime, another remote or a user installation. |
| DNF5 | Request one exact, case-sensitive RPM name per transaction. Constrain its origin and the repositories available for dependencies. Leave dependency resolution to DNF. Reject substitutions, removals and downgrades. |
| Cargo | Use `cargo install --locked` with the published crate name. Verify its installation record and recorded executables. The crate `bottom` provides `btm`. |
| npm | Use `npm install --global` with the full package name, including scope, in the audited user-writable prefix. Verify the exact global manifest and declared commands. |
| pipx | Use `pipx install` for the named distribution in the user's audited environment. Match the normalized main distribution and its commands. The current `pipx` app itself uses DNF. |
| Go | Use `go install` with the full catalog package path followed by `@latest`. Protect existing output paths and verify the embedded Go package path. |

Run as the selecting user with the same home, manager roots and installation scopes as the audit. Limit elevation to the authorized system operation. Never elevate language managers, bootstrap a missing manager, force a reinstall or overwrite an unrelated launcher.

### Repository restrictions

Check the actual configured source, enabled state and package signature verification before the transaction. A repo ID alone grants no trust. Block missing, disabled, unsigned or unverifiable sources. For example, block `antigravity-rpm` if it still has `gpgcheck=0`. No automatic repository setup, key imports or trust changes.

| DNF source | Allowed target origin |
|---|---|
| `repo: fedora` | `fedora` or `updates` only. The whole transaction stays within those two. |
| No `repo` | Restrict the whole transaction to `fedora` and `updates`. Existing copies still match by package name from any origin. |
| `rpmfusion-free` or `rpmfusion-nonfree` | Only the named family and its matching `-updates` channel. Never cross families. |
| Official vendor | Only the exact signed repository, including `charm`, `code`, `openai-chatgpt` and `antigravity-rpm` for their respective records. |
| COPR | Only the exact project reviewed for this app, mapped unambiguously to its trusted configured repository. No current selection authorizes COPR. |

For non-Fedora targets, allow dependencies only from the permitted target repositories and Fedora's pair. Restrict the whole transaction with DNF5 `--repo` and the requested package with `--from-repo` where their sets differ. The latter alone leaves dependency repositories unrestricted. Never pool selections with different restrictions or retry with unrestricted repositories. Check the installed build's origin against the permitted set.

Keep KeePassXC on the host RPM while its [autostart entry](../configs/.config/autostart/org.keepassxc.KeePassXC.desktop) requires `/usr/bin/keepassxc`. Foliate and Joplin use only system Flathub. Their RPMs are evidence. Keep `jdk-latest` an ordinary Fedora request for `java-latest-openjdk-jmods` with no fallback. DNF resolves the development tools and runtime. GraalVM and JDK 11 remain separate detection-only apps.

## Verified latest stable downloads

1. Resolve a `download` only when its turn is reached and the target is safe. Use the audit's roots for `home`, `opt` and `data-bin`. Require the data mount at `/run/media/chxei/data` before using its `bin` directory. Block inaccessible roots, escaping paths, symlink redirection and existing targets. Never mount a drive.
2. Fetch `https://api.github.com/repos/{owner}/{repo}/releases/latest` once per attempt. Require a valid published, non-draft, non-prerelease response and exactly one asset matching the catalog filename, case included. Require state `uploaded`, a positive integer asset ID and a `sha256:` digest with exactly 64 hexadecimal digits.
3. Fetch `https://api.github.com/repos/{owner}/{repo}/releases/assets/{id}` using that response's ID and `Accept: application/octet-stream`. Require successful HTTPS with certificate verification throughout, including redirects. Use private staging. Compare the complete bytes' SHA-256 with the published digest before extraction, permission changes or installation. No tag guessing, alternate releases, cached substitutes or unchecked URL fields.
4. Install only the verified payload. Refuse replacement atomically. Report release, asset ID, digest result and destination. Remove only this attempt's private staging files on exit. Never execute a downloaded application or an archive's setup script.

| Format | Installation and verification |
|---|---|
| `binary`, `appimage` | Place the verified bytes as a regular executable at the declared path. Recheck digest and permissions there. AppImages require tier 6 approval. |
| `archive` | Extract in isolation. Reject absolute or traversing paths, links, special files and ambiguous members. Require exactly one regular file matching the destination basename. Install only that file and verify the installed bytes against the extracted member. |
| `rpm` | Check exact package name and compatible architecture before passing the verified local RPM to DNF. Keep signature safeguards and restrict dependency repositories to Fedora and Updates. Verify the installed build against the artifact. |

For Krokiet, only a clean Cargo failure followed by confirmed absence can reach `qarmin/czkawka` asset `linux_krokiet_x86_64` at `data-bin/linux_krokiet_x86_64`. Cargo success, an existing binary or the old GTK Flatpak each means zero GitHub requests.

## Tech stack, project structure and style

Target Fedora 45 KDE on x86-64 with Bash 5, jq 1.8, the selected manager and local tools for HTTPS, SHA-256 and the declared format. No build step. Keep the command in `scripts/app-installer.sh` and offline tests in `tests/app-installer.sh`. Reuse [catalog validation](../scripts/validate-apps.jq), ID resolution and [the audit](../scripts/app-audit.sh). Keep catalog values as quoted data. Use descriptive lower-case functions, four-space Bash indentation and jq for JSON, as in [the catalog tests](../tests/app-catalog.sh).

```bash
validate() {
    jq -e -s -f scripts/validate-apps.jq "$@" >/dev/null
}
```

## Testing strategy and success criteria

Run after implementation as an ordinary user. Use temporary homes and inventories, a restricted command path, fake manager transactions and recorded HTTP fixtures. Count actual calls, arguments and order. Trap real network, elevation, app launches and host writes. Include the real audit against changing fixtures.

```bash
jq -e -s -f scripts/validate-apps.jq apps.json
bash tests/app-catalog.sh
bash tests/app-audit.sh
bash -n scripts/app-installer.sh
bash -n tests/app-installer.sh
bash tests/app-installer.sh
```

1. **Selection and preview.** Verify 29 defaults (15 DNF, 12 system Flathub, two Cargo), 25 opt-ins and 12 detection-only records. Reject positional IDs in both modes. Test menu input with opt-ins, an empty array, missing or malformed input and mixed valid and invalid IDs. None may implicitly select defaults. Test a small renamed catalog, reversed order, all exit codes and another working directory. Preview twice with identical results, no writes, no network and no install calls.
2. **Handoff replay.** With the [approved audit observations](../tasks/audit-v1/todo.md#task-10-verify-the-full-audit-offline) and prerequisites available, preview eight missing defaults and skip 21. Selecting `krokiet`, `7zz`, `zoxide`, `beekeeper-studio`, `cpu-x`, `hardware-probe` and `protonup-qt` produces seven skips and zero attempts. Never hard-code those observations.
3. **Safety.** Exercise a user Flatpak, alternative RPM, legacy GTK alone, duplicates, broken links, unknown origin, unmounted drive, incomplete and fatal reports, changed catalog and competing runs. A copy appearing after preview or during staging prevents installation. Unrelated unchecked rows do not suppress eligible IDs.
4. **Attempts.** Either or both Krokiet IDs yield one selection. Assert one Cargo success and no lookup, or one clean failure, a fresh audit, one release lookup and one verified asset fetch. Test multiple ordered fallbacks on another ID. Stop on exhaustion, residue despite `missing`, interrupted transactions, successful commands with failed verification and every uncertain result. Trap any attempt to install an alternative.
5. **Managers.** Check exact arguments, identity and post-install evidence for every manager. Test `qalc` → `qalculate`, `ShellCheck`, `bottom` → `btm`, scoped npm, normalized pipx, a Go lookalike and launcher collisions. Verify scope and remote for Flatpaks. A successful rerun makes zero transactions.
6. **Repositories.** Test Fedora and Updates for two unrelated targets, matching and wrong RPM Fusion channels, vendor signature checks and unapproved COPR. A competing third-party build or dependency cannot escape the allowed set. JMODs missing with or without the development package requires one Fedora transaction, JMODs present requires none.
7. **Downloads.** Exercise all four formats. Reject missing, duplicate or incomplete assets, prereleases, invalid IDs or digests, HTTPS downgrade, corrupt bytes, unsafe archives, mismatched RPMs and destination races. Check final contents and audit evidence, including `other` for a fallback and unverified origin for a preferred download. Failure must never publish unverified bytes or disturb existing files.

## Boundaries

- **Always** validate the full selection first, preserve evidence, enforce source restrictions and verify each attempt before considering another.
- **Ask first** before changing catalog or audit contracts, adding dependencies, approving new sources or changing compatibility decisions.
- **Never** execute detection alternatives, change defaults or saved selections, disable verification, run legacy setup scripts, remove existing copies or repair a failed installation automatically.

## Out of scope

The `restore-menu` module owns interactive choices and `dialog`. Defer bootstrap and repository provisioning, upgrades, cleanup, migration, runtime repairs, launch tests and compatibility reassessment. Each needs a separate decision beyond installing a missing selection.

## Open questions

None.
