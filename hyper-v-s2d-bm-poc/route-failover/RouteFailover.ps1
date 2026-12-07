# Functions that move VPC /32 routes to the node that now owns a cluster group.
# Dot-source this file. Windows PowerShell 5.1 compatible. No API key is used:
# the node asks its metadata service for an identity token and trades it for an
# IAM token of the trusted profile that is linked to the bare metal server.

$script:MetadataUri = 'http://169.254.169.254'
$script:MetadataVersion = '2025-06-10'
$script:LogDir = 'C:\ProgramData\hv-route-failover'
$script:EventSource = 'hv-route-failover'

function Write-RouteLog {
    param(
        [Parameter(Mandatory)][string]$Message,
        [ValidateSet('Information', 'Warning', 'Error')][string]$Level = 'Information',
        [int]$EventId = 1000
    )
    $line = '{0} {1,-11} {2}' -f (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ss.fffZ'), $Level, $Message
    Write-Host $line
    try {
        if (-not (Test-Path -LiteralPath $script:LogDir)) { New-Item -ItemType Directory -Path $script:LogDir -Force -ErrorAction Stop | Out-Null }
        Add-Content -LiteralPath (Join-Path $script:LogDir 'route-failover.log') -Value $line -Encoding UTF8 -ErrorAction Stop
    }
    catch { Write-Verbose "Log file not written: $($_.Exception.Message)" }
    try {
        Write-EventLog -LogName Application -Source $script:EventSource -EntryType $Level -EventId $EventId -Message $Message -ErrorAction Stop
    }
    catch { Write-Verbose "Event log not written: $($_.Exception.Message)" }
}

function Invoke-WithRetry {
    param(
        [Parameter(Mandatory)][scriptblock]$Action,
        [int]$Attempts = 3,
        [int]$DelaySeconds = 2
    )
    for ($i = 1; $i -le $Attempts; $i++) {
        try { return & $Action }
        catch {
            if ($i -eq $Attempts) { throw }
            Start-Sleep -Seconds ($DelaySeconds * $i)
        }
    }
}

function Initialize-MetadataRoute {
    # The metadata service answers through the subnet gateway. The cluster nodes carry a
    # 169.254.0.0/16 route on a hidden adapter that wins over the default route, so a host route is needed.
    $existing = Get-NetRoute -DestinationPrefix '169.254.169.254/32' -ErrorAction SilentlyContinue
    if ($existing) { return }
    $default = Get-NetRoute -DestinationPrefix '0.0.0.0/0' -ErrorAction Stop | Sort-Object RouteMetric | Select-Object -First 1
    New-NetRoute -DestinationPrefix '169.254.169.254/32' -InterfaceIndex $default.InterfaceIndex -NextHop $default.NextHop -RouteMetric 1 -PolicyStore ActiveStore | Out-Null
    Write-RouteLog -Message "Added host route 169.254.169.254/32 via $($default.NextHop) for the metadata service."
}

function Get-IamToken {
    param([Parameter(Mandatory)][string]$TrustedProfileId)
    $identity = Invoke-WithRetry -Action {
        Invoke-RestMethod -Method Put -Uri "$script:MetadataUri/identity/v1/token?version=$script:MetadataVersion" `
            -Headers @{ 'Metadata-Flavor' = 'ibm' } -ContentType 'application/json' `
            -Body '{"expires_in":300}' -TimeoutSec 15
    }
    $body = @{ trusted_profile = @{ id = $TrustedProfileId } } | ConvertTo-Json -Compress
    $iam = Invoke-WithRetry -Action {
        Invoke-RestMethod -Method Post -Uri "$script:MetadataUri/identity/v1/iam_tokens?version=$script:MetadataVersion" `
            -Headers @{ Authorization = "Bearer $($identity.access_token)" } -ContentType 'application/json' `
            -Body $body -TimeoutSec 15
    }
    $iam.access_token
}

function Get-VpcEndpoint {
    param([Parameter(Mandatory)]$Config)
    "https://$($Config.region).private.iaas.cloud.ibm.com/v1"
}

function Get-VpcRoutes {
    param([Parameter(Mandatory)]$Config, [Parameter(Mandatory)][string]$Token, [Parameter(Mandatory)][string]$TableId)
    $headers = @{ Authorization = "Bearer $Token" }
    $base = "$(Get-VpcEndpoint -Config $Config)/vpcs/$($Config.vpcId)/routing_tables/$TableId/routes?version=$($Config.apiVersion)&generation=2&limit=100"
    $start = $null
    do {
        $uri = $base
        if ($start) { $uri = "$base&start=$start" }
        $page = Invoke-WithRetry -Action { Invoke-RestMethod -Method Get -Uri $uri -Headers $headers -TimeoutSec 20 }
        $page.routes
        $start = $null
        if ($page.next -and $page.next.href -match '[?&]start=([^&]+)') { $start = $Matches[1] }
    } while ($start)
}

function Set-VpcRouteNextHop {
    param(
        [Parameter(Mandatory)]$Config, [Parameter(Mandatory)][string]$Token,
        [Parameter(Mandatory)][string]$TableId, [Parameter(Mandatory)][string]$RouteId,
        [Parameter(Mandatory)][string]$NextHop
    )
    $uri = "$(Get-VpcEndpoint -Config $Config)/vpcs/$($Config.vpcId)/routing_tables/$TableId/routes/${RouteId}?version=$($Config.apiVersion)&generation=2"
    $body = @{ next_hop = @{ address = $NextHop } } | ConvertTo-Json -Compress
    $result = Invoke-WithRetry -Action {
        Invoke-RestMethod -Method Patch -Uri $uri -Headers @{ Authorization = "Bearer $Token" } `
            -ContentType 'application/json' -Body $body -TimeoutSec 20
    }
    if ($result.next_hop.address -ne $NextHop) {
        throw "Route $RouteId in $TableId answered with next hop $($result.next_hop.address), not $NextHop."
    }
}

function Resolve-LocalNodeIp {
    param([Parameter(Mandatory)]$Config, [Parameter(Mandatory)][string]$NodeName)
    foreach ($p in $Config.nodes.PSObject.Properties) {
        if ($p.Name -ieq $NodeName) { return [string]$p.Value }
    }
    throw "This computer ($NodeName) is not a node in the configuration."
}

function Get-OnlineGroupAddresses {
    param([Parameter(Mandatory)][string]$Group)
    $resources = Get-ClusterResource | Where-Object { $_.OwnerGroup -eq $Group -and $_.ResourceType -eq 'IP Address' -and $_.State -eq 'Online' }
    foreach ($r in $resources) {
        (Get-ClusterParameter -InputObject $r -Name Address).Value
    }
}

function Get-RoutePlan {
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Routes,
        [Parameter(Mandatory)][string[]]$Addresses,
        [Parameter(Mandatory)][string]$NextHop,
        [string]$TableId = '',
        [string]$TableName = ''
    )
    $destinations = $Addresses | ForEach-Object { "$_/32" }
    foreach ($route in $Routes) {
        if ($route.action -ne 'deliver') { continue }
        if ($destinations -notcontains $route.destination) { continue }
        $current = $route.next_hop.address
        $action = 'update'
        if ($current -eq $NextHop) { $action = 'ok' }
        [pscustomobject]@{
            TableId = $TableId; TableName = $TableName; RouteId = $route.id; RouteName = $route.name
            Zone = $route.zone.name; Destination = $route.destination
            Current = $current; Desired = $NextHop; Action = $action
        }
    }
}

function Invoke-RouteFailover {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Config,
        [Parameter(Mandatory)][string]$Group,
        [string]$NodeName = $env:COMPUTERNAME,
        [switch]$DryRun
    )
    $result = [pscustomobject]@{ Group = $Group; Planned = 0; Updated = 0; Unchanged = 0; Failed = 0; Errors = @(); Seconds = 0 }
    $clock = [Diagnostics.Stopwatch]::StartNew()
    if (-not $Config.groups.PSObject.Properties[$Group]) { throw "Group '$Group' is not in the configuration." }
    $nodeIp = Resolve-LocalNodeIp -Config $Config -NodeName $NodeName
    $owner = (Get-ClusterGroup -Name $Group).OwnerNode.Name
    if ($owner -ine $NodeName) {
        Write-RouteLog -Message "Group '$Group' is owned by $owner, not $NodeName. No route is changed."
        return $result
    }
    $configured = @($Config.groups.$Group)
    $online = @(Get-OnlineGroupAddresses -Group $Group | Where-Object { $configured -contains $_ })
    if ($online.Count -eq 0) {
        Write-RouteLog -Message "Group '$Group' has no online address from $($configured -join ', ') on $NodeName. No route is changed."
        return $result
    }
    Write-RouteLog -Message "Group '$Group' is online on $NodeName ($nodeIp) with $($online -join ', '). Checking routes."
    try {
        Initialize-MetadataRoute
        $token = Get-IamToken -TrustedProfileId $Config.trustedProfileId
        $plan = @()
        foreach ($table in $Config.routingTables) {
            $routes = @(Get-VpcRoutes -Config $Config -Token $token -TableId $table)
            $plan += @(Get-RoutePlan -Routes $routes -Addresses $online -NextHop $nodeIp -TableId $table)
        }
        foreach ($address in $online) {
            if (-not ($plan | Where-Object { $_.Destination -eq "$address/32" })) {
                Write-RouteLog -Level Warning -EventId 1003 -Message "No route for $address/32 exists in the configured routing tables. None is created."
            }
        }
    }
    catch {
        $result.Failed++
        $result.Errors += "Could not read the routes: $($_.Exception.Message)"
        Write-RouteLog -Level Error -EventId 1002 -Message "Could not read the routes for group '$Group': $($_.Exception.Message)"
        $result.Seconds = [math]::Round($clock.Elapsed.TotalSeconds, 1)
        return $result
    }
    $result.Unchanged = @($plan | Where-Object Action -eq 'ok').Count
    foreach ($item in ($plan | Where-Object Action -eq 'update')) {
        $result.Planned++
        $label = "$($item.RouteName) ($($item.Destination), $($item.Zone), table $($item.TableId)) from $($item.Current) to $($item.Desired)"
        if ($DryRun) {
            Write-RouteLog -Message "Dry run: would set route $label."
            continue
        }
        try {
            Set-VpcRouteNextHop -Config $Config -Token $token -TableId $item.TableId -RouteId $item.RouteId -NextHop $item.Desired
            $result.Updated++
            Write-RouteLog -EventId 1001 -Message "Route $label updated."
        }
        catch {
            $result.Failed++
            $result.Errors += "Route $($item.RouteName): $($_.Exception.Message)"
            Write-RouteLog -Level Error -EventId 1002 -Message "Route $label failed: $($_.Exception.Message)"
        }
    }
    $result.Seconds = [math]::Round($clock.Elapsed.TotalSeconds, 1)
    $level = 'Information'
    if ($result.Failed -gt 0) { $level = 'Warning' }
    Write-RouteLog -Level $level -EventId 1004 -Message "Group '$Group': $($result.Updated) updated, $($result.Unchanged) already correct, $($result.Failed) failed, in $($result.Seconds) s."
    $result
}
