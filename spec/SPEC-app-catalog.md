# Fedora application catalog — V1

V1 implementation contract · [`app-catalog` in the approved capability map](capability-map.md)

## Objective

When rebuilding my Fedora KDE workstation, I want to choose an app once and have the audit, installer and restore menu agree on its identity and preferred source. For example, a Joplin AppImage and a Joplin Flatpak are two copies of one app. Krokiet and Czkawka are distinct choices.

The catalog records what I want. The audit reports what is present. A local installation, a missing package or a menu selection must never change the catalog automatically.

## Installation source priority

For every app, choose the first source that supports the features required on this workstation. Apply the same order to default and opt-in apps.

| Priority | Source | When to use it |
|---|---|---|
| 1 | System Flathub | First choice whenever the Flatpak fully supports the required workflow. |
| 2 | Fedora repositories via DNF | Use when Flathub lacks the app or cannot provide a required feature. |
| 3 | RPM Fusion or a signed official vendor repository via DNF | Use an approved repository when neither of the first two sources is suitable. |
| 4 | Upstream-supported package manager | Use the project's official package through `pipx`, `npm`, `go install` or Cargo when suitable repository packages are unavailable. |
| 5 | Verified upstream download | Pin the version and verify the SHA-256 digest of the vendor RPM, archive or non-AppImage binary. |
| 6 | Upstream AppImage or COPR repository | Last resort only when none of tiers 1–5 meets the app's requirements. Choose between the two per app. |

- **Uncertain compatibility.** Keep the current source until the required feature is verified. A listing proves availability only. For example, the [KeePassXC autostart entry](../configs/.config/autostart/org.keepassxc.KeePassXC.desktop) uses `/usr/bin/keepassxc`. Keep the Fedora RPM until a Flatpak-compatible launcher works at login.
- **COPR.** Keep approval specific to the app and COPR project. A repository reference in an old script or a default selection does not grant approval.
- **AppImages.** Use a pinned upstream release with the same HTTPS and SHA-256 checks as other downloads. An existing local copy alone is evidence for the audit.

Apply this order when choosing the catalog's `preferred` source. A failed install or temporary outage does not qualify an app for tier 6. Report the failure and keep the recorded choice. Never switch sources, enable another repository or migrate an existing installation automatically.

## Inventory

Use the 29 active entries in [`apps.sh`](../apps.sh) at Git revision `6b8191e` as the default selection. Keep all nine entries missing from the audited machine selected. Exclude commented entries and previously removed apps.

| Group | V1 treatment |
|---|---|
| 11 existing Flatpaks | Keep the exact IDs and specify system Flathub. |
| Foliate and Joplin | Install only from system Flathub using `com.github.johnfactotum.Foliate` and `net.cozic.joplin_desktop`, respectively. Keep RPM names for detection only. Omit the `taw/joplin` COPR. |
| 15 remaining DNF entries | Keep the current choices while compatibility is unverified. Preserve RPM Fusion requirements and Charm for Glow. Use `qalculate` for the `qalc` command. |
| Bottom | Use the official Cargo crate `bottom` for the `btm` executable. Keep the RPM name for detection only. |
| Other installed Flatpaks | Include Authenticator, GPU Screen Recorder, Opera, Stremio Service, RapidRAW, Warehouse, Flatsweep, Gear Lever, LosslessCut and Tagger as opt-in entries. |
| Other apps identified in the audit | Offer CPU-X, Hardware Probe, Beekeeper Studio and ProtonUp-Qt as opt-ins. Keep Krokiet, Thorium, Z-Library, Helium and Mornye detection-only until a suitable source is verified. |
| Pending compatibility checks | Keep FreeFileSync, Postman, Zoom, Ungoogled Chromium, DataGrip and IntelliJ IDEA detection-only. Their local executables identify the apps. Other formats may be recognized during an audit but cannot be selected for installation. |
| Developer tools | Include opt-in entries for VS Code, Antigravity, ChatGPT, Codex CLI, Angular CLI, Cursor Agent, cod, zoxide, 7zz, ADB, pipx, Poetry, tidal-dl, GraalVM and JDK 11. Keep distinct JDKs separate. |

When no verified installation method is available, use a local file as the preferred source. Listing a repository does not certify availability or authorize trusting its current configuration. Require package signature verification for vendor repositories. The inspected `antigravity-rpm` configuration had `gpgcheck=0` and needs correction before installation.

### Existing AppImages

Keep known paths as read-only `file` evidence so the audit can still report older copies. Only a verified tier 6 `download` can install an AppImage. A packaged replacement never authorizes deleting an executable, launcher, profile or user data.

| Existing app | V1 installation source | Selection |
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

