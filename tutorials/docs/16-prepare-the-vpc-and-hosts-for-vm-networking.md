# Prepare the VPC and Hyper-V hosts for VM networking

<!-- evidence: blocked reason="the rebuild runs this chapter as written; each command was run on its own in chapters 25 and 26 on 26 and 27 November 2026" -->

Allow VLANs, route the cluster IPs, turn on IP spoofing, create the external switch and set jumbo frames so that VMs on the cluster reach the VPC.

Chapter 16 of the series. Time: 1 hour, including one maintenance window for steps 5 and 6.

By the end of this chapter you will have:

- the VLAN IDs 100, 201 and 202 allowed on the physical interface of both nodes, and IP spoofing on;
- the security group `poc-s2d-bm-vm-sg` for the VPC interfaces of VMs;
- a `/32` route for each cluster IP address in the default routing table and in a transit gateway ingress routing table;
- the external virtual switch `vSwitch-External` on both nodes, with jumbo frames and a working live migration network list;
- the Windows Firewall group "File and Printer Sharing" on both nodes.

Chapters 20 to 27 use these objects and no longer create them. `provision.sh` and `configure-and-test.ps1` build the same objects: steps 1 to 4 are what `provision.sh` runs after it orders the nodes, and steps 5 to 7 are what `configure-and-test.ps1` runs after the volume exists.

![The VPC objects (host and VM security groups, the default routing table with /32 cluster IP routes, and the transit gateway ingress table) and, for one node, the firewall group, the host virtual adapter with jumbo frames, the external virtual switch, the PCI interface with allowed VLANs and IP spoofing, and the VLANs it carries.](images/16/platform-vpc-and-host.drawio.svg)

The diagram shows the objects of this chapter. Callout 1 is the two security groups, one for hosts and one for the VLAN interfaces of VMs. Callout 2 is the `/32` routes that send each cluster IP to its node, in the default table and in the transit gateway ingress table. Callout 3 is the PCI interface of a node, which allows VLANs 100, 201 and 202 and has IP spoofing on. The node also has the external switch, the host adapter with jumbo frames and the firewall group. [Download the editable diagram](images/16/platform-vpc-and-host.drawio.svg).

## Before you begin

- Chapter 15 is done: the pool and the volume `S2D-CSV` exist and `Cluster Group` is online.
- Your workstation shell is logged in to `eu-de` with the CLI home folder from chapter 10. Steps 1 to 4 run there.
- Your account holds the `IP Spoofing Operator` role. Only that role can turn IP spoofing on, even for an administrator.
- You have the SSH session on the domain controller from chapter 14, with `$DomainCred`, `$Node1IP` and `$Node2IP` set. Steps 5 to 7 send commands to the nodes from there.
- Steps 5 and 6 each cut a node's network for several seconds. Do them in a maintenance window.
- Node 1 is `poc-s2d-bm-spike-02` in the VPC and node 2 is `s2d-bm-n2`. The names of their PCI interfaces differ in your account: take them from the command in step 1.

## Terms used in this tutorial

- **PCI interface:** the physical network interface of a bare metal server in the VPC. Its `allowed_vlans` list says which VLAN IDs it accepts.
- **VLAN interface:** a VPC network interface tied to a PCI interface by a VLAN ID. It has its own subnet address, MAC address and security groups.
- **IP spoofing:** a setting on a VPC network interface. With it on, the server may send and receive traffic for addresses other than the interface's own.
- **Cluster IP address:** an address that the cluster name answers on. The VPC does not know that a node answers for it.
- **/32 route:** a VPC route for one address. Its next hop is the address of the node that holds it. A VPC route does not apply to traffic inside one subnet.
- **Default routing table:** the table that every VPC has. Its routes apply to traffic that leaves each zone's subnets.
- **Transit gateway ingress table:** a custom routing table that applies to traffic that arrives from a transit gateway, such as VPN clients and other VPCs.
- **External virtual switch:** a Hyper-V switch bound to a physical adapter, so VMs on it reach the physical network. With `-AllowManagementOS`, the host shares the adapter through a virtual adapter named `vEthernet (<switch name>)`.
- **Jumbo packet value:** an adapter setting. The value 9014 gives an MTU of 9000 bytes.
- **Scheduled task:** a Windows job that starts a program under an account without an interactive sign-in.

