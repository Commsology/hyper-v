# Manage the Hyper-V cluster and VMs with SCVMM 2025

<!-- evidence: executed where=S2D-BM-CLUSTER lab, eu-de date=2026-11-28 -->

Use System Center Virtual Machine Manager 2025 to manage the Hyper-V cluster, model VLAN 100 as a VM network, create a highly available VM and live migrate it.

Time: 90 minutes. This is a chapter of the series "Run VMs on the lab". By the end you will have:

- SCVMM showing `S2D-BM-CLUSTER` and its two nodes as `OK` and `Responding`, and the standalone host `POC-S2D-BM-REPL` as `OK` and `Responding`;
- a VLAN-based logical network `VPC-VLAN100` with a network site for `10.10.1.0/24` on VLAN 100, and a VM network of the same name;
- the highly available VM `hv-vmm-01`, created through SCVMM, with the VPC address `10.10.1.37` and a reply to ping from your workstation;
- two SCVMM live migrations, node 1 to node 2 and back, with the ping loss measured;
- the answer to what SCVMM does when you move a highly available VM to a host that is not in the cluster.

![SCVMM on POC-S2D-BM-VMM manages the three Hyper-V hosts over WinRM. The VM network VPC-VLAN100 puts hv-vmm-01 on VLAN 100 on node 1. The VPC VLAN interface gives it 10.10.1.37. A move to node 2 in eu-de-3 loses the address.](images/28/scvmm-manages-the-cluster.drawio.svg)

The diagram shows the lab after this chapter; [the draw.io source](images/28/scvmm-manages-the-cluster.drawio.svg) is editable. Callout 1 is the SCVMM server `POC-S2D-BM-VMM` at `10.10.1.9`. Callout 2 is the network model that step 4 creates in SCVMM. Callout 3 is the Hyper-V hosts, which the SCVMM server manages over WinRM through the SCVMM agent on each host. Callout 4 is `hv-vmm-01`, which step 5 creates. Callout 5 is its VPC VLAN interface, as in chapter 25. Callout 6 is step 8, a move to node 2 in a different zone, where the address stops working. Callout 7 is the standalone host `POC-S2D-BM-REPL`, which step 9 uses.

## Before you begin

- Chapters 14 to 25 are done: the cluster `S2D-BM-CLUSTER` runs, `vSwitch-External` exists on both nodes and on `POC-S2D-BM-REPL`, and VLAN 100 is allowed on the nodes' PCI interfaces (chapter 25, step 1).
- Chapter 27 is done: the SDN extension is on node 1's switch. A new VM adapter on node 1 needs the unmanaged port profile, which step 7 sets.
- An SCVMM 2025 server is installed on the VSI `POC-S2D-BM-VMM` (`10.10.1.9`, domain `poc-s2d-bm.local`) and manages the cluster. A Run As account named `DomainAdmin` holds the domain administrator. The Windows ISO from chapter 24 is on the shared volume.
- You can run PowerShell as the domain administrator on `POC-S2D-BM-VMM`, node 1 and `POC-S2D-BM-REPL`. The lab ran the scripts over SSH with a password logon. Commands that start with `Get-SC`, `New-SC` and similar names run on the SCVMM server, after `Import-Module virtualmachinemanager` and `Get-SCVMMServer -ComputerName POC-S2D-BM-VMM`.
- Your workstation shell is logged in to `eu-de` with the CLI home folder from chapter 10, and your VPN reaches `10.10.1.0/24`.

## Terms used in this tutorial

