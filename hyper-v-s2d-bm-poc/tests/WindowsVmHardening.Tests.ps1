BeforeAll {
    . (Join-Path $PSScriptRoot '..' 'hardening' 'HostHardening.ps1')
    $script:VmTiers = @('Safe', 'AccountPolicy', 'UserRights', 'SmbMinimum', 'LsaUefiLock', 'Vbs', 'RemoteAccess', 'Services', 'NotApplicable')
    $script:TablePath = Join-Path $PSScriptRoot '..' 'hardening' 'windows-vm-controls.psd1'
    $script:ScriptPath = Join-Path $PSScriptRoot '..' 'hardening' 'harden-windows-vm.ps1'
}

Describe 'windows-vm-controls.psd1' {
    BeforeAll { $script:Controls = Import-HostControls -Path $script:TablePath -Tiers $script:VmTiers }

    It 'loads with unique ids' {
        ($script:Controls.Id | Select-Object -Unique).Count | Should -Be $script:Controls.Count
    }

    It 'has the tier counts the README and the chapter state' {
        $count = @{}
        $script:Controls | Group-Object Tier | ForEach-Object { $count[$_.Name] = $_.Count }
        $count['Safe'] | Should -Be 252
        $count['AccountPolicy'] | Should -Be 11
        $count['UserRights'] | Should -Be 36
        $count['SmbMinimum'] | Should -Be 4
        $count['LsaUefiLock'] | Should -Be 2
        $count['Vbs'] | Should -Be 6
        $count['RemoteAccess'] | Should -Be 5
        $count['Services'] | Should -Be 26
        $count['NotApplicable'] | Should -Be 35
    }

    It 'is rejected by the host tier list, so a host cannot load it by mistake' {
        { Import-HostControls -Path $script:TablePath } | Should -Throw '*unknown tier*'
    }

    It 'has no Hyper-V, cluster or storage-spaces setting' {
        ($script:Controls | Where-Object { $_.Title -match 'Hyper-V|Cluster|Storage Spaces|S2D' -or $_.Path -match 'Cluster|Hyper-V|VMMS' }) | Should -BeNullOrEmpty
        ($script:Controls | Where-Object { $_.Type -eq 'service' -and $_.Name -in 'vmms', 'ClusSvc', 'vmcompute' }) | Should -BeNullOrEmpty
    }

    It 'does not give a guest the Hyper-V virtual machine group' {
        $row = $script:Controls | Where-Object { $_.Right -eq 'SeCreateSymbolicLinkPrivilege' }
        $row.Value | Should -Be @('*S-1-5-32-544')
    }

    It 'keeps every service that carries SSH, WinRM, RDP or Hyper-V guest services out of the Services tier' {
        $names = ($script:Controls | Where-Object Tier -eq 'Services').Name
        foreach ($keep in 'sshd', 'WinRM', 'TermService', 'vmicheartbeat', 'vmicguestinterface', 'vmicshutdown', 'vmickvpexchange', 'vmicvss', 'vmicrdv', 'vmictimesync', 'fluent-bit') { $names | Should -Not -Contain $keep }
    }

    It 'keeps the settings that can lock out remote access out of the Safe tier' {
        $safe = $script:Controls | Where-Object Tier -eq 'Safe'
        $safe | Where-Object { $_.Name -in 'AllowBasic', 'AllowUnencryptedTraffic', 'LocalAccountTokenFilterPolicy', 'RunAsPPL', 'RequireSecuritySignature', 'EnableVirtualizationBasedSecurity' } | Should -BeNullOrEmpty
        $safe | Where-Object { $_.Type -in 'userright', 'smbconfig', 'service' -and $_.Name -ne 'Spooler' } | Should -BeNullOrEmpty
    }

    It 'turns WinRM Basic and unencrypted traffic off in the RemoteAccess tier' {
        $r = $script:Controls | Where-Object Tier -eq 'RemoteAccess'
        ($r | Where-Object Name -eq 'AllowBasic').Count | Should -Be 2
        ($r | Where-Object Name -eq 'AllowUnencryptedTraffic').Count | Should -Be 2
        ($r | Where-Object { $_.Name -in 'AllowBasic', 'AllowUnencryptedTraffic' -and $_.Value -ne 0 }) | Should -BeNullOrEmpty
    }

    It 'lists domain controller and LAPS controls as not applicable, naming a VM' {
        $na = $script:Controls | Where-Object Tier -eq 'NotApplicable'
        ($na | Where-Object { $_.Reason -like '*not a domain controller*' }) | Should -Not -BeNullOrEmpty
        ($na | Where-Object { $_.Reason -like 'LAPS*' }) | Should -Not -BeNullOrEmpty
        ($na | Where-Object { $_.Reason -like '*the nodes*' }) | Should -BeNullOrEmpty
    }

    It 'selects Safe only by default and adds RemoteAccess and Services only when named' {
        $plan = Select-HostControls -Controls $script:Controls
        $plan.Selected.Count | Should -Be 252
        $plan.OptInLeftOut.Count | Should -Be 90
        $more = Select-HostControls -Controls $script:Controls -Include 'RemoteAccess', 'Services'
        $more.Selected.Count | Should -Be (252 + 5 + 26)
    }

    It 'checks a service that is not installed as passing' {
        $c = $script:Controls | Where-Object { $_.Tier -eq 'Services' } | Select-Object -First 1
        Test-ControlCompliance -Control $c -Current 'absent' | Should -BeTrue
        Test-ControlCompliance -Control $c -Current 'Automatic' | Should -BeFalse
    }
}

Describe 'harden-windows-vm.ps1' {
    It 'offers a switch for every opt-in tier in the table' {
        $params = (Get-Command $script:ScriptPath).Parameters.Keys
        foreach ($s in 'Check', 'IncludeAccountPolicy', 'IncludeUserRights', 'IncludeSmbMinimum', 'IncludeLsaUefiLock', 'IncludeVbs', 'IncludeRemoteAccess', 'IncludeServices') { $params | Should -Contain $s }
    }

    It 'has no reboot command' {
        (Get-Content $script:ScriptPath -Raw) | Should -Not -Match 'Restart-Computer|shutdown\.exe'
    }
}