## Where the management servers sit

A VPC route does not apply to traffic inside a subnet. A server in the same subnet as a cluster IP therefore cannot reach it through the routes in step 4. The lab's domain controller sits in node 1's subnet, so it reached neither the cluster IP nor the Network Controller address. The design puts every management VSI in a management subnet that holds no cluster IP, and the witness VSI in a third zone. `provision.sh --mgmt-zone auto --witness-vsi` builds that layout, and `configure-and-test.ps1 -WitnessIP` uses it. The chapters of this series keep the lab's layout, in which the domain controller is in node 1's subnet.

## Step 1: Allow the VLANs on both nodes' PCI interfaces

A VLAN ID that is not in `allowed_vlans` gets no traffic. VLAN 100 carries the VMs of chapter 25. VLANs 201 and 202 carry the SDN provider network of chapter 26, one per zone. The update replaces the whole list, so send every ID you need. The server stays running. Read the lists first, then update both interfaces.

```sh
ibmcloud is bare-metal-server-network-interfaces poc-s2d-bm-spike-02 --output json | jq -c '.[]|{name,interface_type,allowed_vlans}'
ibmcloud is bare-metal-server-network-interfaces s2d-bm-n2 --output json | jq -c '.[]|{name,interface_type,allowed_vlans}'
ibmcloud is bare-metal-server-network-interface-update poc-s2d-bm-spike-02 <node-1-pci-interface-name> --name <node-1-pci-interface-name> --allowed-vlans 100,201,202 --output json | jq -c '{name,interface_type,allowed_vlans,status}'
ibmcloud is bare-metal-server-network-interface-update s2d-bm-n2 <node-2-pci-interface-name> --name <node-2-pci-interface-name> --allowed-vlans 100,201,202 --output json | jq -c '{name,allowed_vlans}'
```
<!-- ev: allowed-vlans -->

Look at the `allowed_vlans` field of each update: it lists 100, 201 and 202, and `status` is `available`. The lab ran this command with the lists `100`, `100,201` and `100,202`; the chapter's list of three IDs is the value the rebuild runs. A test that sent only `101` to a list of `[100]` left `[101]`.
<!-- ev: replace -->

The console shows the list on the server's **Networking** tab. Look at the `Allowed VLANs` column of the row of type `PCI`. The screenshot shows node 1 with `100, 201`, the value that the lab held for node 1 at that time.

![The Networking tab of the bare metal server poc-s2d-bm-spike-02 in the IBM Cloud console: the PCI interface guts-uncivil-gulp-unseen on poc-s2d-bm-subnet-2 at 10.10.1.4, status Available, allowed VLANs 100 and 201, one security group; the next row is a VLAN (100) interface.](images/16/console-node1-pci-interface.png)

## Step 2: Create the security group for VMs

A VLAN interface keeps its own security group rules. Create one group for the VLAN interfaces of VMs, separate from the group on the hosts. It allows the private range in and everything out.

```sh
SG=$(ibmcloud is security-group-create poc-s2d-bm-vm-sg poc-s2d-bm-vpc --resource-group-name poc-s2d-bm-rg --output json | jq -r .id)
ibmcloud is security-group-rule-add $SG inbound all --remote 10.0.0.0/8 --output json | jq -c '{direction,protocol,remote}'
ibmcloud is security-group-rule-add $SG outbound all --remote 0.0.0.0/0 --output json | jq -c '{direction,protocol,remote}'
```

```text
{"direction":"inbound","protocol":"icmp_tcp_udp","remote":{"cidr_block":"10.0.0.0/8"}}
{"direction":"outbound","protocol":"icmp_tcp_udp","remote":{"cidr_block":"0.0.0.0/0"}}
```
<!-- ev: vm-sg -->

The CLI stored `all` as `icmp_tcp_udp` in both rules. A new security group has no rules, so the group allows nothing until the two rules exist. In the console, the **Rules** tab of `poc-s2d-bm-vm-sg` lists the two rules. Look at the `Source` column of the inbound rule.