- **SCVMM:** System Center Virtual Machine Manager. A management server that keeps an inventory of Hyper-V hosts, clusters, VMs and networks in a database, and changes them through an agent on each host.
- **SCVMM agent:** the service `scvmmagent` on a managed host. The SCVMM server sends its commands to it over WinRM.
- **Run As account:** a credential that SCVMM stores and uses to reach hosts.
- **Logical network:** an SCVMM object that names a physical network. A VLAN-based logical network lists the VLANs that the physical network carries.
- **Network site:** a part of a logical network that holds subnets with VLAN IDs and says which host groups use them. PowerShell calls it a logical network definition.
- **VM network:** the object that a VM adapter connects to. It sits on a logical network, and a VM subnet in it carries the VLAN ID.
- **Standard switch:** a Hyper-V virtual switch that SCVMM did not create. A logical switch is the SCVMM object that SCVMM pushes to hosts. This chapter does not convert `vSwitch-External` into a logical switch.
- **Highly available VM:** SCVMM's name for a VM that is a role in a failover cluster.
- **PowerShell Direct:** a way to run PowerShell inside a VM from its Hyper-V host, with the guest's credentials and no network path to the guest.
- **Unmanaged port profile:** the switch port setting with an all-zero `ProfileId` and `ProfileData` 2. It makes a VM port work on a switch with the SDN extension, with no Network Controller object behind it (chapter 27).

## Step 1: Check that SCVMM sees the cluster and its nodes

List the host clusters and hosts that SCVMM knows, refresh the cluster, then list the hosts again. A refresh makes SCVMM read the current state from the hosts. It took about two minutes in the lab, because SCVMM refreshes every VM on the hosts.

```powershell
Get-SCVMHostCluster | ft ClusterName,Nodes -auto -wrap
Get-SCVMHost | ft Name,HostCluster,OverallState,CommunicationState -auto -wrap
$cl = Get-SCVMHostCluster -Name S2D-BM-CLUSTER
Read-SCVMHostCluster -VMHostCluster $cl | Out-Null
Get-SCVMHost | ? HostCluster -ne $null | % { Read-SCVMHost -VMHost $_ | Out-Null }
Get-SCVMHost | ft Name,OverallState,CommunicationState,AgentVersion -auto -wrap
```

```text
ClusterName    Nodes
-----------    -----
S2D-BM-CLUSTER {s2d-bm-n2.poc-s2d-bm.local, poc-s2d-bm-spik.poc-s2d-bm.local}

Name                             HostCluster                       OverallState CommunicationState
----                             -----------                       ------------ ------------------
s2d-bm-n2.poc-s2d-bm.local       S2D-BM-CLUSTER.poc-s2d-bm.local             OK         Responding
poc-s2d-bm-spik.poc-s2d-bm.local S2D-BM-CLUSTER.poc-s2d-bm.local             OK         Responding
POC-S2D-BM-REPL.poc-s2d-bm.local                                 NeedsAttention      NotResponding
```
<!-- ev: inventory -->

The first two commands printed the cluster and host tables. After the refresh, the last command listed the hosts again:

```text
Name                               OverallState CommunicationState AgentVersion
----                               ------------ ------------------ ------------
POC-S2D-BM-REPL.poc-s2d-bm.local NeedsAttention      NotResponding             
s2d-bm-n2.poc-s2d-bm.local                   OK         Responding             
poc-s2d-bm-spik.poc-s2d-bm.local             OK         Responding             
```

SCVMM listed the cluster with both nodes. Both nodes were `OK` and `Responding` before and after the refresh. The standalone host `POC-S2D-BM-REPL` was `NeedsAttention` and `NotResponding`: the lab had rebuilt that server, so the SCVMM agent was gone. Step 2 repairs it. The SCVMM console shows the same state in **Fabric**, **Servers**, where the **Agent Status** column reads `Responding` for all four managed computers (the three hosts and the SCVMM server):

![The SCVMM console, Fabric workspace, Servers: managed computers poc-s2d-bm-vmm with roles Library and VMM Server, s2d-bm-n2, POC-S2D-BM-REPL and poc-s2d-bm-spik with role Host, all with Agent Status Responding.](images/28/scvmm-managed-computers.png)

## Step 2: Repair the standalone host

`Repair-SCVMHost` asks SCVMM to reinstall or repair the agent with a Run As account. `Add-SCVMHost` with `-Reassociate $true` adds a host that SCVMM already has a record of, and installs the agent again.

