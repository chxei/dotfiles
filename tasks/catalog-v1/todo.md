# App catalog V1 checklist

Follow the [implementation plan](plan.md) and [catalog spec](../../spec/SPEC-app-catalog.md). Run the [standard checks](plan.md#verification-during-implementation) after each task. Use temporary fixtures as an ordinary user and leave the legacy scripts untouched.

## Task 1. List Foliate and Joplin

Start with the two agreed Flathub migrations. Exercise the entire path from JSON input to a list of default IDs and source types.

- **Dependencies** — None. **Scope** — M, three files.
- **Files** — `apps.json`, `scripts/validate-apps.jq`, `tests/app-catalog.sh`.

**Acceptance**

- [x] One UTF-8 JSON object holds an ordered `apps` array. Each entry has a unique lowercase kebab-case ID, nonblank name, boolean default, one preferred source and an alternatives array.
- [x] Foliate and Joplin use system Flathub with exact IDs `com.github.johnfactotum.Foliate` and `net.cozic.joplin_desktop`. Their RPMs and the Joplin AppImage path remain detection evidence. No entry requires `taw/joplin`.
- [x] Validate DNF, Flatpak and file fields. Reject empty or multiple documents, unknown fields or types, missing fields, duplicate IDs or source identities, unsafe package arguments and executable hooks. Invalid input exits nonzero with a location and reason on stderr.

**Verification**

- [x] Run `bash tests/app-catalog.sh` with valid, malformed and reordered inputs. Check that the same ID maps to the same source after reordering.
- [x] Inspect the default listing. Each app appears once even with multiple alternatives.

## Task 2. Validate downloads and COPR

Use test fixtures to exercise download and repository rules without trusting an actual third-party project or fetching files.

- **Dependencies** — Task 1. **Scope** — S, two files.
- **Files** — `scripts/validate-apps.jq`, `tests/app-catalog.sh`.

**Acceptance**

- [x] Accept a pinned HTTPS download with a 64-digit hexadecimal SHA-256 digest and a supported format. Require an RPM package name or a relative executable path under `home`, `data-bin` or `opt`, as applicable.
- [x] Explicit AppImage URLs or target paths require `format` set to `appimage`, regardless of extension case. A COPR reference uses the DNF repository field. Both are tier 6 candidates, with no automatic selection or repository changes.
- [x] Reject unpinned or non-HTTPS downloads, invalid digests, absolute or parent-traversing paths, unknown roots and file-only defaults. Apply the same path rules to file alternatives.

**Verification**

- [x] Run `bash tests/app-catalog.sh` with archive, binary, RPM, AppImage and COPR fixtures. Check negative cases including a mixed-case AppImage disguised as a binary.
- [x] Check that invalid fixtures fail for the intended field and valid fixtures require no network or package commands.

## Checkpoint after Tasks 1–2

- [x] Run the standard checks and review the two sample records and error messages.
- [x] The user kept all 29 defaults and selected Cargo for Bottom.

## Task 3. Preserve the baseline apps

Map the active entries from `apps.sh` at revision `6b8191e` to stable catalog IDs. Store the expected identities in the tests independently of the data being checked.

- **Dependencies** — Tasks 1–2 and the baseline review. **Scope** — M, three files.
- **Files** — `apps.json`, `scripts/validate-apps.jq`, `tests/app-catalog.sh`.

**Acceptance**

- [x] All 29 baseline identities are represented once. Default flags match the review outcome. Exclude commented and previously removed apps.
- [x] Preserve the 11 original Flatpak IDs on system Flathub plus Foliate and Joplin. Use `qalculate` for `qalc` and retain the Fedora KeePassXC source while the saved launcher requires it.
- [x] Preserve the applicable RPM Fusion and Charm requirements. Validate Cargo identifiers in `scripts/validate-apps.jq` and select the `bottom` crate for Bottom without a COPR.

**Verification**

- [x] Compare the default listing with `git show 6b8191e:apps.sh` and the reviewed changes. Account for each difference by ID without executing the script.
- [x] Run `bash tests/app-catalog.sh`. A fixture that swaps one default for another while preserving the count must fail the inventory check.

## Task 4. Catalog optional desktop apps

Add the ten other installed Flatpaks and the fifteen other applications from the [proposed inventory](../../spec/SPEC-app-catalog.md#inventory).

- **Dependencies** — Tasks 1–2. **Scope** — S, two files.
- **Files** — `apps.json`, `tests/app-catalog.sh`.

**Acceptance**

- [x] The 25 additional identities are present with `default` set to false. The two LosslessCut formats share one ID. Krokiet remains distinct from Czkawka.
- [x] Check all six [packaged replacements](../../spec/SPEC-app-catalog.md#existing-appimages) against their exact IDs or package names. Preserve known local paths as file evidence without requiring the data drive to be mounted.
- [x] Helium and Mornye remain detection-only pending verification. A proposed tier 6 source must have a reviewed reason why tiers 1–5 cannot meet the requirement.

**Verification**

- [x] Run `bash tests/app-catalog.sh` and compare the selected IDs before and after adding the optional records. They must be identical.
- [x] Inspect the LosslessCut, Krokiet and Mornye records for accidental duplicates or installable local paths.

## Checkpoint after Tasks 3–4

- [x] Run the standard checks. Review baseline membership and the optional desktop records against the spec.
- [x] Review any changed source with the user, including the higher-priority options considered for each last-resort choice.

## Task 5. Record developer tools

Add the 15 developer tools, including language-managed CLIs, native host tools and separate Java installations.

- **Dependencies** — Tasks 1–2. **Scope** — M, three files.
- **Files** — `apps.json`, `scripts/validate-apps.jq`, `tests/app-catalog.sh`.

**Acceptance**

- [x] Each developer tool is opt-in. Keep GraalVM and JDK 11 distinct. Preserve CLI identities such as `7zz` and ADB when their RPM names differ.
- [x] Validate one manager-specific identifier for each `npm`, `pipx` or `go` source. Accept scoped npm names and Go module paths. Reject options, command strings and unsupported fields.
- [x] Retain existing local executables as detection evidence where applicable. No record runs a setup script, repairs a runtime or changes a selection based on the host.

**Verification**

- [x] Run `bash tests/app-catalog.sh` with positive and negative cases for all three managers. Check that identically named packages from distinct managers are distinguishable.
- [x] Compare the developer tool IDs against the spec and confirm the default listing has not changed.

## Task 6. Prove the catalog works offline

Exercise the full catalog from an ordinary checkout and an isolated temporary directory containing only the inputs required for validation and listing.

- **Dependencies** — Tasks 3–5. **Scope** — S, one or two files.
- **Files** — `tests/app-catalog.sh`, `scripts/validate-apps.jq` if a validation defect surfaces.

**Acceptance**

- [x] Verify the exact union of the reviewed baseline and 40 additional identities. A reordered copy preserves the ID-to-source mapping and selected ID set. A preferred source repeated as an alternative fails validation.
- [x] The same catalog yields identical results with an empty temporary home, a nonexistent test data root and a restricted command path. Leave real mounts and system tools untouched.
- [x] Neither success nor failure modifies the input files or legacy configuration. Tests clean up their temporary files and leave the checkout unchanged.

**Verification**

- [x] Run the standard checks from the repository root. Compare `git status --short --untracked-files=all` before and after, and check input contents for changes.
- [x] Run `bash tests/app-catalog.sh` twice. Confirm that the second run passes without relying on files created by the first.

## Checkpoint after Tasks 5–6

- [x] Review the [eight success criteria](../../spec/SPEC-app-catalog.md#testing-strategy-and-success-criteria) against test results and the source decisions recorded during review.
- [x] Confirm the implementation is confined to catalog data, validation and tests. The existing setup and restore scripts are unchanged.
- [x] The user approved the completed catalog on 14 December 2026. Resume with the read-only `app-audit` specification.

## Verification record

All six tasks passed on Fedora 45 with jq 1.8.2 and Bash 5.3. The suite also passed with an empty temporary home and restricted command path. Both runs left the checkout unchanged. A separate comparison matched all 39 Flatpak IDs against cached Flathub metadata and found all 28 recorded files. These checks establish presence only. No app was installed or launched.
