<#
.SYNOPSIS
    Installs the route failover files on this node. Run it as Administrator on each node.
.DESCRIPTION
    Copies the scripts and configuration to C:\ProgramData\hv-route-failover, limits the folder
    to Administrators and SYSTEM, and registers the event log source. It does not create the
    cluster resource and changes no route. Run the pester tests first.
#>
[CmdletBinding()]
param([string]$Destination = 'C:\ProgramData\hv-route-failover')
$ErrorActionPreference = 'Stop'
$files = 'RouteFailover.ps1', 'Invoke-RouteFailover.ps1', 'RouteFailoverResource.vbs', 'route-failover.json'
New-Item -ItemType Directory -Path $Destination -Force | Out-Null
foreach ($f in $files) { Copy-Item -LiteralPath (Join-Path $PSScriptRoot $f) -Destination $Destination -Force }
& icacls.exe $Destination /inheritance:r /grant 'Administrators:(OI)(CI)F' /grant 'SYSTEM:(OI)(CI)F' | Out-Null
if ($LASTEXITCODE -ne 0) { throw "icacls failed with exit code $LASTEXITCODE" }
if (-not [Diagnostics.EventLog]::SourceExists('hv-route-failover')) {
    New-EventLog -LogName Application -Source 'hv-route-failover'
}
Get-ChildItem -LiteralPath $Destination | Select-Object Name, Length | Format-Table -AutoSize | Out-String
