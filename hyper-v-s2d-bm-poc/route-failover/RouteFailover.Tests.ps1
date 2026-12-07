BeforeAll {
    # Windows-only commands: stub them so the tests also run where the modules are absent.
    foreach ($name in 'Get-ClusterGroup', 'Get-ClusterResource', 'Get-ClusterParameter', 'Get-NetRoute', 'New-NetRoute', 'Write-EventLog') {
        if (-not (Get-Command $name -ErrorAction SilentlyContinue)) {
            Set-Item -Path "function:global:$name" -Value { param($InputObject, $Name, $DestinationPrefix, $NextHop, $InterfaceIndex, $RouteMetric, $PolicyStore, $ErrorAction, $LogName, $Source, $EntryType, $EventId, $Message) }
        }
    }
    . (Join-Path $PSScriptRoot 'RouteFailover.ps1')

    function New-FakeRoute {
        param([string]$Id, [string]$Name, [string]$Destination, [string]$NextHop,
              [string]$Zone = 'eu-de-2', [string]$Action = 'deliver')
        [pscustomobject]@{
            id = $Id; name = $Name; destination = $Destination; action = $Action
            zone = [pscustomobject]@{ name = $Zone }
            next_hop = [pscustomobject]@{ address = $NextHop }
        }
    }
    $script:Config = [pscustomobject]@{
        vpcId = 'vpc-1'; region = 'eu-de'; apiVersion = '2026-11-01'; trustedProfileId = 'Profile-x'
        routingTables = @('rt-default', 'rt-tgw')
        nodes = [pscustomobject]@{ 'NODE-ONE' = '10.10.1.4'; 'NODE-TWO' = '10.10.2.4' }
        groups = [pscustomobject]@{ 'Cluster Group' = @('10.10.1.50', '10.10.2.50'); 'ApiService' = @('10.10.1.60') }
    }
}

Describe 'Get-RoutePlan' {
    It 'marks a route that already points at the node as ok' {
        $routes = @(New-FakeRoute 'r1' 'cip1' '10.10.1.50/32' '10.10.1.4')
        $plan = Get-RoutePlan -Routes $routes -Addresses @('10.10.1.50') -NextHop '10.10.1.4'
        $plan.Action | Should -Be 'ok'
    }

    It 'marks a route that points at the other node for update' {
        $routes = @(New-FakeRoute 'r1' 'ncrest' '10.10.1.60/32' '10.10.1.4')
        $plan = Get-RoutePlan -Routes $routes -Addresses @('10.10.1.60') -NextHop '10.10.2.4'
        $plan.Action | Should -Be 'update'
        $plan.Desired | Should -Be '10.10.2.4'
        $plan.Current | Should -Be '10.10.1.4'
    }

    It 'ignores routes for addresses outside the list' {
        $routes = @(New-FakeRoute 'r1' 'other' '10.10.9.9/32' '10.10.1.4')
        Get-RoutePlan -Routes $routes -Addresses @('10.10.1.60') -NextHop '10.10.2.4' | Should -BeNullOrEmpty
    }

    It 'ignores a route that is not a /32 of the address' {
        $routes = @(New-FakeRoute 'r1' 'wide' '10.10.1.0/24' '10.10.1.4')
        Get-RoutePlan -Routes $routes -Addresses @('10.10.1.60') -NextHop '10.10.2.4' | Should -BeNullOrEmpty
    }

    It 'ignores a route whose action is not deliver' {
        $routes = @(New-FakeRoute 'r1' 'drop60' '10.10.1.60/32' '0.0.0.0' -Action 'drop')
        Get-RoutePlan -Routes $routes -Addresses @('10.10.1.60') -NextHop '10.10.2.4' | Should -BeNullOrEmpty
    }

    It 'plans every route of the address, in every zone' {
        $routes = @(
            New-FakeRoute 'r1' 'a-1' '10.10.1.60/32' '10.10.1.4' 'eu-de-1'
            New-FakeRoute 'r2' 'a-2' '10.10.1.60/32' '10.10.1.4' 'eu-de-2'
            New-FakeRoute 'r3' 'a-3' '10.10.1.60/32' '10.10.1.4' 'eu-de-3'
        )
        @(Get-RoutePlan -Routes $routes -Addresses @('10.10.1.60') -NextHop '10.10.2.4').Count | Should -Be 3
    }
}

