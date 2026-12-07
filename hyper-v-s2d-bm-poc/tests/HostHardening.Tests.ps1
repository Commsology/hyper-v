BeforeAll {
    . (Join-Path $PSScriptRoot '..' 'hardening' 'HostHardening.ps1')
    . (Join-Path $PSScriptRoot '..' 'hardening' 'Invoke-RemoteHardening.ps1')
    $script:TablePath = Join-Path $PSScriptRoot '..' 'hardening' 'host-controls.psd1'

    function New-TempTable([string]$Body) {
        $path = Join-Path ([System.IO.Path]::GetTempPath()) ("hh-test-{0}.psd1" -f [guid]::NewGuid())
        Set-Content -Path $path -Value $Body
        $path
    }
    function New-Reg([string]$Id, $Value = 1, [string]$Op = 'Eq', [hashtable]$Extra = @{}) {
        $c = @{ Id = $Id; Tier = 'Safe'; Type = 'registry'; Title = "control $Id"; Path = 'HKLM\SOFTWARE\Test'; Name = $Id; Kind = 'DWord'; Value = $Value }
        if ($Op -ne 'Eq') { $c.Op = $Op }
        foreach ($k in $Extra.Keys) { $c[$k] = $Extra[$k] }
        $c
    }
}

Describe 'Import-HostControls' {
    BeforeAll { $script:Controls = Import-HostControls -Path $script:TablePath }

    It 'loads the shipped table with unique ids and valid tiers and types' {
        $script:Controls.Count | Should -BeGreaterThan 200
        ($script:Controls.Id | Select-Object -Unique).Count | Should -Be $script:Controls.Count
    }

    It 'has every tier the script offers' {
        $tiers = $script:Controls.Tier | Select-Object -Unique
        foreach ($t in 'Safe', 'AccountPolicy', 'UserRights', 'SmbMinimum', 'LsaUefiLock', 'Vbs', 'NotApplicable') { $tiers | Should -Contain $t }
    }

    It 'rejects a duplicate id' {
        $row = "@{ Id = 'A'; Tier = 'Safe'; Type = 'service'; Title = 't'; Name = 'Spooler'; Value = 'Disabled' }"
        $path = New-TempTable "@{ Controls = @($row, $row) }"
        { Import-HostControls -Path $path } | Should -Throw '*Duplicate*'
    }

    It 'rejects an unknown tier' {
        $path = New-TempTable "@{ Controls = @(@{ Id = 'A'; Tier = 'Maybe'; Type = 'service'; Title = 't'; Name = 'x'; Value = 'y' }) }"
        { Import-HostControls -Path $path } | Should -Throw '*unknown tier*'
    }

    It 'rejects a registry control with no Path' {
        $path = New-TempTable "@{ Controls = @(@{ Id = 'A'; Tier = 'Safe'; Type = 'registry'; Title = 't'; Name = 'x'; Kind = 'DWord'; Value = 1 }) }"
        { Import-HostControls -Path $path } | Should -Throw '*needs Path*'
    }

    It 'rejects a Ge control that has no Min' {
        $path = New-TempTable "@{ Controls = @(@{ Id = 'A'; Tier = 'Safe'; Type = 'firewall'; Title = 't'; Profile = 'Public'; Property = 'LogMaxSizeKilobytes'; Value = 16384; Op = 'Ge' }) }"
        { Import-HostControls -Path $path } | Should -Throw '*needs Min*'
    }

    It 'rejects a table that runs a command' {
        $path = New-TempTable "@{ Controls = @(@{ Id = (Get-Date) }) }"
        { Import-HostControls -Path $path } | Should -Throw
    }

    It 'does not set AllowCustomSSPsAPs, which stopped the Cluster Service after a reboot' {
        ($script:Controls | Where-Object { $_.Type -eq 'registry' -and $_.Name -eq 'AllowCustomSSPsAPs' }) | Should -BeNullOrEmpty
        ($script:Controls | Where-Object Id -eq 'HC-034').Tier | Should -Be 'NotApplicable'
    }

    It 'lists the settings that were set by hand as Safe controls' {
        $safe = $script:Controls | Where-Object Tier -eq 'Safe'
        ($safe | Where-Object { $_.Type -eq 'registry' -and $_.Name -eq 'SecurityLayer' }).Value | Should -Be 2
        ($safe | Where-Object { $_.Type -eq 'registry' -and $_.Name -eq 'MinEncryptionLevel' }).Value | Should -Be 3
        ($safe | Where-Object { $_.Type -eq 'registry' -and $_.Name -eq 'RestrictSendingNTLMTraffic' }).Min | Should -Be 1
        ($safe | Where-Object { $_.Type -eq 'auditpol' -and $_.Subcategory -eq 'Sensitive Privilege Use' }) | Should -Not -BeNullOrEmpty
        ($safe | Where-Object { $_.Type -eq 'firewall' -and $_.Property -eq 'LogFileName' }).Count | Should -Be 3
    }

    It 'keeps the settings that can break the build out of the Safe tier' {
        $safe = $script:Controls | Where-Object Tier -eq 'Safe'
        $safe | Where-Object { $_.Type -eq 'registry' -and $_.Name -in 'AllowBasic', 'AllowUnencryptedTraffic', 'AllowEncryptionOracle', 'FilterAdministratorToken', 'DisableDomainCreds', 'SupportedEncryptionTypes', 'NoAutoUpdate' } | Should -BeNullOrEmpty
        $safe | Where-Object { $_.Type -in 'userright', 'smbconfig' } | Should -BeNullOrEmpty
        $safe | Where-Object { $_.Name -in 'RequireSecuritySignature', 'RunAsPPL', 'EnableVirtualizationBasedSecurity', 'LsaCfgFlags' } | Should -BeNullOrEmpty
    }

    It 'marks domain controller and LAPS controls as not applicable' {
        $na = $script:Controls | Where-Object Tier -eq 'NotApplicable'
        $na.Count | Should -BeGreaterThan 20
        $na | Where-Object { $_.Reason -like 'LAPS*' } | Should -Not -BeNullOrEmpty
        $na | Where-Object { $_.Title -like '*(DC only)*' } | Should -Not -BeNullOrEmpty
    }
}

