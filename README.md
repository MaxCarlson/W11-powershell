# W11-powershell

This repository contains PowerShell scripts for managing and customizing a Windows 11 environment. It is designed to help streamline tasks and improve efficiency on your main machine.

## Table of Contents
- [Introduction](#introduction)
- [Scripts](#scripts)
  - [AddToPath](#addtopath)
  - [EnviormentVariables](#enviormentvariables)
  - [MoveFiles](#movefiles)
  - [Run-Program-Version-X](#run-program-version-x)
  - [WSL2IPUpdater](#wsl2ipupdater)
- [KDEScripts](#kdescripts)
- [Getting Started](#getting-started)
- [Usage](#usage)
- [Contributing](#contributing)
- [License](#license)

## Introduction
This repository holds various PowerShell scripts aimed at enhancing and automating different tasks within a Windows 11 setup.

## Modules

A short list of some of the useful module functions

### SystemUtils
- New-FileLink: Create a sym/hard link from a source at a dest

### PathManager
- Get-PathEntries: Display PATH entries by scope
- Set-PathEntry: Add one path to the User or Machine PATH if it doesn't exist yet

### EnvironmentVariables
- Get-EnvironmentVariables: Display environment variables by scope
- Set-EnvironmentVariable: Persistently set one environment variable by scope
- Remove-EnvironmentVariable: Remove one environment variable by scope

### ClipBoardModule
- Set-FileClipboard (sfc): Set a file equal to the current contents of the clipboard
- Get-FileClipboard (gfc): Set your clipboard equal to the contents of the file
- Add-ClipboardToFile (actf): Append to a file the current contents of your clipboard

## Scripts
Each subfolder under Scripts/ holds it's own windows CMD or PowerShell scripts.

### AddToPath
This folder contains scripts related to modifying the system PATH variable.

### EnviormentVariables
**Location:** [EnviormentVariables](https://github.com/MaxCarlson/W11-powershell/tree/master/Scripts/EnviormentVariables)

This folder contains scripts for managing environment variables.

- **Overview:** Scripts here manage the PATH environment variable on Windows, allowing addition, removal, logging changes, and rolling back modifications. They support both user and system PATH updates.
- **Key Scripts:**
  - `addtopath.ps1`: Adds directories or executables to the PATH, checks for overlaps, logs changes, and supports rollbacks.

### MoveFiles
**Location:** [MoveFiles](https://github.com/MaxCarlson/W11-powershell/tree/master/Scripts/MoveFiles)

This project includes scripts for organizing files by moving them based on their age.

**Key Scripts:**
- **MoveOneDayOldRecursivelyFinal.ps1**: Moves files older than one day from the source to the destination directory.
- **SetupSchedule.ps1**: Sets up a scheduled task to run the file move script at regular intervals.

These scripts automate the management of file movement to keep data organized and ensure old files are relocated appropriately.

### Run-Program-Version-X
**Location:** [Run-Program-Version-X](https://github.com/MaxCarlson/W11-powershell/tree/master/Scripts/Run-Program-Version-X)
  
This folder contains scripts to run the latest version of programs whose file paths change on updates due to version numbers being hard-coded into the path

**Key Scripts:**
- **runLatestVersion.ps1**: Locates and runs the latest version of a specified program based on the directory structure. 
  - **Usage**: `.\runLatestVersion.ps1 -ProgramBase "C:\Path\To\ProgramBase" -ExecutableName "program.exe"`

- **run-syncthing2.cmd**: Batch script that calls `runLatestVersion.ps1` with parameters to run the latest version of Syncthing.
  - **Usage**: Run the batch file directly to execute the latest Syncthing version.

### WSL2IPUpdater
**Location:** [WSL2IPUpdater](https://github.com/MaxCarlson/W11-powershell/tree/master/Scripts/WSL2IPUpdater)

This project includes scripts to manage and log the WSL2 IP address, ensuring the IP remains current for services that rely on it. 

**Key Scripts:**
- **SetupSchedule.ps1**: Sets up a scheduled task to run the IP update script daily.
- **UpdateWSL2SSHServerIP.ps1**: Updates the WSL2 IP address and logs changes if the IP has changed.

**Log Files:**
- **iplog.log**: Records the history of WSL2 IP addresses.
- **WSL2-Last-IP.txt**: Stores the last known WSL2 IP address for comparison.

## KDEScripts
Not documented

## Getting Started & Windows Installer Contract

- **Non-admin user setup (unattended by default):**
  ```powershell
  pwsh -NoProfile -File .\Setup-NoAdmin.ps1
  ```
  Installs/updates the durable `# w11-powershell begin` / `# w11-powershell end` bootstrap block into the resolved PowerShell 7 profile (`MyDocuments\PowerShell\Microsoft.PowerShell_profile.ps1`) and persists `PWSH_REPO`. Optional actions are opt-in (`-InstallTools`, `-TestProfile`, `-AgentLinkLocations`, `-NoPersistEnv`, `-SkipRepoEnv`).
- **Full admin setup:** `.\Setup.ps1` (supports `-NonInteractive`, `-IncludeWslSetup`, `-AgentLinkLocations`). On PowerShell 7+, bundled `PSReadLine` is reused without calling `PowerShellGet`/`PSReadLine` gallery installs.
- **Profile ownership, coexistence, and rollback:**
  ```powershell
  .\Profiles\Install-ProfileBootstrap.ps1 -Action Install -Apply
  .\Profiles\Install-ProfileBootstrap.ps1 -Action Verify
  .\Profiles\Install-ProfileBootstrap.ps1 -Action Uninstall -Apply
  .\Profiles\Install-ProfileBootstrap.ps1 -Action Rollback -Apply
  ```
  `Install-ProfileBootstrap.ps1` manages only the `# w11-powershell begin` ... `# w11-powershell end` block, preserving user customizations and sibling managed blocks (such as `# dev-environment begin` / `# dev-environment end`), upgrading unambiguous unmarked v1 bootstraps in place even alongside DevEnv blocks, and failing closed on malformed or ambiguous legacy blocks and linked profile targets. Backups are target-path-hashed and millisecond/sequence-uniqued under `%LOCALAPPDATA%\W11-powershell\ProfileBackup`. Prefer `-Action Uninstall -Apply` to remove only the W11 block; `-Action Rollback -Apply` performs whole-file restoration (taking a pre-rollback backup first and refusing to overwrite subsequent non-W11/DevEnv changes unless `-Force` is passed).
- **Agent instruction links:** `Ensure-AgentLinks.ps1` is opt-in (`-AgentLinkLocations` defaults to `@()`) so `dotfiles`/`local-agent` ownership is respected unless explicitly requested; supports `-NonInteractive` and `-Force`.
- **Clipboard alias ownership:** `Profiles\CustomProfile.ps1` unshadows built-in `gcb`/`scb` (`Get-Clipboard`/`Set-Clipboard`) aliases only when the launcher commands actually resolve on the active `PATH`, leaving native fallbacks intact when launchers are absent or off-PATH and preserving any user-defined custom aliases.
- **Tests (single command):**
  ```powershell
  pwsh -NoProfile -File .\Tests\Run-Tests.ps1
  ```

To get started with the repository, clone it using:
```bash
git clone https://github.com/MaxCarlson/W11-powershell.git
```

## Usage
To use any script, navigate to its directory and run it using PowerShell with appropriate parameters as demonstrated in the examples above.

## Contributing
Contributions are welcome! Please fork this repository and submit pull requests. Ensure your code adheres to the existing style and includes relevant comments.

## License
This project is licensed under the MIT License - see the [LICENSE](LICENSE) file for details.

## Contact
For any questions or issues, please contact me at carlsonamax@gmail.com.

This README now includes a summarized section for `EnviormentVariables` and outlines each subfolder within `Scripts`. Let me know if you need further customization or additional details for the other folders.