Describe 'Resolve-LocalNodeIp' {
    It 'finds the node address from the computer name, ignoring case' {
        Resolve-LocalNodeIp -Config $script:Config -NodeName 'node-two' | Should -Be '10.10.2.4'
    }

    It 'throws a clear error for a computer that is not a node' {
        { Resolve-LocalNodeIp -Config $script:Config -NodeName 'DC-01' } | Should -Throw '*DC-01*'
    }
}

Describe 'Get-OnlineGroupAddresses' {
    It 'returns only the addresses of IP resources that are online in the group' {
        Mock Get-ClusterResource {
            @(
                [pscustomobject]@{ Name = 'Cluster IP Address'; OwnerGroup = 'Cluster Group'; ResourceType = 'IP Address'; State = 'Online' }
                [pscustomobject]@{ Name = 'Cluster IP Address 10.10.2.50'; OwnerGroup = 'Cluster Group'; ResourceType = 'IP Address'; State = 'Offline' }
                [pscustomobject]@{ Name = 'Cluster Name'; OwnerGroup = 'Cluster Group'; ResourceType = 'Network Name'; State = 'Online' }
                [pscustomobject]@{ Name = 'IPv4 Address 10.10.1.60'; OwnerGroup = 'ApiService'; ResourceType = 'IP Address'; State = 'Online' }
            )
        }
        Mock Get-ClusterParameter {
            if ($InputObject.Name -eq 'Cluster IP Address') { [pscustomobject]@{ Value = '10.10.1.50' } }
            else { [pscustomobject]@{ Value = '10.10.2.50' } }
        }
        Get-OnlineGroupAddresses -Group 'Cluster Group' | Should -Be @('10.10.1.50')
    }
}