Describe 'Select-HostControls' {
    BeforeAll { $script:All = Import-HostControls -Path $script:TablePath }

    It 'selects only Safe controls by default' {
        $plan = Select-HostControls -Controls $script:All
        ($plan.Selected | Where-Object Tier -ne 'Safe') | Should -BeNullOrEmpty
        $plan.OptInLeftOut.Count | Should -BeGreaterThan 0
        ($plan.OptInLeftOut | Where-Object Tier -eq 'Safe') | Should -BeNullOrEmpty
    }

    It 'adds a group only when it is named' {
        $plan = Select-HostControls -Controls $script:All -Include 'Vbs'
        ($plan.Selected | Where-Object Tier -eq 'Vbs').Count | Should -BeGreaterThan 0
        ($plan.Selected | Where-Object Tier -eq 'UserRights') | Should -BeNullOrEmpty
    }

    It 'never selects a not-applicable control' {
        $plan = Select-HostControls -Controls $script:All -Include 'AccountPolicy', 'UserRights', 'SmbMinimum', 'LsaUefiLock', 'Vbs'
        ($plan.Selected | Where-Object Tier -eq 'NotApplicable') | Should -BeNullOrEmpty
        $plan.NotApplicable.Count | Should -BeGreaterThan 0
    }
}

Describe 'Test-ControlCompliance' {
    It 'Eq compares numbers and strings' {
        Test-ControlCompliance -Control (New-Reg 'a' 2) -Current 2 | Should -BeTrue
        Test-ControlCompliance -Control (New-Reg 'a' 2) -Current '2' | Should -BeTrue
        Test-ControlCompliance -Control (New-Reg 'a' 2) -Current 1 | Should -BeFalse
    }

    It 'a value that is not set fails' {
        Test-ControlCompliance -Control (New-Reg 'a' 2) -Current $null | Should -BeFalse
    }

    It 'Ge, Le and Range use the limits, not the written value' {
        Test-ControlCompliance -Control (New-Reg 'a' 1 'Ge' @{ Min = 1 }) -Current 2 | Should -BeTrue
        Test-ControlCompliance -Control (New-Reg 'a' 1 'Ge' @{ Min = 1 }) -Current 0 | Should -BeFalse
        Test-ControlCompliance -Control (New-Reg 'a' 15 'Le' @{ Max = 15 }) -Current 10 | Should -BeTrue
        Test-ControlCompliance -Control (New-Reg 'a' 15 'Le' @{ Max = 15 }) -Current 16 | Should -BeFalse
        Test-ControlCompliance -Control (New-Reg 'a' 900 'Range' @{ Min = 1; Max = 900 }) -Current 0 | Should -BeFalse
        Test-ControlCompliance -Control (New-Reg 'a' 900 'Range' @{ Min = 1; Max = 900 }) -Current 600 | Should -BeTrue
    }

    It 'a key that is absent passes only when the control allows it' {
        Test-ControlCompliance -Control (New-Reg 'a' 4 'Eq' @{ OnlyIfKeyExists = $true }) -Current '<key absent>' | Should -BeTrue
        Test-ControlCompliance -Control (New-Reg 'a' 4) -Current '<key absent>' | Should -BeFalse
    }

    It 'audit settings pass when every wanted flag is on' {
        $c = @{ Id = 'x'; Tier = 'Safe'; Type = 'auditpol'; Title = 't'; Subcategory = 'Logon'; Value = 'SuccessAndFailure' }
        Test-ControlCompliance -Control $c -Current 'Success and Failure' | Should -BeTrue
        Test-ControlCompliance -Control $c -Current 'Success' | Should -BeFalse
        Test-ControlCompliance -Control $c -Current 'No Auditing' | Should -BeFalse
        $c.Value = 'Success'
        Test-ControlCompliance -Control $c -Current 'Success and Failure' | Should -BeTrue
    }

    It 'services pass when disabled or absent' {
        $c = @{ Id = 'x'; Tier = 'Safe'; Type = 'service'; Title = 't'; Name = 'Spooler'; Value = 'Disabled' }
        Test-ControlCompliance -Control $c -Current 'Disabled' | Should -BeTrue
        Test-ControlCompliance -Control $c -Current 'absent' | Should -BeTrue
        Test-ControlCompliance -Control $c -Current 'Automatic' | Should -BeFalse
    }

    It 'user rights compare as sets, and Include allows extra accounts' {
        $eq = @{ Id = 'x'; Tier = 'UserRights'; Type = 'userright'; Title = 't'; Right = 'SeBackupPrivilege'; Value = @('*S-1-5-32-544') }
        Test-ControlCompliance -Control $eq -Current @('*S-1-5-32-544') | Should -BeTrue
        Test-ControlCompliance -Control $eq -Current @('*S-1-5-32-544', '*S-1-5-32-551') | Should -BeFalse
        $none = @{ Id = 'y'; Tier = 'UserRights'; Type = 'userright'; Title = 't'; Right = 'SeTcbPrivilege'; Value = @() }
        Test-ControlCompliance -Control $none -Current @() | Should -BeTrue
        Test-ControlCompliance -Control $none -Current @('*S-1-5-32-544') | Should -BeFalse
        $inc = @{ Id = 'z'; Tier = 'UserRights'; Type = 'userright'; Title = 't'; Right = 'SeDenyBatchLogonRight'; Value = @('*S-1-5-32-546'); Op = 'Include' }
        Test-ControlCompliance -Control $inc -Current @('*S-1-5-32-546', '*S-1-5-32-544') | Should -BeTrue
        Test-ControlCompliance -Control $inc -Current @() | Should -BeFalse
    }

    It 'firewall log names compare without regard to case' {
        $c = @{ Id = 'x'; Tier = 'Safe'; Type = 'firewall'; Title = 't'; Profile = 'Private'; Property = 'LogFileName'; Value = '%SystemRoot%\System32\logfiles\firewall\privatefw.log' }
        Test-ControlCompliance -Control $c -Current '%systemroot%\system32\logfiles\firewall\privatefw.log' | Should -BeTrue
        Test-ControlCompliance -Control $c -Current '%systemroot%\system32\logfiles\firewall\pfirewall.log' | Should -BeFalse
    }
}

