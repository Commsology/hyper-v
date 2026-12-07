#Requires -Version 5.1
<#
.SYNOPSIS
    Functions behind harden-host.ps1: read the control table, compare current and target
    values, and apply a control. Dot-sourced by harden-host.ps1 and by the Pester tests.
#>

$script:ValidTiers = @('Safe', 'AccountPolicy', 'UserRights', 'SmbMinimum', 'LsaUefiLock', 'Vbs', 'NotApplicable')
$script:ValidTypes = @('registry', 'auditpol', 'secedit', 'firewall', 'service', 'userright', 'smbconfig', 'na')
$script:SeceditCache = $null

function Import-HostControls {
    # The table is data only. It is checked with the restricted-language rules of a .psd1 file
    # and loaded as a script block, because Import-PowerShellDataFile refuses a table this size.
    # -Tiers lets a second script (harden-windows-vm.ps1) accept tiers of its own; the default is the host list.
    param([Parameter(Mandatory)][string]$Path, [string[]]$Tiers = $script:ValidTiers)

    $text = [System.IO.File]::ReadAllText($Path)
    $block = [scriptblock]::Create($text)
    $block.CheckRestrictedLanguage([string[]]@(), [string[]]@('true', 'false', 'null'), $false)
    $controls = @((& $block).Controls)

    $seen = @{}
    foreach ($c in $controls) {
        foreach ($field in 'Id', 'Tier', 'Type', 'Title') {
            if (-not $c.ContainsKey($field) -or [string]::IsNullOrWhiteSpace([string]$c[$field])) {
                throw "A control has no $field : $($c | ConvertTo-Json -Compress)"
            }
        }
        if ($seen.ContainsKey($c.Id)) { throw "Duplicate control id $($c.Id)" }
        $seen[$c.Id] = $true
        if ($Tiers -notcontains $c.Tier) { throw "$($c.Id): unknown tier '$($c.Tier)'" }
        if ($script:ValidTypes -notcontains $c.Type) { throw "$($c.Id): unknown type '$($c.Type)'" }
        $required = switch ($c.Type) {
            'registry'  { 'Path', 'Name', 'Kind', 'Value' }
            'auditpol'  { 'Subcategory', 'Value' }
            'secedit'   { 'Section', 'Key', 'Value' }
            'firewall'  { 'Profile', 'Property', 'Value' }
            'service'   { 'Name', 'Value' }
            'userright' { 'Right', 'Value' }
            'smbconfig' { 'Scope', 'Property', 'Value' }
            default     { @() }
        }
        foreach ($field in $required) {
            if (-not $c.ContainsKey($field)) { throw "$($c.Id): a $($c.Type) control needs $field" }
        }
        $op = if ($c.ContainsKey('Op')) { $c.Op } else { 'Eq' }
        $limits = switch ($op) { 'Eq' { @() } 'Include' { @() } 'Ge' { @('Min') } 'Le' { @('Max') } 'Range' { @('Min', 'Max') } default { throw "$($c.Id): unknown Op '$op'" } }
        foreach ($field in $limits) {
            if (-not $c.ContainsKey($field)) { throw "$($c.Id): Op $op needs $field" }
        }
        if ($c.Tier -eq 'NotApplicable' -and $c.Type -ne 'na') { throw "$($c.Id): NotApplicable controls use type na" }
    }
    $controls
}

function Select-HostControls {
    # Safe controls always run. An opt-in tier runs only when it is named in -Include.
    param(
        [Parameter(Mandatory)][object[]]$Controls,
        [string[]]$Include = @()
    )
    $selected = @($Controls | Where-Object { $_.Tier -eq 'Safe' -or ($Include -contains $_.Tier) })
    $left = @($Controls | Where-Object { $_.Tier -ne 'Safe' -and $_.Tier -ne 'NotApplicable' -and ($Include -notcontains $_.Tier) })
    [pscustomobject]@{
        Selected      = $selected
        OptInLeftOut  = $left
        NotApplicable = @($Controls | Where-Object { $_.Tier -eq 'NotApplicable' })
    }
}

