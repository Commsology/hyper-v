BeforeAll {
    . (Join-Path $PSScriptRoot '..' 'ClusterCredSsp.ps1')
}

Describe 'Get-CredSspDelegateTargets' {
    It 'lists each node by short name, full name and IP address, and never a wildcard' {
        $t = Get-CredSspDelegateTargets -NodeNames 'N1', 'N2' -NodeIPs '10.10.1.4', '10.10.2.4' -DomainName 'lab.local'
        $t | Should -Be @('WSMAN/N1', 'WSMAN/N1.lab.local', 'WSMAN/N2', 'WSMAN/N2.lab.local', 'WSMAN/10.10.1.4', 'WSMAN/10.10.2.4')
        ($t | Where-Object { $_ -match '\*' }) | Should -BeNullOrEmpty
    }

    It 'refuses an empty node list' {
        { Get-CredSspDelegateTargets -NodeNames @() -NodeIPs @() -DomainName 'lab.local' } | Should -Throw
    }
}