Consumers select by ID, never by array position. The installer can use only an installable `preferred` source. Entries with a preferred `file` source must have `default: false` and stay out of the install menu. Alternatives let the audit recognize existing copies without authorizing automatic fallback, replacement or removal.

| Source type | Required data and meaning |
|---|---|
| `dnf` | One RPM package name. An optional `repo` identifies a required repository. A COPR project always counts as tier 6. |
| `flatpak` | Exact `appId`, `remote` and `scope` (`system` or `user`). |
| `npm`, `pipx`, `go`, `cargo` | One `package` identifier for that manager. |
| `file` | A known `root` and a relative `path` to an executable. Detection only, even when preferred. |
| `download` | A pinned `version`, HTTPS `url`, `sha256` digest and `format` (`archive`, `binary`, `rpm` or `appimage`). Identify the resulting executable by root and path, or the RPM by package name. The `appimage` format always counts as tier 6. |

Use `home`, `data-bin` and `opt` for the user's home, the mounted data drive's `bin` directory and `/opt`. Resolve these outside the catalog. An unavailable mount cannot establish that an app is missing.

## Tech stack and project structure

Target Fedora 45 KDE on x86-64 with the existing Bash 5 and jq 1.8 tools. The catalog needs no package manager, network access or build step.

| Proposed path | Purpose |
|---|---|
| `apps.json` | Shared, version-controlled defaults. The legacy menu writes to `appsList.json`, so the files must stay separate. |
| `scripts/validate-apps.jq` | Validate the complete catalog and identify invalid records. |
| `tests/app-catalog.sh` | Run offline checks against the catalog and temporary test inputs. |

## Commands

Run these checks from the repository root. The catalog contains 29 defaults, 26 opt-in apps and 14 detection-only records.

```bash
jq -e -s -f scripts/validate-apps.jq apps.json
jq -r '.apps[] | select(.default) | [.id, .preferred.type] | @tsv' apps.json
bash -n tests/app-catalog.sh
bash tests/app-catalog.sh
```

## Testing strategy and success criteria

Use Bash and jq with temporary fixtures. Cover every source type and each failure below. Tests must run as an ordinary user with no changes to the checkout or host packages.

1. A valid catalog returns exit status zero. Check the 29 default identities against the baseline. The initial split is 15 DNF, 13 system Flathub and one Cargo selection. A verified source change can alter that split without changing which apps are selected.
2. Reordering entries preserves every ID and preferred source. Joplin appears once with both alternatives. Krokiet cannot satisfy a Czkawka selection.
3. Empty input, multiple JSON documents, duplicate app IDs, repeated source identities, unknown fields or types, missing required values and non-boolean defaults fail validation. Report a useful location and reason on standard error.
4. Reject executable script fields, package options masquerading as names, absolute or parent-traversing relative paths, non-HTTPS downloads and missing or malformed SHA-256 digests. Treat all values as data.
5. Validation and listing produce the same results on a fresh machine and the audited machine for the same catalog. Neither command invokes installers, probes the host or writes selections back to disk.
6. Assert the exact system Flathub IDs for Foliate and Joplin and the six packaged replacements above. No installable source requires the Joplin COPR. Accept legacy paths as `file` evidence. A file-only entry cannot be selected by default.
7. Review source choices against the priority table. Test that KeePassXC retains its Fedora source while the saved launcher requires the host executable. A Flathub listing alone must never change the selected source. Keep compatibility checks outside the offline validator.
8. Test a pinned `appimage` download and a COPR repository as valid tier 6 sources. Reject an explicit `.AppImage` download or target path labelled as another format, regardless of extension case. During catalog review, confirm that each tier 6 choice lacks a suitable higher-priority source.

## Boundaries

- **Always** preserve application identity, validate before use and keep local observations separate from defaults.
- **Ask first** before changing the approved default selection, introducing a new trusted package source or changing the meaning of an existing ID.
- **Never** store credentials, shell commands or arbitrary installer hooks in the catalog. Never run the existing restore workflow to test catalog data.

## Out of scope and deferred work

- Detection and reporting belong to `app-audit`. Package resolution, downloads and integrity checks on actual files belong to `app-installer`. Menu integration belongs to `restore-menu`.
- Defer Docker source consolidation, Python and Java repairs, and removal of duplicate apps. Each changes existing installations and needs a separate migration decision.
- Leave system bootstrap packages, drivers, services, themes and personal data outside the app selection list. Their setup has separate owners.

## Baseline decisions

Metadata Cleaner, AnyDesk, Czkawka, ShellCheck, Bottom, zpaq, qalc, micro and GOverlay remain selected. No default app needs a COPR.
