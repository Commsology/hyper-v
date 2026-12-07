#Requires -Version 5.1
<#
.SYNOPSIS
    Applies the Windows Server security settings in host-controls.psd1 to a Hyper-V host
    (Windows Server 2025 Datacenter, domain-joined cluster node), or checks them.

.DESCRIPTION
    The control list comes from the failing controls of the "Windows Controls" policy
    (CIS Microsoft Windows Server benchmark) in IBM Cloud Workload Protection.

    -Check changes nothing. It prints the current and target value of each control and
    PASS or FAIL, and the exit code is the number of failing controls.

    Without -Check the script prints the value before and after each change, writes a JSON
    log, and exits with the number of controls still failing.

    The Safe tier is the default. Each opt-in switch adds one group that can break something:

      -IncludeAccountPolicy  Local password and lockout policy. It applies to local accounts only.
                             It can lock out the local Administrator account and refuse short
                             passwords for local accounts created later.
      -IncludeUserRights     Replaces the lists of accounts that hold 36 user rights. It can remove
                             a right that a service account, a backup product or Hyper-V needs
                             (for example "Back up files and directories" or "Access this computer
                             from the network").
      -IncludeSmbMinimum     SMB 3.1.1 as the minimum dialect, and SMB signing required on the
                             server and the client. It refuses older SMB clients and servers and
                             adds CPU cost to cluster storage traffic and backups over SMB.
      -IncludeLsaUefiLock    LSASS runs as a protected process, with the setting stored in UEFI.
                             It cannot be undone from the operating system, needs a reboot, and
                             stops any unsigned LSA plug-in from loading.
      -IncludeVbs            Virtualization Based Security, code integrity and Credential Guard
                             with UEFI lock. Needs Secure Boot and a reboot, blocks drivers that
                             are not compatible with code integrity, and Credential Guard stops
                             NTLM and CredSSP use of saved credentials from the host.

    Controls marked as domain controller settings, and the LAPS controls, are listed as not
    applicable and never applied. Controls that have no confirmed registry value, audit
    subcategory or security policy are not in the table; hardening/README.md lists them.

.EXAMPLE
    .\harden-host.ps1 -Check

.EXAMPLE
    .\harden-host.ps1
#>

[CmdletBinding()]
param(
    [switch]$Check,
    [switch]$IncludeAccountPolicy,
    [switch]$IncludeUserRights,
    [switch]$IncludeSmbMinimum,
    [switch]$IncludeLsaUefiLock,
    [switch]$IncludeVbs,
    [string]$ControlsPath = (Join-Path $PSScriptRoot 'host-controls.psd1'),
    [string]$LogPath = ''
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'HostHardening.ps1')

$identity = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
if (-not $identity.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw 'Run this script from an elevated session.'
}

$include = @()
if ($IncludeAccountPolicy) { $include += 'AccountPolicy' }
if ($IncludeUserRights) { $include += 'UserRights' }
if ($IncludeSmbMinimum) { $include += 'SmbMinimum' }
if ($IncludeLsaUefiLock) { $include += 'LsaUefiLock' }
if ($IncludeVbs) { $include += 'Vbs' }

$controls = Import-HostControls -Path $ControlsPath
$plan = Select-HostControls -Controls $controls -Include $include

$mode = if ($Check) { 'check' } else { 'apply' }
Write-Host "Host: $env:COMPUTERNAME  Mode: $mode  Tiers: Safe$(if ($include) { ', ' + ($include -join ', ') })"
Write-Host "Controls in scope: $($plan.Selected.Count)"

$reader = { param($c) Get-ControlCurrent -Control $c }
$writer = { param($c, $current) Set-ControlValue -Control $c -Current $current }
$guard = { param($c) Test-ControlGuard -Control $c }

$results = @(Invoke-HostControls -Controls $plan.Selected -Reader $reader -Writer $writer -GuardTest $guard -Apply:(-not $Check))

foreach ($r in $results) {
    $line = if ($Check) {
        "[{0}] {1} {2} | current: {3} | target: {4}" -f $r.Status, $r.Id, $r.Title, $r.Before, $r.Target
    }
    elseif ($r.Status -eq 'PASS') {
        "[PASS] {0} {1} | unchanged: {2}" -f $r.Id, $r.Title, $r.Before
    }
    else {
        "[{0}] {1} {2} | before: {3} | after: {4}" -f $r.Status, $r.Id, $r.Title, $r.Before, $r.After
    }
    if ($r.Note) { $line += " | $($r.Note)" }
    Write-Host $line
}

$failing = Get-FailingCount -Results $results
$summary = @(Get-TierSummary -Results $results)

Write-Host ''
Write-Host 'Summary by tier'
$summary | Format-Table Tier, Total, Passing, Failing -AutoSize | Out-String | Write-Host
Write-Host "Failing controls: $failing of $($results.Count)"

if ($plan.OptInLeftOut.Count -gt 0) {
    Write-Host ''
    Write-Host 'Opt-in groups not included (no check made, no change made):'
    $plan.OptInLeftOut | Group-Object Tier | ForEach-Object { Write-Host ("  {0}: {1} controls" -f $_.Name, $_.Count) }
}

Write-Host ''
Write-Host "Not applicable, listed and never applied ($($plan.NotApplicable.Count)):"
foreach ($n in $plan.NotApplicable) { Write-Host ("  {0} {1} | {2}" -f $n.Id, $n.Title, $n.Reason) }

$needsReboot = @($results | Where-Object { $_.Tier -in 'LsaUefiLock', 'Vbs' -and $_.Status -eq 'FIXED' })
if ($needsReboot.Count -gt 0) {
    Write-Host ''
    Write-Host 'A reboot is needed for LSA protection and Virtualization Based Security to take effect. This script does not reboot.'
}

if (-not $Check -or $LogPath) {
    if (-not $LogPath) {
        $dir = Join-Path $env:ProgramData 'HostHardening'
        $LogPath = Join-Path $dir (New-HardeningLogName -Prefix ("harden-{0}" -f $env:COMPUTERNAME))
    }
    $LogPath = [System.IO.Path]::GetFullPath($LogPath)
    Initialize-HardeningLogDirectory -Path (Split-Path -Parent $LogPath)
    $logJson = [pscustomobject]@{
        Computer = $env:COMPUTERNAME
        Time     = (Get-Date).ToString('o')
        Mode     = $mode
        Tiers    = @('Safe') + $include
        Failing  = $failing
        Summary  = $summary
        Results  = $results
    } | ConvertTo-Json -Depth 5
    Write-HardeningLog -Path $LogPath -Content $logJson
    Write-Host "Log written to $LogPath"
}

exit $failing
