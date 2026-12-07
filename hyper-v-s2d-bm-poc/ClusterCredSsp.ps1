# The hosts that CredSSP may delegate credentials to: the cluster nodes only.
# IP addresses are listed because the build connects to the nodes by IP address, which uses NTLM.
function Get-CredSspDelegateTargets {
    param(
        [Parameter(Mandatory)][string[]]$NodeNames,
        [Parameter(Mandatory)][string[]]$NodeIPs,
        [Parameter(Mandatory)][string]$DomainName
    )
    if ($NodeNames.Count -eq 0 -or $NodeIPs.Count -eq 0) { throw 'CredSSP delegation needs at least one node name and IP address' }
    $names = foreach ($n in $NodeNames) { "WSMAN/$n"; "WSMAN/$n.$DomainName" }
    $ips = foreach ($ip in $NodeIPs) { "WSMAN/$ip" }
    @($names) + @($ips)
}