![The Rules tab of the security group poc-s2d-bm-vm-sg in the IBM Cloud console: one inbound rule, ICMP-TCP-UDP, CIDR block 10.0.0.0/8; one outbound rule, ICMP-TCP-UDP, to 0.0.0.0/0.](images/16/console-vm-sg-rules.png)

## Step 3: Turn on IP spoofing on both nodes' PCI interfaces

A node answers for the cluster IPs, which are not its own addresses. Without IP spoofing the VPC drops that traffic. Turn it on for both PCI interfaces:

```sh
ibmcloud is bare-metal-server-network-interface-update poc-s2d-bm-spike-02 <node-1-pci-interface-name> --name <node-1-pci-interface-name> --allow-ip-spoofing true --output json | jq -c '{name,allow_ip_spoofing}'
ibmcloud is bare-metal-server-network-interface-update s2d-bm-n2 <node-2-pci-interface-name> --name <node-2-pci-interface-name> --allow-ip-spoofing true --output json | jq -c '{name,allow_ip_spoofing}'
```

```text
{"name":"guts-uncivil-gulp-unseen","allow_ip_spoofing":true}
{"name":"stimulus-impromptu-spectacle-seesaw","allow_ip_spoofing":true}
```
<!-- ev: spoofing -->

Both updates printed `allow_ip_spoofing` as `true`. The names are the lab's; yours differ. In the console, the edit panel of the PCI interface shows the setting. Look at the toggle `Allow IP spoofing`. The panel was opened to read it and closed with **Cancel**.

![The Edit network interface panel of the PCI interface guts-uncivil-gulp-unseen of node 1 in the IBM Cloud console: Allow IP spoofing is Enabled, MAC address 02:00:02:DF:02:D7, interface type PCI, and the security groups list with poc-s2d-bm-sg selected.](images/16/console-node1-ip-spoofing.png)

## Step 4: Route each cluster IP to its node

The cluster IPs are `10.10.1.50` in node 1's subnet and `10.10.2.50` in node 2's subnet. Create a `/32` route for each in the default table, once for every zone, because a route in the default table applies in its own zone. Then create the transit gateway ingress table and give it the same routes, each in the zone of its destination. Run this from your workstation:

```sh
VPC=$(ibmcloud is vpc poc-s2d-bm-vpc --output json | jq -r .id)
DEF=$(ibmcloud is vpc-routing-tables poc-s2d-bm-vpc --output json | jq -r '.[]|select(.is_default).id')
for z in eu-de-1 eu-de-2 eu-de-3; do
  ibmcloud is vpc-routing-table-route-create $VPC $DEF --zone $z --destination 10.10.1.50/32 --action deliver --next-hop 10.10.1.4 --name cip1-$z --output json | jq -c '{name,zone:.zone.name,destination,next_hop:.next_hop.address}'
  ibmcloud is vpc-routing-table-route-create $VPC $DEF --zone $z --destination 10.10.2.50/32 --action deliver --next-hop 10.10.2.4 --name cip2-$z --output json | jq -c '{name,zone:.zone.name,destination,next_hop:.next_hop.address}'
done
RT=$(ibmcloud is vpc-routing-table-create $VPC --name poc-s2d-bm-tgw-ingress --transit-gateway-ingress true --output json | jq -r .id)
ibmcloud is vpc-routing-table-route-create $VPC $RT --zone eu-de-2 --destination 10.10.1.50/32 --action deliver --next-hop 10.10.1.4 --name cip1 --output json | jq -c '{name,zone:.zone.name,destination,next_hop:.next_hop.address}'
ibmcloud is vpc-routing-table-route-create $VPC $RT --zone eu-de-3 --destination 10.10.2.50/32 --action deliver --next-hop 10.10.2.4 --name cip2 --output json | jq -c '{name,zone:.zone.name,destination,next_hop:.next_hop.address}'
```
<!-- ev: cluster-ip-routes -->

Look at each line: `destination` is the cluster IP with `/32`, and `next_hop` is the node's address. List the routes of both tables with `ibmcloud is vpc-routing-table-routes poc-s2d-bm-vpc <table id>` and check that every route's `lifecycle_state` is `stable`. In the lab, the default table held these six routes and the ingress table held `cip1` in `eu-de-2` and `cip2` in `eu-de-3`, all `stable`; the lab's two cluster nodes were `10.10.1.4` and `10.10.2.4`.

