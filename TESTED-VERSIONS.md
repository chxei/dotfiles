# Tested Fedora installer and audit dependencies

Checked on 14 December 2026 on Fedora Linux 45 KDE, x86-64, kernel `7.3.8-300.fc45.x86_64`. The [catalog](tests/app-catalog.sh), [audit](tests/app-audit.sh) and [installer](tests/app-installer.sh) suites passed as an ordinary user. The [verification commands](tasks/installer-v1/plan.md#verification) run offline.

These versions describe one working test environment. They do not set minimum versions or pin packages. The tables distinguish commands exercised directly from simulated operations. **No live installation, network download or privilege escalation was tested.**

## Verified locally

| Dependency | Version or Fedora build | Checks that passed |
|---|---|---|
| Bash | `5.3.15(1)-release` | Syntax, selection, audit, preview, apply control flow, cancellation and exit codes |
| jq | `1.8.2` | Catalog validation, ID resolution, inventory parsing, decisions and release metadata checks |
| GNU coreutils | `9.11-6.fc45` | Path and file checks, staging, SHA-256, permissions, no-replacement links and cleanup |
| util-linux-core | `2.42.4-1.fc45` | Competing apply runs with `flock` and a read-only `mountpoint` check on the data drive |
| Python and standard library | `3.15.2-1.fc45` | TAR and ZIP validation, DNF plan parsing, sealed local RPM staging and digest checks |
| RPM | `6.1.0-1.fc45` | Local inventory and installed build queries. Successful `rpmkeys` trust checks were simulated |
| DNF5 and libdnf5 | `5.4.9.0-1.fc45` | Cache-only repository checks accepted Fedora, Updates, both RPM Fusion pairs, Charm, Code and OpenAI. The check blocked `antigravity-rpm`. Transactions were simulated |
| Flatpak | `1.18.6` (RPM `1.19.0^really1.18.6-1.fc45`) | The read-only audit matched all 20 system references and origins from `flatpak list`. An isolated user installation exercised two branches and denied access. Preview left a fresh home empty. Remote queries and installs were simulated |
| Go | `go1.27.5-X:nodwarf5` (RPM `1.27.5-2.fc45`) | `go version -m -json` identified `github.com/dim-an/cod` without launching it. Preview found the same tool under a temporary `go env -w GOBIN` setting. Builds were simulated |
| npm and Node.js | `11.19.1` and `24.22.3` | Offline global root lookup and detection of Angular CLI and Codex CLI. Registry lookups and installs were simulated |

The scripts use `env`, `dirname`, `cat`, `stat`, `realpath`, `mkdir`, `mktemp`, `sha256sum`, `chmod`, `ln`, `rm` and `rmdir` from coreutils. Apply uses Linux file descriptors under `/proc/self/fd`. Publishing Go tools and downloaded executables requires hard links on the destination filesystem.

## Installed versions with unverified live operations

| Dependency | Version or Fedora build | Offline coverage |
|---|---|---|
| Cargo and rustc | `1.100.0-1.fc45` each | The audit reads local Cargo records. Simulated build messages and file changes exercised success, clean failure and fallback decisions |
| pipx | `1.19.3-1.fc45` | Synthetic environments exercised normalized distribution names, command paths, interpreters and launcher collisions. The catalog installs pipx itself through DNF |
| curl and libcurl | `8.21.0-13.fc45` with OpenSSL `4.0.4` | Simulated HTTPS responses exercised release selection, redirects and integrity failures. SHA-256 checks used real fixture bytes |
| sudo | `1.9.17-18.p2.fc45` | A test double checked the arguments of restricted DNF5 requests. Authentication and elevation remain unverified |

## Test and verification tools

The suites used GNU grep `3.12-4.fc45`, sed `4.10-2.fc45`, findutils `4.11.0-2.fc45` and diffutils `3.12-6.fc45` to inspect and compare fixtures and command logs. Additional coreutils commands included `cp`, `cut`, `mkfifo`, `mv`, `readlink`, `sleep`, `sort` and `tail`. Git `2.56.1` checked whitespace and working tree status.

When refreshing this record, run the linked checks, record the actual tool versions and keep simulated operations marked unverified until exercised directly.