Describe 'Invoke-RouteFailover' {
    BeforeEach {
        $script:Owner = 'NODE-TWO'
        Mock Get-ClusterGroup { [pscustomobject]@{ Name = $Name; OwnerNode = [pscustomobject]@{ Name = $script:Owner } } }
        Mock Write-RouteLog {}
        Mock Initialize-MetadataRoute {}
        Mock Get-IamToken { 'tok' }
        Mock Get-OnlineGroupAddresses { @('10.10.1.60') }
        Mock Get-VpcRoutes {
            if ($TableId -eq 'rt-default') {
                @(New-FakeRoute 'd1' 'ncrest-eu-de-1' '10.10.1.60/32' '10.10.1.4' 'eu-de-1'
                  New-FakeRoute 'd2' 'cip1-eu-de-1' '10.10.1.50/32' '10.10.1.4' 'eu-de-1')
            } else {
                @(New-FakeRoute 't1' 'ncrest' '10.10.1.60/32' '10.10.1.4' 'eu-de-2')
            }
        }
        Mock Set-VpcRouteNextHop {}
    }

    It 'updates each route of an online address to the local node, in both tables' {
        $r = Invoke-RouteFailover -Config $script:Config -Group 'ApiService' -NodeName 'NODE-TWO'
        Should -Invoke Set-VpcRouteNextHop -Times 2 -Exactly
        Should -Invoke Set-VpcRouteNextHop -Times 1 -Exactly -ParameterFilter { $TableId -eq 'rt-default' -and $RouteId -eq 'd1' -and $NextHop -eq '10.10.2.4' }
        Should -Invoke Set-VpcRouteNextHop -Times 1 -Exactly -ParameterFilter { $TableId -eq 'rt-tgw' -and $RouteId -eq 't1' -and $NextHop -eq '10.10.2.4' }
        $r.Updated | Should -Be 2
        $r.Failed | Should -Be 0
    }

    It 'does not touch routes of an address that is not online here' {
        Mock Get-OnlineGroupAddresses { @() }
        $r = Invoke-RouteFailover -Config $script:Config -Group 'ApiService' -NodeName 'NODE-TWO'
        Should -Invoke Set-VpcRouteNextHop -Times 0 -Exactly
        Should -Invoke Get-IamToken -Times 0 -Exactly
        $r.Updated | Should -Be 0
    }

    It 'does nothing on a node that does not own the group' {
        $script:Owner = 'NODE-ONE'
        $r = Invoke-RouteFailover -Config $script:Config -Group 'ApiService' -NodeName 'NODE-TWO'
        Should -Invoke Set-VpcRouteNextHop -Times 0 -Exactly
        Should -Invoke Get-IamToken -Times 0 -Exactly
        $r.Updated | Should -Be 0
    }

    It 'changes nothing when every route already points at the node' {
        $script:Owner = 'NODE-ONE'
        $r = Invoke-RouteFailover -Config $script:Config -Group 'ApiService' -NodeName 'NODE-ONE'
        Should -Invoke Set-VpcRouteNextHop -Times 0 -Exactly
        $r.Unchanged | Should -Be 2
        $r.Failed | Should -Be 0
    }

    It 'keeps going after one route fails and reports the failure' {
        Mock Set-VpcRouteNextHop { if ($RouteId -eq 'd1') { throw 'next hop is in another zone' } }
        $r = Invoke-RouteFailover -Config $script:Config -Group 'ApiService' -NodeName 'NODE-TWO'
        Should -Invoke Set-VpcRouteNextHop -Times 2 -Exactly
        $r.Updated | Should -Be 1
        $r.Failed | Should -Be 1
        $r.Errors[0] | Should -BeLike '*next hop is in another zone*'
    }

    It 'reports a failure and updates nothing when no token can be had' {
        Mock Get-IamToken { throw 'metadata service unreachable' }
        $r = Invoke-RouteFailover -Config $script:Config -Group 'ApiService' -NodeName 'NODE-TWO'
        Should -Invoke Set-VpcRouteNextHop -Times 0 -Exactly
        $r.Failed | Should -BeGreaterThan 0
        $r.Errors[0] | Should -BeLike '*metadata service unreachable*'
    }

    It 'in dry-run mode lists the changes and makes none' {
        $r = Invoke-RouteFailover -Config $script:Config -Group 'ApiService' -NodeName 'NODE-TWO' -DryRun
        Should -Invoke Set-VpcRouteNextHop -Times 0 -Exactly
        $r.Planned | Should -Be 2
        $r.Updated | Should -Be 0
    }

    It 'throws for a group that is not in the configuration' {
        { Invoke-RouteFailover -Config $script:Config -Group 'Nope' -NodeName 'NODE-ONE' } | Should -Throw '*Nope*'
    }
}

Describe 'Get-IamToken' {
    It 'exchanges the metadata identity token for an IAM token of the trusted profile' {
        Mock Invoke-RestMethod {
            if ($Uri -like '*/identity/v1/token*') { [pscustomobject]@{ access_token = 'identity-jwt' } }
            else { [pscustomobject]@{ access_token = 'iam-jwt' } }
        }
        Get-IamToken -TrustedProfileId 'Profile-x' | Should -Be 'iam-jwt'
        Should -Invoke Invoke-RestMethod -Times 1 -Exactly -ParameterFilter {
            $Uri -like '*/identity/v1/iam_tokens*' -and $Headers.Authorization -eq 'Bearer identity-jwt' -and $Body -like '*Profile-x*'
        }
    }

    It 'retries a failed call before giving up' {
        $script:calls = 0
        Mock Start-Sleep {}
        Mock Invoke-RestMethod {
            $script:calls++
            if ($script:calls -lt 3) { throw 'timeout' }
            if ($Uri -like '*/identity/v1/token*') { [pscustomobject]@{ access_token = 'identity-jwt' } }
            else { [pscustomobject]@{ access_token = 'iam-jwt' } }
        }
        Get-IamToken -TrustedProfileId 'Profile-x' | Should -Be 'iam-jwt'
    }

    It 'throws after the retries are used up' {
        Mock Start-Sleep {}
        Mock Invoke-RestMethod { throw 'timeout' }
        { Get-IamToken -TrustedProfileId 'Profile-x' } | Should -Throw '*timeout*'
        Should -Invoke Invoke-RestMethod -Times 3 -Exactly
    }
}