The **Routing tables** page of the console shows the default table's routes. Look at the `Destination`, `Zone` and `Next hop` columns of the rows `cip1-*` and `cip2-*`: `10.10.1.50/32` goes to `10.10.1.4` and `10.10.2.50/32` to `10.10.2.4`, in each of the three zones. The rows `ncrest-*` and `ncrest2-*` belong to chapter 26.

![The default routing table of poc-s2d-bm-vpc in the IBM Cloud console, first 10 of 12 routes, all Stable with action Deliver: cip1-eu-de-1, -2 and -3 for 10.10.1.50/32 to 10.10.1.4; cip2-eu-de-1, -2 and -3 for 10.10.2.50/32 to 10.10.2.4; ncrest-eu-de-1, -2 and -3 for 10.10.1.60/32 to 10.10.1.4; and ncrest2-eu-de-1 for 10.10.2.60/32 to 10.10.2.4.](images/16/console-default-routes-cluster-ip.png)

A VPC route has one fixed next hop, so a cluster IP answers only while its node owns it. After a failover, change the next hop to the node that now owns the address. The routes do not apply inside a subnet: computers in `10.10.1.0/24`, such as the domain controller, cannot reach `10.10.1.50`.

## Step 5: Create the external switch on each node

Create the switch from a scheduled task that runs as SYSTEM, because the SSH or RDP session drops while the host's address moves to the new virtual adapter. The task writes what it saw to a log. Run this on node 1, wait a minute, read the log, then do the same on node 2.

```powershell
$body = @'
Start-Transcript -Path C:\Windows\Temp\vswitch.log -Force
$t = Measure-Command { New-VMSwitch -Name vSwitch-External -NetAdapterName Ethernet -AllowManagementOS $true | Format-Table Name, SwitchType, NetAdapterInterfaceDescription, AllowManagementOS }
"New-VMSwitch took $([math]::Round($t.TotalSeconds,1)) s"
Start-Sleep 30
Get-NetAdapter | Format-Table Name, InterfaceDescription, MacAddress, Status
Get-NetIPAddress -AddressFamily IPv4 | Where-Object PrefixOrigin -ne WellKnown | Format-Table InterfaceAlias, IPAddress, PrefixOrigin
Get-NetIPInterface -AddressFamily IPv4 -InterfaceAlias 'vEthernet (vSwitch-External)' | Format-Table InterfaceAlias, Dhcp, NlMtu
Get-ClusterNode | Format-Table Name, State
Stop-Transcript
'@
Set-Content -Path C:\Windows\Temp\vswitch.ps1 -Value $body
$a = New-ScheduledTaskAction -Execute powershell.exe -Argument '-NoProfile -ExecutionPolicy Bypass -File C:\Windows\Temp\vswitch.ps1'
Register-ScheduledTask -TaskName MakeVSwitch -Action $a -User SYSTEM -RunLevel Highest -Force | Out-Null
Start-ScheduledTask -TaskName MakeVSwitch
```

Log from node 1 in the lab run:

```text
New-VMSwitch took 10 s

Name                         InterfaceDescription             MacAddress        Status
----                         --------------------             ----------        ------
vEthernet (vSwitch-External) Hyper-V Virtual Ethernet Adapter 02-00-02-DF-02-D7 Up
Ethernet                     Pensando DSC Services Card       02-00-02-DF-02-D7 Up

InterfaceAlias               IPAddress     PrefixOrigin
--------------               ---------     ------------
vEthernet (vSwitch-External) 10.10.1.4             Dhcp
Local Area Connection* 1     169.254.1.192       Manual

InterfaceAlias                  Dhcp NlMtu
--------------                  ---- -----
vEthernet (vSwitch-External) Enabled  1500

Name            State
----            -----
poc-s2d-bm-spik    Up
s2d-bm-n2          Up
```
<!-- ev: switch -->