```powershell
$ra = Get-SCRunAsAccount -Name DomainAdmin
$h = Get-SCVMHost -ComputerName POC-S2D-BM-REPL
Repair-SCVMHost -VMHost $h -Credential $ra | ft Name,OverallState,CommunicationState -auto
$g = Get-SCVMHostGroup -Name 'All Hosts'
Add-SCVMHost -ComputerName POC-S2D-BM-REPL.poc-s2d-bm.local -Credential $ra -VMHostGroup $g -Reassociate $true
Get-SCVMHost -ComputerName POC-S2D-BM-REPL | ft Name,OverallState,CommunicationState,AgentVersion -auto
```

```text
Name                               OverallState CommunicationState
----                               ------------ ------------------
POC-S2D-BM-REPL.poc-s2d-bm.local NeedsAttention      NotResponding

A Hardware Management error has occurred trying to contact server 'poc-s2d-bm-vmm.poc-s2d-bm.local' :w:InternalError :HRESULT 0x8033811e:The WS-Management service cannot process the request. The WMI provider returned an 'invalid parameter' error.

WinRM: URL: [http://poc-s2d-bm-vmm.poc-s2d-bm.local:5985], Verb: [INVOKE], Method: [CreateUrlGroup], Resource: [http://schemas.microsoft.com/wbem/wsman/1/wmi/root/microsoft/bits/BitsCompactServerUrlGroup]

Name                             OverallState CommunicationState AgentVersion
----                             ------------ ------------------ ------------
POC-S2D-BM-REPL.poc-s2d-bm.local           OK         Responding
```
<!-- ev: host-repair -->

`Repair-SCVMHost` returned and the host was still `NotResponding`. `Add-SCVMHost -Reassociate` then ended with an error from the BITS provider on the SCVMM server, and the host was `OK` and `Responding` afterwards. A check on the replica host showed the service `scvmmagent` with `Status` `Running` and `StartType` `Automatic`:

```powershell
Get-Service scvmmagent | ft Name,Status,StartType -auto
```

```text
Name        Status StartType
----        ------ ---------
scvmmagent Running Automatic
```
<!-- ev: host-agent -->

After a refresh, SCVMM listed the host's VM records as `Missing` (6), `PowerOff` (2) and `Running` (1): they are records from before the rebuild, and SCVMM keeps them until someone removes them.

## Step 3: Let the SCVMM server reach the cluster name

