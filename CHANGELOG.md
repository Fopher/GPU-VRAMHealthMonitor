# Changelog

## Unreleased

### Added
- Double-click GUI installer wizard (`installer/Install-GpuVramHealth.ps1`) with a hidden VBS launcher: location choice with validation, component options (Desktop shortcut, Start Menu entry, background checks, auto-start), custom settings with plain-language explanations and strict validation, review page, progress log, dry-run output verification, and automatic rollback on failure. Installs per-user with no administrator prompt.
- Uninstaller (`installer/Uninstall-GpuVramHealth.ps1`) with a confirmation dialog and hidden VBS launcher. Removes app files, shortcuts, the scheduled task, and auto-start; keeps settings and logs unless deletion is explicitly chosen.
- Per-user install manifest (`install.json`) recording version, install directory, and installed components. Enables smart upgrades: re-running the wizard replaces files and reconciles every component against the options just chosen while leaving untouched settings exactly as they were.
- Repeatable ZIP packaging (`tools/Build-InstallerZip.ps1`) with a strict payload allowlist, unexpected/missing file gates, per-entry archive verification, and SHA-256 output.
- `installer/INSTALL.txt` setup guide shipped at the ZIP root.

### Changed
- `Setup-GpuVramHealth.ps1` now reuses the shared installer core (`installer/InstallerCore.ps1`) for shortcut and scheduled-task logic. All existing flags and task settings are unchanged.

## 1.0.0 - 2026-12-28

Initial public release of GPU-VRAM Health Monitor.

### Added
- Dark WinForms desktop panel (`GpuVramHealth.ps1`) with system tray icon, single-instance guard, optional auto-refresh, diagnostic report copy, and safe PID-verified process termination.
- NVIDIA primary metrics via `nvidia-smi` (exact VRAM, temperature, power draw, utilization, multi-GPU index support) and automatic Windows-native fallback for AMD and Intel GPUs (64-bit registry VRAM capacity and WDDM performance counters).
- WDDM >card-size counter-anomaly detection so inflated shared-surface counters do not trigger false alarms.
- Built-in Settings dialog (`src/SettingsDialog.ps1`) backed by `%LOCALAPPDATA%\GpuVramHealthMonitor\config.json` with percentage thresholds, minimum free VRAM warning, customizable protected/AI app lists, quiet app list, pause toggle, and optional auto-reset rules (empty by default).
- Optional background watchdog (`Watch-GpuVram.ps1`) that runs alert-only by default with configurable cooldown, quiet app suppression, pause state, and rotating UTF-8 logs.
- One-step setup helper (`Setup-GpuVramHealth.ps1`) for Desktop shortcut creation and scheduled watchdog task management.
- Zero-dependency test suite (`tools/Run-Tests.ps1`) with syntax and pure-ASCII checks, plus GitHub Actions CI running on both Windows PowerShell 5.1 and PowerShell 7.
