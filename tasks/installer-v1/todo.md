# Fedora application installer checklist

Installer [reviewed on 14 December 2026](#final-review) · [Plan](plan.md) · [Approved specification](../../spec/SPEC-app-installer.md) · [Tested versions](../../TESTED-VERSIONS.md) · [Audit handoff](../audit-v1/todo.md#installer-handoff)

Each task includes the [standard offline checks](plan.md#verification). The verification item names the additional case to exercise in `bash tests/app-installer.sh`. At each checkpoint, record the evidence and review the results before continuing. All transactions, privileges and HTTP responses below are simulated.

## Task 1. Preview a validated selection

**Dependencies** — None. **Scope** — M. **Files** — `scripts/app-installer.sh`, `scripts/app-installer.jq`, `tests/app-installer.sh`.

- [x] Validate the full catalog relative to the script. Select defaults in catalog order while ignoring stdin, or take one JSON array from stdin. Use the existing resolver, preserve first occurrence and validate every ID before any probe. Only `--defaults` and `--apply` are valid flags. Keep apply blocked until Task 3.
- [x] Preview a small selection through the real JSON audit. Show names, IDs, decisions, evidence and exact sources. Only a fully checked absence can produce a proposed install. Empty selections succeed without probing.
- [x] **Verify** from another directory with opt-ins, both Krokiet IDs, reordered or renamed records and empty defaults. Reject absent, malformed or multiple input documents, positional IDs in both modes, unknown options, missing tools and mixed selections containing invalid or detection-only IDs. Expect exit 2 with no probes.

The catalog, audit and initial installer suites and both installer syntax checks passed. The isolated preview used the real audit against a renamed test catalog. Invalid input and empty selections made zero inventory calls. Installation was disabled at this stage.

## Task 2. Replay the audit handoff

**Dependencies** — 1. **Scope** — M. **Files** — `scripts/app-installer.sh`, `scripts/app-installer.jq`, `tests/app-installer.sh`.

- [x] Check the audit exit before parsing a single report. Handle exits 0 and 1 by selected row. Reject unusable reports as fatal. Skip any copy. Report review findings, unknown status and missing, conflicting or malformed rows without suppressing unrelated eligible selections.
- [x] Show required repositories, scopes, manager targets, download details, conditional fallbacks in order and locally visible blockers. Label deferred remote checks. No locks, staging, privilege requests, selection files, transaction simulation or network in preview.
- [x] **Verify** two identical previews of the [handoff fixture](../audit-v1/todo.md#task-10-verify-the-full-audit-offline) with all prerequisites. Expect eight proposals and 21 skips for defaults, seven skips when selecting the seven different sources, and unchanged inputs. Exercise exits 0, 1 and 2, legacy GTK, duplicate, dangling link, unknown origin, unavailable mount and a failed unrelated probe.

### Review after Tasks 1–2

- [x] Compare the preview with the fixture and inspect call logs for zero changes. Confirm that no invocation accepts IDs as arguments or derives defaults from missing input.
- [x] Review the preview with the user before starting apply.

All three offline suites, Bash syntax checks and whitespace checks passed on 14 December 2026. The 66-row fixture produced 58 found apps and eight missing defaults. Both previews had identical output and probe logs. The tests found no unexpected commands or changed inputs. Incomplete Flatpak identities, duplicate rows and changed catalog data all prevented an install proposal for the affected app.

Running `bash scripts/app-installer.sh --defaults` from the checkout, or using its absolute path elsewhere, previews the defaults. The read-only check from outside the checkout on `kfedora` exited 0 with eight proposals and 21 skips. The seven [different-source selections](../audit-v1/todo.md#task-10-verify-the-full-audit-offline) were all skipped. The preview checks local evidence and tool availability. Remote availability, repository trust and release verification remain deferred. No installation path was enabled at this checkpoint.

## Task 3. Serialize apply runs

**Dependencies** — 2. **Scope** — M. **Files** — `scripts/app-installer.sh`, `scripts/app-installer.jq`, `tests/app-installer.sh`.

- [x] Hold an exclusive lock throughout apply. Check the original catalog around audits and before acting. Recheck each ID individually under the lock. Skip existing copies and block any method without a verified execution path.
- [x] Preserve one final outcome per selected ID on stdout, with diagnostics on stderr. Keep earlier results and mark remaining work on cancellation or fatal failure. Continue safe independent selections after a per-ID block.
- [x] **Verify** two competing processes, a copy appearing after preview, a changed fallback list, a cancelled run and a later fatal audit. Assert no stale decisions, no overlapping attempts and lock release on exit.

The offline suites and syntax checks passed. Two apply processes competed for the same home directory lock. The second stopped before probing, and a later run acquired the released lock. A changed fallback list, cancellation and a second audit failing after a skip all preserved the expected outcomes.

## Task 4. Verify a Cargo installation

**Dependencies** — 3. **Scope** — M. **Files** — `scripts/app-installer.sh`, `scripts/app-installer.jq`, `tests/app-installer.sh`.

- [x] For an eligible Cargo source, run `cargo install --locked` once for the exact crate in the audited user root. Protect existing executables. Record the method and outcome and re-audit even after a failure.
- [x] Require one new healthy copy with matching Cargo metadata and executables. End the sequence on success even when evidence is missing. Keep every unexplained failure under review.
- [x] **Verify** `bottom` providing `btm`, an unrelated launcher, a missing executable, and Krokiet success followed by a second run. Expect one install, no GitHub calls and no GTK or RPM alternative.

All offline checks passed with a simulated Cargo manager in a private root containing a space. The audit confirmed the recorded `btm` and Krokiet binaries. A second run issued zero transactions. A missing record or missing executable after a successful command required review. The simulated launcher collision left the existing file unchanged.

## Task 5. Prove when a fallback is allowed

**Dependencies** — 4. **Scope** — M. **Files** — `scripts/app-installer.sh`, `scripts/app-installer.jq`, `tests/app-installer.sh`.

- [x] Attempt each approved method at most once in catalog order. Require positive clean failure evidence and a fresh fully checked absence before advancing. Compare post-install evidence with the actual attempted source, including a valid `other` match.
- [x] Block missing prerequisites, denied authorization, integrity failures, interruption, uncertain results and changes to installation records or executables. Exhaustion reports failure. No cleanup to permit a retry.
- [x] **Verify** multiple ordered fallback crates on a synthetic app. Check the call sequence for clean build failure, exhaustion, residue despite `missing`, a new copy, unchecked evidence, successful command with failed verification and cancellation. Trap all alternatives.

### Review after Tasks 3–5

- [x] Inspect the audit and transaction order. Demonstrate that a nonzero exit plus an empty audit cannot authorize the next method. Confirm a rerun skips existing copies.
- [x] Review the Cargo results with the user before enabling verified downloads.

**Behavior at this checkpoint.** Cargo was the first enabled method. A competing apply run using the same home exited before probing. Tasks 6–7 add verified downloads.

**Evidence for a retry.** Require Cargo exit 101, a numbered Rust compiler error and a single unsuccessful build completion in Cargo's JSON stream. Compare the installed executables and tracking files before and after the failure using file metadata and SHA-256. Require a complete post-attempt audit confirming absence, then check again before starting the next method. Inconclusive failures stay under review.

**Offline results.** All three suites, both installer syntax checks and whitespace checks passed. The real audit and a simulated Cargo command showed two clean failures followed by one verified fallback with `different-source`. The next run skipped that installation. Unexpected files, altered records, stale executables, conflicting build output, interruption, an unchecked inventory and a copy appearing between attempts each stopped the sequence. No live transaction, elevation or HTTP request ran. Actual Cargo build output and network behavior remain untested on the workstation.

## Task 6. Install a verified executable

**Dependencies** — 5. **Scope** — M. **Files** — `scripts/app-installer.sh`, `scripts/github-asset.jq`, `scripts/app-installer.jq`, `tests/app-installer.sh`.

- [x] Check the declared root, mount, parent paths and destination. Only then request GitHub's latest published stable release once. Require one exact uploaded asset, a positive integer ID and a valid SHA-256 digest. Fetch by that ID as octet-stream over verified HTTPS, including redirects.
- [x] Verify private bytes before changing permissions. Re-audit and recheck paths before atomically publishing a binary or approved AppImage without replacement. Check final bytes and execute permission. Report release, ID, digest and target. Preserve any `download origin unverified` finding and remove only private staging on exit.
- [x] **Verify** a clean Krokiet build failure, a fresh absence, one lookup of `qarmin/czkawka` and one fetch of `linux_krokiet_x86_64` to the declared data-bin path. Require zero requests on Cargo success or any existing copy. Reject unpublished or prerelease data, missing or duplicate assets, invalid fields, HTTPS downgrade, corruption, symlinks, mount loss and racing destinations.

All three offline suites passed. After a simulated clean Cargo failure, Krokiet needed one latest release lookup and one asset fetch. The installed bytes matched the published digest and the next run skipped all attempts. The AppImage fixture retained its unverified origin. Tests covered bad metadata, certificate and redirect errors, corrupt bytes, a moved parent, a lost mount, a competing installation and a file created immediately before publication. No staging files remained after success, failure or cancellation.

## Task 7. Publish one verified archive member

**Dependencies** — 6. **Scope** — M. **Files** — `scripts/app-installer.sh`, `scripts/app-installer.jq`, `scripts/extract-app.py`, `tests/app-installer.sh`.

- [x] Apply the same release and digest checks before inspecting an archive. Reject absolute and traversing paths, links, special files and ambiguous members. Extract in isolation and publish only the unique regular file matching the destination basename.
- [x] **Verify** a nested match, missing and repeated names, unsafe siblings, a setup script and a destination race. Compare final bytes with the extracted member and ensure no script ran and no other member was published.

### Review after Tasks 6–7

- [x] Inspect fixture request counts, checksums, final permissions and staging cleanup on success, failure and interruption. Compare a verified fallback with an unverified preferred download.
- [x] Review the download and archive results with the user before starting DNF transactions.

**Behavior at the download checkpoint.** Preview is the default. With `--apply`, the installer can install Cargo crates and verified GitHub binaries, AppImages and archive members. Krokiet's binary is the only download in the approved catalog. The destination directory must already be writable and support hard links. RPM downloads remain blocked until Task 10.

**Archive checks.** The archive reader uses Python 3's standard library, already included in [Fedora setup](../../scripts/preSetup.sh). It inspects TAR and ZIP entries and streams one regular file into private staging. The offline tests confirmed the published bytes matched the selected member. Corrupt bytes never reached the extractor. Unsafe siblings, ambiguous names and a competing destination prevented publication.

All three suites, both installer syntax checks and whitespace checks passed. Tests used the real audit, checksums and filesystem operations in temporary directories with simulated Cargo and HTTP responses. Live GitHub access, TLS negotiation and installation on the workstation were not exercised.

## Task 8. Restrict Fedora transactions

**Dependencies** — 5. **Scope** — M. **Files** — `scripts/app-installer.sh`, `scripts/app-installer.jq`, `scripts/dnf-transaction.py`, `tests/app-installer.sh`.

- [x] Check effective configuration, enabled state, trusted origin and package signature enforcement before using DNF5. For `repo: fedora` and omitted `repo`, constrain the full transaction to Fedora and Updates. Prevent key imports, repository changes, substitutions, removals, upgrades and downgrades.
- [x] Request one exact, case-sensitive name. Let DNF resolve dependencies. Verify the installed build, permitted origin and fresh audit evidence. Keep name-only matching for existing copies without a required repo.
- [x] **Verify** `qalc` → `qalculate`, `ShellCheck`, two unrelated Fedora targets and a competing provider or dependency. Expect one request for `java-latest-openjdk-jmods` with or without an existing development package, zero when JMODs are present. Keep KeePassXC on the host RPM.

All three offline suites, both Bash syntax checks and whitespace checks passed. The installer checked effective Fedora 45 repository settings before resolution and again at the confirmation prompt. Only the inspected DNF5 transaction could receive a single approval after a fresh audit. Disabled channels, a changed source, other actions, a competing copy or a key prompt received none. Mismatched builds and origins required review.

The parser also matched a real DNF5 plan for `micro` in a disposable install root using cached metadata. Closed input declined the transaction. No elevated operation ran.

## Task 9. Restrict third-party repositories

**Dependencies** — 8. **Scope** — M. **Files** — `scripts/dnf-transaction.py`, `tests/app-installer.sh`.

- [x] Allow only the specified RPM Fusion family and its updates, the exact trusted vendor, or an explicitly approved and unambiguously mapped COPR project. No current app authorizes COPR. Narrow targets with `--from-repo` and dependencies with `--repo` to the permitted set plus Fedora and Updates.
- [x] **Verify** both Fusion families, cross-family rejection, exact vendor identities, disabled or substituted sources, `antigravity-rpm` with `gpgcheck=0`, unapproved COPR and a wrong post-install origin. Inspect every argument for separate transactions with no unrestricted retry.

All offline checks passed. Each third-party fixture used a separate restricted transaction. The target was confined to one vendor or a single RPM Fusion family. A dependency from another family blocked approval. All four vendor endpoints were tested with simulated signing enforcement. Unapproved projects never reached DNF.

On this workstation the effective configuration matched both Fedora channels, both RPM Fusion pairs and the Charm, Code and OpenAI endpoints. `antigravity-rpm` failed the signature policy and remains unchanged. A cached, unprivileged DNF5 plan for `pipewire-codec-aptx` selected `rpmfusion-free-updates` in a temporary install root. Closed input declined it.

## Task 10. Install a verified local RPM

**Dependencies** — 6, 8. **Scope** — M. **Files** — `scripts/app-installer.sh`, `scripts/app-installer.jq`, `scripts/dnf-transaction.py`, `tests/app-installer.sh`.

- [x] Reuse verified release retrieval. Require an exact RPM name, compatible architecture and trusted signature before passing the verified local file to DNF. Re-audit before committing. Keep Fedora and Updates as the only dependency sources.
- [x] **Verify** a matching installed build against the artifact. Reject a wrong name, architecture, signature, installed build, extra repository or a newly appeared copy. Retain audit uncertainty about download origin.

### Review after Tasks 8–10

- [x] Inspect target and dependency sources separately. Demonstrate that no action can enable a disabled source, accept an untrusted key, remove a package or bypass verification.
- [x] Review the DNF and local RPM results with the user before starting Flatpak.

**Behavior at the DNF checkpoint.** DNF5 receives one exact package request or a verified local RPM. The [transaction helper](../../scripts/dnf-transaction.py) checks the effective sources, then parses the pending C-locale plan before the installer can answer its confirmation prompt. Unrecognized output or actions block confirmation. No DNF failure authorizes a fallback.

**Local RPMs.** The helper copies the staged asset into a sealed Linux memory file, checks its SHA-256 again and requires `rpmkeys` to verify both signature and digests. RPM and DNF5 read the sealed bytes through the helper's open descriptor. The target must be the exact `x86_64` or `noarch` build from `@commandline`. Dependencies may only come from Fedora and Updates. A preferred download keeps the audit's unverified origin and requires review. The current catalog has no RPM downloads, so these cases use synthetic entries.

**Verification.** All three offline suites, syntax checks and whitespace checks passed. The read-only workstation preview exited 0 with eight proposals and 21 skips. Changed bytes and symlink replacement before sealing blocked the request. Changing staging after sealing left the verified bytes intact. An unexpected build or origin, a partial write or a competing copy stopped the sequence. The verified fallback ran only after a clean build failure and fresh absence. A rerun skipped the existing copy.

Real `rpmkeys` rejected an unsigned test package. In a disposable install root, DNF5 read the sealed local file with a matching digest and showed the expected build and origin. The transaction was declined. Successful signature checks, elevation and completed transactions were simulated. The workstation's live installation path remains untested.

## Task 11. Install exact Flatpak apps

**Dependencies** — 5. **Scope** — M. **Files** — `scripts/app-installer.sh`, `tests/app-installer.sh`.

- [x] Verify the configured remote, enabled state and signature checks in the declared scope. Use `--app`, explicit `--system` or `--user`, the remote and exact ID. Verify the observed app, scope and remote after the transaction.
- [x] **Verify** both scopes, unavailable or untrusted remotes, runtimes, a wrong origin and pre-existing user copies. Foliate and Joplin may only install from system Flathub. Their RPMs or Joplin's AppImage must suppress installation.

The installer uses the selected scope's configured keyring and requires the catalog remote to resolve to `https://dl.flathub.org/repo/` with both commit and summary signatures enabled. Flatpak's remote listing omits summary verification, so the installer checks the scope's OSTree configuration too. It resolves the exact application reference and rechecks absence and trust before installing. The fresh audit and `flatpak info` must agree on the installed app, scope, remote and resolved reference.

All three offline suites, syntax checks and whitespace checks passed. The fixtures covered both scopes, altered trust settings, other origins, a competing copy, partial results and cancellation. Existing RPMs, a user installation and Joplin's AppImage caused no installation requests. Read-only checks on this workstation found a trusted system Flathub remote and no trusted user Flathub remote. Remote lookups and installations were simulated.

## Task 12. Replay the defaults through apply

**Dependencies** — 7, 9, 10, 11. **Scope** — S. **Files** — `tests/app-installer.sh`.

- [x] Exercise the 29 defaults with the actual audit over changing temporary inventories. Check 15 DNF, 12 system Flathub and two Cargo preferences. In the [handoff case](../audit-v1/todo.md#task-10-verify-the-full-audit-offline), expect eight verified installs, 21 skips and zero transactions on rerun.
- [x] **Verify** all seven existing different-source selections produce zero attempts. Simulate an earlier transaction installing a later selection as a dependency and confirm the later selection is skipped.

### Review after Tasks 11–12

- [x] Compare each proposed change with the attempted source and the post-install evidence. Inspect the second run for zero install or download requests.
- [x] Review the Flatpak and defaults replay results with the user before starting npm and pipx.

**Offline replay.** The full catalog contained 15 DNF, 12 system Flathub and two Cargo defaults. Rebuilding the handoff fixture reproduced the original preview exactly. The eight simulated installations matched the proposed IDs and source order. The real audit confirmed five RPMs from Updates (`goverlay`, `micro`, `qalculate`, `ShellCheck` and `zpaq`), AnyDesk and Metadata Cleaner from system Flathub and the Cargo crate `bottom` with its `btm` executable. The other 21 defaults were skipped.

The second apply skipped all 29 defaults, made zero installation or download requests and left the fixture inventories and project unchanged. Selecting the seven existing different-source apps separately made zero attempts. When DNF installed a later selection as a dependency, the fresh audit skipped that selection. All three offline suites, both syntax checks and whitespace checks passed. No network requests, real installs or elevated operations ran.

## Task 13. Install scoped npm packages

**Dependencies** — 5. **Scope** — M. **Files** — `scripts/app-installer.sh`, `scripts/app-installer.jq`, `scripts/app-roots.sh`, `scripts/app-audit.sh`, `tests/app-audit.sh`, `tests/app-installer.sh`.

- [x] Use `npm install --global` with the full package name in the audited, user-writable prefix. Protect existing launchers. Check the exact installed manifest and declared commands.
- [x] **Verify** matching and misleading scopes, a changed or unwritable prefix, broken commands and unrelated launcher collisions. Require zero elevation and no transaction on rerun.

The audit and installer share the offline npm root lookup. Preview flags a missing package in an unsafe or unwritable prefix. Apply checks the registry name, version and declared commands before attempting that exact version. It refuses existing launcher paths, disables forced replacement and lifecycle scripts, and requires the installed manifest, executable paths and exposed commands to agree. A package that depends on an install script may need review.

All three offline suites, Bash syntax and whitespace checks passed. Simulated installs covered two scopes, a same-name package in a different scope, a prefix containing spaces, a moved or unwritable prefix, broken launchers, misleading manifests, collisions, interruption and a rerun. The workstation preview skipped Angular CLI and Codex CLI in `/usr/local/lib/node_modules`. That directory is not writable by the current user. No live registry lookup, install or elevation ran.

## Task 14. Install pipx distributions

**Dependencies** — 5. **Scope** — M. **Files** — `scripts/app-installer.sh`, `scripts/app-installer.jq`, `scripts/app-roots.sh`, `scripts/app-audit.sh`, `tests/app-installer.sh`.

- [x] Use `pipx install` in the audited user environment. Verify the normalized main distribution and declared commands. Keep the catalog's pipx application on DNF.
- [x] **Verify** equivalent separators and case, a dependency with the requested name, wrong environments, missing commands, broken interpreters and launcher collisions. Never bootstrap a manager.

The installer and audit use the same pipx home. The installer directs pipx's launchers into a private directory, checks the main distribution and every declared command against the audit, then links each command into the user's bin directory without replacement. It checks the final links and repeats the audit. A collision can leave a new environment and some commands in place. The installer reports that partial result for review and a rerun skips the retained environment.

### Review after Tasks 13–14

- [x] Inspect user roots, package identities and command paths. Confirm no unrelated launcher was overwritten and no manager was elevated.

All three offline suites, catalog validation, Bash syntax and whitespace checks passed. The pipx fixtures covered default, XDG, legacy and explicit homes, custom bin paths, incorrect packages or environments, missing and non-executable interpreters, missing managers and cancellation. An existing launcher, a dangling link, a competing launcher during publication and a redirected staging directory all survived unchanged. Neither language manager was elevated. No uncertain result triggered a fallback.

The read-only workstation preview skipped Angular CLI and Codex CLI from npm and pipx from Fedora Updates. The catalog has no pipx-managed distributions, so those transactions used synthetic entries. No real installation or network request ran.

## Task 15. Install Go tools

**Dependencies** — 5. **Scope** — M. **Files** — `scripts/app-installer.sh`, `scripts/app-installer.jq`, `scripts/app-roots.sh`, `scripts/app-audit.sh`, `tests/app-installer.sh`.

- [x] Use `go install` with the full package path and `@latest`. Protect the audited output path and verify the embedded Go package path without launching the tool.
- [x] **Verify** explicit `GOBIN`, first `GOPATH` entry, a same-name executable from a different project, a dangling link and an occupied destination. A lookalike can block publication even if the app audits as missing.

Go and pipx share private staging in the audited command directory. Go uses the local toolchain and a temporary `GOBIN`. After the build the installer checks for competing copies, reads the embedded package path with `go version -m -json`, publishes by hard link without replacement and checks the installed identity through the audit. The audit and installer agree on Go's executable name for paths ending in a major version such as `/v2`.

All three suites, catalog validation, Bash syntax and whitespace checks passed. The simulated Go builds covered all three bin locations, wrong identities, failures, interruption, redirected paths, competing copies and a collision during publication. A rerun issued zero install requests. On the workstation the real Go probe identified `github.com/dim-an/cod` in `~/.local/bin/cod`. The preview skipped it. No tool was launched or installed.

## Task 16. Verify the complete installer offline

**Dependencies** — 1–15. **Scope** — S. **Files** — `scripts/app-installer.sh`, `tests/app-installer.sh`, `TESTED-VERSIONS.md`.

- [x] Check all [seven acceptance groups](../../spec/SPEC-app-installer.md#testing-strategy-and-success-criteria) with the complete inventory, reordered records and a renamed sample. Confirm 29 defaults, 25 opt-ins and 12 detection-only records. Keep all decisions independent of names, positions and saved state.
- [x] **Verify** exact stdout outcomes, stderr diagnostics, exits 0, 1 and 2, call counts and order. Compare fixture contents and Git status before and after the suite. Confirm no real network, elevation, application launch, setup script or host change.
- [x] Create [TESTED-VERSIONS.md](../../TESTED-VERSIONS.md) in the repository root. Record the exact versions of Bash, jq, Cargo, Go and every other dependency used by the installer and audit, along with the checks that passed for each version. Mark tools exercised only through simulations as unverified.

### Final review

- [x] Record the full suite results and any limits of simulated transactions.
- [x] Installer V1 marked as reviewed at the user's request on 14 December 2026. The [restore menu](../../spec/SPEC-restore-menu.md) can proceed.

**14 December 2026.** Catalog validation, the catalog, audit and installer suites, Bash syntax checks and `git diff --check` passed. The tests left Git status and input checksums unchanged. Reversing the catalog and renaming Qalculate preserved the input order of all 54 installable IDs. Preview proposed eight and skipped 46. Including detection-only IDs stopped the entire selection before probing.

The simulated defaults run verified eight new installations and skipped 21. A second run skipped all 29. A separate run skipped every one of the 25 opt-ins. Neither repeat pass issued a transaction or changed the inventories. A regression test caught a download staging directory replaced with a symlink before opening. Downloads, Go and pipx now verify private staging before enabling writes or cleanup. The replacement test preserved unrelated files and issued zero requests.

The workstation audit reported 58 found and eight missing across 66 entries, with no unchecked rows. The preview matched the fixture's eight proposals. Cache-only DNF checks still blocked `antigravity-rpm`. Live installs, registry and release requests, privilege escalation and successful RPM signature verification remain untested. No restore menu or setup script ran.
