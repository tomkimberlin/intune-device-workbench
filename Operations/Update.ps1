# Runs outside the UI and Graph runspaces. Checking only fetches Git metadata
# and objects. Updating the working tree requires the exact commit confirmed.
[CmdletBinding()]
param(
    [ValidatePattern('^[0-9a-f]{40}$')][string]$InstallCommit
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$source = 'https://github.com/tomkimberlin/intune-device-workbench'
$git = Get-Command git.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1

function Invoke-UpdateGit {
    param([string[]]$Arguments, [switch]$Network)

    $info = [Diagnostics.ProcessStartInfo]::new()
    $info.FileName = $git.Source
    $info.WorkingDirectory = $root
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    $info.Environment['GIT_TERMINAL_PROMPT'] = '0'
    $info.Environment['GCM_INTERACTIVE'] = 'never'
    foreach ($arg in @('--no-optional-locks', '-c', 'credential.interactive=never') + $Arguments) {
        $info.ArgumentList.Add($arg)
    }
    $process = [Diagnostics.Process]::Start($info)
    try {
        $output = $process.StandardOutput.ReadToEndAsync()
        $null = $process.StandardError.BaseStream.CopyToAsync([IO.Stream]::Null)
        if ($Network -and -not $process.WaitForExit(30000)) {
            $process.Kill($true)
            throw 'Update check timed out.'
        }
        $process.WaitForExit()
        if ($process.ExitCode -ne 0) { throw 'Git operation failed.' }
        return $output.GetAwaiter().GetResult().Trim()
    }
    finally { $process.Dispose() }
}

function New-UpdateResult {
    param([string]$State, [string]$Message, [string]$Commit = '')
    [pscustomobject]@{ State=$State; Message=$Message; Commit=$Commit }
}

if (-not $git) { return New-UpdateResult Blocked 'Install Git for Windows to use in-app updates.' }
if (-not (Test-Path -LiteralPath (Join-Path $root '.git'))) {
    return New-UpdateResult Blocked 'In-app updates require a Git checkout of Workbench.'
}
$failure = 'Open the official Workbench checkout on the main branch to update.'
try {
    $top = Invoke-UpdateGit @('rev-parse','--show-toplevel')
    $origin = (Invoke-UpdateGit @('remote','get-url','origin')).TrimEnd('/')
    # GitHub preserves older checkouts with different repository capitalization.
    if ([IO.Path]::GetFullPath($top) -ne $root -or $origin -notin @($source, "$source.git") -or
        (Invoke-UpdateGit @('branch','--show-current')) -ne 'main') {
        return New-UpdateResult Blocked $failure
    }
    $head = Invoke-UpdateGit @('rev-parse','HEAD')
    $failure = 'Could not check GitHub. Check the connection and try again.'
    $null = Invoke-UpdateGit @('fetch','--quiet','--no-tags','--no-recurse-submodules','--no-write-fetch-head',
        'origin','refs/heads/main:refs/remotes/origin/main') -Network
    $target = Invoke-UpdateGit @('rev-parse','refs/remotes/origin/main')
    if ($target -cnotmatch '^[0-9a-f]{40}$') { throw 'Invalid update revision.' }
    if ($head -eq $target) { return New-UpdateResult Current 'Workbench is up to date.' }
    $failure = 'Local history differs from GitHub. Review the main branch before updating.'
    $null = Invoke-UpdateGit @('merge-base','--is-ancestor',$head,$target)
    if ($InstallCommit -ne $target) {
        return New-UpdateResult Available 'A Workbench update is available.' $target
    }

    $failure = 'Could not verify the update. Check the local checkout and try again.'
    if ((Invoke-UpdateGit @('status','--porcelain=v1','--untracked-files=normal')) -or
        (Invoke-UpdateGit @('branch','--show-current')) -ne 'main' -or (Invoke-UpdateGit @('rev-parse','HEAD')) -ne $head) {
        return New-UpdateResult Blocked 'Local changes found. Save or commit them before installing the update.'
    }
    if ((Invoke-UpdateGit @('ls-tree','--name-only',$target,'--','M365Workbench.settings.psd1'))) {
        return New-UpdateResult Blocked 'This update includes a local settings file. Installation stopped.'
    }
    foreach ($path in 'IntuneDeviceWorkbench.ps1','assets/WorkbenchWindow.xaml') {
        $null = Invoke-UpdateGit @('cat-file','-e',"${target}:$path")
    }
    $failure = 'Git could not safely apply the update. Check for local changes and retry.'
    $null = Invoke-UpdateGit @('merge','--ff-only','--no-overwrite-ignore',$target)
    if ((Invoke-UpdateGit @('rev-parse','HEAD')) -ne $target) { throw 'Unexpected local revision.' }
    New-UpdateResult Installed 'Update installed.' $target
}
catch { New-UpdateResult Error $failure }
