# Connect Hyper-V VMs across zones with an SDN network

<!-- evidence: executed where=S2D-BM-CLUSTER lab, eu-de date=2026-11-27 -->

Put two Hyper-V VMs in different VPC zones on one SDN virtual network, live-migrate one across zones with its address, and route the network to the VPC.

Time: 90 minutes. This is a chapter of the series "Run VMs on the lab". By the end you will have:

- the virtual network `probe-vnet` with the subnet `192.168.100.0/24`, which the VPC does not see;
- the VM `sdn-vm-a` on node 1 in `eu-de-2` and the VM `sdn-vm-b` on node 2 in `eu-de-3`, pinging each other;
- a live migration of `sdn-vm-b` to the other zone and back that kept its address;
- the appliance VM `sdn-gw`, which routes the virtual network to the VPC, so that `sdn-vm-b` reaches the domain controller and the file server.

## Choose how the virtual network reaches the VPC

Chapter 26 set up the Network Controller and the provider network. A virtual network is an overlay: the hosts carry its traffic between them inside VXLAN packets, so a VM keeps its address on whichever node runs it, in either zone. The VPC knows none of the virtual network's addresses, so traffic to the VPC leaves through a VM that has a foot in both networks. Microsoft documents this as a user-defined route to a virtual appliance; it needs no SDN gateway or load balancer.