function ConvertTo-Int64OrNull {
    param($Value)
    $n = [int64]0
    if ($null -ne $Value -and [int64]::TryParse([string]$Value, [ref]$n)) { return $n }
    $null
}

function ConvertFrom-AuditInclusion {
    # "Success and Failure" -> @('Success','Failure'); "No Auditing" -> @()
    param([string]$Text)
    $flags = @()
    if ($Text -match 'Success') { $flags += 'Success' }
    if ($Text -match 'Failure') { $flags += 'Failure' }
    $flags
}

function Test-ControlCompliance {
    # $Current is what the reader returned. Returns $true when the control passes.
    param([Parameter(Mandatory)][hashtable]$Control, $Current)

    $op = if ($Control.ContainsKey('Op')) { $Control.Op } else { 'Eq' }

    switch ($Control.Type) {
        'registry' {
            if ($Current -is [string] -and $Current -eq '<key absent>') { return [bool]$Control.OnlyIfKeyExists }
            if ($null -eq $Current) { return $false }
        }
        'service' {
            if ($Current -eq 'absent') { return $true }
            return ([string]$Current -eq [string]$Control.Value)
        }
        'auditpol' {
            $have = @(ConvertFrom-AuditInclusion -Text ([string]$Current))
            $want = @(ConvertFrom-AuditInclusion -Text ([string]$Control.Value))
            foreach ($w in $want) { if ($have -notcontains $w) { return $false } }
            return $true
        }
        'userright' {
            $have = @($Current | ForEach-Object { ([string]$_).TrimStart('*') } | Where-Object { $_ })
            $want = @($Control.Value | ForEach-Object { ([string]$_).TrimStart('*') })
            $missing = @($want | Where-Object { $have -notcontains $_ })
            if ($op -eq 'Include') { return ($missing.Count -eq 0) }
            $extra = @($have | Where-Object { $want -notcontains $_ })
            return ($missing.Count -eq 0 -and $extra.Count -eq 0)
        }
    }

    if ($null -eq $Current) { return $false }

    if ($op -eq 'Eq') {
        $a = ConvertTo-Int64OrNull $Current
        $b = ConvertTo-Int64OrNull $Control.Value
        if ($null -ne $a -and $null -ne $b) { return ($a -eq $b) }
        return ([string]$Current -ieq [string]$Control.Value)
    }
    $n = ConvertTo-Int64OrNull $Current
    if ($null -eq $n) { return $false }
    switch ($op) {
        'Ge'    { return ($n -ge [int64]$Control.Min) }
        'Le'    { return ($n -le [int64]$Control.Max) }
        'Range' { return ($n -ge [int64]$Control.Min -and $n -le [int64]$Control.Max) }
        default { throw "$($Control.Id): unknown Op '$op'" }
    }
}

function Format-ControlTarget {
    param([Parameter(Mandatory)][hashtable]$Control)
    $op = if ($Control.ContainsKey('Op')) { $Control.Op } else { 'Eq' }
    if ($Control.Type -eq 'na') { return $Control.Reason }
    if ($Control.Type -eq 'userright') {
        $text = ($Control.Value -join ',')
        if ($text -eq '') { $text = 'no one' }
        if ($op -eq 'Include') { return "includes $text" }
        return $text
    }
    switch ($op) {
        'Ge'    { ">= $($Control.Min)" }
        'Le'    { "<= $($Control.Max)" }
        'Range' { "$($Control.Min) to $($Control.Max)" }
        default { [string]$Control.Value }
    }
}

function Format-CurrentValue {
    param($Value)
    if ($null -eq $Value) { return '<not set>' }
    if ($Value -is [array]) {
        if ($Value.Count -eq 0) { return 'no one' }
        return ($Value -join ',')
    }
    [string]$Value
}

