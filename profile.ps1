# PSReadLine must be loaded before PSFzf (PSFzf README).
if (-not (Get-Module -Name PSReadLine)) {
    Import-Module PSReadLine
}
Import-Module PSFzf

# PSFzf UI Customization (Boxed and Modern Look)
$env:FZF_DEFAULT_OPTS = "--height 40% --layout=reverse --border --margin=1 --padding=1 --info=inline --preview-window='right:60%' --color='hl:148,hl+:154,pointer:032,marker:010,bg+:237,gutter:008,border:057,header:037,label:065,query:158' --prompt='> ' --pointer='▶' --marker='✓'"

# Ctrl+t file preview with bat; Ctrl+/ cycles the preview window (fzf README example)
$env:FZF_CTRL_T_OPTS = "--preview 'bat -n --color=always {}' --bind 'ctrl-/:change-preview-window(down|hidden|)'"

# Key handlers live in Set-PredictionSource_Override below: CTT's
# Initialize-PSReadLine sets EditMode, which resets every key handler,
# and only then calls that override.

# --- 1. CORE UTILITIES ---
# Use CTT's built-in 'Invoke-Profile' to reload if available (regular pwsh), else reload manually.
# Called plainly it refreshes env vars, modules and key bindings only; edited functions and
# aliases need '. Reload-Profile' (dot-sourced) or a new window.
function Import-Profile {
    if (Get-Command Invoke-Profile -ErrorAction SilentlyContinue) {
        Invoke-Profile
    } else {
        . $PROFILE.CurrentUserAllHosts
        . $PROFILE.CurrentUserCurrentHost
    }
}
Set-Alias -Name Reload-Profile -Value Import-Profile

# Choco keeps a package record when its app is removed outside choco (Revo, Settings), and
# 'choco upgrade all' then reinstalls the app on the next release. Its .registry snapshot
# names the uninstall keys each package created; all of them gone means the app was removed
# (ORPHAN) or upgraded by another manager under a new key (DRIFT, same name still installed).
function Get-ChocoOwnershipIssue {
    $root = 'C:\ProgramData\chocolatey\.chocolatey'
    $arpNames = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*' -ErrorAction SilentlyContinue |
        Where-Object DisplayName | ForEach-Object { $_.DisplayName }
    foreach ($line in choco list --limit-output) {
        $name, $ver = $line -split '\|'
        $snap = Join-Path $root "$name.$ver\.registry"
        if (-not (Test-Path -LiteralPath $snap)) { continue }
        $keys = @(([xml](Get-Content -LiteralPath $snap -Raw)).registrySnapshot.keys.key)
        if (-not $keys) { continue }
        $alive = $false
        foreach ($k in $keys) {
            $hiveName, $sub = $k.KeyPath -split '\\', 2
            $hive = if ($hiveName -eq 'HKEY_CURRENT_USER') { 'CurrentUser' } else { 'LocalMachine' }
            $view = if ($k.RegistryView -eq 'Registry32') { 'Registry32' } else { 'Registry64' }
            $base = [Microsoft.Win32.RegistryKey]::OpenBaseKey($hive, $view)
            $h = $base.OpenSubKey($sub)
            $base.Close()
            if ($h) { $h.Close(); $alive = $true; break }
        }
        if ($alive) { continue }
        $stem = ($keys[0].displayName -replace '[\s\-]*v?\d+(\.\d+)+.*$', '').Trim()
        $state = if ($stem -and ($arpNames | Where-Object { $_ -like "$stem*" })) { 'DRIFT' } else { 'ORPHAN' }
        [pscustomobject]@{ Package = $name; Version = $ver; State = $state }
    }
}

