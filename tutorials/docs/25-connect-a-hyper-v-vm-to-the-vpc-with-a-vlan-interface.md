# Connect a Hyper-V VM to the VPC with a VLAN interface

<!-- evidence: executed where=S2D-BM-CLUSTER lab, eu-de date=2026-11-26 -->

Give a Hyper-V VM its own VPC address with a VLAN interface on the external switch, then move it between bare metal servers and keep the address.

Time: 1 hour. This is a chapter of the series "Run VMs on the lab". By the end you will have:

- a floating VLAN interface in the VPC with the address `10.10.1.20` and the security group `poc-s2d-bm-vm-sg`;
- the VM `poc-s2d-bm-vm-02` on VLAN 100 with the address `10.10.1.20`, reachable from the domain controller, the other node and your VPN client;
- a live migration to a server in the same zone that kept the address, and one to the other zone that lost it.

## Choose how VMs reach the network

Hyper-V has two ways to put VMs on a network that spans several hosts. This chapter uses the first; the SDN chapter uses the second. The table is an approximate mapping for orientation, not an equivalence:

| Pattern | OpenShift | NSX | Hyper-V |
|---|---|---|---|
| VLAN-backed, VM on the physical network | localnet | VLAN-backed segment | External virtual switch, VM adapter tagged with a VLAN ID |
| Overlay, VM network carried between hosts in tunnels | layer2 (UDN or CUDN) | Overlay segment | Hyper-V SDN: Network Controller with VXLAN virtual networks |

On IBM Cloud VPC, the VLAN-backed pattern needs one more object than on a physical switch. VPC delivers traffic only to addresses that it knows, so each VM gets a VLAN interface: a VPC object tied to the server's physical interface by a VLAN ID, with its own subnet address, MAC address and security group. A VLAN interface belongs to one subnet, and a subnet to one zone.

