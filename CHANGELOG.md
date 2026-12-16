# Changelog

## 1.0.0 - 2026-12-16

First release.

- `deBLOATazon.ps1` (Windows PowerShell 5.1 / PowerShell 7) and `deBLOATazon.sh` (bash 3.2+).
- Commands: `status`, `list`, `debloat`, `block-updates`, `unblock-updates`, `restore`, `restore-all`.
- Three tiers in `packages.txt`: `safe`, `aggressive`, `chrome-only` (63 packages).
- Undo log for every run, shared format between both scripts.
- Tested on Fire 7 (2022), Fire OS 8.3.3.8.
