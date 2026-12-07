#Requires -Version 5.1
<#
.SYNOPSIS
    Configures a 2-node Hyper-V + Storage Spaces Direct cluster on bare metal
    servers with local NVMe storage and validates the deployment end-to-end.

.DESCRIPTION
    Run this script from the Domain Controller VSI ({prefix}-dc-01) after
    provisioning with provision.sh. It executes 12 phases, plus step 8b:
      1. Prerequisites check
      2. Active Directory setup
      3. Domain join for node VSIs
      4. Hyper-V & Failover Clustering feature install
      5. Cluster validation & creation
      6. File share witness configuration
      7. Enable Storage Spaces Direct
      8. Create Cluster Shared Volume (nested two-way mirror by default)
     8b. External switch, jumbo frames and the file-sharing firewall group on both nodes
      9. Deploy test VMs
     10. HA failover test
     11. Validation report
     12. Host hardening, Safe tier of hardening/harden-host.ps1, one node at a time, only
         after phases 1 to 11 pass (skip it with -SkipHardening)

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File configure-and-test.ps1 `
        -Node1IP 10.10.0.5 -Node2IP 10.10.0.6 -AdminPassword "<password>"
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)]
    [string]$Node1IP,

    [Parameter(Mandatory=$true)]
    [string]$Node2IP,

    [Parameter(Mandatory=$true)]
    [string]$AdminPassword,

    [string]$DomainName = "poc-s2d-bm.local",

    [string]$ClusterName = "S2D-BM-CLUSTER",

    # One address per subnet the nodes are in (a cluster across two zones needs two).
    [string[]]$ClusterIP = @("10.10.0.50"),

    [int]$CSVSizeGB = 500,

    # Resiliency of the volume this script creates. Nested resiliency is the default for
    # production volumes (HV-STO-REQD-002); TwoWayMirror is for volumes whose loss during a
    # second failure is acceptable.
    [ValidateSet('NestedMirror', 'NestedMirrorAcceleratedParity', 'TwoWayMirror')]
    [string]$VolumeResiliency = 'NestedMirror',

    [string]$VolumeName = "S2D-CSV",

    # Address of the file share witness VSI (provision.sh --witness-vsi). Without it the
    # witness share is on this domain controller.
    [string]$WitnessIP = "",

    [string]$SwitchName = "vSwitch-External",

    # The jumbo packet value of the host adapter; 9014 gives an MTU of 9000.
    [int]$JumboPacket = 9014,

    [string]$Prefix = "poc-s2d-bm",

    # Skip phase 12, the Safe tier of hardening/harden-host.ps1 on both nodes.
    [switch]$SkipHardening
)

$ErrorActionPreference = "Stop"

. (Join-Path $PSScriptRoot 'PlatformSettings.ps1')
. (Join-Path $PSScriptRoot 'ClusterCredSsp.ps1')

###############################################################################
# Globals & Helpers
###############################################################################
$SecurePassword = ConvertTo-SecureString $AdminPassword -AsPlainText -Force
$LocalCred      = New-Object System.Management.Automation.PSCredential("Administrator", $SecurePassword)

# Domain credentials (used after domain join)
$NetBIOSName    = ($DomainName -split '\.')[0].ToUpper()
$DomainCred     = New-Object System.Management.Automation.PSCredential(
    "$NetBIOSName\Administrator", $SecurePassword)
$DomainAdminCred = $null  # Set after clusteradmin is created

$Node1Name = "$Prefix-node-01"
$Node2Name = "$Prefix-node-02"
$DCName    = "$Prefix-dc-01"

# DC private IP (this machine)
$DCIP = (Get-NetIPAddress -AddressFamily IPv4 |
    Where-Object { $_.IPAddress -like "10.10.*" } |
    Select-Object -First 1).IPAddress

# Track test results for the final report
$TestResults = @{
    ClusterOnline  = $false
    Node1Up        = $false
    Node2Up        = $false
    QuorumOK       = $false
    S2DPoolHealthy = $false
    S2DPoolName    = ""
    RawCapacityTB  = 0
    UsableCapacityTB = 0
    CSVOK          = $false
    CSVSizeActualGB = 0
    VM01Running    = $false
    VM01Node       = ""
    VM02Running    = $false
    VM02Node       = ""
    LiveMigrationOK = $false
    LiveMigrationTarget = ""
    HAFailoverOK   = $false
    OverallPass    = $false
}

# Helper: Run a scriptblock on a cluster node (needed because the cluster virtual
# IP is not routable inside the VPC — cluster cmdlets only work locally on nodes).
# CredSSP passes the credentials on, so cluster cmdlets still work when the other
# node owns the cluster core group (without it they fail with "Access is denied").
function Invoke-ClusterCmd {
    param(
        [scriptblock]$ScriptBlock,
        [object[]]$ArgumentList = @(),
        [string]$OnNode = $Node1IP
    )
    if ($ArgumentList.Count -gt 0) {
        Invoke-Command -ComputerName $OnNode -Credential $DomainCred -Authentication Credssp `
            -ScriptBlock $ScriptBlock -ArgumentList $ArgumentList -ErrorAction Stop
    }
    else {
        Invoke-Command -ComputerName $OnNode -Credential $DomainCred -Authentication Credssp `
            -ScriptBlock $ScriptBlock -ErrorAction Stop
    }
}

# Allow this machine to delegate credentials to the cluster nodes only over WinRM (CredSSP),
# and the nodes to accept them. The policy keys are set directly because Group Policy on a DC
# overrides Enable-WSManCredSSP's local setting. The targets are the node names and IP addresses,
# not a wildcard. The NTLM-only key is set too, because a connection by IP address uses NTLM.
function Enable-ClusterCredSSP {
    $targets = Get-CredSspDelegateTargets -NodeNames $Node1Name, $Node2Name -NodeIPs $Node1IP, $Node2IP -DomainName $DomainName
    Enable-WSManCredSSP -Role Client -DelegateComputer ($targets | ForEach-Object { $_ -replace '^WSMAN/', '' }) -Force | Out-Null
    $reg = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\CredentialsDelegation'
    foreach ($k in 'AllowFreshCredentials', 'AllowFreshCredentialsWhenNTLMOnly') {
        Remove-Item -Path "$reg\$k" -Recurse -Force -ErrorAction SilentlyContinue
        New-Item -Path "$reg\$k" -Force | Out-Null
        Set-ItemProperty -Path $reg -Name $k -Value 1 -Type DWord
        $i = 1
        foreach ($t in $targets) { Set-ItemProperty -Path "$reg\$k" -Name ([string]$i) -Value $t -Type String; $i++ }
    }
    Set-ItemProperty -Path $reg -Name 'ConcatenateDefaults_AllowFresh' -Value 1 -Type DWord
    Set-ItemProperty -Path $reg -Name 'ConcatenateDefaults_AllowFreshNTLMOnly' -Value 1 -Type DWord
    foreach ($ip in @($Node1IP, $Node2IP)) {
        Invoke-Command -ComputerName $ip -Credential $DomainCred -ScriptBlock {
            Enable-WSManCredSSP -Role Server -Force | Out-Null
        }
    }
}

# Host name of the node at this IP address (used to match cluster node names).
function Get-NodeHostName([string]$IP) {
    [string](Invoke-Command -ComputerName $IP -Credential $DomainCred -ScriptBlock { $env:COMPUTERNAME })
}

# Mount path of the first Cluster Shared Volume, as the cluster reports it.
function Get-CSVPath {
    Invoke-ClusterCmd {
        # Indexing, not Select-Object -First 1: stopping the pipeline makes this cmdlet throw.
        @(Get-ClusterSharedVolume)[0].SharedVolumeInfo.FriendlyVolumeName
    }
}

function Write-Phase {
    param([int]$Number, [string]$Title)
    Write-Host ""
    Write-Host ("=" * 60) -ForegroundColor Cyan
    Write-Host "  Phase $Number - $Title" -ForegroundColor Cyan
    Write-Host ("=" * 60) -ForegroundColor Cyan
    Write-Host ""
}

function Write-Step {
    param([string]$Message)
    Write-Host "  >> $Message" -ForegroundColor Yellow
}

function Write-OK {
    param([string]$Message)
    Write-Host "  [OK] $Message" -ForegroundColor Green
}

function Write-Fail {
    param([string]$Message)
    Write-Host "  [FAIL] $Message" -ForegroundColor Red
}

function Wait-ForWinRM {
    param(
        [string]$ComputerName,
        [PSCredential]$Credential,
        [int]$TimeoutSeconds = 600,
        [int]$IntervalSeconds = 15
    )

    Write-Step "Waiting for WinRM on $ComputerName (timeout: ${TimeoutSeconds}s)..."
    $sw = [System.Diagnostics.Stopwatch]::StartNew()

    while ($sw.Elapsed.TotalSeconds -lt $TimeoutSeconds) {
        try {
            # Try Negotiate first (works with domain creds / Kerberos), fall back to Basic
            try {
                $session = New-PSSession -ComputerName $ComputerName -Credential $Credential -ErrorAction Stop
            }
            catch {
                $session = New-PSSession -ComputerName $ComputerName -Credential $Credential -Authentication Basic -ErrorAction Stop
            }
            Remove-PSSession $session
            Write-OK "WinRM reachable on $ComputerName"
            return $true
        }
        catch {
            $elapsed = [int]$sw.Elapsed.TotalSeconds
            Write-Host "    Waiting... (${elapsed}s elapsed)" -ForegroundColor Gray
            Start-Sleep -Seconds $IntervalSeconds
        }
    }

    throw "Timed out waiting for WinRM on $ComputerName after ${TimeoutSeconds}s"
}

###############################################################################
# Phase 1 - Prerequisites Check
###############################################################################
function Invoke-Phase1 {
    Write-Phase 1 "Prerequisites Check"

    # Test WinRM to both nodes (use Basic auth for pre-domain local accounts)
    Write-Step "Testing WinRM connectivity to $Node1IP ($Node1Name)..."
    try {
        $s = New-PSSession -ComputerName $Node1IP -Credential $LocalCred -Authentication Basic -ErrorAction Stop
        Remove-PSSession $s
        Write-OK "WinRM OK: $Node1IP"
    }
    catch {
        throw "Cannot reach $Node1IP via WinRM. Ensure WinRM is enabled. Error: $_"
    }

    Write-Step "Testing WinRM connectivity to $Node2IP ($Node2Name)..."
    try {
        $s = New-PSSession -ComputerName $Node2IP -Credential $LocalCred -Authentication Basic -ErrorAction Stop
        Remove-PSSession $s
        Write-OK "WinRM OK: $Node2IP"
    }
    catch {
        throw "Cannot reach $Node2IP via WinRM. Ensure WinRM is enabled. Error: $_"
    }

    # Ping tests
    Write-Step "Testing network connectivity (ping)..."
    $targets = @(
        @{ Name = "DC -> Node1"; Target = $Node1IP },
        @{ Name = "DC -> Node2"; Target = $Node2IP }
    )
    foreach ($t in $targets) {
        if (Test-Connection -ComputerName $t.Target -Count 2 -Quiet) {
            Write-OK "$($t.Name) ($($t.Target)): reachable"
        }
        else {
            throw "$($t.Name) ($($t.Target)): UNREACHABLE"
        }
    }

    # Cross-node ping via WinRM
    Write-Step "Testing Node1 -> Node2 connectivity..."
    $crossPing = Invoke-Command -ComputerName $Node1IP -Credential $LocalCred -Authentication Basic -ScriptBlock {
        Test-Connection -ComputerName $using:Node2IP -Count 2 -Quiet
    }
    if ($crossPing) {
        Write-OK "Node1 -> Node2: reachable"
    }
    else {
        throw "Node1 cannot reach Node2 at $Node2IP"
    }

    Write-Step "Testing Node2 -> Node1 connectivity..."
    $crossPing2 = Invoke-Command -ComputerName $Node2IP -Credential $LocalCred -Authentication Basic -ScriptBlock {
        Test-Connection -ComputerName $using:Node1IP -Count 2 -Quiet
    }
    if ($crossPing2) {
        Write-OK "Node2 -> Node1: reachable"
    }
    else {
        throw "Node2 cannot reach Node1 at $Node1IP"
    }

    Write-OK "All prerequisites passed"
}

###############################################################################
# Phase 2 - Active Directory Setup
###############################################################################
function Invoke-Phase2 {
    Write-Phase 2 "Active Directory Setup"

    # Install AD DS and DNS roles on this DC
    Write-Step "Installing AD-Domain-Services and DNS roles..."
    $features = Install-WindowsFeature -Name AD-Domain-Services, DNS -IncludeManagementTools
    if ($features.Success) {
        Write-OK "AD DS and DNS roles installed"
    }
    else {
        throw "Failed to install AD DS / DNS roles"
    }

    # Promote to domain controller
    Write-Step "Promoting to domain controller for forest: $DomainName"
    $safeModePassword = $SecurePassword

    Import-Module ADDSDeployment
    Install-ADDSForest `
        -DomainName $DomainName `
        -DomainNetbiosName $NetBIOSName `
        -SafeModeAdministratorPassword $safeModePassword `
        -InstallDns:$true `
        -CreateDnsDelegation:$false `
        -DatabasePath "C:\Windows\NTDS" `
        -LogPath "C:\Windows\NTDS" `
        -SysvolPath "C:\Windows\SYSVOL" `
        -NoRebootOnCompletion:$true `
        -Force:$true

    Write-OK "AD forest created: $DomainName"

    # Reboot and wait for AD to come up
    Write-Step "Rebooting DC to complete AD promotion..."
    Restart-Computer -Force
    Start-Sleep -Seconds 10

    # The script will terminate here due to reboot. When resumed, Phase 2
    # completion is detected by checking if AD is operational.
    # In practice, the user re-runs the script or this is handled by the
    # wait-and-resume logic below.
}

function Wait-ForADOperational {
    Write-Step "Waiting for Active Directory to become operational..."
    $timeout = 300
    $sw = [System.Diagnostics.Stopwatch]::StartNew()

    while ($sw.Elapsed.TotalSeconds -lt $timeout) {
        try {
            Get-ADDomainController -ErrorAction Stop | Out-Null
            Write-OK "Active Directory is operational"
            return
        }
        catch {
            Write-Host "    AD not ready yet... ($([int]$sw.Elapsed.TotalSeconds)s)" -ForegroundColor Gray
            Start-Sleep -Seconds 10
        }
    }

    throw "Timed out waiting for AD to become operational"
}

function Invoke-Phase2-PostReboot {
    Write-Phase 2 "Active Directory Setup (post-reboot)"

    Wait-ForADOperational

    # Create clusteradmin domain account
    Write-Step "Creating domain admin account: clusteradmin"
    try {
        Get-ADUser -Identity "clusteradmin" -ErrorAction Stop | Out-Null
        Write-OK "clusteradmin already exists"
    }
    catch {
        New-ADUser -Name "clusteradmin" `
            -SamAccountName "clusteradmin" `
            -UserPrincipalName "clusteradmin@$DomainName" `
            -AccountPassword $SecurePassword `
            -Enabled $true `
            -PasswordNeverExpires $true `
            -ChangePasswordAtLogon $false

        Add-ADGroupMember -Identity "Domain Admins" -Members "clusteradmin"
        Add-ADGroupMember -Identity "Enterprise Admins" -Members "clusteradmin"
        Write-OK "clusteradmin created and added to Domain Admins / Enterprise Admins"
    }

    $script:DomainAdminCred = New-Object System.Management.Automation.PSCredential(
        "$NetBIOSName\clusteradmin", $SecurePassword)
}

###############################################################################
# Phase 3 - Join Nodes to Domain
###############################################################################
function Invoke-Phase3 {
    Write-Phase 3 "Join Nodes to Domain"

    foreach ($node in @(@{IP=$Node1IP; Name=$Node1Name}, @{IP=$Node2IP; Name=$Node2Name})) {
        $ip   = $node.IP
        $name = $node.Name

        Write-Step "Configuring DNS on $name ($ip) to point to DC ($DCIP)..."
        Invoke-Command -ComputerName $ip -Credential $LocalCred -Authentication Basic -ScriptBlock {
            $adapter = Get-NetAdapter | Where-Object { $_.Status -eq 'Up' } | Select-Object -First 1
            Set-DnsClientServerAddress -InterfaceIndex $adapter.ifIndex -ServerAddresses $using:DCIP
        }
        Write-OK "DNS set to $DCIP on $name"

        # Check if already domain-joined before attempting join
        $currentDomain = Invoke-Command -ComputerName $ip -Credential $LocalCred -Authentication Basic -ScriptBlock {
            (Get-WmiObject Win32_ComputerSystem).Domain
        }
        if ($currentDomain -eq $DomainName) {
            Write-OK "$name already joined to $DomainName — skipping"
            continue
        }

        Write-Step "Joining $name to domain $DomainName..."
        # Build credential on remote side to avoid serialization issues with Basic auth
        $domUser = "$NetBIOSName\Administrator"
        $domPass = $AdminPassword
        Invoke-Command -ComputerName $ip -Credential $LocalCred -Authentication Basic -ScriptBlock {
            $pw = ConvertTo-SecureString $using:domPass -AsPlainText -Force
            $cred = New-Object System.Management.Automation.PSCredential($using:domUser, $pw)
            Add-Computer -DomainName $using:DomainName `
                -Credential $cred `
                -Restart -Force
        }
        Write-OK "$name domain join initiated (rebooting)"
    }

    # Wait for both nodes to come back with domain credentials
    Start-Sleep -Seconds 60
    Wait-ForWinRM -ComputerName $Node1IP -Credential $DomainCred -TimeoutSeconds 600
    Wait-ForWinRM -ComputerName $Node2IP -Credential $DomainCred -TimeoutSeconds 600

    # Verify domain membership (retry — domain auth may take a moment)
    foreach ($node in @(@{IP=$Node1IP; Name=$Node1Name}, @{IP=$Node2IP; Name=$Node2Name})) {
        $domain = $null
        for ($attempt = 1; $attempt -le 6; $attempt++) {
            try {
                $domain = Invoke-Command -ComputerName $node.IP -Credential $DomainCred -ScriptBlock {
                    (Get-WmiObject Win32_ComputerSystem).Domain
                } -ErrorAction Stop
                break
            }
            catch {
                Write-Host "    Retry $attempt/6 for $($node.Name): $_" -ForegroundColor Gray
                Start-Sleep -Seconds 15
            }
        }
        if ($domain -eq $DomainName) {
            Write-OK "$($node.Name) joined domain: $domain"
        }
        else {
            throw "$($node.Name) domain join failed. Current domain: $domain"
        }
    }
}

###############################################################################
# Phase 4 - Hyper-V & Failover Clustering Features
###############################################################################
function Invoke-Phase4 {
    Write-Phase 4 "Install Hyper-V & Failover Clustering Features"

    $featureList = @(
        "Hyper-V",
        "Failover-Clustering",
        "RSAT-Clustering",
        "RSAT-Clustering-Mgmt",
        "RSAT-Clustering-PowerShell",
        "Data-Center-Bridging",
        "FS-FileServer"
    )

    $rebootNeeded = $false
    foreach ($node in @(@{IP=$Node1IP; Name=$Node1Name}, @{IP=$Node2IP; Name=$Node2Name})) {
        Write-Step "Installing features on $($node.Name) ($($node.IP))..."

        $result = Invoke-Command -ComputerName $node.IP -Credential $DomainCred -ScriptBlock {
            Install-WindowsFeature -Name $using:featureList -IncludeManagementTools -Restart
        }

        if ($result.Success) {
            Write-OK "Features installed on $($node.Name) (RestartNeeded: $($result.RestartNeeded))"
            if ($result.RestartNeeded -ne 'No') {
                $rebootNeeded = $true
            }
        }
        else {
            throw "Feature installation failed on $($node.Name)"
        }
    }

    if ($rebootNeeded) {
        Write-Step "Rebooting nodes for feature installation..."
        foreach ($ip in @($Node1IP, $Node2IP)) {
            try {
                Invoke-Command -ComputerName $ip -Credential $DomainCred -ScriptBlock {
                    Restart-Computer -Force
                } -ErrorAction SilentlyContinue
            }
            catch {
                # Expected — connection drops during restart
            }
        }

        Start-Sleep -Seconds 30
        Wait-ForWinRM -ComputerName $Node1IP -Credential $DomainCred -TimeoutSeconds 600
        Wait-ForWinRM -ComputerName $Node2IP -Credential $DomainCred -TimeoutSeconds 600
    }

    # IBM's stock image ships the "File and Printer Sharing" firewall group off. With it off, a
    # shared-nothing live migration to the host fails with "The network path was not found"
    # (IMP-3). Turn it on for every Hyper-V host.
    foreach ($node in @(@{IP=$Node1IP; Name=$Node1Name}, @{IP=$Node2IP; Name=$Node2Name})) {
        Invoke-Command -ComputerName $node.IP -Credential $DomainCred -ScriptBlock {
            Enable-NetFirewallRule -DisplayGroup 'File and Printer Sharing'
        }
        Write-OK "Firewall group 'File and Printer Sharing' enabled on $($node.Name)"
    }

    # Verify Hyper-V is installed
    foreach ($node in @(@{IP=$Node1IP; Name=$Node1Name}, @{IP=$Node2IP; Name=$Node2Name})) {
        $hv = Invoke-Command -ComputerName $node.IP -Credential $DomainCred -ScriptBlock {
            (Get-WindowsFeature Hyper-V).Installed
        }
        if ($hv) {
            Write-OK "Hyper-V verified on $($node.Name)"
        }
        else {
            throw "Hyper-V not installed on $($node.Name)"
        }
    }
}

###############################################################################
# Phase 5 - Cluster Validation & Creation
###############################################################################
function Invoke-Phase5 {
    Write-Phase 5 "Cluster Validation & Creation"

    # Ensure RSAT Clustering tools are installed on DC
    if (-not (Get-Command Test-Cluster -ErrorAction SilentlyContinue)) {
        Write-Step "Installing RSAT-Clustering PowerShell tools on DC..."
        Install-WindowsFeature -Name RSAT-Clustering-PowerShell, RSAT-Clustering-Mgmt -IncludeAllSubFeature | Out-Null
        Write-OK "RSAT-Clustering tools installed"
    }

    # Resolve node FQDNs
    $Node1FQDN = Invoke-Command -ComputerName $Node1IP -Credential $DomainCred -ScriptBlock {
        "$env:COMPUTERNAME.$((Get-WmiObject Win32_ComputerSystem).Domain)"
    }
    $Node2FQDN = Invoke-Command -ComputerName $Node2IP -Credential $DomainCred -ScriptBlock {
        "$env:COMPUTERNAME.$((Get-WmiObject Win32_ComputerSystem).Domain)"
    }
    Write-OK "Node1 FQDN: $Node1FQDN"
    Write-OK "Node2 FQDN: $Node2FQDN"

    # Run cluster validation (skip storage — S2D handles it)
    Write-Step "Running cluster validation (skipping storage tests)..."
    $validation = Test-Cluster -Node $Node1FQDN, $Node2FQDN -Include "Inventory","Network","System Configuration" -WarningAction SilentlyContinue
    Write-OK "Cluster validation complete (report: $($validation.FullName))"

    # Create the cluster
    Write-Step "Creating cluster: $ClusterName (IP: $ClusterIP)..."
    New-Cluster -Name $ClusterName `
        -Node $Node1FQDN, $Node2FQDN `
        -StaticAddress $ClusterIP `
        -NoStorage `
        -Force

    Start-Sleep -Seconds 30

    # Verify cluster is online via a node (Get-Cluster from DC fails without CredSSP)
    $cluster = $null
    for ($attempt = 1; $attempt -le 8; $attempt++) {
        try {
            $cluster = Invoke-Command -ComputerName $Node1IP -Credential $DomainCred -ScriptBlock {
                Get-Cluster -ErrorAction Stop
            }
            break
        }
        catch {
            Write-Host "    Waiting for cluster registration... ($attempt/8)" -ForegroundColor Gray
            Start-Sleep -Seconds 15
        }
    }
    if ($cluster) {
        Write-OK "Cluster '$ClusterName' created"
    }
    else {
        throw "Cluster creation failed — could not connect to cluster"
    }

    $nodes = Invoke-ClusterCmd { Get-ClusterNode }
    foreach ($n in $nodes) {
        if ($n.State -eq 'Up') {
            Write-OK "Node $($n.Name): Up"
        }
        else {
            Write-Fail "Node $($n.Name): $($n.State)"
        }
    }
}

###############################################################################
# Phase 6 - File Share Witness
###############################################################################
function Initialize-WitnessHost {
    # Join the witness VSI to the domain so that the cluster's computer account can be
    # granted access on it. Skipped when it is already a member.
    $domain = $null
    try {
        $domain = Invoke-Command -ComputerName $WitnessIP -Credential $DomainCred -ErrorAction Stop -ScriptBlock {
            (Get-CimInstance Win32_ComputerSystem).Domain
        }
    }
    catch {}
    if ($domain -eq $DomainName) {
        Write-OK "Witness host $WitnessIP is already in $DomainName"
        return
    }
    Write-Step "Joining the witness host $WitnessIP to $DomainName..."
    Invoke-Command -ComputerName $WitnessIP -Credential $LocalCred -Authentication Basic -ScriptBlock {
        param($dc, $domainName, $user, $pw)
        $adapter = Get-NetAdapter | Where-Object { $_.Status -eq 'Up' } | Select-Object -First 1
        Set-DnsClientServerAddress -InterfaceIndex $adapter.ifIndex -ServerAddresses $dc
        $cred = New-Object System.Management.Automation.PSCredential($user, (ConvertTo-SecureString $pw -AsPlainText -Force))
        Add-Computer -DomainName $domainName -Credential $cred -Restart -Force
    } -ArgumentList @($DCIP, $DomainName, "$NetBIOSName\Administrator", $AdminPassword)
    Start-Sleep -Seconds 30
    Wait-ForWinRM -ComputerName $WitnessIP -Credential $DomainCred -TimeoutSeconds 900
}

function Invoke-Phase6 {
    Write-Phase 6 "File Share Witness"

    $witnessPath  = "C:\ClusterWitness\$ClusterName"
    $shareName    = "$ClusterName$"
    $witnessHost  = if ($WitnessIP) { $WitnessIP } else { $DCIP }
    $shareUNC     = "\\$witnessHost\$shareName"
    $access       = @(Get-WitnessAccess -NetBIOSName $NetBIOSName -ClusterName $ClusterName)

    if ($WitnessIP) { Initialize-WitnessHost }

    # Create the folder and the share on the witness host. Only the cluster computer account and
    # Administrators have access, on the share and on the folder: no Everyone entry.
    Write-Step "Creating the witness folder and share $shareName on $witnessHost (access: $($access.Identity -join ', '))..."
    $createShare = {
        param($path, $name, $entries)
        if (-not (Test-Path $path)) { New-Item -Path $path -ItemType Directory -Force | Out-Null }
        if (-not (Get-SmbShare -Name $name -ErrorAction SilentlyContinue)) {
            New-SmbShare -Name $name -Path $path -FullAccess ($entries | ForEach-Object { $_.Identity }) `
                -Description 'Cluster quorum file share witness' | Out-Null
        }
        $acl = Get-Acl $path
        $acl.SetAccessRuleProtection($true, $false)
        foreach ($r in @($acl.Access)) { $acl.RemoveAccessRule($r) | Out-Null }
        foreach ($e in $entries) {
            $acl.AddAccessRule((New-Object System.Security.AccessControl.FileSystemAccessRule(
                $e.Identity, $e.Rights, 'ContainerInherit,ObjectInherit', 'None', 'Allow')))
        }
        Set-Acl -Path $path -AclObject $acl
    }
    if ($WitnessIP) {
        Invoke-Command -ComputerName $WitnessIP -Credential $DomainCred -ScriptBlock $createShare `
            -ArgumentList @($witnessPath, $shareName, $access)
    }
    else {
        & $createShare $witnessPath $shareName $access
    }
    Write-OK "Share created: $shareUNC"

    # Configure cluster quorum
    Write-Step "Configuring cluster quorum with file share witness..."
    Invoke-ClusterCmd -ScriptBlock {
        param($unc)
        Set-ClusterQuorum -FileShareWitness $unc
    } -ArgumentList @($shareUNC)

    # Verify quorum
    $quorum = Invoke-ClusterCmd { Get-ClusterQuorum }
    Write-OK "Quorum type: $($quorum.QuorumType)"
    Write-OK "Witness: $($quorum.QuorumResource.Name)"
}

###############################################################################
# Phase 7 - Enable Storage Spaces Direct (Bare Metal NVMe)
###############################################################################
function Invoke-Phase7 {
    Write-Phase 7 "Enable Storage Spaces Direct (NVMe)"

    # Verify both nodes are Datacenter edition (required for S2D)
    Write-Step "Verifying Windows Server Datacenter edition on both nodes..."
    foreach ($node in @(@{IP=$Node1IP; Name=$Node1Name}, @{IP=$Node2IP; Name=$Node2Name})) {
        $edition = Invoke-Command -ComputerName $node.IP -Credential $DomainCred -ScriptBlock {
            (Get-WindowsEdition -Online).Edition
        }
        if ($edition -notmatch "Datacenter") {
            throw "S2D requires Windows Server Datacenter edition. $($node.Name) is '$edition'. Use IBM's stock Datacenter image (see provision.sh)."
        }
        Write-OK "$($node.Name) edition: $edition"
    }

    # Drive gate: every data drive must report NVMe, be poolable and healthy, and no
    # Intel VMD controller may be present. Behind VMD, S2D cannot create volumes.
    Write-Step "Running the S2D drive gate on both nodes..."
    $gateCode = Get-Content -Raw -Path (Join-Path $PSScriptRoot 'S2DDriveGate.ps1')
    $gateFailed = $false
    foreach ($node in @(@{IP=$Node1IP; Name=$Node1Name}, @{IP=$Node2IP; Name=$Node2Name})) {
        $failures = @(Invoke-Command -ComputerName $node.IP -Credential $DomainCred -ScriptBlock {
            param($code)
            . ([scriptblock]::Create($code))
            $in = Get-S2DDriveGateInput
            Get-S2DDriveGateFailures -Disks $in.Disks -VmdControllers $in.VmdControllers
        } -ArgumentList $gateCode)
        if ($failures.Count -gt 0) {
            $failures | ForEach-Object { Write-Fail "$($node.Name): $_" }
            $gateFailed = $true
        }
        else {
            Write-OK "$($node.Name): drive gate passed"
        }
    }
    if ($gateFailed) { throw 'Drive gate failed. S2D was not enabled.' }

    # Nodes in different subnets (one per zone) get one automatic site each. With more than
    # one site, S2D expects a stretched cluster and refuses unless Storage Replica is installed.
    # Put both nodes in a single fault domain so S2D builds a normal two-node pool.
    Write-Step "Removing automatic cluster sites (one site per subnet)..."
    Invoke-ClusterCmd {
        (Get-Cluster).AutoAssignNodeSite = 0
        Get-ClusterFaultDomain -Type Node | ForEach-Object { Set-ClusterFaultDomain -Name $_.Name -Parent "" }
        Get-ClusterFaultDomain -Type Site | ForEach-Object { Remove-ClusterFaultDomain -Name $_.Name -Confirm:$false }
    }
    $sites = @(Invoke-ClusterCmd { Get-ClusterFaultDomain -Type Site })
    if ($sites.Count -gt 0) { throw "Cluster still has $($sites.Count) site(s); S2D would need Storage Replica." }
    Write-OK "No cluster sites; both nodes are in one fault domain"

    # Enable S2D with no workarounds: no bus type override, no forced cache setting,
    # no skipped eligibility checks. On all-NVMe nodes S2D turns the cache off itself.
    # On bx3d the storage bus driver does not claim the data drives until each node has
    # rebooted once with S2D enabled (BM-TEST-JOURNAL Test 20). Until then the enable
    # call waits for a pool that never forms. So run it as a job, give it 15 minutes,
    # and if there is still no pool, reboot the nodes one at a time; the cluster Health
    # service then builds the pool by itself.
    Write-Step "Enabling Storage Spaces Direct (waits up to 15 minutes)..."
    $enableJob = Invoke-Command -ComputerName $Node1IP -Credential $DomainCred -Authentication Credssp -AsJob -ScriptBlock {
        Enable-ClusterStorageSpacesDirect -Confirm:$false
    }
    Wait-Job $enableJob -Timeout 900 | Out-Null
    $poolNow = Invoke-ClusterCmd { Get-StoragePool -IsPrimordial $false -ErrorAction SilentlyContinue }
    if ($poolNow) {
        Receive-Job $enableJob -ErrorAction Continue | Out-Null
        Write-OK "S2D enabled and the pool exists"
    }
    else {
        Stop-Job $enableJob
        Write-Step "No pool yet: the data drives are not claimed. Rebooting each node once..."
        foreach ($node in @(@{IP=$Node2IP; Name=$Node2Name; Other=$Node1IP}, @{IP=$Node1IP; Name=$Node1Name; Other=$Node2IP})) {
            $hostName = Get-NodeHostName $node.IP
            Restart-Computer -ComputerName $node.IP -Credential $DomainCred -Force -Wait -For PowerShell -Timeout 1800 -Delay 15
            $sw = [System.Diagnostics.Stopwatch]::StartNew()
            do {
                Start-Sleep -Seconds 15
                $state = [string](Invoke-ClusterCmd -OnNode $node.Other -ScriptBlock {
                    param($n) (Get-ClusterNode -Name $n).State
                } -ArgumentList @($hostName))
            } while ($state -ne 'Up' -and $sw.Elapsed.TotalMinutes -lt 15)
            if ($state -ne 'Up') { throw "$($node.Name) did not rejoin the cluster after the reboot (state: $state)" }
            Write-OK "$($node.Name) rebooted and rejoined the cluster"
        }
    }

    # Wait for pool to become healthy
    Write-Step "Waiting for S2D storage pool to report healthy..."
    $timeout = 900
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $pool = $null

    while ($sw.Elapsed.TotalSeconds -lt $timeout) {
        $pool = Invoke-ClusterCmd {
            Get-StoragePool | Where-Object {
                $_.FriendlyName -ne "Primordial" -and $_.IsPrimordial -eq $false
            } | Select-Object -First 1
        }

        if ($pool -and $pool.HealthStatus -eq "Healthy") {
            break
        }
        Start-Sleep -Seconds 5
    }

    if (-not $pool) {
        throw "S2D storage pool was not created"
    }

    Write-OK "Pool: $($pool.FriendlyName) — $($pool.HealthStatus)"

    # Report capacity
    $poolName = $pool.FriendlyName
    $rawBytes = Invoke-ClusterCmd -ScriptBlock {
        param($pName)
        (Get-StoragePool -FriendlyName $pName | Get-PhysicalDisk | Measure-Object -Property Size -Sum).Sum
    } -ArgumentList @($poolName)
    $rawTB       = [math]::Round($rawBytes / 1TB, 2)
    $usableTB    = [math]::Round($rawTB * (Get-ResiliencyEfficiency -Resiliency $VolumeResiliency), 2)

    Write-OK "Raw capacity:    $rawTB TB"
    Write-OK "Usable ($VolumeResiliency): $usableTB TB"

    # Report disk health
    $diskInfo = Invoke-ClusterCmd -ScriptBlock {
        param($pName)
        $disks = Get-StoragePool -FriendlyName $pName | Get-PhysicalDisk
        @{
            Count        = $disks.Count
            HealthyCount = ($disks | Where-Object { $_.HealthStatus -eq 'Healthy' }).Count
            BusTypes     = ($disks | Group-Object -Property BusType | ForEach-Object { "$($_.Name): $($_.Count)" }) -join ', '
        }
    } -ArgumentList @($poolName)
    Write-OK "Physical disks: $($diskInfo.Count) total, $($diskInfo.HealthyCount) healthy"
    Write-OK "Bus types: $($diskInfo.BusTypes)"

    # Store for report
    $script:TestResults.S2DPoolHealthy = ($pool.HealthStatus -eq "Healthy")
    $script:TestResults.S2DPoolName    = $pool.FriendlyName
    $script:TestResults.RawCapacityTB  = $rawTB
    $script:TestResults.UsableCapacityTB = $usableTB
}

###############################################################################
# Phase 8 - Create Cluster Shared Volume
###############################################################################
function Invoke-Phase8 {
    Write-Phase 8 "Create Cluster Shared Volume"

    # Use New-Volume which handles: virtual disk creation → partition → format → CSV
    # in a single operation. This is the recommended approach for S2D.
    $poolName = Invoke-ClusterCmd {
        $p = Get-StoragePool | Where-Object {
            $_.FriendlyName -ne "Primordial" -and $_.IsPrimordial -eq $false
        } | Select-Object -First 1
        $p.FriendlyName
    }

    # Nested resiliency needs the tiers NestedMirrorOnSSD and NestedParityOnSSD. Windows
    # Server 2025 ships them; create them if a build does not (Microsoft's Plan volumes).
    if ($VolumeResiliency -ne 'TwoWayMirror') {
        Invoke-ClusterCmd -ScriptBlock {
            param($pName, $both)
            if (-not (Get-StorageTier -FriendlyName NestedMirrorOnSSD -ErrorAction SilentlyContinue)) {
                New-StorageTier -StoragePoolFriendlyName $pName -FriendlyName NestedMirrorOnSSD `
                    -ResiliencySettingName Mirror -MediaType SSD -NumberOfDataCopies 4 | Out-Null
            }
            if ($both -and -not (Get-StorageTier -FriendlyName NestedParityOnSSD -ErrorAction SilentlyContinue)) {
                New-StorageTier -StoragePoolFriendlyName $pName -FriendlyName NestedParityOnSSD `
                    -ResiliencySettingName Parity -MediaType SSD -NumberOfDataCopies 2 -PhysicalDiskRedundancy 1 `
                    -NumberOfGroups 1 -FaultDomainAwareness StorageScaleUnit -ColumnIsolation PhysicalDisk | Out-Null
            }
        } -ArgumentList @($poolName, ($VolumeResiliency -eq 'NestedMirrorAcceleratedParity'))
    }

    Write-Step "Creating ${CSVSizeGB} GB volume $VolumeName ($VolumeResiliency) with CSVFS_ReFS..."
    $volumeParams = Get-NewVolumeParameters -Resiliency $VolumeResiliency -SizeGB $CSVSizeGB `
        -PoolName $poolName -FriendlyName $VolumeName
    Invoke-ClusterCmd -ScriptBlock {
        param($params)
        New-Volume @params
    } -ArgumentList @($volumeParams)
    Write-OK "Volume created and added as CSV"

    Start-Sleep -Seconds 10

    # Verify CSV path on both nodes. Server 2025 names the mount folder after the volume
    # (C:\ClusterStorage\S2D-CSV), so read the path from the cluster rather than assume Volume1.
    Write-Step "Verifying CSV accessibility..."
    $csvPath = Get-CSVPath
    $csvReachable = $true
    foreach ($node in @(@{IP=$Node1IP; Name=$Node1Name}, @{IP=$Node2IP; Name=$Node2Name})) {
        $csvExists = Invoke-Command -ComputerName $node.IP -Credential $DomainCred -ScriptBlock {
            param($p) Test-Path $p
        } -ArgumentList $csvPath
        if ($csvExists) {
            Write-OK "CSV accessible on $($node.Name) at $csvPath"
        }
        else {
            Write-Fail "CSV NOT accessible on $($node.Name) at $csvPath"
            $csvReachable = $false
        }
    }

    # Store for report
    $csv = Invoke-ClusterCmd { @(Get-ClusterSharedVolume)[0] }
    if ($csv) {
        $csvInfo = Invoke-ClusterCmd -ScriptBlock {
            param($csvName)
            Get-ClusterSharedVolume -Name $csvName |
                Select-Object -ExpandProperty SharedVolumeInfo |
                Select-Object -ExpandProperty Partition
        } -ArgumentList @($csv.Name)
        $script:TestResults.CSVOK = $csvReachable
        $script:TestResults.CSVSizeActualGB = [math]::Round($csvInfo.Size / 1GB, 0)
    }
}

###############################################################################
# Phase 8b - Host network: external switch, jumbo frames
# Creating the switch moves each node's address to a new virtual adapter, and setting jumbo
# frames resets that adapter, so each node loses its network for several seconds. Both steps
# run as scheduled tasks under SYSTEM so that the dropped session cannot stop them.
###############################################################################
function Invoke-NodeTask {
    param([string]$IP, [string]$TaskName, [string]$Body, [string]$LogPath)
    Invoke-Command -ComputerName $IP -Credential $DomainCred -ScriptBlock {
        param($name, $body, $log)
        $file = "C:\Windows\Temp\$name.ps1"
        Set-Content -Path $file -Value $body
        Remove-Item -Path $log -ErrorAction SilentlyContinue
        $a = New-ScheduledTaskAction -Execute powershell.exe -Argument "-NoProfile -ExecutionPolicy Bypass -File $file"
        Register-ScheduledTask -TaskName $name -Action $a -User SYSTEM -RunLevel Highest -Force | Out-Null
        Start-ScheduledTask -TaskName $name
    } -ArgumentList @($TaskName, $Body, $LogPath)
    # The session may drop here while the adapter moves; wait for the node and for the log to end.
    Start-Sleep -Seconds 45
    Wait-ForWinRM -ComputerName $IP -Credential $DomainCred -TimeoutSeconds 600 | Out-Null
    $log = $null
    for ($i = 0; $i -lt 20; $i++) {
        $log = Invoke-Command -ComputerName $IP -Credential $DomainCred -ScriptBlock {
            param($path) if (Test-Path $path) { Get-Content -Raw $path }
        } -ArgumentList @($LogPath)
        if ($log -match 'Transcript stopped') { break }
        Start-Sleep -Seconds 10
    }
    Invoke-Command -ComputerName $IP -Credential $DomainCred -ScriptBlock {
        param($name) Unregister-ScheduledTask -TaskName $name -Confirm:$false
    } -ArgumentList @($TaskName)
    $log
}

function Invoke-Phase8b {
    Write-Phase 8 "Host network: external switch and jumbo frames (step 8b)"

    foreach ($node in @(@{IP=$Node1IP; Name=$Node1Name}, @{IP=$Node2IP; Name=$Node2Name})) {
        $exists = Invoke-Command -ComputerName $node.IP -Credential $DomainCred -ScriptBlock {
            param($n) [bool](Get-VMSwitch -Name $n -ErrorAction SilentlyContinue)
        } -ArgumentList @($SwitchName)
        if ($exists) {
            Write-OK "Switch $SwitchName already exists on $($node.Name)"
        }
        else {
            Write-Step "Creating $SwitchName on $($node.Name) (the node loses its network for about 10 seconds)..."
            $body = Get-VSwitchTaskBody -SwitchName $SwitchName -AdapterName 'Ethernet' -LogPath 'C:\Windows\Temp\vswitch.log'
            $log = Invoke-NodeTask -IP $node.IP -TaskName MakeVSwitch -Body $body -LogPath 'C:\Windows\Temp\vswitch.log'
            Write-Host $log
        }
    }

    # The switch change left the core cluster group failed and the live migration network list
    # empty, so the first live migration failed. Start the group and set the list again.
    Write-Step "Restoring the core cluster group and the live migration network list..."
    Invoke-ClusterCmd -ScriptBlock {
        param($orderValue)
        Start-ClusterGroup -Name 'Cluster Group' | Out-Null
        Get-ClusterResourceType -Name 'Virtual Machine' | Set-ClusterParameter -Name MigrationNetworkOrder -Value $orderValue
    } -ArgumentList @((Get-MigrationNetworkOrder -Networks @(Invoke-ClusterCmd { Get-ClusterNetwork } | Select-Object Name, Id)))
    $group = Invoke-ClusterCmd { Get-ClusterGroup -Name 'Cluster Group' }
    if ([string]$group.State -ne 'Online') { throw "Cluster Group is $($group.State) after the switch change" }
    Write-OK "Cluster Group is Online and MigrationNetworkOrder is set"

    foreach ($node in @(@{IP=$Node1IP; Name=$Node1Name}, @{IP=$Node2IP; Name=$Node2Name})) {
        $mtu = Invoke-Command -ComputerName $node.IP -Credential $DomainCred -ScriptBlock {
            param($n) (Get-NetIPInterface -AddressFamily IPv4 -InterfaceAlias "vEthernet ($n)").NlMtu
        } -ArgumentList @($SwitchName)
        if ($mtu -eq ($JumboPacket - 14)) {
            Write-OK "Jumbo frames already set on $($node.Name) (MTU $mtu)"
            continue
        }
        Write-Step "Setting jumbo packet $JumboPacket on $($node.Name)..."
        $body = Get-JumboTaskBody -SwitchName $SwitchName -JumboPacket $JumboPacket -LogPath 'C:\Windows\Temp\jumbo.log'
        Write-Host (Invoke-NodeTask -IP $node.IP -TaskName SetJumbo -Body $body -LogPath 'C:\Windows\Temp\jumbo.log')
    }

    # Jumbo frames reset the adapter too; check the group again, then check the path.
    Invoke-ClusterCmd { Get-ClusterGroup | Where-Object { $_.State -eq 'Failed' } | Start-ClusterGroup | Out-Null }
    Write-Step "Checking that a 8972-byte packet with the don't-fragment flag passes node 1 to node 2..."
    $ping = Invoke-Command -ComputerName $Node1IP -Credential $DomainCred -ScriptBlock {
        param($ip) ping.exe -n 2 -f -l 8972 $ip
    } -ArgumentList @($Node2IP)
    if (($ping -match 'Reply from') -and -not ($ping -match 'needs to be fragmented|timed out')) {
        Write-OK "9000-byte packets pass between the nodes"
    }
    else {
        Write-Fail "A 8972-byte packet did not pass between the nodes: $($ping -join ' ')"
    }
}

###############################################################################
# Phase 9 - Deploy Test VMs
###############################################################################
function Invoke-Phase9 {
    Write-Phase 9 "Deploy Test VMs"

    $vmPath = Get-CSVPath

    # Create TestVM-01 on Node1
    Write-Step "Creating TestVM-01 on $Node1Name..."
    Invoke-Command -ComputerName $Node1IP -Credential $DomainCred -ScriptBlock {
        $vmName = "TestVM-01"
        $path   = $using:vmPath

        if (Get-VM -Name $vmName -ErrorAction SilentlyContinue) {
            Write-Host "    $vmName already exists"
        }
        else {
            New-VM -Name $vmName `
                -MemoryStartupBytes 4GB `
                -Generation 2 `
                -NoVHD `
                -Path $path

            Set-VM -Name $vmName -ProcessorCount 2 -StaticMemory
            Write-Host "    $vmName created"
        }
    }
    Write-OK "TestVM-01 created on $Node1Name"

    # Create TestVM-02 on Node2
    Write-Step "Creating TestVM-02 on $Node2Name..."
    Invoke-Command -ComputerName $Node2IP -Credential $DomainCred -ScriptBlock {
        $vmName = "TestVM-02"
        $path   = $using:vmPath

        if (Get-VM -Name $vmName -ErrorAction SilentlyContinue) {
            Write-Host "    $vmName already exists"
        }
        else {
            New-VM -Name $vmName `
                -MemoryStartupBytes 4GB `
                -Generation 2 `
                -NoVHD `
                -Path $path

            Set-VM -Name $vmName -ProcessorCount 2 -StaticMemory
            Write-Host "    $vmName created"
        }
    }
    Write-OK "TestVM-02 created on $Node2Name"

    # Make VMs highly available
    Write-Step "Making VMs highly available..."
    Invoke-ClusterCmd -ScriptBlock {
        param($vm1, $vm2)
        Add-ClusterVirtualMachineRole -VMName $vm1
        Add-ClusterVirtualMachineRole -VMName $vm2
    } -ArgumentList @("TestVM-01", "TestVM-02")
    Write-OK "Both VMs registered as cluster roles"

    # Start VMs
    Write-Step "Starting test VMs..."
    Invoke-ClusterCmd -ScriptBlock {
        param($res1, $res2)
        Start-ClusterResource -Name $res1
        Start-ClusterResource -Name $res2
    } -ArgumentList @("Virtual Machine TestVM-01", "Virtual Machine TestVM-02")

    Start-Sleep -Seconds 10

    # Verify running state
    foreach ($vmName in @("TestVM-01", "TestVM-02")) {
        $vmGroup = Invoke-ClusterCmd -ScriptBlock {
            param($name)
            Get-ClusterGroup | Where-Object { $_.Name -like "*$name*" }
        } -ArgumentList @($vmName)

        # Also check via Get-VM across nodes
        $vmState = $null
        $vmOwner = $null
        foreach ($node in @($Node1IP, $Node2IP)) {
            $vm = Invoke-Command -ComputerName $node -Credential $DomainCred -ScriptBlock {
                Get-VM -Name $using:vmName -ErrorAction SilentlyContinue
            }
            if ($vm) {
                $vmState = $vm.State
                $vmOwner = $node
                break
            }
        }

        if ($vmState -eq "Running" -or $vmState -eq 2) {
            Write-OK "${vmName}: Running on $vmOwner"
        }
        else {
            Write-Fail "${vmName}: state = $vmState"
        }
    }

    # Store results for report
    $groups = Invoke-ClusterCmd {
        Get-ClusterGroup | Where-Object { $_.GroupType -eq 'VirtualMachine' }
    }
    foreach ($g in $groups) {
        if ($g.Name -match "TestVM-01") {
            $script:TestResults.VM01Running = ($g.State -eq 'Online')
            $script:TestResults.VM01Node    = $g.OwnerNode
        }
        if ($g.Name -match "TestVM-02") {
            $script:TestResults.VM02Running = ($g.State -eq 'Online')
            $script:TestResults.VM02Node    = $g.OwnerNode
        }
    }
}

###############################################################################
# Phase 10 - Live migration and node drain test
# Stopping the cluster service drains the node: its VMs are live-migrated, not failed
# over. This checks that VMs leave a node that goes away in a controlled way. An unplanned
# failover (node lost without warning) is tested by hand: tutorials chapter 22.
###############################################################################
function Invoke-Phase10 {
    Write-Phase 10 "Live Migration and Node Drain Test"

    # Identify where TestVM-01 is running
    Write-Step "Identifying current owner of TestVM-01..."
    $vm01Group = Invoke-ClusterCmd {
        Get-ClusterGroup | Where-Object { $_.Name -match "TestVM-01" }
    }
    $sourceNode = $vm01Group.OwnerNode
    Write-OK "TestVM-01 is on: $sourceNode"

    # Determine the other node
    $allNodes = Invoke-ClusterCmd { Get-ClusterNode }
    $targetNode = ($allNodes | Where-Object { $_.Name -ne $sourceNode }).Name
    Write-OK "Migration target: $targetNode"

    # Live migrate TestVM-01
    Write-Step "Live migrating TestVM-01 from $sourceNode to $targetNode..."
    Invoke-ClusterCmd -ScriptBlock {
        param($groupName, $tNode)
        Move-ClusterVirtualMachineRole -Name $groupName -Node $tNode -MigrationType Live
    } -ArgumentList @($vm01Group.Name, $targetNode)

    Start-Sleep -Seconds 10

    # Verify migration
    $vm01Group = Invoke-ClusterCmd {
        Get-ClusterGroup | Where-Object { $_.Name -match "TestVM-01" }
    }
    if ($vm01Group.OwnerNode -eq $targetNode -and $vm01Group.State -eq 'Online') {
        Write-OK "Live migration successful: TestVM-01 now on $targetNode (Online)"
        $script:TestResults.LiveMigrationOK = $true
        $script:TestResults.LiveMigrationTarget = $targetNode
    }
    else {
        Write-Fail "Live migration may have failed: owner=$($vm01Group.OwnerNode), state=$($vm01Group.State)"
        $script:TestResults.LiveMigrationTarget = $vm01Group.OwnerNode
    }

    # Simulate node failure on Node-02
    Write-Step "Draining node 2: stopping the cluster service on $Node2Name..."
    # Identify node 2 by its IP address; host names vary between builds.
    $node02ClusterName = Get-NodeHostName $Node2IP

    # Record what VMs were on Node-02 before failure
    $vmsOnNode02 = @(Invoke-ClusterCmd -ScriptBlock {
        param($n02Name)
        Get-ClusterGroup | Where-Object {
            $_.GroupType -eq 'VirtualMachine' -and $_.OwnerNode.Name -eq $n02Name
        }
    } -ArgumentList @($node02ClusterName))
    Write-OK "VMs on $node02ClusterName before failure: $($vmsOnNode02.Name -join ', ')"

    Invoke-Command -ComputerName $Node2IP -Credential $DomainCred -ScriptBlock {
        Stop-Service ClusSvc -Force
    }
    Write-OK "Cluster service stopped on $node02ClusterName"

    # Wait for failover
    Write-Step "Waiting 30 seconds for failover..."
    Start-Sleep -Seconds 30

    # Check that VMs that were on Node-02 have failed over to Node-01
    # Node-02 cluster service is down, so all cluster commands must target Node-01
    $node01ClusterName = (Invoke-ClusterCmd -OnNode $Node1IP -ScriptBlock {
        @(Get-ClusterNode | Where-Object { $_.State -eq 'Up' })[0]
    }).Name

    $failoverOK = $true
    if ($vmsOnNode02.Count -gt 0) {
        foreach ($vmGroup in $vmsOnNode02) {
            $current = Invoke-ClusterCmd -OnNode $Node1IP -ScriptBlock {
                param($gName)
                Get-ClusterGroup -Name $gName -ErrorAction SilentlyContinue
            } -ArgumentList @($vmGroup.Name)
            if ($current -and $current.OwnerNode -eq $node01ClusterName -and $current.State -eq 'Online') {
                Write-OK "$($vmGroup.Name) failed over to $node01ClusterName (Online)"
            }
            else {
                Write-Fail "$($vmGroup.Name) failover issue: owner=$($current.OwnerNode) state=$($current.State)"
                $failoverOK = $false
            }
        }
    }
    else {
        # Nothing was on node 2, so failover was not tested; do not report it as passed.
        Write-Fail "No VMs were on $node02ClusterName, so failover was not tested"
        $failoverOK = $false
    }

    $script:TestResults.HAFailoverOK = $failoverOK

    # Restart cluster service on Node-02
    Write-Step "Restarting cluster service on $node02ClusterName..."
    Invoke-Command -ComputerName $Node2IP -Credential $DomainCred -ScriptBlock {
        Start-Service ClusSvc
    }

    # Wait for rejoin
    Write-Step "Waiting for $node02ClusterName to rejoin cluster..."
    $timeout = 120
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    while ($sw.Elapsed.TotalSeconds -lt $timeout) {
        $nodeState = (Invoke-ClusterCmd -OnNode $Node1IP -ScriptBlock {
            param($n02Name)
            Get-ClusterNode -Name $n02Name -ErrorAction SilentlyContinue
        } -ArgumentList @($node02ClusterName)).State
        if ($nodeState -eq 'Up') {
            Write-OK "$node02ClusterName rejoined cluster (Up)"
            break
        }
        Start-Sleep -Seconds 5
    }
    if ($nodeState -ne 'Up') {
        Write-Fail "$node02ClusterName did not rejoin (state: $nodeState)"
    }

    # Update final node/VM states for report
    $groups = Invoke-ClusterCmd {
        Get-ClusterGroup | Where-Object { $_.GroupType -eq 'VirtualMachine' }
    }
    foreach ($g in $groups) {
        if ($g.Name -match "TestVM-01") {
            $script:TestResults.VM01Running = ($g.State -eq 'Online')
            $script:TestResults.VM01Node    = $g.OwnerNode
        }
        if ($g.Name -match "TestVM-02") {
            $script:TestResults.VM02Running = ($g.State -eq 'Online')
            $script:TestResults.VM02Node    = $g.OwnerNode
        }
    }
}

###############################################################################
# Phase 11 - Validation Report
###############################################################################
function Invoke-Phase11 {
    Write-Phase 11 "Validation Report"

    # Gather final cluster state
    Write-Step "Gathering cluster status..."

    $clusterState = "OFFLINE"
    try {
        $cl = Invoke-ClusterCmd { Get-Cluster -ErrorAction Stop }
        $clusterState = "ONLINE"
        $script:TestResults.ClusterOnline = $true
    }
    catch {
        $script:TestResults.ClusterOnline = $false
    }

    # Identify the nodes by IP address; host names vary between builds.
    $nodes = Invoke-ClusterCmd { Get-ClusterNode -ErrorAction SilentlyContinue }
    $node1State = "DOWN"
    $node2State = "DOWN"
    $node1DisplayName = Get-NodeHostName $Node1IP
    $node2DisplayName = Get-NodeHostName $Node2IP
    foreach ($n in $nodes) {
        if ($n.Name -eq $node1DisplayName -and $n.State -eq 'Up') { $node1State = "UP"; $script:TestResults.Node1Up = $true }
        if ($n.Name -eq $node2DisplayName -and $n.State -eq 'Up') { $node2State = "UP"; $script:TestResults.Node2Up = $true }
    }

    # Pool health: after the failover test S2D resynchronises the returning node, and the
    # pool reports Degraded until that finishes. Wait for the repair jobs, then read it.
    Write-Step "Waiting for S2D repair jobs to finish (up to 15 minutes)..."
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    do {
        $running = @(Invoke-ClusterCmd { Get-StorageJob | Where-Object { $_.JobState -eq 'Running' } }).Count
        if ($running -eq 0) { break }
        Start-Sleep -Seconds 15
    } while ($sw.Elapsed.TotalMinutes -lt 15)
    $poolNow = Invoke-ClusterCmd { Get-StoragePool -IsPrimordial $false | Select-Object FriendlyName, HealthStatus }
    $script:TestResults.S2DPoolName    = $poolNow.FriendlyName
    $script:TestResults.S2DPoolHealthy = ([string]$poolNow.HealthStatus -eq 'Healthy')

    # Quorum
    $quorumStatus = "FAIL"
    try {
        $q = Invoke-ClusterCmd { Get-ClusterQuorum }
        if ($q.QuorumResource) { $quorumStatus = "OK"; $script:TestResults.QuorumOK = $true }
    }
    catch {}

    # CSV check
    try {
        $csv = Invoke-ClusterCmd { @(Get-ClusterSharedVolume)[0] }
        if ($csv -and $csv.State -eq 'Online') {
            $script:TestResults.CSVOK = $true
            $csvInfo = Invoke-ClusterCmd -ScriptBlock {
                param($csvName)
                Get-ClusterSharedVolume -Name $csvName |
                    Select-Object -ExpandProperty SharedVolumeInfo |
                    Select-Object -ExpandProperty Partition
            } -ArgumentList @($csv.Name)
            $script:TestResults.CSVSizeActualGB = [math]::Round($csvInfo.Size / 1GB, 0)
        }
    }
    catch {}

    # Determine overall result
    $r = $script:TestResults
    $overallPass = $r.ClusterOnline -and $r.Node1Up -and $r.Node2Up -and
                   $r.QuorumOK -and $r.S2DPoolHealthy -and $r.CSVOK -and
                   $r.VM01Running -and $r.VM02Running -and
                   $r.LiveMigrationOK -and $r.HAFailoverOK

    $overallResult = if ($overallPass) { "PASS" } else { "FAIL" }
    $script:TestResults.OverallPass = [bool]$overallPass

    # Build report
    $timestamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss UTC"
    $report = @"
S2D Bare Metal PoC Validation Report
Generated: $timestamp
==========================================
Cluster:         $ClusterName - $clusterState
Nodes:           $node1DisplayName - $node1State
                 $node2DisplayName - $node2State
Quorum:          File Share Witness - $quorumStatus
S2D Pool:        $($r.S2DPoolName) - $(if($r.S2DPoolHealthy){'Healthy'}else{'Degraded'})
Raw Capacity:    $($r.RawCapacityTB) TB
Usable ($VolumeResiliency): $($r.UsableCapacityTB) TB
CSV:             $(Get-CSVPath) - $(if($r.CSVOK){'OK'}else{'FAIL'})
CSV Size:        $($r.CSVSizeActualGB) GB
------------------------------------------
VM Tests:
  TestVM-01:     Running on $($r.VM01Node) - $(if($r.VM01Running){'PASS'}else{'FAIL'})
  TestVM-02:     Running on $($r.VM02Node) - $(if($r.VM02Running){'PASS'}else{'FAIL'})
  Live Migration: TestVM-01 migrated to $($r.LiveMigrationTarget) - $(if($r.LiveMigrationOK){'PASS'}else{'FAIL'})
  Node drain:    VMs moved off a stopped node - $(if($r.HAFailoverOK){'PASS'}else{'FAIL'})
------------------------------------------
Overall Result:  $overallResult
==========================================
"@

    # Write to desktop
    $desktopPath = [Environment]::GetFolderPath("Desktop")
    $reportPath  = Join-Path $desktopPath "S2D-BM-PoC-Validation-Report.txt"
    $report | Out-File -FilePath $reportPath -Encoding UTF8

    Write-OK "Report written to: $reportPath"

    # Also print to console
    Write-Host ""
    Write-Host $report
    Write-Host ""

    if ($overallPass) {
        Write-OK "Overall Result: PASS"
    }
    else {
        Write-Fail "Overall Result: FAIL"
    }
}

###############################################################################
# Phase 12 - Host hardening (Safe tier)
# Runs hardening/harden-host.ps1 on one node at a time, from a private folder under ProgramData
# (random name, Administrators and SYSTEM only, file hashes compared before the run, folder removed after). After each node it checks that every
# cluster node is Up, every volume is Healthy and no storage job runs, and it stops if not.
# The Safe tier does not touch cluster networks, WinRM or SSH settings, SMB signing,
# user rights, the certificate stores that the vTPM guardian uses, or anything that needs a
# reboot (see hardening/README.md).
###############################################################################
function Get-ClusterHealthProblems {
    $problems = Invoke-ClusterCmd {
        $p = @()
        foreach ($n in Get-ClusterNode) { if ($n.State -ne 'Up') { $p += "node $($n.Name) is $($n.State)" } }
        foreach ($v in Get-VirtualDisk) { if ([string]$v.HealthStatus -ne 'Healthy') { $p += "volume $($v.FriendlyName) is $($v.HealthStatus)" } }
        $jobs = @(Get-StorageJob | Where-Object { $_.JobState -eq 'Running' })
        if ($jobs.Count -gt 0) { $p += "$($jobs.Count) storage job(s) running" }
        $p
    }
    @($problems | Where-Object { $_ })
}

function Invoke-Phase12 {
    Write-Phase 12 "Host hardening (Safe tier)"

    if (-not $script:TestResults.OverallPass) {
        Write-Fail "Phases 1 to 11 did not all pass. Host hardening was not run."
        return
    }

    $source = Join-Path $PSScriptRoot 'hardening'
    . (Join-Path $source 'Invoke-RemoteHardening.ps1')

    foreach ($node in @(@{ Name = $Node1Name; IP = $Node1IP }, @{ Name = $Node2Name; IP = $Node2IP })) {
        Write-Step "Hardening $($node.Name) ($($node.IP))..."
        $output = Invoke-RemoteHardening -ComputerName $node.IP -Credential $DomainCred -SourceDir $source
        $exit = ($output | Where-Object { $_ -like 'EXITCODE=*' } | Select-Object -Last 1) -replace 'EXITCODE=', ''
        $output | Where-Object { $_ -notlike 'EXITCODE=*' } | Where-Object { $_ -match '^\[(FIXED|FAIL|SKIPPED|ERROR)\]|^Failing controls|^Log written' } | ForEach-Object { Write-Host "    $_" }
        Write-OK "$($node.Name): $exit control(s) still failing after the Safe tier"

        Write-Step "Checking the cluster after $($node.Name)..."
        $problems = Get-ClusterHealthProblems
        if ($problems.Count -gt 0) {
            Write-Fail ("Cluster problems after hardening $($node.Name): " + ($problems -join '; '))
            throw "Stopped hardening after $($node.Name) because the cluster is not healthy."
        }
        Write-OK "All nodes Up, all volumes Healthy, no storage jobs running"
    }
}

###############################################################################
# Main — Orchestrator
###############################################################################

Write-Host ""
Write-Host ("=" * 60) -ForegroundColor Cyan
Write-Host "  Hyper-V + S2D PoC Configuration (Bare Metal / NVMe)" -ForegroundColor Cyan
Write-Host "  Cluster: $ClusterName | Domain: $DomainName" -ForegroundColor Cyan
Write-Host ("=" * 60) -ForegroundColor Cyan
Write-Host ""
Write-Host "  DC:      $DCName ($DCIP)"
Write-Host "  Node 1:  $Node1Name ($Node1IP)"
Write-Host "  Node 2:  $Node2Name ($Node2IP)"
Write-Host ""

# Determine if AD is already set up (post-reboot resume)
$adOperational = $false
try {
    Import-Module ActiveDirectory -ErrorAction Stop
    Get-ADDomainController -ErrorAction Stop | Out-Null
    $adOperational = $true
}
catch {}

if ($adOperational) {
    Write-Host "  AD is operational — resuming from Phase 2 (post-reboot)..." -ForegroundColor Yellow
    Write-Host ""

    Invoke-Phase2-PostReboot

    # Check if nodes are already domain-joined (try domain creds, fall back to local/Basic)
    $nodesJoined = $false
    try {
        $s = New-PSSession -ComputerName $Node1IP -Credential $DomainCred -ErrorAction Stop
        $domain = Invoke-Command -Session $s -ScriptBlock { (Get-WmiObject Win32_ComputerSystem).Domain }
        Remove-PSSession $s
        if ($domain -eq $DomainName) { $nodesJoined = $true }
    }
    catch {
        # Domain creds may not work yet; try local creds with Basic auth
        try {
            $s2 = New-PSSession -ComputerName $Node1IP -Credential $LocalCred -Authentication Basic -ErrorAction Stop
            $domain2 = Invoke-Command -Session $s2 -ScriptBlock { (Get-WmiObject Win32_ComputerSystem).Domain }
            Remove-PSSession $s2
            if ($domain2 -eq $DomainName) { $nodesJoined = $true }
        }
        catch {}
    }

    if (-not $nodesJoined) {
        Invoke-Phase3
    }
    else {
        Write-Step "Nodes already domain-joined — skipping Phase 3"
    }

    # Check if features are installed
    $featuresInstalled = $false
    try {
        $hv = Invoke-Command -ComputerName $Node1IP -Credential $DomainCred -ScriptBlock {
            (Get-WindowsFeature Hyper-V).Installed
        }
        $fc = Invoke-Command -ComputerName $Node1IP -Credential $DomainCred -ScriptBlock {
            (Get-WindowsFeature Failover-Clustering).Installed
        }
        if ($hv -and $fc) { $featuresInstalled = $true }
    }
    catch {}

    if (-not $featuresInstalled) {
        Invoke-Phase4
    }
    else {
        Write-Step "Hyper-V & Clustering features already installed — skipping Phase 4"
    }

    Write-Step "Enabling CredSSP between this machine and the nodes..."
    Enable-ClusterCredSSP
    Write-OK "CredSSP enabled"

    # Check if cluster exists (query via node since cluster virtual IP is not routable)
    $clusterExists = $false
    try {
        $nodeCluster = Invoke-Command -ComputerName $Node1IP -Credential $DomainCred -ErrorAction Stop -ScriptBlock {
            (Get-Cluster -ErrorAction Stop).Name
        }
        if ($nodeCluster) { $clusterExists = $true }
    }
    catch {}

    if (-not $clusterExists) {
        Invoke-Phase5
    }
    else {
        Write-Step "Cluster '$ClusterName' already exists — skipping Phase 5"
    }

    # Check if quorum is configured
    $quorumConfigured = $false
    try {
        $q = Invoke-ClusterCmd { Get-ClusterQuorum -ErrorAction Stop }
        if ($q.QuorumResource) { $quorumConfigured = $true }
    }
    catch {}

    if (-not $quorumConfigured) {
        Invoke-Phase6
    }
    else {
        Write-Step "Cluster quorum already configured — skipping Phase 6"
    }

    # Check if S2D is enabled
    $s2dEnabled = $false
    try {
        $pool = Invoke-ClusterCmd {
            Get-StoragePool | Where-Object {
                $_.FriendlyName -ne "Primordial" -and $_.IsPrimordial -eq $false
            }
        }
        if ($pool) { $s2dEnabled = $true }
    }
    catch {}

    if (-not $s2dEnabled) {
        Invoke-Phase7
    }
    else {
        Write-Step "S2D already enabled — skipping Phase 7"
        # Still capture pool info for report
        $pool = Invoke-ClusterCmd {
            Get-StoragePool | Where-Object {
                $_.FriendlyName -ne "Primordial" -and $_.IsPrimordial -eq $false
            } | Select-Object -First 1
        }
        $poolName = $pool.FriendlyName
        $rawBytes = Invoke-ClusterCmd -ScriptBlock {
            param($pName)
            (Get-StoragePool -FriendlyName $pName | Get-PhysicalDisk | Measure-Object -Property Size -Sum).Sum
        } -ArgumentList @($poolName)
        $script:TestResults.S2DPoolHealthy   = ($pool.HealthStatus -eq "Healthy")
        $script:TestResults.S2DPoolName      = $pool.FriendlyName
        $script:TestResults.RawCapacityTB    = [math]::Round($rawBytes / 1TB, 2)
        $script:TestResults.UsableCapacityTB = [math]::Round($rawBytes / 1TB * (Get-ResiliencyEfficiency -Resiliency $VolumeResiliency), 2)
    }

    # Check if CSV exists
    $csvExists = $false
    try {
        $csv = Invoke-ClusterCmd { Get-ClusterSharedVolume -ErrorAction Stop }
        if ($csv) { $csvExists = $true }
    }
    catch {}

    if (-not $csvExists) {
        Invoke-Phase8
    }
    else {
        Write-Step "CSV already exists — skipping Phase 8"
        $script:TestResults.CSVOK = $true
        $firstCsv = if ($csv -is [array]) { $csv[0] } else { $csv }
        $csvInfo = Invoke-ClusterCmd -ScriptBlock {
            param($csvName)
            Get-ClusterSharedVolume -Name $csvName |
                Select-Object -ExpandProperty SharedVolumeInfo |
                Select-Object -ExpandProperty Partition
        } -ArgumentList @($firstCsv.Name)
        $script:TestResults.CSVSizeActualGB = [math]::Round($csvInfo.Size / 1GB, 0)
    }

    # Host network: switch and jumbo frames (skips itself on a node that has them)
    Invoke-Phase8b

    # Check if VMs exist
    $vmsExist = $false
    try {
        $groups = Invoke-ClusterCmd {
            Get-ClusterGroup | Where-Object { $_.GroupType -eq 'VirtualMachine' }
        }
        if ($groups.Count -ge 2) { $vmsExist = $true }
    }
    catch {}

    if (-not $vmsExist) {
        Invoke-Phase9
    }
    else {
        Write-Step "Test VMs already exist — skipping Phase 9"
        foreach ($g in $groups) {
            if ($g.Name -match "TestVM-01") {
                $script:TestResults.VM01Running = ($g.State -eq 'Online')
                $script:TestResults.VM01Node    = $g.OwnerNode
            }
            if ($g.Name -match "TestVM-02") {
                $script:TestResults.VM02Running = ($g.State -eq 'Online')
                $script:TestResults.VM02Node    = $g.OwnerNode
            }
        }
    }

    Invoke-Phase10
    Invoke-Phase11
    if ($SkipHardening) {
        Write-Step "Skipping host hardening (-SkipHardening)"
    }
    else {
        Invoke-Phase12
    }
}
else {
    # Fresh run — start from Phase 1
    Invoke-Phase1
    Invoke-Phase2

    # Script will terminate here due to DC reboot after AD promotion.
    # User must re-run the script after the DC comes back up.
    # The script will detect AD is operational and resume from Phase 2 post-reboot.
    Write-Host ""
    Write-Host ("=" * 60) -ForegroundColor Yellow
    Write-Host "  DC is rebooting to complete AD promotion." -ForegroundColor Yellow
    Write-Host "  Re-run this script after the DC is back online." -ForegroundColor Yellow
    Write-Host ("=" * 60) -ForegroundColor Yellow
}