Describe 'parsers' {
    It 'reads the inclusion setting from auditpol CSV' {
        $csv = @('Machine Name,Policy Target,Subcategory,Subcategory GUID,Inclusion Setting,Exclusion Setting', 'N1,System,Logon,{GUID},Success and Failure,')
        ConvertFrom-AuditpolCsv -Lines $csv | Should -Be 'Success and Failure'
    }

    It 'reads sections and keys from a secedit export' {
        $inf = @('[System Access]', 'MinimumPasswordLength = 7', '[Privilege Rights]', 'SeNetworkLogonRight = *S-1-1-0,*S-1-5-32-544')
        $p = ConvertFrom-SeceditExport -Lines $inf
        $p['System Access']['MinimumPasswordLength'] | Should -Be '7'
        (ConvertTo-SidList $p['Privilege Rights']['SeNetworkLogonRight']) | Should -Be @('*S-1-1-0', '*S-1-5-32-544')
        ConvertTo-SidList '' | Should -BeNullOrEmpty
    }
    It 'names an SMB dialect number as the Smb2DialectMin setting accepts it' {
        ConvertTo-SmbDialectName 785 | Should -Be 'SMB311'
        ConvertTo-SmbDialectName ([uint32]770) | Should -Be 'SMB302'
        ConvertTo-SmbDialectName 514 | Should -Be 'SMB202'
        ConvertTo-SmbDialectName 'SMB311' | Should -Be 'SMB311'
        ConvertTo-SmbDialectName 999 | Should -Be '999'
    }
    It 'keeps account names and prefixes only SIDs when merging a user right' {
        Merge-UserRightList -Have @('CLIUSR') -Want @('*S-1-5-32-546') | Should -Be @('CLIUSR', '*S-1-5-32-546')
        Merge-UserRightList -Have @('S-1-5-32-546') -Want @('*S-1-5-32-546') | Should -Be @('*S-1-5-32-546')
        Merge-UserRightList -Have @() -Want @('*S-1-5-32-546') | Should -Be @('*S-1-5-32-546')
    }
}