To make a VM highly available, SCVMM sends WinRM requests to the cluster name `S2D-BM-CLUSTER`, which resolves to the cluster IP address `10.10.1.50`. The lab delivers that address with the VPC custom route `cip1`, which sends `10.10.1.50/32` to node 1. A VPC route does not apply to traffic inside a subnet ([chapter 16](16-prepare-the-vpc-and-hosts-for-vm-networking.md#where-the-management-servers-sit)). The SCVMM server is in the same subnet as `10.10.1.50`, so the route never sees its traffic. The layout that chapter 16 describes puts management servers in a subnet with no cluster IP, which needs no host route. Check TCP 5985 on the cluster name and on the two nodes from the SCVMM server:

```powershell
Test-NetConnection S2D-BM-CLUSTER.poc-s2d-bm.local -Port 5985 | ft ComputerName,RemoteAddress,TcpTestSucceeded -auto
foreach ($ip in '10.10.1.4','10.10.2.4') { "$ip 5985: " + (Test-NetConnection $ip -Port 5985 -InformationLevel Quiet) }
```

```text
ComputerName                    RemoteAddress TcpTestSucceeded
------------                    ------------- ----------------
S2D-BM-CLUSTER.poc-s2d-bm.local 10.10.1.50               False

10.10.1.4 5985: True
10.10.2.4 5985: True
```
<!-- ev: cluster-name-blocked -->

Port 5985 answered on both nodes and did not answer on the cluster name. In the lab, creating a highly available VM failed at this point with "The connection to the agent 'S2D-BM-CLUSTER.poc-s2d-bm.local' was lost". Add a persistent host route on the SCVMM server that sends `10.10.1.50` to the subnet gateway `10.10.1.1`, which applies the VPC route:

```text
route -p add 10.10.1.50 mask 255.255.255.255 10.10.1.1
```

Check the route and the port:

```powershell
"5985 to cluster name: " + (Test-NetConnection S2D-BM-CLUSTER.poc-s2d-bm.local -Port 5985 -InformationLevel Quiet)
route print -4 10.10.1.50 | ? { $_ -match '10.10.1.50' }
```

```text
5985 to cluster name: True
       10.10.1.50  255.255.255.255        10.10.1.1        10.10.1.9    271
       10.10.1.50  255.255.255.255        10.10.1.1       1
```
<!-- ev: cluster-route -->

The port answered, and the route table held the active route and the persistent one. The lab's owner added the route from their own session; `New-NetRoute -PolicyStore PersistentStore` failed with "Invalid parameter" on this server, and `route -p` worked.

## Step 4: Model VLAN 100 in SCVMM

SCVMM needs a VM network to put a VM adapter on VLAN 100. Create a VLAN-based logical network, a network site for the subnet of node 1's zone, a VM network and a VM subnet. These objects live in the SCVMM database only. Nothing in this step changes a host, a switch or the Network Controller.

```powershell
$hg = Get-SCVMHostGroup -Name 'All Hosts'
$ln = New-SCLogicalNetwork -Name 'VPC-VLAN100' -LogicalNetworkDefinitionIsolation $true -EnableNetworkVirtualization $false -UseGRE $false -IsPVLAN $false
$svl = New-SCSubnetVLan -Subnet '10.10.1.0/24' -VLanID 100
$def = New-SCLogicalNetworkDefinition -Name 'VPC-VLAN100-eu-de-2' -LogicalNetwork $ln -VMHostGroup $hg -SubnetVLan $svl
$vmn = New-SCVMNetwork -Name 'VPC-VLAN100' -LogicalNetwork $ln -IsolationType 'VLANNetwork'
$null = New-SCVMSubnet -Name 'VPC-VLAN100-subnet' -VMNetwork $vmn -LogicalNetworkDefinition $def -SubnetVLan $svl
Get-SCLogicalNetworkDefinition | ft Name,LogicalNetwork,@{n='Subnets';e={($_.SubnetVLans|%{"$($_.Subnet) vlan $($_.VLanID)"}) -join ','}} -auto
Get-SCVMNetwork | ft Name,LogicalNetwork,IsolationType -auto
```

```text
Name                LogicalNetwork Subnets
----                -------------- -------
VPC-VLAN100-eu-de-2 VPC-VLAN100    10.10.1.0/24 vlan 100

Name             LogicalNetwork   IsolationType
----             --------------   -------------
VPC-VLAN100      VPC-VLAN100        VLANNetwork
vSwitch-External vSwitch-External   NoIsolation
```
<!-- ev: vlan-model -->

SCVMM already had a logical network and a VM network named `vSwitch-External`, which it created from the standard switch it found on each host. The new objects sit next to them. Then tell SCVMM that each host's physical adapter carries `VPC-VLAN100`. For each of the three hosts, `$nic` is the host's physical adapter and `$ln` is the logical network. The command changes the adapter's record in the SCVMM database. It does not change the adapter or the switch on the host.

```powershell
Set-SCVMHostNetworkAdapter -VMHostNetworkAdapter $nic -AddOrSetLogicalNetwork $ln
```

Read the result back for all three hosts:

```powershell
$hosts = Get-SCVMHost
foreach ($h in $hosts) {
  foreach ($n in Get-SCVMHostNetworkAdapter -VMHost $h) { "$($h.Name.Split('.')[0]) | adapter $($n.Name) | LN: $(($n.LogicalNetworks|%{$_.Name}) -join ', ')" }
}
```

```text
POC-S2D-BM-REPL | adapter Pensando DSC Services Card | LN: vSwitch-External, VPC-VLAN100
s2d-bm-n2 | adapter Pensando DSC Services Card | LN: vSwitch-External, VPC-VLAN100
poc-s2d-bm-spik | adapter Pensando DSC Services Card | LN: vSwitch-External, VPC-VLAN100
```
<!-- ev: host-adapters -->

On each host, the adapter listed both logical networks. A second read, of the virtual switches, showed `vSwitch-External` on each host with both logical networks and no logical switch, so it is still a standard switch. The lab's owner ran the `Set-SCVMHostNetworkAdapter` command from their own session. The console shows the two logical networks and the two VM networks:

![The SCVMM console, Fabric workspace, Networking, Logical Networks: VPC-VLAN100 and vSwitch-External, both with network compliance Fully compliant.](images/28/scvmm-logical-networks.png)

![The SCVMM console, VMs and Services workspace, VM Networks: VPC-VLAN100 and vSwitch-External, both with gateway connection No.](images/28/scvmm-vm-networks.png)

## Step 5: Create the VPC interface and the VM in SCVMM

A VM gets a VPC address only through its own VLAN interface (chapter 25). Create it on node 1 with the next free address, as in chapter 25 step 2. `$SG` is the ID of the security group `poc-s2d-bm-vm-sg`.

```sh
ibmcloud is bare-metal-server-network-interface-create poc-s2d-bm-spike-02 --subnet poc-s2d-bm-subnet-2 \
  --interface-type vlan --name hv-vmm-01-nic --address 10.10.1.37 --auto-delete false \
  --ip-name hv-vmm-01-ip --security-groups $SG --vlan 100 --allow-interface-to-float true \
  --allow-ip-spoofing false --vpc poc-s2d-bm-vpc --output json \
  | jq -c '{id,name,interface_type,vlan,allow_interface_to_float,mac_address,ip:.primary_ip.address,status}'
```

```text
{"id":"<nic-id>","name":"hv-vmm-01-nic","interface_type":"vlan","vlan":100,"allow_interface_to_float":true,"mac_address":"02:00:1D:DF:02:D7","ip":"10.10.1.37","status":"available"}
```
<!-- ev: vlan-nic -->

The interface was `available` with VLAN 100, the address `10.10.1.37` and the MAC address `02:00:1D:DF:02:D7`. Now create the VM through SCVMM, on node 1, with that MAC address, on the VM network from step 4. SCVMM builds a job group of the VM's parts (a SCSI adapter, a network adapter and a 40 GB dynamic disk), then creates the VM as a generation 2, highly available VM on the cluster shared volume. A generation 2 VM needs a synthetic network adapter, so the command has `-Synthetic`.

```powershell
$jg = [guid]::NewGuid().ToString()
$vmn = Get-SCVMNetwork -Name 'VPC-VLAN100'
$sub = Get-SCVMSubnet -Name 'VPC-VLAN100-subnet'
$h = Get-SCVMHost -ComputerName poc-s2d-bm-spik
$null = New-SCVirtualScsiAdapter -JobGroup $jg -AdapterID 7 -ShareVirtualScsiAdapter $false -ScsiControllerType DefaultTypeNoType
$null = New-SCVirtualNetworkAdapter -JobGroup $jg -Synthetic -MACAddressType Static -MACAddress '02:00:1D:DF:02:D7' -VMNetwork $vmn -VMSubnet $sub -IPv4AddressType Dynamic -IPv6AddressType Dynamic
$null = New-SCVirtualDiskDrive -SCSI -Bus 0 -LUN 0 -JobGroup $jg -VirtualHardDiskSizeMB 40960 -Dynamic -Filename 'hv-vmm-01.vhdx' -VolumeType BootAndSystem
New-SCVirtualMachine -Name 'hv-vmm-01' -VMHost $h -Path 'C:\ClusterStorage\S2D-CSV' -JobGroup $jg -Generation 2 -CPUCount 2 -MemoryMB 2048 -DynamicMemoryEnabled $false -HighlyAvailable $true -StartAction NeverAutoTurnOnVM -StopAction SaveVM | ft Name,VMHost,Status,IsHighlyAvailable,Generation -auto
```

```text
Name      VMHost                             Status IsHighlyAvailable Generation
----      ------                             ------ ----------------- ----------
hv-vmm-01 poc-s2d-bm-spik.poc-s2d-bm.local PowerOff              True          2
```
<!-- ev: vm-create -->

SCVMM created `hv-vmm-01` on node 1 as a highly available, generation 2 VM, powered off. On node 1, the cluster held the role `SCVMM hv-vmm-01 Resources` with the state `Offline`, and the VM's adapter was on `vSwitch-External` with the static MAC address `02001DDF02D7` and access VLAN 100. The `Create virtual machine` job ended as `Completed w/ Info`, with no message text. In the console, **Hardware Configuration** of the VM shows the adapter on the VM network `VPC-VLAN100`, with the VM subnet, VLAN ID 100 and the static MAC address:

![The properties of hv-vmm-01 in the SCVMM console, Hardware Configuration, Network Adapter 1: connected to the VM network VPC-VLAN100, VM subnet VPC-VLAN100-subnet, Enable VLAN selected with VLAN ID 100, static MAC address 02:00:1D:DF:02:D7.](images/28/scvmm-vm-network-adapter.png)

## Step 6: Put Windows on the VM's disk

The VM has an empty 40 GB disk. SCVMM's library holds only blank disks, so the lab applied the Windows Server 2025 image to the disk as in chapter 24, steps 1 to 4: mount the ISO, initialise the disk with a GPT layout, apply image 1, run `bcdboot`, write the unattend file, and dismount. The differences from chapter 24 are the disk, which belongs to the VM that SCVMM created, and the computer name:

```powershell
$vhdPath = (Get-VMHardDiskDrive -VMName hv-vmm-01).Path
$disk = Mount-VHD -Path $vhdPath -Passthru | Get-Disk
"disk partition style before: $($disk.PartitionStyle)"
# ... chapter 24 steps 2 to 4, with <ComputerName>HV-VMM-01</ComputerName> in the unattend file
```

The guest's administrator password was generated on node 1 into a file, which the unattend step reads, so it never appears in a command or on screen:

```powershell
$chars = (48..57)+(65..90)+(97..122)
$p = -join ((1..20) | % { [char]($chars | Get-Random) }); Set-Content -Path C:\ProgramData\hv-vmm-01-guestpw.txt -Value ($p + 'aA1!') -NoNewline
```

```text
disk partition style before: RAW

PartitionNumber DriveLetter Type     SizeGB
--------------- ----------- ----     ------
              1             Reserved   0.02
              2           E System     0.25
              3           F Basic     39.73

applied in 2.2 minutes
Boot files successfully created.

Name         Length
----         ------
unattend.xml   1243

VHDX and ISO dismounted
```
<!-- ev: guest-disk -->

The disk was `RAW` before. The image was applied in 2.2 minutes, `bcdboot` reported `Boot files successfully created`, and the unattend file was 1,243 bytes. The full script is in `evidence/runs/28-build-guest-disk.ps1`.

## Step 7: Set the port profile, start the VM from SCVMM and check the address

Node 1's switch has the SDN extension, so the new adapter needs the unmanaged port profile before it carries traffic (chapter 27, step 9). Set it on node 1, then start the VM from SCVMM:

```powershell
$a = Get-VMNetworkAdapter -VMName hv-vmm-01
$FeatureId = '9940cd46-8b06-43bb-b9d5-93d50381fd56'
$f = Get-VMSystemSwitchExtensionPortFeature -FeatureId $FeatureId
$f.SettingData.ProfileId = '{00000000-0000-0000-0000-000000000000}'; $f.SettingData.NetCfgInstanceId = '{56785678-a0e5-4a26-bc9b-c0cba27311a3}'
$f.SettingData.CdnLabelString = 'TestCdn'; $f.SettingData.CdnLabelId = 1111; $f.SettingData.ProfileName = 'Testprofile'
$f.SettingData.VendorId = '{1FA41B39-B444-4E43-B35A-E1F7985FD548}'; $f.SettingData.VendorName = 'NetworkController'; $f.SettingData.ProfileData = 2
Add-VMSwitchExtensionPortFeature -VMSwitchExtensionFeature $f -VMNetworkAdapter $a | Out-Null
Get-VMSwitchExtensionPortFeature -FeatureId $FeatureId -VMNetworkAdapter $a | ft @{n='ProfileId';e={$_.SettingData.ProfileId}},@{n='ProfileData';e={$_.SettingData.ProfileData}} -auto
```

```text
ProfileId                              ProfileData
---------                              -----------
{00000000-0000-0000-0000-000000000000}           2
```

On the SCVMM server:

```powershell
$vm = Get-SCVirtualMachine -Name hv-vmm-01
Start-SCVirtualMachine -VM $vm | ft Name,Status,VMHost -auto
```

```text
Name       Status VMHost
----       ------ ------
hv-vmm-01 Running poc-s2d-bm-spik.poc-s2d-bm.local
```
<!-- ev: start -->

Then, on node 1, wait for PowerShell Direct, turn on the ping rule in the guest, wait for a DHCP address and read it. The password file is the one from step 6.

```powershell
$pw = (Get-Content C:\ProgramData\hv-vmm-01-guestpw.txt -Raw)
$cred = New-Object pscredential('Administrator', (ConvertTo-SecureString $pw -AsPlainText -Force))
$d = Get-Date; $ok = $false
do { try { $r = Invoke-Command -VMName hv-vmm-01 -Credential $cred -ScriptBlock { $env:COMPUTERNAME } -ErrorAction Stop; $ok = $true } catch { Start-Sleep 10 } } until ($ok -or ((Get-Date)-$d).TotalSeconds -gt 240)
"guest computer name: $r"
Invoke-Command -VMName hv-vmm-01 -Credential $cred -ScriptBlock {
  Set-NetFirewallRule -Name FPS-ICMP4-ERQ-In -Enabled True
  $d = Get-Date; do { $x = Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue | ? PrefixOrigin -eq Dhcp; if (-not $x) { Start-Sleep 5 } } until ($x -or ((Get-Date)-$d).TotalSeconds -gt 120)
  Get-NetIPConfiguration | Format-List InterfaceAlias, @{n='IPv4';e={$_.IPv4Address.IPAddress}}, @{n='Gateway';e={$_.IPv4DefaultGateway.NextHop}}
  foreach ($t in '10.10.1.6','10.10.1.4') { "--- $t"; (ping.exe -n 3 $t) -match 'Packets' | % { $_.Trim() } }
}
```

```text
guest computer name: HV-VMM-01

InterfaceAlias : Ethernet
IPv4           : 10.10.1.37
Gateway        : 10.10.1.1

--- 10.10.1.6
Packets: Sent = 3, Received = 3, Lost = 0 (0% loss),
--- 10.10.1.4
Packets: Sent = 3, Received = 3, Lost = 0 (0% loss),
```
<!-- ev: reach -->

The guest got `10.10.1.37` from VPC DHCP, with the gateway `10.10.1.1`, and reached the domain controller and node 1 with no loss. From the workstation, through the VPN, `ping -c 3 10.10.1.37` received 3 of 3 replies.

## Step 8: Live migrate the VM with SCVMM, node 1 to node 2 and back

Start a ping to `10.10.1.37` from your workstation and leave it running. On the SCVMM server, move the VM to node 2. Then move it back.

```powershell
$vm = Get-SCVirtualMachine -Name hv-vmm-01
$dst = Get-SCVMHost -ComputerName s2d-bm-n2
$t = Measure-Command { $null = Move-SCVirtualMachine -VM $vm -VMHost $dst -ErrorAction Stop }
$vm = Get-SCVirtualMachine -Name hv-vmm-01
"on $($vm.VMHost.Name.Split('.')[0]), HA=$($vm.IsHighlyAvailable), Status=$($vm.Status), took $([math]::Round($t.TotalSeconds,1)) s"
```

```text
start 13:10:23 UTC on poc-s2d-bm-spik, HA=True
end 13:10:47 UTC: on s2d-bm-n2, HA=True, Status=Running, took 23.6 s
```

Run the same commands with `-ComputerName poc-s2d-bm-spik` to move the VM back:

```text
start 13:11:22 UTC on s2d-bm-n2, HA=True
end 13:11:42 UTC: on poc-s2d-bm-spik, HA=True, Status=Running, took 19 s
```
<!-- ev: move-cluster -->

Both moves completed, and the VM stayed highly available. The first took 23.6 seconds and the second 19 seconds. SCVMM named the jobs "Move virtual machine hv-vmm-01 from poc-s2d-bm-spik.poc-s2d-bm.local to s2d-bm-n2.poc-s2d-bm.local using cluster" and the reverse. The ping on the workstation received a reply every second until 13:10:30. The next replies, 59 requests later, came at 13:11:30, which was after the move back began and before it ended. The VM was running on node 2 between those times, and the address did not work there. That is the zone limit from chapter 25: a VLAN interface follows a VM only within its zone, and node 2 is in `eu-de-3`. The console shows both jobs as `Completed` in the job history, and the job that the next step describes as `Failed`:

![The SCVMM console, Jobs workspace, History: two Move virtual machine jobs for hv-vmm-01 with status Completed, and earlier Live migrate virtual machine and Move virtual machine jobs with status Failed. The selected job, shown in the status line, moves hv-vmm-01 from poc-s2d-bm-spik to s2d-bm-n2 using cluster.](images/28/scvmm-job-history.png)

## Step 9: Try to move the VM to the standalone host

Ask SCVMM to move the highly available VM to `POC-S2D-BM-REPL`, which is in node 1's zone but not in the cluster. Chapter 25 made this move with `Move-VM` after removing the VM from the cluster.

```powershell
$vm = Get-SCVirtualMachine -Name hv-vmm-01
$repl = Get-SCVMHost -ComputerName POC-S2D-BM-REPL
try { Move-SCVirtualMachine -VM $vm -VMHost $repl -Path 'D:\Hyper-V' -ErrorAction Stop } catch { "ERROR: $($_.Exception.Message)" }
$vm = Get-SCVirtualMachine -Name hv-vmm-01
"after: $($vm.VMHost.Name) HA=$($vm.IsHighlyAvailable) Status=$($vm.Status)"
```

```text
ERROR: Cannot create or update a highly available virtual machine because Virtual Machine Manager could not locate or access D:\Hyper-V\hv-vmm-01\.
Ensure that the path exists and that the path is for a cluster disk in available storage, and then try the operation again.
after: poc-s2d-bm-spik.poc-s2d-bm.local HA=True Status=Running
```
<!-- ev: move-repl -->

SCVMM refused the move. It treated the destination as the target of a highly available VM, which needs a cluster disk, and the VM stayed on node 1, running and highly available. SCVMM did not take the VM out of the cluster for the move. Taking the VM out of the cluster, as in chapter 25 step 7, is the way to a standalone host in this lab. This step was tried with the destination folder `D:\Hyper-V`, which exists on the replica host. SCVMM still held the host's folder from before the rebuild as `V:\Hyper-V`, and a first try with `D:\VMs\hv-vmm-01` failed with "cannot find or cannot access the location".

## If it fails

- **Creating the VM fails with "The connection to the agent 'S2D-BM-CLUSTER...' was lost":** the SCVMM server cannot reach the cluster IP address on TCP 5985. Add the route in step 3.
- **Creating the VM fails with "The legacy (emulated) network adapter type is not compatible with the VM":** a generation 2 VM takes only a synthetic adapter. Add `-Synthetic` to `New-SCVirtualNetworkAdapter`.
- **A later move fails with "The cluster group could not be found", and SCVMM shows `IsHighlyAvailable` as `False`:** a failed create had left an empty VM with its own cluster role `SCVMM hv-vmm-01 Resources` on the node, so the next create got a second role, `SCVMM hv-vmm-01 Resources (1)`. Stop the VM, remove its cluster role (`Remove-ClusterGroup -RemoveResources`), the VM (`Remove-VM`) and its folder on the node, remove the VM in SCVMM, check that `Get-VM` and `Get-ClusterGroup` list no `hv-vmm-01`, and run step 5 again. After a failed create, check for the empty VM before you retry.
- **The guest gets no address:** the unmanaged port profile in step 7 is missing, or the VM adapter's MAC address differs from the VLAN interface's.

## Next steps

Leave `hv-vmm-01`, its VLAN interface and the SCVMM objects in place. The lab's resources are removed together in the last chapter of the series.

Next: [Monitor the Hyper-V cluster and alert on faults](29-monitor-the-hyper-v-cluster-and-alert-on-faults.md).

## Where these come from

No vendor page is cited. The steps and output come from the lab's own run, and the guest disk script is `evidence/runs/28-build-guest-disk.ps1`.