![Two VMs on the virtual network 192.168.100.0/24: sdn-vm-a on node 1 in eu-de-2 and sdn-vm-b on node 2 in eu-de-3, joined by VXLAN between the provider addresses. The appliance VM sdn-gw on node 1 has 192.168.100.4 on the virtual network and 10.10.1.21 on a VPC VLAN interface, and the virtual network's route table sends 10.0.0.0/8 to it.](images/27/sdn-virtual-network.drawio.svg)

The diagram shows the lab after this chapter. Callout 1 is the virtual network `probe-vnet`: each host's distributed router answers on `192.168.100.1`. Callout 2 is the VXLAN tunnel between the provider addresses of node 1 and node 2, carried by the VPC. Callout 3 is the live migration of `sdn-vm-b` to node 1 and back, with its address `192.168.100.10` kept. Callout 4 is the appliance `sdn-gw`: the route table sends `10.0.0.0/8` to its address `192.168.100.4`, and it translates that traffic to its VPC address `10.10.1.21` on VLAN 100. [Download the editable diagram](images/27/sdn-virtual-network.drawio.svg).

## Before you begin

- Chapter 26 is done: the Network Controller answers on `https://poc-s2d-bm-nc.poc-s2d-bm.local`, and both nodes have their provider subnet.
- Run the Network Controller commands on node 2 (`s2d-bm-n2`), as in chapter 26.
- Chapter 16 is done: both nodes have `vSwitch-External` and the security group `poc-s2d-bm-vm-sg` exists.
- The Windows Server 2025 evaluation ISO from chapter 24 is at `C:\ClusterStorage\S2D-CSV\ISO\WS2025-eval.iso`. `$cred` is the guests' local administrator, as in chapter 24 step 6; set it in each PowerShell session that runs a block that uses it.
- Node 1 is `poc-s2d-bm-spike-02` in the VPC, `POC-S2D-BM-SPIK` as a computer and `poc-s2d-bm-spik` as a cluster node; node 2 is `s2d-bm-n2`.
- Step 9 uses the file server `POC-S2D-BM-FS` (`10.10.1.8`), a Windows VSI with an SMB share in node 1's subnet, as a second VPC target. Any VPC host that answers on TCP 445 works in its place.

## Terms used in this page

- **Virtual network:** a Network Controller object that holds an address space for VMs. Its subnets are carried between hosts in VXLAN.
- **Network interface (Network Controller):** the controller's object for one VM network adapter: its MAC address, its IP address and its subnet. The controller gives each one an instance ID.
- **Port profile:** a setting on a VM network adapter that tells the virtual switch's SDN extension which Network Controller network interface the adapter is. Hyper-V stores it as a switch extension port feature.
- **Distributed router:** the router that every host runs for every virtual subnet. VMs use the subnet's first address, `192.168.100.1`, as their gateway.
- **Virtual appliance:** a VM that the virtual network's route table names as the next hop for some destinations.
- **Unmanaged adapter:** a VM network adapter on an SDN host that the Network Controller does not manage. It needs a port profile that says so.

## Step 1: Create the virtual network

On node 2, create the virtual network `probe-vnet` with one subnet, `probe-subnet`, both `192.168.100.0/24`, on the provider logical network `HNVPA` from chapter 26:

```powershell
$u = 'https://poc-s2d-bm-nc.poc-s2d-bm.local'
$ln = Get-NetworkControllerLogicalNetwork -ConnectionUri $u -ResourceId HNVPA
$vp = New-Object Microsoft.Windows.NetworkController.VirtualNetworkProperties
$vp.AddressSpace = New-Object Microsoft.Windows.NetworkController.AddressSpace
$vp.AddressSpace.AddressPrefixes = @('192.168.100.0/24')
$vp.LogicalNetwork = $ln
$sn = New-Object Microsoft.Windows.NetworkController.VirtualSubnet
$sn.ResourceId = 'probe-subnet'
$sn.Properties = New-Object Microsoft.Windows.NetworkController.VirtualSubnetProperties
$sn.Properties.AddressPrefix = '192.168.100.0/24'
$vp.Subnets = @($sn)
$vn = New-NetworkControllerVirtualNetwork -ConnectionUri $u -ResourceId 'probe-vnet' -Properties $vp -Force -PassInnerException
"vnet: $($vn.ResourceId) state=$($vn.Properties.ProvisioningState)"
```

```text
vnet: probe-vnet state=Updating
```
<!-- ev: vnet -->

A few seconds later, `(Get-NetworkControllerVirtualNetwork -ConnectionUri $u -ResourceId probe-vnet).Properties.ProvisioningState` returned `Succeeded`.

## Step 2: Create a network interface for each VM

Create one Network Controller network interface per VM, with a fixed address in `probe-subnet` and a MAC address from the controller's pool. The IP configuration's subnet must be a reference object that holds only the subnet's path: setting it to the subnet object read from the virtual network fails with "Cannot convert ... VirtualSubnet ... to type ... Subnet".

```powershell
$u = 'https://poc-s2d-bm-nc.poc-s2d-bm.local'
$vn = Get-NetworkControllerVirtualNetwork -ConnectionUri $u -ResourceId probe-vnet
$ref = New-Object Microsoft.Windows.NetworkController.Subnet
$ref.ResourceRef = $vn.Properties.Subnets[0].ResourceRef
$np = New-Object Microsoft.Windows.NetworkController.NetworkInterfaceProperties
$np.PrivateMacAllocationMethod = 'Dynamic'
$ip = New-Object Microsoft.Windows.NetworkController.NetworkInterfaceIpConfiguration
$ip.ResourceId = 'probe-ip'
$ip.Properties = New-Object Microsoft.Windows.NetworkController.NetworkInterfaceIpConfigurationProperties
$ip.Properties.PrivateIPAddress = '192.168.100.10'
$ip.Properties.PrivateIPAllocationMethod = 'Static'
$ip.Properties.Subnet = $ref
$np.IpConfigurations = @($ip)
New-NetworkControllerNetworkInterface -ConnectionUri $u -ResourceId 'probe-nic-01' -Properties $np -Force -PassInnerException | Out-Null
Start-Sleep 5
$nic = Get-NetworkControllerNetworkInterface -ConnectionUri $u -ResourceId probe-nic-01
"nic: instanceId=$($nic.InstanceId) mac=$($nic.Properties.PrivateMacAddress) prov=$($nic.Properties.ProvisioningState)"
```

Run the same block again with `probe-ip2`, `192.168.100.11` and `probe-nic-02`.

```text
nic: instanceId=8bfae8ce-658b-460f-a8c0-27f7903d9d6c mac=001DD84F0005 prov=Succeeded
nic: instanceId=2658d65f-67d8-406b-88b2-f84cf1f81998 mac=001DD84F0007 prov=Succeeded
```
<!-- ev: nics -->

Note each interface's instance ID and MAC address: step 3 gives them to the VMs. The lab paired them like this:

| VM | Network interface | Address | Instance ID | MAC address |
|---|---|---|---|---|
| `sdn-vm-b` (node 2) | `probe-nic-01` | `192.168.100.10` | `8bfae8ce-658b-460f-a8c0-27f7903d9d6c` | `001DD84F0005` |
| `sdn-vm-a` (node 1) | `probe-nic-02` | `192.168.100.11` | `2658d65f-67d8-406b-88b2-f84cf1f81998` | `001DD84F0007` |

Caption: VMs and their Network Controller network interfaces.

## Step 3: Create the two VMs with their port profiles

On node 1, build a bootable disk for each VM on the shared volume, as in chapter 24: `C:\ClusterStorage\S2D-CSV\sdn-vm-a\sdn-vm-a.vhdx` and `C:\ClusterStorage\S2D-CSV\sdn-vm-b\sdn-vm-b.vhdx`, each with the computer name in its unattend file. Applying the image took 2.1 and 2.2 minutes.

Then create each VM on the node that will run it: `sdn-vm-a` on node 1 with `probe-nic-02`, and `sdn-vm-b` on node 2 with `probe-nic-01`. The script gives the VM adapter the interface's MAC address and adds the port profile whose `ProfileId` is the interface's instance ID, then starts the VM, waits for the guest and sets its static address with the distributed router as gateway. The guest's MTU is 1400 bytes, leaving room for the VXLAN headers. Save it as a script file, for example `new-sdn-vm.ps1`, and run it on node 1 with `-Vm sdn-vm-a -Mac 001DD84F0007 -Iid 2658d65f-67d8-406b-88b2-f84cf1f81998 -Ip 192.168.100.11`, and on node 2 with `-Vm sdn-vm-b -Mac 001DD84F0005 -Iid 8bfae8ce-658b-460f-a8c0-27f7903d9d6c -Ip 192.168.100.10`. Use your own instance IDs and MAC addresses from step 2:

```powershell
param([string]$Vm, [string]$Mac, [string]$Iid, [string]$Ip)
$dir = "C:\ClusterStorage\S2D-CSV\$Vm"
New-VM -Name $Vm -Generation 2 -MemoryStartupBytes 2GB -VHDPath "$dir\$Vm.vhdx" -Path C:\ClusterStorage\S2D-CSV -SwitchName vSwitch-External | Out-Null
Set-VM -Name $Vm -StaticMemory -ProcessorCount 2
Set-VMNetworkAdapter -VMName $Vm -StaticMacAddress $Mac
$a = Get-VMNetworkAdapter -VMName $Vm
$FeatureId = '9940cd46-8b06-43bb-b9d5-93d50381fd56'
$f = Get-VMSystemSwitchExtensionPortFeature -FeatureId $FeatureId
$f.SettingData.ProfileId = "{$Iid}"; $f.SettingData.NetCfgInstanceId = '{56785678-a0e5-4a26-bc9b-c0cba27311a3}'
$f.SettingData.CdnLabelString = 'TestCdn'; $f.SettingData.CdnLabelId = 1111; $f.SettingData.ProfileName = 'Testprofile'
$f.SettingData.VendorId = '{1FA41B39-B444-4E43-B35A-E1F7985FD548}'; $f.SettingData.VendorName = 'NetworkController'; $f.SettingData.ProfileData = 1
Add-VMSwitchExtensionPortFeature -VMSwitchExtensionFeature $f -VMNetworkAdapter $a | Out-Null
Start-VM $Vm
$start = Get-Date
do { $r = Invoke-Command -VMName $Vm -Credential $cred -EA SilentlyContinue { $env:COMPUTERNAME }; if (-not $r) { Start-Sleep 20 } } until ($r -or ((Get-Date)-$start).TotalMinutes -gt 15)
"$Vm guest answered as $r after $([math]::Round(((Get-Date)-$start).TotalMinutes,1)) min"
Invoke-Command -VMName $Vm -Credential $cred {
  param($ip)
  $if = Get-NetAdapter | ? Status -eq Up | select -First 1
  Get-NetIPAddress -InterfaceIndex $if.ifIndex -AddressFamily IPv4 -EA SilentlyContinue | Remove-NetIPAddress -Confirm:$false -EA SilentlyContinue
  New-NetIPAddress -InterfaceIndex $if.ifIndex -IPAddress $ip -PrefixLength 24 -DefaultGateway 192.168.100.1 | Out-Null
  Set-NetIPInterface -InterfaceIndex $if.ifIndex -NlMtu 1400
  Enable-NetFirewallRule -Name FPS-ICMP4-ERQ-In -EA SilentlyContinue
  "guest $env:COMPUTERNAME ip " + ((Get-NetIPAddress -InterfaceIndex $if.ifIndex -AddressFamily IPv4).IPAddress) + " mac " + $if.MacAddress
} -ArgumentList $Ip
```

```text
sdn-vm-a guest answered as SDN-VM-A after 1.1 min
guest SDN-VM-A ip 192.168.100.11 mac 00-1D-D8-4F-00-07
sdn-vm-b guest answered as SDN-VM-B after 1.4 min
guest SDN-VM-B ip 192.168.100.10 mac 00-1D-D8-4F-00-05
```
<!-- ev: vms -->

Both guests had their addresses and the controller's MAC addresses. When each VM started, its node's host agent created the provider host adapters: `Get-ProviderAddress` listed `10.10.11.11` and `10.10.11.12` on VLAN 201 on node 1, and `10.10.12.11` and `10.10.12.12` on VLAN 202 on node 2. Add both VMs to the cluster with `Add-ClusterVirtualMachineRole -VMName <name> -Name <name>`.

## Step 4: Ping across the zones

From node 1, ping the distributed router and `sdn-vm-b` from inside `sdn-vm-a`. The 1372-byte ping with the don't-fragment flag fills the guest's 1400-byte MTU:

```powershell
Invoke-Command -VMName sdn-vm-a -Credential $cred {
  "from $env:COMPUTERNAME"
  ping -n 4 192.168.100.1
  ping -n 6 192.168.100.10
  ping -n 3 -f -l 1372 192.168.100.10
}
```

```text
from SDN-VM-A

Pinging 192.168.100.1 with 32 bytes of data:
Reply from 192.168.100.1: bytes=32 time=2ms TTL=128
...
    Packets: Sent = 4, Received = 4, Lost = 0 (0% loss),

Pinging 192.168.100.10 with 32 bytes of data:
Reply from 192.168.100.10: bytes=32 time=18ms TTL=128
Reply from 192.168.100.10: bytes=32 time=3ms TTL=128
...
    Packets: Sent = 6, Received = 6, Lost = 0 (0% loss),

Pinging 192.168.100.10 with 1372 bytes of data:
Reply from 192.168.100.10: bytes=1372 time=2ms TTL=128
...
    Packets: Sent = 3, Received = 3, Lost = 0 (0% loss),
```
<!-- ev: ping -->

`sdn-vm-a` in `eu-de-2` reached `sdn-vm-b` in `eu-de-3` with no loss, at 2 to 3 milliseconds.

## Step 5: Live-migrate a VM to the other zone with a ping running

On node 1, start a ping from `sdn-vm-a` to `sdn-vm-b` every half second, move `sdn-vm-b` to node 1 in `eu-de-2`, wait, move it back to node 2 in `eu-de-3`, and count the lost replies:

```powershell
$s = New-PSSession -VMName sdn-vm-a -Credential $cred
$job = Invoke-Command -Session $s -AsJob { $out = @(); $t0 = Get-Date; for ($i=0; $i -lt 200; $i++) { $r = ping -n 1 -w 500 192.168.100.10 | Select-String 'Reply from 192.168.100.10'; $out += ("{0:N1} {1}" -f ((Get-Date)-$t0).TotalSeconds, $(if ($r) {'ok'} else {'LOST'})); Start-Sleep -Milliseconds 400 }; $out }
$t0 = Get-Date; Start-Sleep 15
"$([math]::Round(((Get-Date)-$t0).TotalSeconds,1)) s: live-migrate sdn-vm-b to node1 (eu-de-2)"
$m = Measure-Command { Move-ClusterVirtualMachineRole -Name sdn-vm-b -Node poc-s2d-bm-spik -MigrationType Live | Out-Null }
"$([math]::Round(((Get-Date)-$t0).TotalSeconds,1)) s: done in $([math]::Round($m.TotalSeconds,1)) s; owner $((Get-ClusterGroup sdn-vm-b).OwnerNode)"
Start-Sleep 20
"$([math]::Round(((Get-Date)-$t0).TotalSeconds,1)) s: live-migrate sdn-vm-b back to node2 (eu-de-3)"
$m = Measure-Command { Move-ClusterVirtualMachineRole -Name sdn-vm-b -Node s2d-bm-n2 -MigrationType Live | Out-Null }
"$([math]::Round(((Get-Date)-$t0).TotalSeconds,1)) s: done in $([math]::Round($m.TotalSeconds,1)) s; owner $((Get-ClusterGroup sdn-vm-b).OwnerNode)"
$res = $job | Wait-Job | Receive-Job
Remove-PSSession $s
"ping samples: $($res.Count), lost: $(@($res | ? { $_ -like '*LOST' }).Count)"
"lost samples (seconds since ping start): " + (($res | ? { $_ -like '*LOST' }) -join ', ')
```

```text
15 s: live-migrate sdn-vm-b to node1 (eu-de-2)
18.8 s: done in 3.8 s; owner poc-s2d-bm-spik
38.9 s: live-migrate sdn-vm-b back to node2 (eu-de-3)
44.4 s: done in 5.6 s; owner s2d-bm-n2
ping samples: 200, lost: 16
lost samples (seconds since ping start): 17.6 LOST, 18.1 LOST, 18.6 LOST, 19.1 LOST, 19.6 LOST, 20.1 LOST, 20.6 LOST, 21.1 LOST, 21.6 LOST, 42.1 LOST, 42.6 LOST, 43.1 LOST, 43.6 LOST, 44.1 LOST, 44.6 LOST, 45.1 LOST
```
<!-- ev: migrate -->

The moves took 3.8 and 5.6 seconds, and `sdn-vm-b` kept `192.168.100.10` in both zones. The ping lost 9 samples, about 4.5 seconds, around the first move and 7 samples, about 3.5 seconds, around the second. Chapter 25's VLAN interface pattern lost the VM's network entirely on the same move across zones.

## Step 6: Route the virtual network to an appliance address

On node 2, create a third network interface, `probe-nic-gw`, with the address `192.168.100.4` for the appliance. Then create the route table `probe-rt`, which sends `10.0.0.0/8`, the VPC's addresses, to that address, and attach it to `probe-subnet`:

```powershell
$u = 'https://poc-s2d-bm-nc.poc-s2d-bm.local'
$vn = Get-NetworkControllerVirtualNetwork -ConnectionUri $u -ResourceId probe-vnet
$ref = New-Object Microsoft.Windows.NetworkController.Subnet; $ref.ResourceRef = $vn.Properties.Subnets[0].ResourceRef
$np = New-Object Microsoft.Windows.NetworkController.NetworkInterfaceProperties; $np.PrivateMacAllocationMethod = 'Dynamic'
$ip = New-Object Microsoft.Windows.NetworkController.NetworkInterfaceIpConfiguration; $ip.ResourceId = 'gw-ip'
$ip.Properties = New-Object Microsoft.Windows.NetworkController.NetworkInterfaceIpConfigurationProperties
$ip.Properties.PrivateIPAddress = '192.168.100.4'; $ip.Properties.PrivateIPAllocationMethod = 'Static'; $ip.Properties.Subnet = $ref
$np.IpConfigurations = @($ip)
New-NetworkControllerNetworkInterface -ConnectionUri $u -ResourceId 'probe-nic-gw' -Properties $np -Force -PassInnerException | Out-Null
$nic = Get-NetworkControllerNetworkInterface -ConnectionUri $u -ResourceId probe-nic-gw
"gw nic: instanceId=$($nic.InstanceId) mac=$($nic.Properties.PrivateMacAddress)"
$rt = New-Object Microsoft.Windows.NetworkController.RouteTableProperties
$r = New-Object Microsoft.Windows.NetworkController.Route; $r.ResourceId = 'to-vpc'
$r.Properties = New-Object Microsoft.Windows.NetworkController.RouteProperties
$r.Properties.AddressPrefix = '10.0.0.0/8'; $r.Properties.NextHopType = 'VirtualAppliance'; $r.Properties.NextHopIpAddress = '192.168.100.4'
$rt.Routes = @($r)
$table = New-NetworkControllerRouteTable -ConnectionUri $u -ResourceId 'probe-rt' -Properties $rt -Force -PassInnerException
$vn = Get-NetworkControllerVirtualNetwork -ConnectionUri $u -ResourceId probe-vnet
$vn.Properties.Subnets[0].Properties.RouteTable = $table
New-NetworkControllerVirtualNetwork -ConnectionUri $u -ResourceId probe-vnet -Properties $vn.Properties -Force -PassInnerException | Out-Null
Start-Sleep 5
$vn = Get-NetworkControllerVirtualNetwork -ConnectionUri $u -ResourceId probe-vnet
"subnet route table: $($vn.Properties.Subnets[0].Properties.RouteTable.ResourceRef) vnet=$($vn.Properties.ProvisioningState)"
```

```text
gw nic: instanceId=74354dd3-b3e3-4048-b05b-0a93423e848b mac=001DD84F0009
subnet route table: /routeTables/probe-rt vnet=Succeeded
```
<!-- ev: route-table -->

The subnet used `probe-rt`, and the virtual network was `Succeeded`.

## Step 7: Give the appliance a VPC address

The appliance's second adapter uses chapter 25's pattern: a floating VLAN interface on VLAN 100 in node 1's subnet, with the security group `poc-s2d-bm-vm-sg` from chapter 16 step 2. Run this from your workstation, with `$VMSG` set to that group's ID:

```sh
ibmcloud is bare-metal-server-network-interface-create poc-s2d-bm-spike-02 --subnet poc-s2d-bm-subnet-2 --interface-type vlan \
  --name poc-s2d-bm-sdn-gw-nic --address 10.10.1.21 --auto-delete false --ip-name poc-s2d-bm-sdn-gw-ip --security-groups $VMSG \
  --vlan 100 --allow-interface-to-float true --allow-ip-spoofing false --vpc poc-s2d-bm-vpc --output json \
  | jq -c '{name,vlan,mac_address,ip:.primary_ip.address,float:.allow_interface_to_float,status}'
```

```text
{"name":"poc-s2d-bm-sdn-gw-nic","vlan":100,"mac_address":"02:00:0F:DF:02:D7","ip":"10.10.1.21","float":true,"status":"available"}
```
<!-- ev: gw-vpc-nic -->

The interface was `available` with the address `10.10.1.21` and the MAC address `02:00:0F:DF:02:D7`.

![The Edit network interface panel for poc-s2d-bm-sdn-gw-nic in the IBM Cloud console: subnet poc-s2d-bm-subnet-2, IP spoofing disabled, MAC address 02:00:0F:DF:02:D7, interface type VLAN, VLAN ID 100, and Allow interface to float on.](images/27/console-sdn-gw-interface.png)

## Step 8: Create the appliance VM

On node 1, build the disk `C:\ClusterStorage\S2D-CSV\sdn-gw\sdn-gw.vhdx` as in step 3, with the computer name `SDN-GW`. Then create the VM with two adapters: `sdn`, with the MAC address and port profile of `probe-nic-gw`, and `vpc`, with the VLAN interface's MAC address on access VLAN 100. The script uses the lab's values: replace `001DD84F0009` (and `00-1D-D8-4F-00-09`) and the `ProfileId` with your `probe-nic-gw` MAC address and instance ID from step 6, and `02000FDF02D7` (and `02-00-0F-DF-02-D7`) with your VLAN interface's MAC address from step 7. Inside the guest, the script sets `192.168.100.4` on `sdn` with no gateway, turns on IP forwarding on both adapters, and creates a Windows NAT for the virtual network's addresses:

```powershell
$Vm = 'sdn-gw'; $dir = "C:\ClusterStorage\S2D-CSV\$Vm"
New-VM -Name $Vm -Generation 2 -MemoryStartupBytes 2GB -VHDPath "$dir\$Vm.vhdx" -Path C:\ClusterStorage\S2D-CSV -SwitchName vSwitch-External | Out-Null
Set-VM -Name $Vm -StaticMemory -ProcessorCount 2
Rename-VMNetworkAdapter -VMName $Vm -NewName sdn
Set-VMNetworkAdapter -VMName $Vm -Name sdn -StaticMacAddress 001DD84F0009
$a = Get-VMNetworkAdapter -VMName $Vm -Name sdn
$FeatureId = '9940cd46-8b06-43bb-b9d5-93d50381fd56'
$f = Get-VMSystemSwitchExtensionPortFeature -FeatureId $FeatureId
$f.SettingData.ProfileId = '{74354dd3-b3e3-4048-b05b-0a93423e848b}'; $f.SettingData.NetCfgInstanceId = '{56785678-a0e5-4a26-bc9b-c0cba27311a3}'
$f.SettingData.CdnLabelString = 'TestCdn'; $f.SettingData.CdnLabelId = 1111; $f.SettingData.ProfileName = 'Testprofile'
$f.SettingData.VendorId = '{1FA41B39-B444-4E43-B35A-E1F7985FD548}'; $f.SettingData.VendorName = 'NetworkController'; $f.SettingData.ProfileData = 1
Add-VMSwitchExtensionPortFeature -VMSwitchExtensionFeature $f -VMNetworkAdapter $a | Out-Null
Add-VMNetworkAdapter -VMName $Vm -Name vpc -SwitchName vSwitch-External -StaticMacAddress 02000FDF02D7
Set-VMNetworkAdapterVlan -VMName $Vm -VMNetworkAdapterName vpc -Access -VlanId 100
Start-VM $Vm
$start = Get-Date
do { $r = Invoke-Command -VMName $Vm -Credential $cred -EA SilentlyContinue { $env:COMPUTERNAME }; if (-not $r) { Start-Sleep 20 } } until ($r -or ((Get-Date)-$start).TotalMinutes -gt 15)
Invoke-Command -VMName $Vm -Credential $cred {
  $sdn = Get-NetAdapter | ? MacAddress -eq '00-1D-D8-4F-00-09'; $vpc = Get-NetAdapter | ? MacAddress -eq '02-00-0F-DF-02-D7'
  Rename-NetAdapter -Name $sdn.Name -NewName sdn; Rename-NetAdapter -Name $vpc.Name -NewName vpc
  New-NetIPAddress -InterfaceAlias sdn -IPAddress 192.168.100.4 -PrefixLength 24 | Out-Null
  Set-NetIPInterface -InterfaceAlias sdn -NlMtu 1400 -Forwarding Enabled
  Set-NetIPInterface -InterfaceAlias vpc -Forwarding Enabled
  $d = Get-Date; do { $a = Get-NetIPAddress -InterfaceAlias vpc -AddressFamily IPv4 -EA SilentlyContinue | ? PrefixOrigin -eq Dhcp; if (-not $a) { Start-Sleep 5 } } until ($a -or ((Get-Date)-$d).TotalSeconds -gt 90)
  "vpc adapter: $($a.IPAddress)/$($a.PrefixLength) gw $((Get-NetRoute -InterfaceAlias vpc -DestinationPrefix 0.0.0.0/0 -EA SilentlyContinue).NextHop)"
  New-NetNat -Name sdn-nat -InternalIPInterfaceAddressPrefix 192.168.100.0/24 | Out-Null
  Get-NetNat | ft -HideTableHeaders Name, InternalIPInterfaceAddressPrefix, Active
}
```

```text
vpc adapter: / gw

sdn-nat 192.168.100.0/24                   True
```
<!-- ev: gw-vm -->

The NAT was active, but after 90 seconds the `vpc` adapter still had no address: VPC DHCP did not answer it. Step 9 fixes that. The VM's settings show the two adapters:

![Settings for sdn-gw: two network adapters, sdn and vpc, both on vSwitch-External; vpc is selected and Enable virtual LAN identification is ticked with VLAN ID 100.](images/27/sdn-gw-network-adapters.png)

## Step 9: Mark the VPC adapter as unmanaged and test the path

Once the SDN extension is on a host's switch, a VM adapter with no port profile carried no traffic in the lab: the `vpc` adapter got no DHCP answer. An adapter that the Network Controller does not manage gets the profile with an all-zero `ProfileId` and `ProfileData` 2. Chapter 25's VM already had that profile and kept working; a new adapter such as `vpc` does not have it. On node 1, add it and renew the guest's address:

```powershell
$a = Get-VMNetworkAdapter -VMName sdn-gw -Name vpc
$FeatureId = '9940cd46-8b06-43bb-b9d5-93d50381fd56'
$f = Get-VMSystemSwitchExtensionPortFeature -FeatureId $FeatureId
$f.SettingData.ProfileId = '{00000000-0000-0000-0000-000000000000}'; $f.SettingData.NetCfgInstanceId = '{56785678-a0e5-4a26-bc9b-c0cba27311a3}'
$f.SettingData.CdnLabelString = 'TestCdn'; $f.SettingData.CdnLabelId = 1111; $f.SettingData.ProfileName = 'Testprofile'
$f.SettingData.VendorId = '{1FA41B39-B444-4E43-B35A-E1F7985FD548}'; $f.SettingData.VendorName = 'NetworkController'; $f.SettingData.ProfileData = 2
Add-VMSwitchExtensionPortFeature -VMSwitchExtensionFeature $f -VMNetworkAdapter $a | Out-Null
Invoke-Command -VMName sdn-gw -Credential $cred {
  ipconfig /renew vpc | Out-Null
  $d = Get-Date; do { $x = Get-NetIPAddress -InterfaceAlias vpc -AddressFamily IPv4 -EA SilentlyContinue | ? PrefixOrigin -eq Dhcp; if (-not $x) { Start-Sleep 5 } } until ($x -or ((Get-Date)-$d).TotalSeconds -gt 90)
  "vpc adapter: $($x.IPAddress)/$($x.PrefixLength) gw $((Get-NetRoute -InterfaceAlias vpc -DestinationPrefix 0.0.0.0/0 -EA SilentlyContinue).NextHop)"
  "appliance -> DC 10.10.1.6: " + (Test-NetConnection 10.10.1.6 -InformationLevel Quiet -WarningAction SilentlyContinue)
  "appliance -> sdn-vm-b 192.168.100.10: " + (Test-NetConnection 192.168.100.10 -InformationLevel Quiet -WarningAction SilentlyContinue)
}
```

```text
vpc adapter: 10.10.1.21/24 gw 10.10.1.1
appliance -> DC 10.10.1.6: True
appliance -> sdn-vm-b 192.168.100.10: True
```
<!-- ev: unmanaged -->

The appliance had `10.10.1.21` from VPC DHCP and reached both networks. Now test from `sdn-vm-b` on node 2, in the other zone: an LDAP connection to the domain controller, an SMB connection to the file server, and the route the packets take:

```powershell
Invoke-Command -VMName sdn-vm-b -Credential $cred {
  "TCP 389 to DC: " + (Test-NetConnection 10.10.1.6 -Port 389 -InformationLevel Quiet -WarningAction SilentlyContinue)
  "TCP 445 to file server 10.10.1.8: " + (Test-NetConnection 10.10.1.8 -Port 445 -InformationLevel Quiet -WarningAction SilentlyContinue)
  tracert -d -h 4 -w 500 10.10.1.6
}
```

```text
TCP 389 to DC: True
TCP 445 to file server 10.10.1.8: True

Tracing route to 10.10.1.6 over a maximum of 4 hops

  1    <1 ms    <1 ms    <1 ms  192.168.100.1
  2     2 ms     2 ms     2 ms  192.168.100.4
  3     4 ms     3 ms     3 ms  10.10.1.6

Trace complete.
```
<!-- ev: vpc-path -->

`sdn-vm-b` reached the domain controller and the file server. The route went from the distributed router `192.168.100.1` to the appliance `192.168.100.4` and then to the domain controller. The VPC sees this traffic as coming from `10.10.1.21`, so VPC hosts cannot open connections to the VMs' `192.168.100.x` addresses.

The controller showed all three network interfaces as `Success`:

```powershell
Get-NetworkControllerNetworkInterface -ConnectionUri https://poc-s2d-bm-nc.poc-s2d-bm.local | % { "nic {0} ip={1} cfg={2}" -f $_.ResourceId, $_.Properties.IpConfigurations[0].Properties.PrivateIPAddress, $_.Properties.ConfigurationState.Status }
```

```text
nic probe-nic-01 ip=192.168.100.10 cfg=Success
nic probe-nic-02 ip=192.168.100.11 cfg=Success
nic probe-nic-gw ip=192.168.100.4 cfg=Success
```
<!-- ev: nic-state -->

Hyper-V Manager on node 1 and Failover Cluster Manager show the three VMs. The screenshots were taken after a later drain of node 2 had moved every role to node 1, so both test VMs ran on node 1:

![Hyper-V Manager on POC-S2D-BM-SPIK listing sdn-gw, sdn-vm-a and sdn-vm-b as Running, with the lab's other VMs.](images/27/hyperv-manager-sdn-vms.png)

![Failover Cluster Manager, Roles view sorted by name: sdn-vm-a and sdn-vm-b are Virtual Machine roles, Running, owned by poc-s2d-bm-spik.](images/27/failover-cluster-sdn-vms.png)

`sdn-gw` is not a cluster role. The appliance is one VM on one node. If it or node 1 stops, VMs on the virtual network lose the VPC until the appliance runs again. Its VLAN interface floats only between servers in node 1's zone, so the appliance cannot run on node 2.

## If it fails

- **`New-NetworkControllerNetworkInterface` fails with `SubnetIsRequired`:** the IP configuration's subnet was not a reference object. Build it with `New-Object Microsoft.Windows.NetworkController.Subnet` and set only `ResourceRef`, as in step 2.
- **A network interface stays in `Failure` and the VMs cannot ping each other:** check the provider VLAN interfaces in the VPC as in chapter 26 step 2. In the lab, one stuck `pending` and one that had learned another MAC address blocked all traffic to node 2 until they were created again.
- **A new VM adapter that is not on the virtual network gets no traffic:** give it the unmanaged port profile, as in step 9.

## Next steps

Leave the VMs, the virtual network and the appliance in place. The lab's resources are removed together in the last chapter of the series.

Next: [Manage the Hyper-V cluster and VMs with SCVMM 2025](28-manage-the-cluster-with-scvmm.md).

## Where these come from

- Use network virtual appliances on a virtual network, Microsoft Learn: [https://learn.microsoft.com/en-us/windows-server/networking/sdn/manage/use-network-virtual-appliances-on-a-vn](https://learn.microsoft.com/en-us/windows-server/networking/sdn/manage/use-network-virtual-appliances-on-a-vn)
- Hyper-V Network Virtualization technical details, Microsoft Learn: [https://learn.microsoft.com/en-us/windows-server/networking/sdn/technologies/hyper-v-network-virtualization/hyperv-network-virtualization-technical-details-windows-server](https://learn.microsoft.com/en-us/windows-server/networking/sdn/technologies/hyper-v-network-virtualization/hyperv-network-virtualization-technical-details-windows-server)
- Network Controller on Failover Clustering, Microsoft Learn: [https://learn.microsoft.com/en-us/windows-server/networking/sdn/technologies/network-controller/network-controller-failover-clustering](https://learn.microsoft.com/en-us/windows-server/networking/sdn/technologies/network-controller/network-controller-failover-clustering)
