# Exercise the real updater against a disposable, local Git remote.
& {
    if (-not (Get-Command git.exe -CommandType Application -ErrorAction SilentlyContinue)) { return }
    $folder = Join-Path $testRoot 'Update fixture'
    $source = Join-Path $folder 'Origin'
    $client = Join-Path $folder 'Client'
    $updater = Join-Path $client 'Operations/Update.ps1'
    function Invoke-FixtureGit {
        param($Directory, [Parameter(ValueFromRemainingArguments)]$GitArguments)
        $result = & git.exe -C $Directory -c user.name=Fixture -c user.email=fixture@contoso.com -c commit.gpgsign=false @GitArguments 2>&1
        if ($LASTEXITCODE -ne 0) { throw "Update fixture failed: $result" }
        $result
    }
    try {
        $null = [IO.Directory]::CreateDirectory((Join-Path $source 'assets'))
        $null = [IO.Directory]::CreateDirectory((Join-Path $source 'Operations'))
        $null = Invoke-FixtureGit $source init -q -b main
        $testScript = [IO.File]::ReadAllText((Join-Path $productionOperations 'Update.ps1')).Replace(
            'https://github.com/tomkimberlin/intune-device-workbench', $source.ToLowerInvariant().Replace("'","''"))
        [IO.File]::WriteAllText((Join-Path $source 'Operations/Update.ps1'), $testScript)
        [IO.File]::WriteAllText((Join-Path $source '.gitignore'), '*.settings.psd1')
        [IO.File]::WriteAllText((Join-Path $source 'assets/WorkbenchWindow.xaml'), 'demo')
        $entry = Join-Path $source 'IntuneDeviceWorkbench.ps1'
        [IO.File]::WriteAllText($entry, 'first')
        $null = Invoke-FixtureGit $source add .
        $null = Invoke-FixtureGit $source commit -qm initial
        $null = Invoke-FixtureGit $folder clone -q --no-local $source $client
        $null = Invoke-FixtureGit $client remote set-url origin $source
        $local = Join-Path $client 'M365Workbench.settings.psd1'
        [IO.File]::WriteAllText($local, 'fixture')
        Assert-Equal -Actual (& $updater).State -Expected 'Current' -Name 'Git update check recognizes an up-to-date checkout'
        $null = Invoke-FixtureGit $client remote set-url origin "$source-other"
        Assert-Equal -Actual (& $updater).State -Expected 'Blocked' -Name 'Updates reject a different repository even with a matching name prefix'
        $null = Invoke-FixtureGit $client remote set-url origin $source
        [IO.File]::WriteAllText($entry, 'second')
        $null = Invoke-FixtureGit $source commit -qam second
        $offer = & $updater
        $installedEntry = Join-Path $client 'IntuneDeviceWorkbench.ps1'
        Assert-True -Condition ($offer.State -eq 'Available' -and [IO.File]::ReadAllText($installedEntry) -eq 'first') -Name 'Checking for updates leaves installed files alone'
        [IO.File]::WriteAllText($installedEntry, 'local edit')
        $blocked = & $updater -InstallCommit $offer.Commit
        Assert-True -Condition ($blocked.State -eq 'Blocked' -and [IO.File]::ReadAllText($installedEntry) -eq 'local edit') -Name 'An update preserves local edits'
        [IO.File]::WriteAllText($installedEntry, 'first')
        [IO.File]::WriteAllText($entry, 'third')
        $null = Invoke-FixtureGit $source commit -qam third
        $changed = & $updater -InstallCommit $offer.Commit
        Assert-True -Condition ($changed.State -eq 'Available' -and $changed.Commit -ne $offer.Commit -and
            [IO.File]::ReadAllText($installedEntry) -eq 'first') -Name 'A newer commit needs a new confirmation'
        $installed = & $updater -InstallCommit $changed.Commit
        Assert-True -Condition ($installed.State -eq 'Installed' -and [IO.File]::ReadAllText($installedEntry) -eq 'third' -and
            [IO.File]::ReadAllText($local) -eq 'fixture') -Name 'A confirmed update fast-forwards and preserves ignored settings'
        $null = Invoke-FixtureGit $client switch -qc feature
        Assert-Equal -Actual (& $updater).State -Expected 'Blocked' -Name 'Feature branches are never updated'
    }
    finally {
        $item = Get-Item -LiteralPath $folder
        if ($item.Parent.FullName -eq $testRoot -and $item.Name -eq 'Update fixture') {
            Remove-Item -LiteralPath $item.FullName -Recurse -Force
        }
    }
}
