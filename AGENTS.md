# Repository Guidelines

## Project Structure & Module Organization
This repository is a small collection of standalone PowerShell scripts. All scripts live at the repo root:
- `clouddisk_file_check.ps1` (NAS volume scan and CSV export)
- `Invoke-VdaRollingReboot.ps1` (Citrix VDA rolling reboot workflow)
- `windows_grouppolicy_conllector.ps1` (Group Policy collection)
There are no dedicated `src/` or `tests/` folders at this time.

## Build, Test, and Development Commands
There is no build step. Run scripts directly from PowerShell:
```powershell
.\clouddisk_file_check.ps1 -VolumeListPath C:\temp\CommandFiles\CloudDisk_File_Check\volumeList.txt
.\Invoke-VdaRollingReboot.ps1 -DeliveryGroupName "VDI-Prod" -WhatIf
.\windows_grouppolicy_conllector.ps1
```
`Invoke-VdaRollingReboot.ps1` requires Windows PowerShell 5.1 (`#Requires -Version 5.1`).

## Coding Style & Naming Conventions
- Indentation: 4 spaces.
- Use advanced functions (`[CmdletBinding()]`) and parameter blocks for new scripts.
- Prefer verb-noun naming for functions and scripts (e.g., `Invoke-`, `Get-`, `Set-`).
- Keep comment-based help (`.SYNOPSIS`, `.DESCRIPTION`, `.PARAMETER`, `.EXAMPLE`) up to date.

## Testing Guidelines
No automated tests are present (no Pester usage detected). Validate changes by:
- Running scripts with `-WhatIf` or a non-production target.
- Verifying generated outputs (e.g., CSV files) in the specified result folders.
If you add tests, place them in a `tests/` folder and name them `*.Tests.ps1`.

## Commit & Pull Request Guidelines
Recent commits use short, imperative summaries (e.g., “Add …”, “Prevent …”). Follow that pattern and keep messages concise.
For pull requests:
- Provide a clear description of what changed and why.
- Include sample commands used to validate behavior.
- Call out any environment prerequisites (e.g., Citrix modules, NAS access).

## Security & Configuration Tips
Scripts may touch production resources (NAS shares, Citrix VDAs). Avoid hardcoding credentials; prefer parameters or secure prompts. Validate paths and inputs before running in production.