![The VM's adapter is tagged VLAN 100 on the external switch of node 1, the VPC VLAN interface gives it 10.10.1.20, the interface floats to the replica server in the same zone, and a move to node 2 in eu-de-3 loses the address.](images/25/vm-vpc-vlan-interface.drawio.svg)

The diagram shows the lab after this chapter. Callout 1 is the VM's network adapter, tagged with VLAN 100 on the external switch of node 1. Callout 2 is the VPC VLAN interface `poc-s2d-bm-vm-02-nic`, which gives the VM the address `10.10.1.20` and the security group `poc-s2d-bm-vm-sg`. Callout 3 is the move in step 6: the interface follows the VM to `poc-s2d-bm-replica`, which is in the same zone. Callout 4 is the move in step 7: node 2 is in the zone `eu-de-3`, and the address does not follow the VM there. [Download the editable diagram](images/25/vm-vpc-vlan-interface.drawio.svg).

## Before you begin

- Chapter 24 is done: `poc-s2d-bm-vm-02` runs on node 1 and answers PowerShell Direct.
- Chapter 16 is done: VLAN 100 is allowed on both nodes' physical interfaces, the security group `poc-s2d-bm-vm-sg` exists, and both nodes have the external switch `vSwitch-External` with a working live migration network list.
- Your workstation shell is logged in to `eu-de` with the CLI home folder from chapter 10.
- For steps 5 and 6 you need a second Hyper-V host in node 1's zone, `eu-de-2`. The lab uses `poc-s2d-bm-replica` (`cx3d-metal-48x128`, `10.10.1.7`), ordered as in chapter 12 with `--pnic-allowed-vlans 100`, joined to the domain, with the Hyper-V role, the same external switch as chapter 16 step 5, the Windows Firewall group "File and Printer Sharing" enabled as in chapter 16 step 7, and a local volume `V:` for VMs.

## Terms used in this tutorial

- **PCI interface:** the physical network interface of a bare metal server in the VPC. Its `allowed_vlans` list says which VLAN IDs it accepts.
- **VLAN interface:** a VPC network interface tied to a PCI interface by a VLAN ID. Traffic tagged with that VLAN ID goes to it. It has its own subnet address, MAC address and security groups.
- **Floating:** a VLAN interface created with `allow_interface_to_float` set can move to another bare metal server. IBM's page says the setting cannot be changed after the interface is created.
- **External virtual switch:** a Hyper-V switch bound to a physical adapter, so VMs on it reach the physical network. With `-AllowManagementOS`, the host shares the adapter through a virtual adapter named `vEthernet (<switch name>)`.
- **Access VLAN:** a VLAN ID set on a VM's network adapter. The switch tags the VM's traffic with that ID and removes the tag on traffic to the VM.
- **Shared-nothing live migration:** a live migration between two Hyper-V hosts that share no storage. `Move-VM -IncludeStorage` copies the disk while the VM runs.
- **Kerberos constrained delegation:** an Active Directory setting that lets one computer act for a user towards named services on another computer. Live migration started from a remote session uses it.

## Step 1: Create the VM's VLAN interface

Create a VLAN interface on node 1 in node 1's subnet, with VLAN ID 100, a fixed address, floating turned on, IP spoofing off and the security group `poc-s2d-bm-vm-sg` from chapter 16 step 2. The interface keeps its own security group rules, which is why VMs have a group of their own.

```sh
SG=$(ibmcloud is security-group poc-s2d-bm-vm-sg --output json | jq -r .id)
ibmcloud is bare-metal-server-network-interface-create poc-s2d-bm-spike-02 --subnet poc-s2d-bm-subnet-2 \
  --interface-type vlan --name poc-s2d-bm-vm-02-nic --address 10.10.1.20 --auto-delete false \
  --ip-name poc-s2d-bm-vm-02-ip --security-groups $SG --vlan 100 --allow-interface-to-float true \
  --allow-ip-spoofing false --vpc poc-s2d-bm-vpc --output json \
  | jq -c '{id,name,interface_type,vlan,allow_interface_to_float,mac_address,ip:.primary_ip.address,status}'
```

```text
{"id":"<nic-id>","name":"poc-s2d-bm-vm-02-nic","interface_type":"vlan","vlan":100,"allow_interface_to_float":true,"mac_address":"02:00:0B:DF:02:D7","ip":"10.10.1.20","status":"available"}
```
<!-- ev: vlan-nic -->

The interface was `available` with VLAN 100, floating on, the address `10.10.1.20` and the MAC address `02:00:0B:DF:02:D7`. Note the MAC address: step 2 gives it to the VM. Node 1 stayed `running`. The console shows the interface on the server's **Networking** tab:

![The bare metal server's network interfaces in the IBM Cloud console: the PCI interface with allowed VLAN 100 and address 10.10.1.4, and the VLAN interface poc-s2d-bm-vm-02-nic of type VLAN (100) with address 10.10.1.20.](images/25/console-node1-network-interfaces.png)

![The Edit network interface panel for poc-s2d-bm-vm-02-nic: IP spoofing disabled, MAC address 02:00:0B:DF:02:D7, interface type VLAN, VLAN ID 100, and Allow interface to float on.](images/25/console-vlan-interface-floating.png)

## Step 2: Connect the VM to the switch on VLAN 100

Stop the VM, give its adapter the VLAN interface's MAC address, connect it to the switch, set VLAN 100, and start it. With the VPC interface's own MAC address, the guest gets its address from VPC DHCP. IBM's page says DHCP does not work with any other MAC address, so a guest with its own MAC address needs a static address.

```powershell
Stop-VM -Name poc-s2d-bm-vm-02
Set-VMNetworkAdapter -VMName poc-s2d-bm-vm-02 -StaticMacAddress 02000BDF02D7
Connect-VMNetworkAdapter -VMName poc-s2d-bm-vm-02 -SwitchName vSwitch-External
Set-VMNetworkAdapterVlan -VMName poc-s2d-bm-vm-02 -Access -VlanId 100
Start-VM -Name poc-s2d-bm-vm-02
Get-VMNetworkAdapter -VMName poc-s2d-bm-vm-02 | Format-Table VMName, SwitchName, MacAddress, DynamicMacAddressEnabled, Status
Get-VMNetworkAdapterVlan -VMName poc-s2d-bm-vm-02 | Format-Table VMName, OperationMode, AccessVlanId
```

```text
VMName           SwitchName       MacAddress   DynamicMacAddressEnabled Status
------           ----------       ----------   ------------------------ ------
poc-s2d-bm-vm-02 vSwitch-External 02000BDF02D7                    False {Ok}

VMName OperationMode AccessVlanId
------ ------------- ------------
              Access          100
```
<!-- ev: adapter -->

The adapter was on `vSwitch-External` with the static MAC address `02000BDF02D7` and access VLAN 100. The VM's settings in Hyper-V Manager show the same:

![Settings for poc-s2d-bm-vm-02, Network Adapter page: virtual switch vSwitch-External and Enable virtual LAN identification selected with VLAN ID 100.](images/25/vm-settings-network-vlan.png)

![Settings for poc-s2d-bm-vm-02, Network Adapter Advanced Features page: Static MAC address 02-00-0B-DF-02-D7.](images/25/vm-settings-advanced-mac.png)

## Step 3: Check the guest's address and what it reaches

Read the guest's address, then ping the domain controller, node 1 and node 2 from inside the guest. `$cred` is the guest's local administrator, as in chapter 24 step 6. The ping rule for ICMP is turned on first, so that other computers can ping the guest.

```powershell
Invoke-Command -VMName poc-s2d-bm-vm-02 -Credential $cred -ScriptBlock {
  Get-NetIPConfiguration | Format-List InterfaceAlias, @{n='IPv4';e={$_.IPv4Address.IPAddress}}, @{n='Gateway';e={$_.IPv4DefaultGateway.NextHop}}
  Set-NetFirewallRule -Name FPS-ICMP4-ERQ-In -Enabled True
  foreach ($t in '10.10.1.6','10.10.1.4','10.10.2.4') { "--- $t"; (ping.exe -n 3 $t) -match 'Packets' | ForEach-Object { $_.Trim() } }
}
```

```text
InterfaceAlias : Ethernet
IPv4           : 10.10.1.20
Gateway        : 10.10.1.1

--- 10.10.1.6
Packets: Sent = 3, Received = 3, Lost = 0 (0% loss),
--- 10.10.1.4
Packets: Sent = 3, Received = 3, Lost = 0 (0% loss),
--- 10.10.2.4
Packets: Sent = 3, Received = 3, Lost = 0 (0% loss),
```
<!-- ev: reach -->

The guest had `10.10.1.20` from VPC DHCP, with the gateway `10.10.1.1`. It reached the domain controller, node 1 and node 2 in the other zone with no loss. From the workstation, through the VPN, `ping -c 3 10.10.1.20` received 3 of 3 replies.

## Step 4: Prepare live migration to a host in the same zone

The replica host is not in the cluster, so the move is a shared-nothing live migration. With Kerberos, the source host acts for you towards the destination. On the domain controller, let node 1 and the replica delegate to each other for the migration service and for file sharing:

```powershell
Import-Module ActiveDirectory
$pairs = @(@('POC-S2D-BM-SPIK','POC-S2D-BM-REPL'), @('POC-S2D-BM-REPL','POC-S2D-BM-SPIK'))
foreach ($p in $pairs) {
  $src = $p[0]; $dst = $p[1]; $fqdn = "$dst.poc-s2d-bm.local".ToLower()
  $spns = @("Microsoft Virtual System Migration Service/$dst", "Microsoft Virtual System Migration Service/$fqdn", "cifs/$dst", "cifs/$fqdn")
  Set-ADComputer -Identity $src -Add @{'msDS-AllowedToDelegateTo' = $spns}
}
```

On the replica, turn on live migration with Kerberos, and on node 1 set Kerberos too:

```powershell
Enable-VMMigration
Set-VMHost -VirtualMachineMigrationAuthenticationType Kerberos -UseAnyNetworkForMigration $true
```
<!-- ev: delegation -->

Both computer accounts listed the four service names in `msDS-AllowedToDelegateTo`, and the replica reported `VirtualMachineMigrationEnabled : True` with `Kerberos`.

## Step 5: Move the VM to the replica host with a ping running

Start a ping to `10.10.1.20` from your workstation. Then, on node 1, take the VM out of the cluster (the VM stays) and move it with its disk to the replica.

```powershell
Remove-ClusterGroup -Name poc-s2d-bm-vm-02 -RemoveResources -Force
Move-VM -Name poc-s2d-bm-vm-02 -DestinationHost poc-s2d-bm-repl -IncludeStorage -DestinationStoragePath V:\Hyper-V\poc-s2d-bm-vm-02
Get-VM -ComputerName poc-s2d-bm-repl -Name poc-s2d-bm-vm-02 | Format-Table ComputerName, Name, State
```

```text
ComputerName    Name               State
------------    ----               -----
POC-S2D-BM-REPL poc-s2d-bm-vm-02 Running
```
<!-- ev: move-same-zone -->

The move took 40.8 seconds and the VM was `Running` on the replica. The ping lost one reply, sequence 136, during the move. The VPC moved the VLAN interface by itself: after the move, `ibmcloud is bare-metal-server-network-interfaces poc-s2d-bm-replica` listed `poc-s2d-bm-vm-02-nic`, and node 1 no longer did.

## Step 6: Move the VM back and make it a cluster role again

On the replica, move the VM back to the shared volume on node 1. Then, on node 1, add it to the cluster.

```powershell
Move-VM -Name poc-s2d-bm-vm-02 -DestinationHost poc-s2d-bm-spik -IncludeStorage -DestinationStoragePath C:\ClusterStorage\S2D-CSV\poc-s2d-bm-vm-02
```

```powershell
Add-ClusterVirtualMachineRole -VMName poc-s2d-bm-vm-02 | Format-Table Name, OwnerNode, State
```

```text
Name             OwnerNode        State
----             ---------        -----
poc-s2d-bm-vm-02 poc-s2d-bm-spik Online
```
<!-- ev: move-back -->

The move back took 70.3 seconds, and the ping running during it lost no replies. The VLAN interface was listed on node 1 again, and the role was `Online`:

![Failover Cluster Manager, Roles view of S2D-BM-CLUSTER: poc-s2d-bm-vm-02 Running on poc-s2d-bm-spik.](images/25/failover-cluster-roles.png)

## Step 7: See what happens on a move to the other zone

Node 2 is in `eu-de-3`. Live-migrate the VM to it with the cluster, and ping it from your workstation.

```powershell
Move-ClusterVirtualMachineRole -Name poc-s2d-bm-vm-02 -Node s2d-bm-n2 -MigrationType Live | Format-Table Name, OwnerNode, State
```

```text
Name             OwnerNode  State
----             ---------  -----
poc-s2d-bm-vm-02 s2d-bm-n2 Online
```
<!-- ev: move-other-zone -->

The migration took 8.9 seconds and succeeded, but the VM lost its network: the workstation's ping got no replies, and pings from inside the guest got "Destination host unreachable". The VLAN interface stayed on node 1, because node 2 has no interface in node 1's subnet. Move the VM back to node 1 with the same command and `-Node poc-s2d-bm-spik`; in the lab, the ping then received 10 of 10 replies.

A VM keeps its VPC address only between servers in the same zone. A cluster whose VMs use this pattern keeps its nodes in one zone. A cluster across zones needs the overlay pattern in the SDN chapter.

## If it fails

- **A live migration fails with "A cluster network is not available for this operation":** the switch change left the live migration network list empty. Set `MigrationNetworkOrder` as in chapter 16 step 5.
- **`Move-VM` fails with "Failed to create folder" and "The network path was not found":** the destination's Windows Firewall blocks file sharing. IBM's stock Windows image ships with the "File and Printer Sharing (SMB-In)" rule disabled. Run `Enable-NetFirewallRule -DisplayGroup "File and Printer Sharing"` on the destination.
- **The guest gets no address:** check the VLAN ID on the VM adapter, VLAN 100 in `allowed_vlans` of the PCI interface of the server that runs the VM, and the VM adapter's MAC address against the VLAN interface's.

## Next steps

Leave the VLAN interface, the switch and the VM in place. The lab's resources are removed together in the last chapter of the series.

Next: [Deploy the Hyper-V Network Controller on the cluster](26-deploy-the-network-controller-on-the-cluster.md).

## Where these come from

- Networking overview for Bare Metal Servers on VPC, IBM Cloud Docs: [https://cloud.ibm.com/docs/vpc?topic=vpc-bare-metal-servers-network](https://cloud.ibm.com/docs/vpc?topic=vpc-bare-metal-servers-network)
- Set up hosts for live migration without Failover Clustering, Microsoft Learn: [https://learn.microsoft.com/en-us/windows-server/virtualization/hyper-v/deploy/set-up-hosts-for-live-migration-without-failover-clustering](https://learn.microsoft.com/en-us/windows-server/virtualization/hyper-v/deploy/set-up-hosts-for-live-migration-without-failover-clustering)