function Invoke-HostControls {
    # Reader and Writer are script blocks so that the tests can run without a host.
    #   Reader: param($Control) -> current value
    #   Writer: param($Control, $Current) -> changes the host
    #   GuardTest: param($Control) -> $null when the change is safe, otherwise the reason it is skipped
    param(
        [Parameter(Mandatory)][object[]]$Controls,
        [Parameter(Mandatory)][scriptblock]$Reader,
        [scriptblock]$Writer,
        [scriptblock]$GuardTest,
        [switch]$Apply
    )

    foreach ($c in $Controls) {
        $r = [ordered]@{
            Id = $c.Id; Tier = $c.Tier; Type = $c.Type; Title = $c.Title
            Target = (Format-ControlTarget -Control $c); Before = ''; After = ''; Status = ''; Note = ''
        }
        try {
            $current = & $Reader $c
            $r.Before = Format-CurrentValue $current
            if (Test-ControlCompliance -Control $c -Current $current) {
                $r.Status = 'PASS'
                $r.After = $r.Before
            }
            elseif (-not $Apply) {
                $r.Status = 'FAIL'
            }
            else {
                $guard = if ($GuardTest -and $c.ContainsKey('Guard')) { & $GuardTest $c } else { $null }
                if ($guard) {
                    $r.Status = 'SKIPPED'
                    $r.After = $r.Before
                    $r.Note = $guard
                }
                else {
                    & $Writer $c $current
                    $after = & $Reader $c
                    $r.After = Format-CurrentValue $after
                    $r.Status = if (Test-ControlCompliance -Control $c -Current $after) { 'FIXED' } else { 'FAIL' }
                }
            }
        }
        catch {
            $r.Status = 'ERROR'
            $r.Note = $_.Exception.Message
        }
        [pscustomobject]$r
    }
}

function Get-FailingCount {
    param([object[]]$Results)
    @($Results | Where-Object { $_.Status -in 'FAIL', 'ERROR', 'SKIPPED' }).Count
}

function Get-TierSummary {
    param([object[]]$Results)
    $Results | Group-Object Tier | ForEach-Object {
        [pscustomobject]@{
            Tier    = $_.Name
            Total   = $_.Count
            Passing = @($_.Group | Where-Object { $_.Status -in 'PASS', 'FIXED' }).Count
            Failing = Get-FailingCount -Results $_.Group
        }
    }
}

# ---------------------------------------------------------------------------
# Parsers (no host needed)
# ---------------------------------------------------------------------------

function ConvertFrom-AuditpolCsv {
    # auditpol /get /subcategory:"X" /r prints a CSV with an "Inclusion Setting" column.
    param([string[]]$Lines)
    $rows = @($Lines | Where-Object { $_ -and $_.Trim() } | ConvertFrom-Csv)
    if ($rows.Count -eq 0) { return $null }
    [string]$rows[0].'Inclusion Setting'
}

function ConvertFrom-SeceditExport {
    # secedit /export writes an .inf: [Section] headers and "Key = value" lines.
    param([string[]]$Lines)
    $result = @{}
    $section = ''
    foreach ($line in $Lines) {
        $t = $line.Trim()
        if ($t -match '^\[(.+)\]$') { $section = $Matches[1]; if (-not $result.ContainsKey($section)) { $result[$section] = @{} }; continue }
        if ($section -and $t -match '^([^=]+?)\s*=\s*(.*)$') { $result[$section][$Matches[1].Trim()] = $Matches[2].Trim() }
    }
    $result
}