Describe 'Invoke-HostControls' {
    BeforeEach {
        $script:Fake = @{ a = 1; b = 0; c = 5 }
        $script:Writes = @()
        $script:Reader = { param($c) $script:Fake[$c.Name] }
        $script:Writer = { param($c, $current) $script:Writes += $c.Id; $script:Fake[$c.Name] = $c.Value }
        $script:Table = @((New-Reg 'a' 1), (New-Reg 'b' 1), (New-Reg 'c' 1 'Le' @{ Max = 3 }))
    }

    It '-Check reports PASS and FAIL, counts the failures and changes nothing' {
        $r = @(Invoke-HostControls -Controls $script:Table -Reader $script:Reader)
        ($r | ForEach-Object Status) | Should -Be @('PASS', 'FAIL', 'FAIL')
        Get-FailingCount -Results $r | Should -Be 2
        $script:Fake.b | Should -Be 0
        $r[1].Before | Should -Be '0'
        $r[1].Target | Should -Be '1'
        $r[2].Target | Should -Be '<= 3'
    }

    It 'apply writes only the failing controls and reports before and after' {
        $r = @(Invoke-HostControls -Controls $script:Table -Reader $script:Reader -Writer $script:Writer -Apply)
        ($r | ForEach-Object Status) | Should -Be @('PASS', 'FIXED', 'FIXED')
        $script:Writes | Should -Be @('b', 'c')
        $r[1].Before | Should -Be '0'
        $r[1].After | Should -Be '1'
        Get-FailingCount -Results $r | Should -Be 0
    }

    It 'a second apply changes nothing' {
        $null = Invoke-HostControls -Controls $script:Table -Reader $script:Reader -Writer $script:Writer -Apply
        $script:Writes = @()
        $r = @(Invoke-HostControls -Controls $script:Table -Reader $script:Reader -Writer $script:Writer -Apply)
        $script:Writes | Should -BeNullOrEmpty
        ($r | ForEach-Object Status | Select-Object -Unique) | Should -Be 'PASS'
    }

    It 'a write that does not take effect is reported as FAIL' {
        $noop = { param($c, $current) $script:Writes += $c.Id }
        $r = @(Invoke-HostControls -Controls @($script:Table[1]) -Reader $script:Reader -Writer $noop -Apply)
        $r[0].Status | Should -Be 'FAIL'
    }

    It 'a guarded control is skipped with the reason and counted as failing' {
        $guarded = @(New-Reg 'b' 1 'Eq' @{ Guard = 'NoPublicProfileNic' })
        $r = @(Invoke-HostControls -Controls $guarded -Reader $script:Reader -Writer $script:Writer -GuardTest { param($c) 'a network is on the Public profile' } -Apply)
        $r[0].Status | Should -Be 'SKIPPED'
        $r[0].Note | Should -Be 'a network is on the Public profile'
        $script:Writes | Should -BeNullOrEmpty
        Get-FailingCount -Results $r | Should -Be 1
    }

    It 'a reader error becomes ERROR and does not stop the run' {
        $bad = { param($c) if ($c.Name -eq 'b') { throw 'no such setting' } else { 1 } }
        $r = @(Invoke-HostControls -Controls $script:Table -Reader $bad)
        $r[1].Status | Should -Be 'ERROR'
        $r[1].Note | Should -Be 'no such setting'
        $r[0].Status | Should -Be 'PASS'
        Get-FailingCount -Results $r | Should -Be 1
    }

    It 'treats the settings applied by hand as already passing' {
        $byHand = @{ SecurityLayer = 2; MinEncryptionLevel = 3; RestrictSendingNTLMTraffic = 1 }
        $table = @((New-Reg 'SecurityLayer' 2), (New-Reg 'MinEncryptionLevel' 3), (New-Reg 'RestrictSendingNTLMTraffic' 1 'Ge' @{ Min = 1 }))
        $r = @(Invoke-HostControls -Controls $table -Reader { param($c) $byHand[$c.Name] })
        ($r | ForEach-Object Status | Select-Object -Unique) | Should -Be 'PASS'
    }

    It 'summarises by tier' {
        $table = @((New-Reg 'a' 1), (New-Reg 'b' 1), (New-Reg 'c' 1 'Eq' @{ Tier = 'Vbs' }))
        $r = @(Invoke-HostControls -Controls $table -Reader $script:Reader)
        $s = @(Get-TierSummary -Results $r)
        ($s | Where-Object Tier -eq 'Safe').Failing | Should -Be 1
        ($s | Where-Object Tier -eq 'Vbs').Failing | Should -Be 1
    }
}