The switch took 10 seconds on node 1 and 13.7 seconds on node 2. The new virtual adapter took the physical adapter's MAC address, and the host kept its address from VPC DHCP. Both nodes stayed `Up`. The new adapter's MTU was 1500; before the switch, the physical adapter `Ethernet` had an MTU of 9148. Remove the task with `Unregister-ScheduledTask -TaskName MakeVSwitch -Confirm:$false` on each node. In Hyper-V Manager, the switch shows as an external network on the Pensando adapter, shared with the management operating system:

![Virtual Switch Manager on POC-S2D-BM-SPIK: vSwitch-External, connection type External network on the Pensando DSC Services Card, with Allow management operating system to share this network adapter selected.](images/25/virtual-switch-manager.png)

Then check the cluster. In the lab, the cluster had logged its network interfaces as failed while the address moved, its core group `Cluster Group` was left `Failed`, and the list of networks for live migration was empty, so the first live migration failed with "A cluster network is not available for this operation". Start the group and set the list again:

```powershell
Start-ClusterGroup -Name 'Cluster Group' | Format-Table Name, OwnerNode, State
$ids = (Get-ClusterNetwork | Sort-Object Name | ForEach-Object { $_.Id }) -join ';'
Get-ClusterResourceType -Name 'Virtual Machine' | Set-ClusterParameter -Name MigrationNetworkOrder -Value $ids
Get-ClusterResourceType -Name 'Virtual Machine' | Get-ClusterParameter -Name MigrationNetworkOrder | Format-List Name, Value
```

```text
Name          OwnerNode  State
----          ---------  -----
Cluster Group s2d-bm-n2 Online

Name  : MigrationNetworkOrder
Value : 6513195a-2f4e-4992-9cb8-5fe0a4e91b9f;32440eeb-09a5-4cc7-a970-2604b09235e3
```
<!-- ev: cluster-repair -->

`Cluster Group` was `Online`, and the list held the IDs of both cluster networks. Failover Cluster Manager shows the two cluster networks, one per zone subnet:

![Failover Cluster Manager, Networks view of S2D-BM-CLUSTER: Cluster Network 1 and Cluster Network 2, both Up, with Cluster Network 1 on 10.10.1.0/24 selected.](images/25/failover-cluster-networks.png)

## Step 6: Set jumbo frames on both nodes

Microsoft's SDN planning page asks for an MTU of at least 1674 bytes on the physical network, so that VXLAN packets of full-size VM frames are not split. Creating the switch left the host's virtual adapter at 1500 bytes, so raise it. Set the adapter's jumbo packet value from a scheduled task that runs as SYSTEM, because the adapter resets and the remote session drops. Run this on node 1, then on node 2:

```powershell
$body = @'
Start-Transcript -Path C:\Windows\Temp\jumbo.log -Force
Set-NetAdapterAdvancedProperty -Name 'vEthernet (vSwitch-External)' -RegistryKeyword '*JumboPacket' -RegistryValue 9014
Start-Sleep 20
Get-NetIPInterface -AddressFamily IPv4 -InterfaceAlias 'vEthernet (vSwitch-External)' | Format-Table InterfaceAlias, NlMtu
Get-ClusterNode | Format-Table Name, State
Stop-Transcript
'@
Set-Content -Path C:\Windows\Temp\jumbo.ps1 -Value $body
$a = New-ScheduledTaskAction -Execute powershell.exe -Argument '-NoProfile -ExecutionPolicy Bypass -File C:\Windows\Temp\jumbo.ps1'
Register-ScheduledTask -TaskName SetJumbo -Action $a -User SYSTEM -RunLevel Highest -Force | Out-Null
Start-ScheduledTask -TaskName SetJumbo
```
<!-- ev: jumbo -->

When the log at `C:\Windows\Temp\jumbo.log` shows `NlMtu` 9000, remove the task with `Unregister-ScheduledTask -TaskName SetJumbo -Confirm:$false`. Turning jumbo frames on reset the adapter in the lab and left `Cluster Group` failed; start it again with `Start-ClusterGroup -Name 'Cluster Group'` and check that its state is `Online`. Then, on node 1, send pings with the don't-fragment flag to node 2's address. The largest size, 8972 bytes, plus 28 bytes of headers makes a 9000-byte packet:

