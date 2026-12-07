BeforeAll {
    . (Join-Path $PSScriptRoot '..' 'PlatformSettings.ps1')
}

Describe 'Get-WitnessAccess' {
    BeforeAll {
        $script:entries = @(Get-WitnessAccess -NetBIOSName 'POC-S2D-BM' -ClusterName 'S2D-BM-CLUSTER')
    }
    It 'grants the cluster computer account and the Administrators group, nobody else' {
        $script:entries.Identity | Should -Be @('POC-S2D-BM\S2D-BM-CLUSTER$', 'BUILTIN\Administrators')
    }
    It 'gives each of them full control' {
        $script:entries | ForEach-Object { $_.Rights | Should -Be 'FullControl' }
    }
    It 'never names Everyone, Users or Authenticated Users' {
        $script:entries.Identity -match 'Everyone|Users|Authenticated' | Should -BeNullOrEmpty
    }
}

Describe 'Get-NewVolumeParameters' {
    It 'nested two-way mirror uses the nested mirror tier and the full size' {
        $p = Get-NewVolumeParameters -Resiliency NestedMirror -SizeGB 500 -PoolName 'S2D on C' -FriendlyName 'S2D-CSV'
        $p.StorageTierFriendlyNames | Should -Be @('NestedMirrorOnSSD')
        $p.StorageTierSizes | Should -Be @(500GB)
        $p.FileSystem | Should -Be 'CSVFS_ReFS'
        $p.FriendlyName | Should -Be 'S2D-CSV'
        $p.StoragePoolFriendlyName | Should -Be 'S2D on C'
        $p.ContainsKey('ResiliencySettingName') | Should -BeFalse
    }
    It 'nested mirror-accelerated parity splits 20 percent mirror and 80 percent parity' {
        $p = Get-NewVolumeParameters -Resiliency NestedMirrorAcceleratedParity -SizeGB 100 -PoolName 'p' -FriendlyName 'v'
        $p.StorageTierFriendlyNames | Should -Be @('NestedMirrorOnSSD', 'NestedParityOnSSD')
        $p.StorageTierSizes | Should -Be @(20GB, 80GB)
    }
    It 'two-way mirror keeps the thin Mirror volume of the earlier builds' {
        $p = Get-NewVolumeParameters -Resiliency TwoWayMirror -SizeGB 500 -PoolName 'p' -FriendlyName 'v'
        $p.ResiliencySettingName | Should -Be 'Mirror'
        $p.Size | Should -Be 500GB
        $p.ProvisioningType | Should -Be 'Thin'
        $p.ContainsKey('StorageTierFriendlyNames') | Should -BeFalse
    }
    It 'refuses an unknown resiliency' {
        { Get-NewVolumeParameters -Resiliency Nope -SizeGB 1 -PoolName 'p' -FriendlyName 'v' } | Should -Throw
    }
}

Describe 'Get-ResiliencyEfficiency' {
    It 'is 0.5 for a two-way mirror and 0.25 for a nested two-way mirror' {
        Get-ResiliencyEfficiency -Resiliency TwoWayMirror | Should -Be 0.5
        Get-ResiliencyEfficiency -Resiliency NestedMirror | Should -Be 0.25
    }
    It 'is about a third for mirror-accelerated parity' {
        Get-ResiliencyEfficiency -Resiliency NestedMirrorAcceleratedParity | Should -BeGreaterThan 0.3
        Get-ResiliencyEfficiency -Resiliency NestedMirrorAcceleratedParity | Should -BeLessThan 0.35
    }
}

Describe 'Get-VSwitchTaskBody' {
    BeforeAll { $script:body = Get-VSwitchTaskBody -SwitchName 'vSwitch-External' -AdapterName 'Ethernet' -LogPath 'C:\Windows\Temp\vswitch.log' }
    It 'creates the switch on the adapter, shared with the host' {
        $script:body | Should -Match 'New-VMSwitch -Name vSwitch-External -NetAdapterName Ethernet -AllowManagementOS \$true'
    }
    It 'logs to the given file' {
        $script:body | Should -Match 'Start-Transcript -Path C:\\Windows\\Temp\\vswitch.log'
        $script:body | Should -Match 'Stop-Transcript'
    }
    It 'parses as PowerShell' {
        $errors = $null
        [System.Management.Automation.Language.Parser]::ParseInput($script:body, [ref]$null, [ref]$errors) | Out-Null
        $errors | Should -BeNullOrEmpty
    }
}

Describe 'Get-JumboTaskBody' {
    BeforeAll { $script:body = Get-JumboTaskBody -SwitchName 'vSwitch-External' -JumboPacket 9014 -LogPath 'C:\Windows\Temp\jumbo.log' }
    It 'sets the jumbo packet value on the host adapter of the switch' {
        $script:body | Should -Match "Set-NetAdapterAdvancedProperty -Name 'vEthernet \(vSwitch-External\)' -RegistryKeyword '\*JumboPacket' -RegistryValue 9014"
    }
    It 'parses as PowerShell' {
        $errors = $null
        [System.Management.Automation.Language.Parser]::ParseInput($script:body, [ref]$null, [ref]$errors) | Out-Null
        $errors | Should -BeNullOrEmpty
    }
}

Describe 'Get-MigrationNetworkOrder' {
    It 'joins the cluster network IDs sorted by network name, with semicolons' {
        $nets = @(
            [pscustomobject]@{ Name = 'Cluster Network 2'; Id = 'b' },
            [pscustomobject]@{ Name = 'Cluster Network 1'; Id = 'a' })
        Get-MigrationNetworkOrder -Networks $nets | Should -Be 'a;b'
    }
}
