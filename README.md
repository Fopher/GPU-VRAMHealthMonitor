# GPU-VRAM Health Monitor

Lightweight Windows GPU VRAM monitor, per-process usage viewer, and optional background alert watchdog built with native PowerShell and WinForms. Zero external dependencies.

![GPU-VRAM Health Monitor demo screenshot](docs/screenshot.png)

## Features

- **NVIDIA-first with AMD and Intel fallback:** Uses `nvidia-smi` for exact physical VRAM, temperature, power draw, utilization, and multi-GPU selection (`gpuIndex`). On AMD and Intel GPUs, falls back automatically to 64-bit Windows registry VRAM capacity and WDDM performance counters (hiding temperature and power when unavailable).
- **Per-process resident VRAM list:** Displays resident VRAM per process (`\GPU Process Memory(*)\Local Usage`), tags protected system processes and configurable AI apps, and prevents accidental termination of protected items.
- **WDDM counter-anomaly guard:** Flags per-process WDDM readings that exceed physical card capacity as unverified counter anomalies rather than raising false alarms.
- **PID-recycling-safe process termination:** Re-verifies both PID and process name before ending a user-selected app.
- **Dark WinForms GUI and system tray:** Live status dot tray icon, single-instance guard, optional auto-refresh, one-click diagnostic report copy, pause alerts toggle, and minimize-to-tray behavior.
- **Built-in Settings dialog:** Editable percentage thresholds (`warnUsedPercent`, `criticalUsedPercent`), minimum free VRAM warning, alert cooldown, protected and AI app lists, quiet apps, and optional auto-reset rules backed by `%LOCALAPPDATA%\GpuVramHealthMonitor\config.json`.
- **Safe background watchdog:** Alert-only by default. Sends cooldown-gated Windows Toast alerts, suppresses alerts automatically when paused or while a configured quiet app (such as a game) is running, and ships with an empty auto-reset list that can never target protected or AI processes.

## Requirements

- Windows 10 or Windows 11
- Windows PowerShell 5.1 (built into Windows) or PowerShell 7+
- Optional: NVIDIA drivers with `nvidia-smi` for temperature, power draw, and exact physical memory queries

## Quick Start

### Installer (recommended)

1. Download the latest setup ZIP from the [Releases](https://github.com/Fopher/GPU-VRAMHealthMonitor/releases) page, or build it yourself (see [Building the installer ZIP](#building-the-installer-zip)).
2. Extract the ZIP to any folder on your PC.
3. Double-click `installer\Install-GpuVramHealthHidden.vbs`. If Windows shows a security prompt for a downloaded script, choose Run only if you obtained the ZIP from the official repository.
4. The setup wizard explains each choice, installs to your user account, and needs no administrator password. Defaults: Desktop shortcut, Start Menu entry, and 5-minute background checks are on; auto-start of the monitor at sign-in is off.

To uninstall later, open the Start Menu folder "GPU-VRAM Health Monitor" and run "Uninstall GPU-VRAM Health Monitor". Settings and logs are kept unless you choose to delete them.

### Run without installing (fallback)

Run the GUI directly from a repository checkout:

```powershell
Set-Location "<path-to>\GPU-VRAMHealthMonitor"
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\GpuVramHealth.ps1
```

Print a one-shot text report in the terminal:

```powershell
Set-Location "<path-to>\GPU-VRAMHealthMonitor"
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\GpuVramHealth.ps1 -DryRun
```

Preview the UI with synthetic demo data (no GPU query required):

```powershell
Set-Location "<path-to>\GPU-VRAMHealthMonitor"
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\GpuVramHealth.ps1 -DemoMode
```

## Repository Setup Helper (Shortcut and 5-Minute Watchdog)

`Setup-GpuVramHealth.ps1` is a repository-side helper for developers. It creates a hidden-console Desktop shortcut and registers the optional 5-minute watchdog task (`GpuVramHealthMonitor-Watchdog`) without copying any files:

```powershell
Set-Location "<path-to>\GPU-VRAMHealthMonitor"
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\Setup-GpuVramHealth.ps1 -All
```

Other setup flags:

- `-Status` (default): show shortcut, watchdog task, and config status
- `-CreateShortcut` / `-RemoveShortcut`: manage the Desktop shortcut only
- `-InstallWatchdog` / `-UninstallWatchdog`: manage the scheduled watchdog task only
- `-IntervalMinutes <1-60>`: customize watchdog cadence (default `5`)
- `-Verify`: run GUI and watchdog dry-runs
- `-UninstallAll`: remove both the Desktop shortcut and the scheduled task

## Building the Installer ZIP

Build the clean setup ZIP with the repeatable build script. It runs the test suite first, refuses to ship unexpected or missing runtime files, verifies every archive entry against the payload allowlist, and prints the SHA-256 hash:

```powershell
Set-Location "<path-to>\GPU-VRAMHealthMonitor"
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\tools\Build-InstallerZip.ps1 -Version 1.1.0
```

The ZIP is written to `dist\GPU-VRAMHealthMonitor-<version>-Setup.zip` and contains the runtime files, the `INSTALL.txt` guide at the root, and both hidden launchers.

## Configuration

Settings are saved as UTF-8 JSON (without BOM) at `%LOCALAPPDATA%\GpuVramHealthMonitor\config.json`. See `config.example.json` for a full sample.

| Key | Default | Description |
| :--- | :--- | :--- |
| `gpuIndex` | `0` | GPU index to query on multi-GPU systems. |
| `warnUsedPercent` | `85` | Percentage used that triggers a warning alert. |
| `criticalUsedPercent` | `92` | Percentage used that triggers a critical alert. |
| `minFreeMiBWarning` | `1536` | Warns if free VRAM drops below this amount (set `0` to disable). |
| `minProcessDisplayMiB` | `50` | Minimum resident VRAM required to show a normal app in the list. |
| `refreshIntervalSeconds` | `3` | Auto-refresh timer interval when `Auto` is checked. |
| `watchdogCooldownMinutes` | `30` | Minimum gap between repeated Toast alerts for the same condition. |
| `alertsPaused` | `false` | When `true`, background watchdog alerts are paused. |
| `protectedProcesses` | Windows core | Process names (without `.exe`) that can never be ended or auto-reset. |
| `aiProcesses` | Common local AI apps | Tagged as `AI / Protected app` and excluded from auto-reset. |
| `quietApps` | `[]` | Process names that suppress background alerts while running (for example, games). |
| `autoResetRules` | `[]` | Optional rules (`{ "processName": "app", "thresholdMiB": 4096 }`). Empty by default; protected and AI apps are always rejected. |

Logs rotate at 512 KB in `%LOCALAPPDATA%\GpuVramHealthMonitor\logs\watchdog.log`.

## Testing

Run the syntax check, pure-ASCII check, and unit tests on both Windows PowerShell 5.1 and PowerShell 7:

```powershell
Set-Location "<path-to>\GPU-VRAMHealthMonitor"
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\tools\Run-Tests.ps1
pwsh -NoProfile -File .\tools\Run-Tests.ps1
```

## License

MIT License. See [LICENSE](LICENSE).