Describe 'Set-VpcRouteNextHop' {
    It 'sends a PATCH with the next hop address to the private VPC endpoint' {
        Mock Invoke-RestMethod { [pscustomobject]@{ next_hop = [pscustomobject]@{ address = '10.10.2.4' } } }
        Set-VpcRouteNextHop -Config $script:Config -Token 'tok' -TableId 'rt-tgw' -RouteId 't1' -NextHop '10.10.2.4'
        Should -Invoke Invoke-RestMethod -Times 1 -Exactly -ParameterFilter {
            $Method -eq 'Patch' -and
            $Uri -like 'https://eu-de.private.iaas.cloud.ibm.com/v1/vpcs/vpc-1/routing_tables/rt-tgw/routes/t1?version=2026-11-01*' -and
            $Headers.Authorization -eq 'Bearer tok' -and
            ($Body | ConvertFrom-Json).next_hop.address -eq '10.10.2.4'
        }
    }

    It 'throws when the response does not show the new next hop' {
        Mock Invoke-RestMethod { [pscustomobject]@{ next_hop = [pscustomobject]@{ address = '10.10.1.4' } } }
        { Set-VpcRouteNextHop -Config $script:Config -Token 'tok' -TableId 'rt-tgw' -RouteId 't1' -NextHop '10.10.2.4' } |
            Should -Throw '*10.10.1.4*'
    }
}

Describe 'Initialize-MetadataRoute' {
    It 'adds a host route to the metadata address through the default gateway when it is missing' {
        Mock Get-NetRoute { if ($DestinationPrefix -eq '0.0.0.0/0') { [pscustomobject]@{ NextHop = '10.10.1.1'; InterfaceIndex = 7 } } }
        Mock New-NetRoute {}
        Initialize-MetadataRoute
        Should -Invoke New-NetRoute -Times 1 -Exactly -ParameterFilter {
            $DestinationPrefix -eq '169.254.169.254/32' -and $NextHop -eq '10.10.1.1' -and $InterfaceIndex -eq 7
        }
    }

    It 'adds nothing when the host route exists' {
        Mock Get-NetRoute { [pscustomobject]@{ NextHop = '10.10.1.1'; InterfaceIndex = 7 } }
        Mock New-NetRoute {}
        Initialize-MetadataRoute
        Should -Invoke New-NetRoute -Times 0 -Exactly
    }
}

Describe 'Invoke-RouteFailover output' {
    It 'returns one result object, with the log lines kept out of the output' {
        Mock Get-ClusterGroup { [pscustomobject]@{ Name = $Name; OwnerNode = [pscustomobject]@{ Name = 'NODE-TWO' } } }
        Mock Initialize-MetadataRoute {}
        Mock Get-IamToken { 'tok' }
        Mock Get-OnlineGroupAddresses { @('10.10.1.60') }
        Mock Get-VpcRoutes { @(New-FakeRoute 'd1' 'ncrest' '10.10.1.60/32' '10.10.1.4') }
        Mock Set-VpcRouteNextHop {}
        $out = @(Invoke-RouteFailover -Config $script:Config -Group 'ApiService' -NodeName 'NODE-TWO')
        $out.Count | Should -Be 1
        $out[0].Updated | Should -Be 2
    }
}
