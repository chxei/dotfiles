# Fedora application installer implementation plan

Installer [reviewed on 14 December 2026](todo.md#final-review) · [Approved installer V1](../../spec/SPEC-app-installer.md) · [Increment checklist](todo.md) · [Tested versions](../../TESTED-VERSIONS.md) · [Completed audit](../audit-v1/plan.md) · [Handoff evidence](../audit-v1/todo.md#task-10-verify-the-full-audit-offline)

## User flow

On Fedora 45 KDE, preview the missing defaults offline with `bash scripts/app-installer.sh --defaults`. Adding `--apply` requests installation and starts a fresh check. Without `--defaults`, read exactly one JSON array from standard input. An empty array selects nothing. Never take IDs as arguments.

The [audit fixture](../audit-v1/todo.md#task-10-verify-the-full-audit-offline) produces eight proposed installs and 21 skips for the 29 defaults. These counts describe one workstation at one point in time. They belong only in tests.

## Design

- **Selection.** Keep one Bash entry point in `scripts/app-installer.sh`. Resolve the project relative to the script, validate a snapshot of [apps.json](../../apps.json) with [the validator](../../scripts/validate-apps.jq) and normalize the whole selection with [the resolver](../../scripts/resolve-app-ids.jq). Check every canonical ID before probing. Preserve selection order. Stop if the catalog changes, including changes to fallbacks or alternatives that audit rows omit.
- **Decisions.** Use `scripts/app-installer.jq` for checking selected [audit rows](../../spec/SPEC-app-audit.md#json-contract-for-scripts), matching attempted sources and rendering evidence. Invoke [the audit](../../scripts/app-audit.sh) directly with `--json`. Capture its status before parsing. Exits 0 and 1 permit per-ID decisions. A bad report or unexpected exit stops the run. Preview uses one report. Apply serializes competing runs and audits immediately before each method, before publishing staged results and after every attempt.
- **Execution.** A single Bash loop owns progression through `preferred` and ordered `fallbacks`. Source functions take quoted data, perform their own prerequisite and trust checks and return transaction evidence. No function chooses the next method. The [catalog](../../spec/SPEC-app-catalog.md#installation-source-priority) owns compatibility and order. Never dispatch on app identity, run `alternatives` or install a `file`.
- **Reporting.** Show what was found, the proposed or attempted source, reasons and any remaining uncertainty. Keep one final outcome per ID on stdout and diagnostics on stderr. Follow the [installer exit codes](../../spec/SPEC-app-installer.md#preview-and-results) independently of the audit exit code. Continue safe, independent selections after a per-app problem. On a fatal error or cancellation, preserve prior results and identify the unfinished selections.

## When another attempt is safe

| Evidence | Action |
|---|---|
| Any copy or remnant before an attempt | Skip every method. A different source alone is fine. Keep duplicate, broken, legacy, unverified and unchecked evidence visible for review. |
| No unique, consistent, fully checked `missing` row | Stop for that ID. A row must match the catalog and contain empty `copies`, `findings` and `unchecked` to establish absence. |
| Success reported | End attempts. Require matching transaction evidence and one healthy copy of the attempted target. An approved fallback can match `other`. Preserve any unverified download origin for review. |
| Failure proven to have made no installation changes, plus newly confirmed absence | Advance once to the next approved method if available. For Cargo, require evidence of a failed build before publication and unchanged executable and installation records. |
| Anything else | Stop. This includes uncertain or partial changes, missing tools, trust failures and unexplained command failures even with an empty audit. Never repair or remove files to permit a retry. |

## Order and review points

| Increments | Demonstration at review |
|---|---|
| [1–2](todo.md#task-1-preview-a-validated-selection) | Preview defaults and menu input with no writes. Replay the audit handoff. |
| [3–5](todo.md#task-3-serialize-apply-runs) | Skip existing copies under lock, verify Cargo and prove which failures allow one more attempt. |
| [6–7](todo.md#task-6-install-a-verified-executable) | Reach GitHub only when eligible. Publish verified binaries, AppImages and archive members without replacing files. |
| [8–10](todo.md#task-8-restrict-fedora-transactions) | Verify Fedora, restricted third-party repositories and local RPMs, including dependency origins. |
| [11–12](todo.md#task-11-install-exact-flatpak-apps) | Verify Flatpak scope and trust. Restore all missing defaults in fixtures and rerun with zero transactions. |
| [13–14](todo.md#task-13-install-scoped-npm-packages) | Verify npm and pipx identities and launcher protection under the selecting user. |
| [15–16](todo.md#task-15-install-go-tools) | Verify Go build identity and demonstrate the entire [acceptance suite](../../spec/SPEC-app-installer.md#testing-strategy-and-success-criteria) offline. |

Build the decision logic before enabling any transaction. Incomplete methods must block safely. Once the attempt rules are tested, manager and HTTP fixtures can be prepared independently. Integrate sequentially because the entry point, matching rules and tests are shared. Archive handling depends on verified downloads. Local RPMs also need the DNF restrictions. Keep unfinished work disconnected from the legacy scripts and menu.

## Risks to prove before enabling a method

| Risk | Required proof |
|---|---|
| DNF5 can accept a provider or enable a disabled repo. Its `--from-repo` leaves dependencies unrestricted. | Inspect effective configuration and package signature policy before selecting repositories. Restrict the whole transaction with `--repo`. Narrow the target with `--from-repo` when needed. Check the exact resolved actions before authorizing them and the installed build and origin afterwards. Block any path that could import keys or change trust. |
| A manager could write outside the audited root or replace an unrelated command. | Bind the transaction to the same user, root and scope as the audit. Prove collision protection with pre-existing files and links. Elevate only the specific authorized system operation. |
| A destination or mounted drive could change while fetching an asset. | Stage privately on the target filesystem, recheck the mount, parents, target and audit, then publish with an atomic operation that refuses replacement. Verify final contents and permissions. Remove only private staging. |

## Verification

Start each increment with a failing offline fixture. Follow [the audit suite](../../tests/app-audit.sh) with temporary projects, homes, inventories and a restricted command path. Use the real audit with changing inventories and inject malformed reports only in isolated copies. Log exact arguments and order for fake transactions and HTTP responses. Trap real elevation, network access, host writes and launches. Keep test controls out of the production interface.

Run these checks after each implementation increment. No build step is required. Record results in the checklist and commit each verified change separately.

```bash
jq -e -s -f scripts/validate-apps.jq apps.json
bash tests/app-catalog.sh
bash tests/app-audit.sh
bash -n scripts/app-audit.sh
bash -n scripts/app-roots.sh
bash -n scripts/app-installer.sh
bash -n tests/app-installer.sh
bash tests/app-installer.sh
git diff --check
```

## Scope

The [four-module map](../../spec/capability-map.md) and approved contracts stand. No open product decisions. Review any proposed new dependency, source, compatibility change or contract change first. Leave live installs, repository provisioning, the restore menu, cleanup, upgrades, migration and runtime repairs outside this work.