```powershell
foreach ($size in 1472, 1646, 4000, 8000, 8972) { $r = ping.exe -n 2 -f -l $size 10.10.2.4; "{0,5} bytes: {1}" -f $size, (($r -match 'Reply from|needs to be fragmented|timed out' | Select-Object -First 1) -as [string]).Trim() }
```

```text
 1472 bytes: Reply from 10.10.2.4: bytes=1472 time=1ms TTL=126
 1646 bytes: Reply from 10.10.2.4: bytes=1646 time=1ms TTL=126
 4000 bytes: Reply from 10.10.2.4: bytes=4000 time=1ms TTL=126
 8000 bytes: Reply from 10.10.2.4: bytes=8000 time=1ms TTL=126
 8972 bytes: Reply from 10.10.2.4: bytes=8972 time=1ms TTL=126
```
<!-- ev: path-mtu -->

Every size got a reply, so the VPC path between the two zones carries 9000-byte packets. Before node 2's adapter was raised too, every size larger than 1472 bytes timed out: both ends need the setting. With jumbo frames off on both nodes in a later test, network throughput between the zones fell from about 7.3 GB/s to 2.6 GB/s.
<!-- ev: jumbo-perf -->

## Step 7: Turn on file sharing in the Windows Firewall on both nodes

IBM's stock Windows image ships the firewall group "File and Printer Sharing" turned off. With it off, a shared-nothing live migration to a host fails with "The network path was not found". Turn the group on for every Hyper-V host. Run this from the domain controller:

```powershell
foreach ($ip in $Node1IP, $Node2IP) {
    Invoke-Command -ComputerName $ip -Credential $DomainCred -ScriptBlock {
        Enable-NetFirewallRule -DisplayGroup 'File and Printer Sharing'
        Get-NetFirewallRule -DisplayGroup 'File and Printer Sharing' | Group-Object Enabled | Format-Table Name, Count
    }
}
```
<!-- ev: firewall-group -->

Look at the `Name` column of the second command: `True` is the only value for each node. The lab ran the `Enable-NetFirewallRule` command on a standalone host, not on the cluster nodes.

## If it fails

- **A live migration fails with "A cluster network is not available for this operation":** the switch change left the live migration network list empty. Set `MigrationNetworkOrder` as in step 5.
- **Pings larger than 1472 bytes time out in step 6:** the other node's adapter is still at 1500 bytes. Run the jumbo frame task on both nodes.
- **`bare-metal-server-network-interface-update` is refused for `--allow-ip-spoofing`:** the account lacks the `IP Spoofing Operator` role.
- **A cluster IP does not answer from another subnet:** check that both routes of step 4 are `stable`, that IP spoofing is on, and that the client is not in the cluster IP's own subnet.

## Next steps

Leave the objects in place. They are removed with the rest of the lab in the last chapter of the series; the security group and the routes are listed in its ledger.

Next: [Add a third node to the Hyper-V cluster on IBM Cloud](17-add-a-third-node-to-the-cluster.md).

## Where these come from

- Networking overview for Bare Metal Servers on VPC, IBM Cloud Docs: [https://cloud.ibm.com/docs/vpc?topic=vpc-bare-metal-servers-network](https://cloud.ibm.com/docs/vpc?topic=vpc-bare-metal-servers-network)
- ibmcloud is commands for VPC routing tables, IBM Cloud Docs: [https://cloud.ibm.com/docs/vpc?topic=vpc-vpc-reference](https://cloud.ibm.com/docs/vpc?topic=vpc-vpc-reference)
- Plan a Software Defined Network infrastructure, Microsoft Learn: [https://learn.microsoft.com/en-us/azure/azure-local/concepts/plan-software-defined-networking-infrastructure-23h2](https://learn.microsoft.com/en-us/azure/azure-local/concepts/plan-software-defined-networking-infrastructure-23h2)
- Set up hosts for live migration without Failover Clustering, Microsoft Learn: [https://learn.microsoft.com/en-us/windows-server/virtualization/hyper-v/deploy/set-up-hosts-for-live-migration-without-failover-clustering](https://learn.microsoft.com/en-us/windows-server/virtualization/hyper-v/deploy/set-up-hosts-for-live-migration-without-failover-clustering)