# Choco owns what it can, then scoop, then winget; winget pins keep 'upgrade --all' off choco's apps.
function Update-App {
    [CmdletBinding(SupportsShouldProcess)]
    param()

    $issues = @(Get-ChocoOwnershipIssue)
    $orphans = @($issues | Where-Object State -eq 'ORPHAN')
    if ($issues) { $issues | Format-Table -AutoSize | Out-Host }
    if ($orphans) {
        Write-Warning "Removed outside choco; 'choco upgrade all' would reinstall them. Drop the records first:"
        $orphans | ForEach-Object { Write-Warning "  choco uninstall $($_.Package) -y -n --skip-autouninstaller" }
        return
    }
    if ($PSCmdlet.ShouldProcess('choco, scoop, winget', 'upgrade all')) {
        choco upgrade all -y
        scoop update -a
        winget upgrade --all --include-unknown --accept-package-agreements --accept-source-agreements
    }
}
Set-Alias -Name Update-Apps -Value Update-App

# --- 2. DEVELOPER OPTIMIZATIONS (JS/TS, Python, Git) ---
function Remove-NodeModulesDirectory {
    [CmdletBinding(SupportsShouldProcess)]
    param()

    $dir = Get-ChildItem -Path . -Filter "node_modules" -Recurse -Directory -ErrorAction SilentlyContinue |
           Select-Object -ExpandProperty FullName |
           fzf --prompt="Clean node_modules > " --header="Select to REMOVE"
    if ($dir -and $PSCmdlet.ShouldProcess($dir, 'Remove directory')) {
        Write-Information -MessageData "Removing $dir..." -InformationAction Continue
        Remove-Item -Path $dir -Recurse -Force
    }
}

# Python/VirtualEnv Auto-Activation (very useful for devs)
function venv {
    if (Test-Path ".\venv\Scripts\Activate.ps1") { . .\venv\Scripts\Activate.ps1 }
    elseif (Test-Path ".\.venv\Scripts\Activate.ps1") { . .\.venv\Scripts\Activate.ps1 }
    else { Write-Warning "No virtualenv (venv or .venv) found in current directory." }
}

# Shortcut for common dev tasks
function nr { npm run $args }
function py { python $args }

# --- 3. POWER USER GIT & UI ---
Import-Module posh-git -ErrorAction SilentlyContinue

# Smart Git Checkout (Fuzzy Search) - Type 'gco' to select branch
function gco {
    $branches = git branch -a | ForEach-Object { $_.Trim().TrimStart("*").Trim() }
    if ($null -eq $branches) { return }
    $branch = $branches | fzf --height 40% --header "Check out branch" --border --layout=reverse --info=inline
    if ($branch) {
        if ($branch -match "^remotes/") {
            $local = $branch -replace "^remotes/[^/]+/", ""
            git checkout -b $local $branch
        } else {
            git checkout $branch
        }
    }
}

# Fuzzy Process Killer (Type 'kp' to kill a process)
function kp {
    # The ID comes first so it can be read back; fzf runs previews through cmd, where cmdlets do not exist,
    # so memory and window title are in the row instead.
    $proc = Get-Process | Sort-Object ProcessName | ForEach-Object {
        '{0,-8}{1,7:N0} MB  {2}  {3}' -f $_.Id, ($_.WorkingSet64 / 1MB), $_.ProcessName, $_.MainWindowTitle
    } | fzf --header "Kill Process" --border --layout=reverse --info=inline
    if ($proc -match '^\s*(\d+)\s') {
        Stop-Process -Id ([int]$Matches[1]) -Confirm
    }
}

# Fuzzy File Opener (Type 'fo' to open a file in VS Code)
function fo {
    $file = fzf --header "Open File in VS Code" --border --layout=reverse --info=inline --preview 'bat -n --color=always {}'
    if ($file) {
        code $file
    }
}

