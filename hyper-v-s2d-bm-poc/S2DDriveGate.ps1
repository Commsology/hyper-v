# Drive gate for Storage Spaces Direct on bare metal.
# Returns one message per problem. An empty result means S2D may be enabled on this node.
# Data drives are all drives that are not the boot drive. Each must report the NVMe bus type,
# be poolable and healthy, and no Intel VMD controller may be present (VMD blocks S2D volumes).
function Get-S2DDriveGateFailures {
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Disks,
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$VmdControllers,
        [int]$MinDataDrives = 4
    )
    foreach ($c in $VmdControllers) { "Intel VMD controller present: $($c.InstanceId)" }

    $data = @($Disks | Where-Object { -not $_.IsBoot })
    if ($data.Count -lt $MinDataDrives) { "$($data.Count) data drives, need $MinDataDrives" }

    foreach ($d in $data) {
        if ($d.BusType -ne 'NVMe')            { "$($d.FriendlyName): bus type is $($d.BusType)" }
        if (-not $d.CanPool)                  { "$($d.FriendlyName): cannot be pooled ($($d.CannotPoolReason))" }
        if ($d.HealthStatus -ne 'Healthy')    { "$($d.FriendlyName): health is $($d.HealthStatus)" }
    }
}

# Reads this machine's drives and VMD controllers in the shape Get-S2DDriveGateFailures expects.
function Get-S2DDriveGateInput {
    $bootNumbers = @(Get-Disk | Where-Object { $_.IsBoot -or $_.IsSystem } | ForEach-Object { [string]$_.Number })
    $disks = Get-PhysicalDisk | ForEach-Object {
        [pscustomobject]@{
            FriendlyName     = $_.FriendlyName
            BusType          = [string]$_.BusType
            CanPool          = [bool]$_.CanPool
            CannotPoolReason = ($_.CannotPoolReason -join ', ')
            HealthStatus     = [string]$_.HealthStatus
            IsBoot           = $bootNumbers -contains [string]$_.DeviceId
        }
    }
    $vmd = Get-PnpDevice -PresentOnly | Where-Object { $_.InstanceId -match 'VEN_8086&DEV_(28C0|201D)' } |
        ForEach-Object { [pscustomobject]@{ InstanceId = $_.InstanceId; FriendlyName = $_.FriendlyName } }
    [pscustomobject]@{ Disks = @($disks); VmdControllers = @($vmd) }
}