function ConvertTo-SidList {
    param([string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) { return @() }
    @($Text -split ',' | ForEach-Object { $_.Trim().Trim('"') } | Where-Object { $_ })
}

function Merge-UserRightList {
    param([string[]]$Have = @(), [string[]]$Want = @())
    $have = @($Have | ForEach-Object { $e = ([string]$_).TrimStart('*'); if ($e -match '^S-\d-') { "*$e" } else { $e } })
    @($have + $Want | Select-Object -Unique)
}

# ---------------------------------------------------------------------------
# Host readers and writers (need a Windows Server host)
# ---------------------------------------------------------------------------

function Get-RegistryKeyName {
    param([string]$Path)
    $Path -replace '^HKLM\\', 'HKEY_LOCAL_MACHINE\'
}

function Get-SeceditPolicy {
    if ($null -eq $script:SeceditCache) {
        $file = Join-Path ([System.IO.Path]::GetTempPath()) ("hh-secedit-{0}.inf" -f [guid]::NewGuid())
        try {
            & secedit.exe /export /cfg $file /areas SECURITYPOLICY USER_RIGHTS /quiet | Out-Null
            if ($LASTEXITCODE -ne 0) { throw "secedit /export failed with exit code $LASTEXITCODE" }
            $script:SeceditCache = ConvertFrom-SeceditExport -Lines (Get-Content -Path $file)
        }
        finally {
            Remove-Item -Path $file -ErrorAction SilentlyContinue
        }
    }
    $script:SeceditCache
}

function Invoke-SeceditConfigure {
    param([string]$Area, [string]$Section, [string]$Key, [string]$Value)
    $dir = [System.IO.Path]::GetTempPath()
    $id = [guid]::NewGuid()
    $inf = Join-Path $dir "hh-$id.inf"
    $db = Join-Path $dir "hh-$id.sdb"
    try {
        $content = "[Unicode]`r`nUnicode=yes`r`n[Version]`r`nsignature=`"`$CHICAGO`$`"`r`nRevision=1`r`n[$Section]`r`n$Key = $Value`r`n"
        Set-Content -Path $inf -Value $content -Encoding Unicode
        & secedit.exe /configure /db $db /cfg $inf /areas $Area /quiet | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "secedit /configure failed with exit code $LASTEXITCODE for $Key" }
    }
    finally {
        Remove-Item -Path $inf, $db -ErrorAction SilentlyContinue
        $script:SeceditCache = $null
    }
}

function Get-ControlCurrent {
    param([Parameter(Mandatory)][hashtable]$Control)
    switch ($Control.Type) {
        'registry' {
            $key = Get-RegistryKeyName $Control.Path
            if ($Control.OnlyIfKeyExists) {
                $sub = $Control.Path -replace '^HKLM\\', ''
                $k = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey($sub)
                if ($null -eq $k) { return '<key absent>' }
                $k.Close()
            }
            [Microsoft.Win32.Registry]::GetValue($key, $Control.Name, $null)
        }
        'auditpol' {
            $out = & auditpol.exe /get /subcategory:"$($Control.Subcategory)" /r
            if ($LASTEXITCODE -ne 0) { throw "auditpol /get failed for $($Control.Subcategory)" }
            ConvertFrom-AuditpolCsv -Lines $out
        }
        'secedit' {
            $policy = Get-SeceditPolicy
            if ($policy.ContainsKey($Control.Section) -and $policy[$Control.Section].ContainsKey($Control.Key)) { $policy[$Control.Section][$Control.Key] } else { $null }
        }
        'firewall' {
            $p = Get-NetFirewallProfile -Name $Control.Profile -PolicyStore localhost -ErrorAction Stop
            [string]$p.($Control.Property)
        }
        'service' {
            $s = Get-Service -Name $Control.Name -ErrorAction SilentlyContinue
            if ($null -eq $s) { 'absent' } else { [string]$s.StartType }
        }
        'userright' {
            $policy = Get-SeceditPolicy
            if ($policy.ContainsKey('Privilege Rights') -and $policy['Privilege Rights'].ContainsKey($Control.Right)) {
                , @(ConvertTo-SidList $policy['Privilege Rights'][$Control.Right])
            }
            else { , @() }
        }
        'smbconfig' {
            $cfg = if ($Control.Scope -eq 'Server') { Get-SmbServerConfiguration } else { Get-SmbClientConfiguration }
            $value = $cfg.($Control.Property)
            if ($null -eq $value) { throw "Get-Smb$($Control.Scope)Configuration has no property $($Control.Property) on this host" }
            if ($Control.Property -eq 'Smb2DialectMin') { ConvertTo-SmbDialectName $value } else { [string]$value }
        }
        default { throw "$($Control.Id): no reader for type $($Control.Type)" }
    }
}

function ConvertTo-SmbDialectName {
    param([Parameter(Mandatory)]$Value)
    $names = @{ '514' = 'SMB202'; '528' = 'SMB210'; '768' = 'SMB300'; '770' = 'SMB302'; '785' = 'SMB311' }
    $key = [string]$Value
    if ($names.ContainsKey($key)) { $names[$key] } else { $key }
}

function Set-ControlValue {
    param([Parameter(Mandatory)][hashtable]$Control, $Current)
    switch ($Control.Type) {
        'registry' {
            $kind = [Microsoft.Win32.RegistryValueKind]$Control.Kind
            $value = if ($Control.Kind -eq 'DWord') { [int]$Control.Value } else { [string]$Control.Value }
            [Microsoft.Win32.Registry]::SetValue((Get-RegistryKeyName $Control.Path), $Control.Name, $value, $kind)
        }
        'auditpol' {
            $flags = @(ConvertFrom-AuditInclusion -Text ([string]$Current)) + @(ConvertFrom-AuditInclusion -Text ([string]$Control.Value)) | Select-Object -Unique
            $s = if ($flags -contains 'Success') { 'enable' } else { 'disable' }
            $f = if ($flags -contains 'Failure') { 'enable' } else { 'disable' }
            & auditpol.exe /set /subcategory:"$($Control.Subcategory)" /success:$s /failure:$f | Out-Null
            if ($LASTEXITCODE -ne 0) { throw "auditpol /set failed for $($Control.Subcategory)" }
        }
        'secedit' {
            Invoke-SeceditConfigure -Area 'SECURITYPOLICY' -Section $Control.Section -Key $Control.Key -Value ([string]$Control.Value)
        }
        'firewall' {
            $profileArgs = @{ Name = $Control.Profile; PolicyStore = 'localhost'; ($Control.Property) = $Control.Value }
            Set-NetFirewallProfile @profileArgs -ErrorAction Stop
        }
        'service' {
            $s = Get-Service -Name $Control.Name -ErrorAction Stop
            Set-Service -Name $Control.Name -StartupType $Control.Value
            if ($Control.Value -eq 'Disabled' -and $s.Status -eq 'Running') { Stop-Service -Name $Control.Name -Force }
        }
        'userright' {
            $want = @($Control.Value)
            $op = if ($Control.ContainsKey('Op')) { $Control.Op } else { 'Eq' }
            if ($op -eq 'Include') {
                $want = @(Merge-UserRightList -Have @($Current) -Want $want)
            }
            Invoke-SeceditConfigure -Area 'USER_RIGHTS' -Section 'Privilege Rights' -Key $Control.Right -Value ($want -join ',')
        }
        'smbconfig' {
            if ($Control.Scope -eq 'Server') { Set-SmbServerConfiguration -Smb2DialectMin $Control.Value -Force -Confirm:$false }
            else { Set-SmbClientConfiguration -Smb2DialectMin $Control.Value -Force -Confirm:$false }
        }
        default { throw "$($Control.Id): no writer for type $($Control.Type)" }
    }
}

function Test-ControlGuard {
    # Returns $null when the change is safe, or the reason it is skipped.
    param([Parameter(Mandatory)][hashtable]$Control)
    if ($Control.Guard -eq 'NoPublicProfileNic') {
        $public = @(Get-NetConnectionProfile | Where-Object { $_.NetworkCategory -eq 'Public' })
        if ($public.Count -gt 0) {
            return "skipped: $($public.InterfaceAlias -join ', ') is on the Public profile, and this setting would block its local firewall rules"
        }
    }
    $null
}

# ---------------------------------------------------------------------------
# Log folder: a folder that only Administrators and SYSTEM can write to
# ---------------------------------------------------------------------------

$script:TrustedLogIdentities = @('BUILTIN\Administrators', 'NT AUTHORITY\SYSTEM', 'S-1-5-32-544', 'S-1-5-18')
$script:WriteRights = @('Write', 'Modify', 'FullControl', 'CreateFiles', 'CreateDirectories', 'AppendData', 'WriteData', 'WriteAttributes', 'WriteExtendedAttributes', 'Delete', 'DeleteSubdirectoriesAndFiles', 'ChangePermissions', 'TakeOwnership')

function Get-LogDirectoryProblems {
    # Pure check, no host needed. Returns one text per problem, or nothing when the folder is safe to write a log into.
    #   Owner: the owner of the folder. Attributes: its file attributes. Rules: its access rules.
    param(
        [Parameter(Mandatory)][string]$Owner,
        [Parameter(Mandatory)][System.IO.FileAttributes]$Attributes,
        [object[]]$Rules = @()
    )
    if ($script:TrustedLogIdentities -notcontains $Owner) {
        "the owner is $Owner, not Administrators or SYSTEM"
    }
    if ($Attributes -band [System.IO.FileAttributes]::ReparsePoint) {
        'the folder is a reparse point (a link to another place)'
    }
    foreach ($rule in $Rules) {
        if ("$($rule.AccessControlType)" -ne 'Allow') { continue }
        $identity = "$($rule.IdentityReference)"
        if ($script:TrustedLogIdentities -contains $identity) { continue }
        $rights = @("$($rule.FileSystemRights)" -split ',\s*')
        if (@($rights | Where-Object { $script:WriteRights -contains $_ }).Count -gt 0) {
            "$identity has write access ($($rule.FileSystemRights))"
        }
    }
}

function Initialize-HardeningLogDirectory {
    # Creates the folder with an access list for Administrators and SYSTEM only, inheritance removed, in one step.
    # If the folder exists, it is used only when Get-LogDirectoryProblems finds nothing wrong with it.
    param([Parameter(Mandatory)][string]$Path)

    if (Test-Path -LiteralPath $Path) {
        $item = Get-Item -LiteralPath $Path -Force
        if (-not $item.PSIsContainer) { throw "$Path exists and is not a folder" }
        $acl = Get-Acl -LiteralPath $Path
        $problems = @(Get-LogDirectoryProblems -Owner $acl.Owner -Attributes $item.Attributes -Rules @($acl.Access))
        if ($problems.Count -gt 0) {
            throw "Refusing to write logs to $Path : $($problems -join '; '). Remove the folder or fix it, then run the script again."
        }
        return
    }

    $security = New-Object System.Security.AccessControl.DirectorySecurity
    $security.SetAccessRuleProtection($true, $false)
    foreach ($sid in 'S-1-5-32-544', 'S-1-5-18') {
        $identity = New-Object System.Security.Principal.SecurityIdentifier($sid)
        $security.AddAccessRule((New-Object System.Security.AccessControl.FileSystemAccessRule($identity, 'FullControl', 'ContainerInherit,ObjectInherit', 'None', 'Allow')))
    }
    $info = New-Object System.IO.DirectoryInfo($Path)
    $info.Create($security)
}

function New-HardeningLogName {
    param([Parameter(Mandatory)][string]$Prefix)
    '{0}-{1}-{2}.json' -f $Prefix, (Get-Date -Format 'yyyyMMdd-HHmmss'), [guid]::NewGuid().ToString('N').Substring(0, 8)
}

function Write-HardeningLog {
    # CreateNew: the write fails if anything, including a link, already exists at the path.
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Content)
    $stream = [System.IO.File]::Open($Path, [System.IO.FileMode]::CreateNew, [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)
    try {
        $bytes = (New-Object System.Text.UTF8Encoding($true)).GetPreamble() + [System.Text.Encoding]::UTF8.GetBytes($Content)
        $stream.Write($bytes, 0, $bytes.Length)
    }
    finally {
        $stream.Dispose()
    }
}