# Fuzzy Docker Manager (if docker exists)
function dps {
    if (Get-Command docker -ErrorAction SilentlyContinue) {
        $container = docker ps -a --format "table {{.ID}}\t{{.Names}}\t{{.Status}}\t{{.Image}}" |
            fzf --header "Select Container" --header-lines 1 --border --layout=reverse
        if ($container) {
            $id = ($container -split "\s+")[0]
            $action = "Stop", "Start", "Restart", "Remove", "Logs", "Shell" | fzf --header "Action for $id"
            switch ($action) {
                "Stop"    { docker stop $id }
                "Start"   { docker start $id }
                "Restart" { docker restart $id }
                "Remove"  { docker rm -f $id }
                "Logs"    { docker logs -f $id }
                "Shell"   { docker exec -it $id sh }
            }
        }
    } else {
        Write-Warning "Docker not found in PATH"
    }
}

# Alias mapping
Set-Alias -Name kll -Value kp
Set-Alias -Name v -Value fo

# --- 4. CTT OVERRIDES & FIXES ---
# CTT's Update-PowerShell forwards its own -WhatIf/-Confirm here via @PSBoundParameters
function Update-PowerShell_Override {
    [CmdletBinding(SupportsShouldProcess)]
    param()

    # Chocolatey owns PowerShell 7 (powershell-core); winget has a blocking pin on Microsoft.PowerShell
    if ($PSCmdlet.ShouldProcess('powershell-core', 'choco upgrade')) {
        Write-Information -MessageData "Upgrading PowerShell 7 via Chocolatey (elevated choco window)..." -InformationAction Continue
        # visible-window: interactive update he runs himself; choco prints its progress in the elevated window
        Start-Process -FilePath choco -ArgumentList 'upgrade', 'powershell-core', '-y' -Verb RunAs -Wait
    }
}

function Set-PredictionSource_Override {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '',
        Justification = 'Name is fixed by the CTT override contract; it only changes PSReadLine state of the current session.')]
    param()

    # PSFzf's documented way to bind its handlers: Ctrl+t files, Ctrl+r history,
    # Alt+c cd into a directory, Alt+a pick an argument from history
    Set-PsFzfOption -PSReadlineChordProvider 'Ctrl+t' `
                    -PSReadlineChordReverseHistory 'Ctrl+r' `
                    -PSReadlineChordSetLocation 'Alt+c' `
                    -PSReadlineChordReverseHistoryArgs 'Alt+a'

    # Force Tab to use FZF instead of CTT's MenuComplete
    Set-PSReadLineKeyHandler -Key Tab -ScriptBlock { Invoke-FzfTabCompletion }

    if ($PSVersionTable.PSEdition -eq "Core") {
        # Improved prediction settings
        Set-PSReadLineOption -PredictionSource HistoryAndPlugin
        Set-PSReadLineOption -MaximumHistoryCount 10000
    } else {
        # Desktop version - use History only
        Set-PSReadLineOption -MaximumHistoryCount 10000
    }
}

# --- Minimalisque workspace identity (switches GitHub/npm/Node env inside D:\Work\Minimalisque) ---
$minimalisqueEnv = Join-Path $HOME '.config\minimalisque\shell\minimalisque-env.ps1'
if (Test-Path -LiteralPath $minimalisqueEnv) { . $minimalisqueEnv }
Remove-Variable minimalisqueEnv

# --- gh dash follows the workspace's GitHub account ---
# gh resolves the account from GH_CONFIG_DIR (personal account inside the personal
# workspaces, the other one elsewhere), but gh-dash reads the machine-wide keyring slot, which whichever
# account logged in last owns. Hand gh-dash the token gh resolves for this directory,
# for that process only.
function gh {
    if ($args.Count -gt 0 -and $args[0] -eq 'dash') {
        $token = & gh.exe auth token 2>$null
        if ($token) {
            $previous = $env:GH_TOKEN
            $env:GH_TOKEN = $token
            try { & gh.exe @args }
            finally {
                if ($null -eq $previous) { Remove-Item Env:GH_TOKEN -ErrorAction SilentlyContinue }
                else { $env:GH_TOKEN = $previous }
            }
            return
        }
    }
    & gh.exe @args
}
