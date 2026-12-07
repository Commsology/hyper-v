BeforeAll {
    . (Join-Path $PSScriptRoot '..' 'S2DDriveGate.ps1')

    function New-FakeDisk {
        param(
            [string]$Name = 'Micron_7450',
            [string]$BusType = 'NVMe',
            [bool]$CanPool = $true,
            [string]$CannotPoolReason = '',
            [string]$HealthStatus = 'Healthy',
            [bool]$IsBoot = $false
        )
        [pscustomobject]@{
            FriendlyName = $Name; BusType = $BusType; CanPool = $CanPool
            CannotPoolReason = $CannotPoolReason; HealthStatus = $HealthStatus; IsBoot = $IsBoot
        }
    }
    function New-DataDisks([int]$Count, [string]$BusType = 'NVMe') {
        1..$Count | ForEach-Object { New-FakeDisk -Name "Micron_7450_$_" -BusType $BusType }
    }
}

Describe 'Get-S2DDriveGateFailures' {
    It 'four healthy NVMe data drives and no VMD controller passes' {
        Get-S2DDriveGateFailures -Disks (New-DataDisks 4) -VmdControllers @() | Should -BeNullOrEmpty
    }

    It 'boot drive is ignored' {
        $boot = New-FakeDisk -Name 'M.2 NVMe 2-Bay RAID Kit' -CanPool $false -CannotPoolReason 'Insufficient Capacity' -IsBoot $true
        Get-S2DDriveGateFailures -Disks (@($boot) + (New-DataDisks 4)) -VmdControllers @() | Should -BeNullOrEmpty
    }

    It 'RAID bus type fails with the bus type named' {
        $result = @(Get-S2DDriveGateFailures -Disks (New-DataDisks 4 -BusType 'RAID') -VmdControllers @())
        $result.Count | Should -BeGreaterThan 0
        $result | Where-Object { $_ -like '*bus type is RAID*' } | Should -HaveCount 4
        $result | Where-Object { $_ -like '*No data drives*' } | Should -BeNullOrEmpty
    }

    It 'VMD controller present fails' {
        $vmd = [pscustomobject]@{ InstanceId = 'PCI\VEN_8086&DEV_28C0&SUBSYS_0'; FriendlyName = 'Intel VMD' }
        Get-S2DDriveGateFailures -Disks (New-DataDisks 4) -VmdControllers @($vmd) |
            Should -Contain 'Intel VMD controller present: PCI\VEN_8086&DEV_28C0&SUBSYS_0'
    }

    It 'fewer than four data drives fails' {
        Get-S2DDriveGateFailures -Disks (New-DataDisks 3) -VmdControllers @() | Should -Contain '3 data drives, need 4'
    }

    It 'no data drives at all fails' {
        Get-S2DDriveGateFailures -Disks @() -VmdControllers @() | Should -Contain '0 data drives, need 4'
    }

    It 'CanPool false fails with the reason' {
        $disks = @(New-DataDisks 3) + @(New-FakeDisk -Name 'Micron_7450_4' -CanPool $false -CannotPoolReason 'In a Pool')
        Get-S2DDriveGateFailures -Disks $disks -VmdControllers @() | Should -Contain 'Micron_7450_4: cannot be pooled (In a Pool)'
    }

    It 'unhealthy drive fails' {
        $disks = @(New-DataDisks 3) + @(New-FakeDisk -Name 'Micron_7450_4' -HealthStatus 'Warning')
        Get-S2DDriveGateFailures -Disks $disks -VmdControllers @() | Should -Contain 'Micron_7450_4: health is Warning'
    }
}
