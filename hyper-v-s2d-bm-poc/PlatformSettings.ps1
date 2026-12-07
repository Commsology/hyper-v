# Settings of the platform that configure-and-test.ps1 builds on the nodes and the witness host.
# Each function returns data or script text and changes nothing, so tests/PlatformSettings.Tests.ps1
# can check it without a cluster.

# Who may use the file share witness. The cluster computer account holds the vote, so it
# needs Full Control; Administrators manage the share. Nobody else gets access, so there is
# no Everyone entry. Used for both the share permissions and the NTFS permissions.
function Get-WitnessAccess {
    param(
        [Parameter(Mandatory)][string]$NetBIOSName,
        [Parameter(Mandatory)][string]$ClusterName
    )
    [pscustomobject]@{ Identity = "$NetBIOSName\$ClusterName$"; Rights = 'FullControl' }
    [pscustomobject]@{ Identity = 'BUILTIN\Administrators';      Rights = 'FullControl' }
}

# Parameters for New-Volume. Nested resiliency is the default for production volumes: it keeps
# four copies in a two-node pool, so the pool survives a drive failure while one node is down.
# A two-way mirror keeps two copies and tolerates one failure at a time. Windows Server 2025
# ships the tiers NestedMirrorOnSSD and NestedParityOnSSD.
function Get-NewVolumeParameters {
    param(
        [Parameter(Mandatory)][ValidateSet('NestedMirror', 'NestedMirrorAcceleratedParity', 'TwoWayMirror')][string]$Resiliency,
        [Parameter(Mandatory)][int]$SizeGB,
        [Parameter(Mandatory)][string]$PoolName,
        [Parameter(Mandatory)][string]$FriendlyName
    )
    $p = @{
        StoragePoolFriendlyName = $PoolName
        FriendlyName            = $FriendlyName
        FileSystem              = 'CSVFS_ReFS'
    }
    switch ($Resiliency) {
        'NestedMirror' {
            $p.StorageTierFriendlyNames = @('NestedMirrorOnSSD')
            $p.StorageTierSizes         = @($SizeGB * 1GB)
        }
        'NestedMirrorAcceleratedParity' {
            $mirror = [int][math]::Round($SizeGB * 0.2)
            $p.StorageTierFriendlyNames = @('NestedMirrorOnSSD', 'NestedParityOnSSD')
            $p.StorageTierSizes         = @(($mirror * 1GB), (($SizeGB - $mirror) * 1GB))
        }
        'TwoWayMirror' {
            $p.ResiliencySettingName = 'Mirror'
            $p.Size                  = $SizeGB * 1GB
            $p.ProvisioningType      = 'Thin'
        }
    }
    $p
}

# Share of the pool's raw capacity that a volume can hold. Microsoft's table gives 34.1 percent
# for mirror-accelerated parity with four drives per server and a 20 percent mirror.
function Get-ResiliencyEfficiency {
    param([Parameter(Mandatory)][ValidateSet('NestedMirror', 'NestedMirrorAcceleratedParity', 'TwoWayMirror')][string]$Resiliency)
    switch ($Resiliency) {
        'TwoWayMirror'                  { 0.5 }
        'NestedMirror'                  { 0.25 }
        'NestedMirrorAcceleratedParity' { 0.33 }
    }
}

# Script that a scheduled task runs as SYSTEM to create the external switch. The remote session
# drops while the host's address moves to the new virtual adapter, so the task writes a log.
function Get-VSwitchTaskBody {
    param(
        [Parameter(Mandatory)][string]$SwitchName,
        [Parameter(Mandatory)][string]$AdapterName,
        [Parameter(Mandatory)][string]$LogPath
    )
@"
Start-Transcript -Path $LogPath -Force
`$t = Measure-Command { New-VMSwitch -Name $SwitchName -NetAdapterName $AdapterName -AllowManagementOS `$true | Format-Table Name, SwitchType, NetAdapterInterfaceDescription, AllowManagementOS }
"New-VMSwitch took `$([math]::Round(`$t.TotalSeconds,1)) s"
Start-Sleep 30
Get-NetAdapter | Format-Table Name, InterfaceDescription, MacAddress, Status
Get-NetIPInterface -AddressFamily IPv4 -InterfaceAlias 'vEthernet ($SwitchName)' | Format-Table InterfaceAlias, Dhcp, NlMtu
Get-ClusterNode | Format-Table Name, State
Stop-Transcript
"@
}

# Script that a scheduled task runs as SYSTEM to set the jumbo packet value on the host adapter.
# The adapter resets, which drops the remote session.
function Get-JumboTaskBody {
    param(
        [Parameter(Mandatory)][string]$SwitchName,
        [Parameter(Mandatory)][int]$JumboPacket,
        [Parameter(Mandatory)][string]$LogPath
    )
@"
Start-Transcript -Path $LogPath -Force
Set-NetAdapterAdvancedProperty -Name 'vEthernet ($SwitchName)' -RegistryKeyword '*JumboPacket' -RegistryValue $JumboPacket
Start-Sleep 20
Get-NetIPInterface -AddressFamily IPv4 -InterfaceAlias 'vEthernet ($SwitchName)' | Format-Table InterfaceAlias, NlMtu
Get-ClusterNode | Format-Table Name, State
Stop-Transcript
"@
}

# Value of MigrationNetworkOrder: the IDs of the cluster networks, sorted by name. Creating the
# switch left the list empty, and live migration then failed.
function Get-MigrationNetworkOrder {
    param([Parameter(Mandatory)][object[]]$Networks)
    (($Networks | Sort-Object Name | ForEach-Object { $_.Id }) -join ';')
}
