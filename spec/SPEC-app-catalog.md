# Fedora application catalog — V2

[`app-catalog` in the approved capability map](capability-map.md) · Includes the [approved changes to V1](SPEC-app-catalog-variants.md).

## Objective

When rebuilding my Fedora KDE workstation, I want to choose an app once and have the audit, installer and restore menu agree on its identity and preferred source. A Joplin AppImage and a Joplin Flatpak are two copies of one app. A saved Czkawka selection now resolves to Krokiet.

The catalog records what I want. The audit reports what is present. A local installation, a missing package or a menu selection must never change the catalog automatically.

## Installation source priority

Choose the first source that supports the features required on this workstation. Apply the same order to default and opt-in apps, with one [Fedora-only exception for OpenJDK](SPEC-app-catalog-variants.md#fedora-openjdk-only).

| Priority | Source | When to use it |
|---|---|---|
| 1 | System Flathub | First choice whenever the Flatpak fully supports the required workflow. |
| 2 | Fedora repositories via DNF | Use when Flathub lacks the app or cannot provide a required feature. |
| 3 | RPM Fusion or a signed official vendor repository via DNF | Use an approved repository when neither of the first two sources is suitable. |
| 4 | Upstream-supported package manager | Use the project's official package through `pipx`, `npm`, `go install` or Cargo when suitable repository packages are unavailable. |
| 5 | Verified upstream download | Resolve the latest stable release and verify the SHA-256 digest of the selected RPM, archive or non-AppImage binary. |
| 6 | Upstream AppImage or COPR repository | Last resort only when none of tiers 1–5 meets the app's requirements. Choose between the two per app. |

- **Uncertain compatibility.** Keep the current source until the required feature is verified. A listing proves availability only. For example, the [KeePassXC autostart entry](../configs/.config/autostart/org.keepassxc.KeePassXC.desktop) uses `/usr/bin/keepassxc`. Keep the Fedora RPM until a Flatpak-compatible launcher works at login.
- **COPR.** Keep approval specific to the app and COPR project. A repository reference in an old script or a default selection does not grant approval.
- **AppImages.** Use the latest stable release with the same HTTPS and SHA-256 checks as other downloads. An existing local copy alone is evidence for the audit.

Choose `preferred` first and list explicitly approved `fallbacks` in priority order. Catalog order breaks ties. A failed install or temporary outage cannot qualify an app for tier 6. The [future installer](SPEC-app-audit.md#one-installation-per-app) stops at the first success. It may try the next fallback only after a clean failure and a fresh audit confirming absence. Stop on partial or uncertain results. Never rewrite the source order or migrate existing installations automatically.

## Inventory

The 29 defaults come from the active entries in [`apps.sh`](../apps.sh) at Git revision `6b8191e`, with Krokiet replacing Czkawka. Exclude commented entries and previously removed apps.

| Group | Catalog choice |
|---|---|
| 10 retained Flatpaks | Keep the exact IDs and specify system Flathub. |
| Krokiet | Use the Cargo crate `krokiet` with `--locked`. The only approved fallback is the [latest Linux x86-64 binary](SPEC-app-catalog-variants.md#krokiet-replaces-czkawka). Its target also identifies the existing local copy. Keep the old Czkawka GTK Flatpak for detection only. |
| Foliate and Joplin | Install only from system Flathub using `com.github.johnfactotum.Foliate` and `net.cozic.joplin_desktop`, respectively. Keep RPM names for detection only. Omit the `taw/joplin` COPR. |
| 15 remaining DNF entries | Keep the current choices while compatibility is unverified. Preserve RPM Fusion requirements and Charm for Glow. Use `qalculate` for the `qalc` command. |
| Bottom | Use the official Cargo crate `bottom` for the `btm` executable. Keep the RPM name for detection only. |
| Other installed Flatpaks | Include Authenticator, GPU Screen Recorder, Opera, Stremio Service, RapidRAW, Warehouse, Flatsweep, Gear Lever, LosslessCut and Tagger as opt-in entries. |
| Other apps identified in the audit | Offer CPU-X, Hardware Probe, Beekeeper Studio and ProtonUp-Qt as opt-ins. Keep Thorium, Z-Library, Helium and Mornye detection-only until a suitable source is verified. |
| Pending compatibility checks | Keep FreeFileSync, Postman, Zoom, Ungoogled Chromium, DataGrip and IntelliJ IDEA detection-only. Their local executables identify the apps. Other formats may be recognized during an audit but cannot be selected for installation. |
| Developer tools | Offer VS Code, Antigravity, ChatGPT, Codex CLI, Angular CLI, cod, zoxide, 7zz, ADB, pipx, Poetry and tidal-dl as opt-ins. Keep Cursor Agent detection-only. |
| Java | Offer `jdk-latest` with JMODs as one opt-in. Fedora 45's `java-latest-openjdk-jmods` requires the matching development tools and runtime. Restrict the whole DNF transaction to signed packages from `fedora` and `updates`, with no fallback. GraalVM and JDK 11 remain detection-only. |

When no verified installation method is available, use a local file as the preferred source. Listing a repository does not certify availability or authorize trusting its current configuration. Require package signature verification for vendor repositories. The inspected `antigravity-rpm` configuration had `gpgcheck=0` and needs correction before installation.

### Existing AppImages

Keep known paths as read-only `file` evidence so the audit can still report older copies. Only a verified tier 6 `download` can install an AppImage. A packaged replacement never authorizes deleting an executable, launcher, profile or user data.

| Existing app | Installation source | Selection |
|---|---|---|
| Joplin | System Flathub · `net.cozic.joplin_desktop` | Default |
| LosslessCut | System Flathub · `no.mifi.losslesscut` | Opt-in |
| Beekeeper Studio | System Flathub · `io.beekeeperstudio.Studio` | Opt-in |
| ProtonUp-Qt | System Flathub · `net.davidotek.pupgui2` | Opt-in |
| CPU-X | Fedora · `cpu-x` | Opt-in |
| Hardware Probe | Fedora · `hw-probe` | Opt-in |
| Helium and Mornye | Potential AppImage fallbacks. Check the remaining higher-priority sources and verify each upstream release first. | Detection only pending verification |

## Catalog contract and code style

Use one UTF-8 JSON object in `apps.json` with an ordered `apps` array. Indent with two spaces. Each entry has a unique, stable lower-case kebab-case `id`, a nonempty display `name`, a boolean `default`, one `preferred` source and an array of `alternatives`. Preserve the case of package names, Flatpak IDs and file paths.

```json
{
  "apps": [
    {
      "id": "joplin",
      "name": "Joplin",
      "default": true,
      "preferred": {
        "type": "flatpak",
        "appId": "net.cozic.joplin_desktop",
        "remote": "flathub",
        "scope": "system"
      },
      "alternatives": [
        { "type": "dnf", "package": "joplin" },
        { "type": "file", "root": "data-bin", "path": "appimages/joplin.appimage" }
      ]
    }
  ]
}
```

Consumers select by ID, never by array position. Resolve saved selections with `scripts/resolve-app-ids.jq`. It accepts a JSON array of IDs, maps `czkawka` to `krokiet` and keeps the first occurrence of each resulting ID. Consumers still check membership and installability against the validated catalog.

An optional `fallbacks` array contains approved installation sources in order. An omitted field means an empty array. A `file` cannot be a fallback. Entries with a preferred `file` must have `default: false`, have no fallbacks and stay out of the install menu. The audit checks all three source roles. The installer never executes `alternatives`. Each installation target must be unique across roles and apps, including RPMs and files delivered by downloads.

| Source type | Required data and meaning |
|---|---|
| `dnf` | One RPM package name. An optional `repo` identifies a required repository. A COPR project always counts as tier 6. |
| `flatpak` | Exact `appId`, `remote` and `scope` (`system` or `user`). |
| `npm`, `pipx`, `go`, `cargo` | One `package` identifier for that manager. |
| `file` | A known `root` and a relative `path` to an executable. Detection only, even when preferred. |
| `download` | Use `provider: "github"`, `repository` (owner/repo), exact `asset` filename and `format` (`archive`, `binary`, `rpm` or `appimage`). Identify the resulting executable by root and path, or the RPM by package name. The `appimage` format always counts as tier 6. |

Downloads always use the latest stable GitHub release. Omit version, tag, URL and checksum fields. Only the installer resolves the release, when it actually needs the download. Fetch `https://api.github.com/repos/{owner}/{repo}/releases/latest` once per attempt. Require exactly one uploaded asset with the specified name and a valid `sha256:` digest. Download that asset over HTTPS using its ID from the same response and verify the bytes before use. Stop if resolution or verification fails. The audit stays offline and an existing copy never triggers an automatic update.

Use `home`, `data-bin` and `opt` for the user's home, the mounted data drive's `bin` directory and `/opt`. Resolve these outside the catalog. An unavailable mount cannot establish that an app is missing.

## Tech stack and project structure

Target Fedora 45 KDE on x86-64 with the existing Bash 5 and jq 1.8 tools. The catalog needs no package manager, network access or build step.

| Path | Purpose |
|---|---|
| `apps.json` | Shared, version-controlled defaults. The legacy menu writes to `appsList.json`, so the files must stay separate. |
| `scripts/validate-apps.jq` | Validate the complete catalog and identify invalid records. |
| `scripts/resolve-app-ids.jq` | Normalize and deduplicate saved selections. |
| `tests/app-catalog.sh` | Run offline checks against the catalog and temporary test inputs. |

## Commands

Run these checks from the repository root. The catalog contains 29 defaults, 27 opt-in apps and 13 detection-only records.

```bash
jq -e -s -f scripts/validate-apps.jq apps.json
jq -r '.apps[] | select(.default) | [.id, .preferred.type] | @tsv' apps.json
printf '%s\n' '["czkawka","joplin","krokiet"]' | jq -f scripts/resolve-app-ids.jq
bash -n tests/app-catalog.sh
bash tests/app-catalog.sh
```

## Testing strategy and success criteria

Use Bash and jq with temporary fixtures. Cover every source type and each failure below. Tests must run as an ordinary user with no changes to the checkout or host packages.

1. A valid catalog returns exit status zero. Verify all 69 identities and the 29 defaults, split into 15 DNF, 12 system Flathub and two Cargo selections.
2. Reordering entries preserves every ID and its source order. Joplin appears once with both alternatives. Selecting Czkawka, Krokiet or both yields one Krokiet choice.
3. Empty input, multiple JSON documents, duplicate app IDs, repeated source identities, unknown fields or types, missing required values and non-boolean defaults fail validation. Report a useful location and reason on standard error.
4. Reject executable script fields, package options masquerading as names, absolute or parent-traversing relative paths, invalid repository or asset names and explicit release, URL or checksum fields. Treat all values as data.
5. Validation and listing produce the same results on a fresh machine and the audited machine for the same catalog. Neither command invokes installers, probes the host or writes selections back to disk.
6. Assert the exact system Flathub IDs for Foliate and Joplin and the six packaged replacements above. No installable source requires the Joplin COPR. Accept legacy paths as `file` evidence. A file-only entry cannot be selected by default.
7. Review source choices against the priority table. Test that KeePassXC retains its Fedora source while the saved launcher requires the host executable. A Flathub listing alone must never change the selected source. Keep compatibility checks outside the offline validator.
8. Test a latest-release `appimage` download and a COPR repository as valid tier 6 sources. Reject an explicit `.AppImage` asset or target path labelled as another format, regardless of extension case. During catalog review, confirm that each tier 6 choice lacks a suitable higher-priority source.
9. Validate ordered fallbacks with the same rules as preferred sources. Reject duplicate targets, invalid fallback lists and attempts to install a detection-only app. Check the exact Krokiet fallback and Fedora JDK policy.

## Boundaries

- **Always** preserve application identity, validate before use and keep local observations separate from defaults.
- **Ask first** before changing the approved default selection, introducing a new trusted package source or changing the meaning of an existing ID.
- **Never** store credentials, shell commands or arbitrary installer hooks in the catalog. Never run the existing restore workflow to test catalog data.

## Out of scope and deferred work

- Detection and reporting belong to `app-audit`. Package resolution, downloads and integrity checks on actual files belong to `app-installer`. Menu integration belongs to `restore-menu`.
- Defer Docker source consolidation, Python and Java repairs, and removal of duplicate apps. Each changes existing installations and needs a separate migration decision.
- Leave system bootstrap packages, drivers, services, themes and personal data outside the app selection list. Their setup has separate owners.

## Baseline decisions

Metadata Cleaner, AnyDesk, Krokiet, ShellCheck, Bottom, zpaq, qalc, micro and GOverlay remain selected. No default app needs a COPR.
