# Fedora application setup

Approved on 14 December 2026 for Fedora 45 KDE.

| Module | Responsibility | Depends on |
|---|---|---|
| [`app-catalog`](SPEC-app-catalog.md) · [Approved changes](SPEC-app-catalog-variants.md) | Define app names, preferred sources, approved fallbacks, detection alternatives and default selections. | — |
| [`app-audit`](SPEC-app-audit.md) | Check for missing, duplicate, broken or differently installed apps without changing the system. | `app-catalog` |
| [`app-installer`](SPEC-app-installer.md) | Preview and install selected apps through package managers or verified manual downloads. Reuse audit checks to make reruns safe. | `app-catalog`, `app-audit` |
| [`restore-menu`](SPEC-restore-menu.md) | Present choices in `dialog` and pass selections to the installer without changing catalog defaults. | `app-catalog`, `app-installer` |

## Build order

`app-catalog` → `app-audit` → `app-installer` → `restore-menu`
