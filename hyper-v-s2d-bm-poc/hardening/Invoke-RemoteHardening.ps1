#Requires -Version 5.1
<#
.SYNOPSIS
    Runs harden-host.ps1 on a remote node from a private folder, and removes the folder afterwards.

.DESCRIPTION
    The three files run as administrator on the node, so they are staged where a local user
    cannot replace them: a new folder under ProgramData with a random name, created with an
    access list that allows only Administrators and SYSTEM and has no inheritance. The access
    list is read back and the SHA-256 hash of each copied file is compared with the local file
    before anything runs. Dot-sourced by configure-and-test.ps1 (phase 12).
#>

$script:HardeningFiles = @('harden-host.ps1', 'HostHardening.ps1', 'host-controls.psd1')

function Compare-FileHashSets {
    # Returns the names whose hash differs or is missing. Hash text is compared without regard to case.
    param([Parameter(Mandatory)][hashtable]$Expected, [Parameter(Mandatory)][hashtable]$Actual)
    @($Expected.Keys | Where-Object { -not $Actual.ContainsKey($_) -or ([string]$Actual[$_] -ine [string]$Expected[$_]) } | Sort-Object)
}

function Invoke-RemoteHardening {
    param(
        [Parameter(Mandatory)][string]$ComputerName,
        [Parameter(Mandatory)][pscredential]$Credential,
        [Parameter(Mandatory)][string]$SourceDir,
        [hashtable]$ScriptParameters = @{}
    )

    $local = @{}
    foreach ($name in $script:HardeningFiles) {
        $local[$name] = (Get-FileHash -Path (Join-Path $SourceDir $name) -Algorithm SHA256).Hash
    }

    $session = New-PSSession -ComputerName $ComputerName -Credential $Credential -ErrorAction Stop
    $dir = $null
    try {
        # The folder is created with its access list in one step, so it is never open to other users.
        $dir = Invoke-Command -Session $session -ScriptBlock {
            $path = Join-Path $env:ProgramData ('HostHardening-' + [guid]::NewGuid().ToString('N'))
            $acl = New-Object System.Security.AccessControl.DirectorySecurity
            $acl.SetAccessRuleProtection($true, $false)
            foreach ($sid in 'S-1-5-32-544', 'S-1-5-18') {
                $identity = New-Object System.Security.Principal.SecurityIdentifier($sid)
                $rule = New-Object System.Security.AccessControl.FileSystemAccessRule($identity, 'FullControl', 'ContainerInherit,ObjectInherit', 'None', 'Allow')
                $acl.AddAccessRule($rule)
            }
            (New-Object System.IO.DirectoryInfo($path)).Create($acl)
            $path
        }

        Invoke-Command -Session $session -ScriptBlock {
            param($path)
            $acl = Get-Acl -Path $path
            $sids = @($acl.Access | ForEach-Object { $_.IdentityReference.Translate([System.Security.Principal.SecurityIdentifier]).Value } | Sort-Object -Unique)
            if (-not $acl.AreAccessRulesProtected) { throw "$path inherits its access list" }
            if (($sids -join ',') -ne 'S-1-5-18,S-1-5-32-544') { throw "$path has an unexpected access list: $($sids -join ',')" }
        } -ArgumentList @($dir)

        Copy-Item -Path ($script:HardeningFiles | ForEach-Object { Join-Path $SourceDir $_ }) -Destination $dir -ToSession $session -Force

        $remote = Invoke-Command -Session $session -ScriptBlock {
            param($path, $names)
            $h = @{}
            foreach ($n in $names) { $h[$n] = (Get-FileHash -Path (Join-Path $path $n) -Algorithm SHA256).Hash }
            $h
        } -ArgumentList @($dir, $script:HardeningFiles)
        $bad = Compare-FileHashSets -Expected $local -Actual $remote
        if ($bad.Count -gt 0) { throw "Hash mismatch after copying to ${ComputerName}: $($bad -join ', '). Nothing was run." }

        Invoke-Command -Session $session -ScriptBlock {
            param($path, $params)
            & (Join-Path $path 'harden-host.ps1') @params *>&1 | ForEach-Object { $_.ToString() }
            "EXITCODE=$LASTEXITCODE"
        } -ArgumentList @($dir, $ScriptParameters)
    }
    finally {
        if ($dir) {
            Invoke-Command -Session $session -ScriptBlock { param($path) Remove-Item -Path $path -Recurse -Force -ErrorAction SilentlyContinue } -ArgumentList @($dir)
        }
        Remove-PSSession $session
    }
}