Describe 'Compare-FileHashSets' {
    It 'returns nothing when every hash matches, ignoring case' {
        Compare-FileHashSets -Expected @{ a = 'ABC'; b = 'DEF' } -Actual @{ a = 'abc'; b = 'DEF' } | Should -BeNullOrEmpty
    }

    It 'names the files whose hash differs' {
        Compare-FileHashSets -Expected @{ a = 'ABC'; b = 'DEF' } -Actual @{ a = 'abc'; b = 'XYZ' } | Should -Be @('b')
    }

    It 'names a file that is missing on the node' {
        Compare-FileHashSets -Expected @{ a = 'ABC'; b = 'DEF' } -Actual @{ a = 'ABC' } | Should -Be @('b')
    }
}

Describe 'firewall controls use the policy store' {
    BeforeAll {
        $script:FwCalls = @()
        function Get-NetFirewallProfile { param($Name, $PolicyStore, $ErrorAction) $script:FwCalls += "get:$PolicyStore"; [pscustomobject]@{ LogFileName = 'NotConfigured' } }
        function Set-NetFirewallProfile { param($Name, $PolicyStore, $LogFileName, $ErrorAction) $script:FwCalls += "set:$PolicyStore"; }
    }
    BeforeEach { $script:FwCalls = @() }

    It 'reads the local policy store, so a default value is not reported as configured' {
        $c = @{ Id = 'x'; Tier = 'Safe'; Type = 'firewall'; Title = 't'; Profile = 'Private'; Property = 'LogFileName'; Value = 'p.log' }
        Get-ControlCurrent -Control $c | Should -Be 'NotConfigured'
        $script:FwCalls | Should -Contain 'get:localhost'
    }

    It 'writes the local policy store' {
        $c = @{ Id = 'x'; Tier = 'Safe'; Type = 'firewall'; Title = 't'; Profile = 'Private'; Property = 'LogFileName'; Value = 'p.log' }
        Set-ControlValue -Control $c -Current 'NotConfigured'
        $script:FwCalls | Should -Contain 'set:localhost'
    }
}
