<#
.SYNOPSIS
    Moves the VPC routes of a cluster group to the node that runs the group now.
.DESCRIPTION
    Run by the Generic Script cluster resource on the node that owns the group (see
    RouteFailoverResource.vbs). Reads route-failover.json next to this file, finds the group's
    online IP addresses, and sets the next hop of each /32 route for them to this node's address
    in every configured routing table. Exits 0 when nothing failed, 1 otherwise. It never stops
    the cluster resource: the caller decides what a failure means.
.PARAMETER ResourceName
    Name of the Generic Script cluster resource. The group is the resource's owner group.
.PARAMETER DryRun
    Log what would change and change nothing.
.PARAMETER Group
    Cluster group name, instead of ResourceName.
#>
[CmdletBinding()]
param(
    [string]$ResourceName,
    [string]$Group,
    [string]$ConfigPath,
    [switch]$DryRun
)
$ErrorActionPreference = 'Stop'
if (-not $ConfigPath) { $ConfigPath = Join-Path $PSScriptRoot 'route-failover.json' }
. (Join-Path $PSScriptRoot 'RouteFailover.ps1')

$mutex = New-Object System.Threading.Mutex($false, 'Global\hv-route-failover')
$held = $false
try {
    $held = $mutex.WaitOne([TimeSpan]::FromSeconds(120))
    if (-not $held) { throw 'Another route update is still running after 120 seconds.' }
    if (-not $Group) {
        if (-not $ResourceName) { throw 'Give -Group or -ResourceName.' }
        $Group = (Get-ClusterResource -Name $ResourceName).OwnerGroup.Name
    }
    $config = Get-Content -LiteralPath $ConfigPath -Raw | ConvertFrom-Json
    $result = Invoke-RouteFailover -Config $config -Group $Group -DryRun:$DryRun
    if ($result.Failed -gt 0) { exit 1 }
    exit 0
}
catch {
    Write-RouteLog -Level Error -EventId 1005 -Message "Route failover stopped: $($_.Exception.Message)"
    exit 1
}
finally {
    if ($held) { $mutex.ReleaseMutex() }
    $mutex.Dispose()
}
