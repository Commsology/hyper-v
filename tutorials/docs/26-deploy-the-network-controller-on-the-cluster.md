# Deploy the Hyper-V Network Controller on the cluster

<!-- evidence: executed where=S2D-BM-CLUSTER lab, eu-de date=2026-11-26 -->

Run Hyper-V Network Controller as a failover cluster role on two bare metal nodes in different VPC zones, with VPC addresses for its provider network.

Time: 2 hours. This is a chapter of the series "Run VMs on the lab". By the end you will have:

- confirmation that frames of 9000 bytes pass between the two nodes;
- one VPC subnet per zone for the provider network, with VLAN interfaces that give each node two provider addresses;
- the Network Controller running as cluster groups on `S2D-BM-CLUSTER`, answering on `https://poc-s2d-bm-nc.poc-s2d-bm.local`;
- both nodes registered as Network Controller hosts, each with its own provider subnet.

Chapter 27 uses this to put VMs on a virtual network that spans both zones.

## How SDN uses the VPC network

Hyper-V software-defined networking (SDN) gives VMs addresses on a virtual network that the VPC does not see. The table is an approximate mapping for orientation, not an equivalence:

| Pattern | OpenShift | NSX | Hyper-V |
|---|---|---|---|
| VLAN-backed, VM on the physical network | localnet | VLAN-backed segment | External virtual switch, VM adapter tagged with a VLAN ID |
| Overlay, VM network carried between hosts in tunnels | layer2 (UDN or CUDN) | Overlay segment | Hyper-V SDN: Network Controller with VXLAN virtual networks |

Each host wraps a VM's packet in a VXLAN packet and sends it from one of its own provider addresses to a provider address of the other host. The VPC carries only these outer packets. The VPC delivers traffic only to and from addresses it knows, so every provider address must be a VPC address: each one is the reserved address of a VLAN interface on the node. One VLAN ID belongs to one subnet and one subnet to one zone, so each zone gets its own provider subnet and VLAN ID.

![Node 1 in eu-de-2 and node 2 in eu-de-3 each run the external switch, the Network Controller host agent and two provider host adapters. Each provider adapter uses a VPC VLAN interface: VLAN 201 in subnet 10.10.11.0/24 for node 1, VLAN 202 in subnet 10.10.12.0/24 for node 2. The Network Controller runs as cluster groups and answers on 10.10.1.60, routed to node 1.](images/26/sdn-provider-network.drawio.svg)

The diagram shows the lab after this chapter. Callout 1 is the Network Controller: eight cluster groups, with its database on the shared volume and its REST address `10.10.1.60`. Callout 2 is the host agent on each node, which receives policy from the controller. Callout 3 is the pair of provider host adapters on each node, `PAhostVNic1` and `PAhostVNic2`, each tagged with the zone's VLAN ID. Callout 4 is the VPC VLAN interfaces that give those adapters their addresses: `10.10.11.11` and `10.10.11.12` on node 1, `10.10.12.11` and `10.10.12.12` on node 2. The VPC routes between the two provider subnets. [Download the editable diagram](images/26/sdn-provider-network.drawio.svg).

## Before you begin

- Chapter 16 is done: both nodes have the external switch `vSwitch-External`, jumbo frames, VLANs 100, 201 and 202 in their `allowed_vlans` list, IP spoofing on, and the routing table `poc-s2d-bm-tgw-ingress`.
- Run the PowerShell blocks as the domain administrator `POC-S2D-BM\Administrator`, on the node or the domain controller each step names. Run the Network Controller commands from node 2 (`s2d-bm-n2`): a REST call from node 1, which owns the REST address, falls back from Kerberos to NTLM and is refused.
- Step 4 restarts both nodes one at a time. Do it in a maintenance window.
- Node 1 has three names: `poc-s2d-bm-spike-02` in the VPC, `POC-S2D-BM-SPIK` as a Windows computer, and `poc-s2d-bm-spik` as a cluster node (chapter 12 explains the 15-character limit). Node 2 is `s2d-bm-n2` everywhere.
- In the PowerShell blocks, `$cred` is the domain administrator's credential (`$cred = Get-Credential 'POC-S2D-BM\Administrator'`) and `$pw` is its password as a secure string (`$pw = $cred.Password`).

## Terms used in this page

- **Network Controller:** the Windows Server role that holds the SDN configuration (virtual networks, VM network interfaces, routes) and pushes it to the Hyper-V hosts. Clients use its REST interface.
- **Network Controller on Failover Clustering:** a way to run the Network Controller, new in Windows Server 2025, as cluster groups on the Hyper-V cluster itself instead of on separate VMs.
- **SDN Express:** Microsoft's PowerShell module for deploying SDN. It installs the host agent and registers hosts with the controller.
- **Host agent (`NcHostAgent`):** the Windows service on each Hyper-V host that receives policy from the Network Controller and programs the virtual switch.
- **Provider address (PA):** an address on the physical network that a host uses as the source and destination of VXLAN packets. Microsoft calls the physical network the HNV provider network (`HNVPA`).
- **Provider host adapter:** a host virtual network adapter, `PAhostVNic1` or `PAhostVNic2`, that the host agent creates on the virtual switch to hold a provider address.
- **VXLAN:** a tunnel format that carries a VM's Ethernet frame inside a UDP packet between hosts. The added headers make each packet larger than the VM's frame.
- **Path MTU:** the largest packet that crosses the network between two hosts without being split.

## Step 1: Check that 9000-byte frames pass between the nodes

Microsoft's SDN planning page asks for an MTU of at least 1674 bytes on the physical network, so that VXLAN packets of full-size VM frames are not split. Chapter 16 step 6 set the jumbo packet value 9014 on the host's virtual adapter of both nodes. Check the path before you build on it. On node 1, send pings with the don't-fragment flag to node 2's address. The largest size, 8972 bytes, plus 28 bytes of headers makes a 9000-byte packet:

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

Every size got a reply, so the VPC path between the two zones carries 9000-byte packets. Before node 2's adapter was raised too, every size larger than 1472 bytes timed out: both ends need the setting, so repeat chapter 16 step 6 on a node that fails this check.

## Step 2: Create the provider subnets and VLAN interfaces in the VPC

Create one address prefix and one subnet per zone for the provider network, and give each node two VLAN interfaces in its zone's provider subnet. Chapter 16 step 1 already allowed the provider VLAN IDs 201 and 202 on the PCI interfaces. The host agent creates two provider host adapters per node, so each node needs two provider addresses. Run this from your workstation. First read the IDs that the commands need:

```sh
VPC=$(ibmcloud is vpc poc-s2d-bm-vpc --output json | jq -r .id)
SG=$(ibmcloud is security-group poc-s2d-bm-sg --output json | jq -r .id)
```

Then create the provider network:

```sh
for z in 2 3; do n=$((z+9))
  ibmcloud is vpc-address-prefix-create poc-s2d-bm-pa-prefix-$z $VPC eu-de-$z 10.10.$n.0/24 --output json | jq -c '{name,cidr,zone:.zone.name}'
  ibmcloud is subnet-create poc-s2d-bm-pa-$z $VPC --ipv4-cidr-block 10.10.$n.0/24 --zone eu-de-$z --resource-group-name poc-s2d-bm-rg --output json | jq -c '{name,ipv4_cidr_block}'
done
SN3=$(ibmcloud is subnet poc-s2d-bm-subnet-3 --output json | jq -r .id)
ibmcloud is subnet-reserved-ip-create $SN3 --address 10.10.2.60 --name poc-s2d-bm-nc-rest-2 --output json | jq -c '{name,address,owner}'
for z in eu-de-1 eu-de-2 eu-de-3; do
  ibmcloud is vpc-routing-table-route-create $VPC $DEF --zone $z --destination 10.10.2.60/32 --action deliver --next-hop 10.10.2.4 --name ncrest2-$z --output json | jq -c '{name,zone:.zone.name,destination,next_hop:.next_hop.address}'
done
ibmcloud is vpc-routing-table-route-create $VPC $RT --zone eu-de-3 --destination 10.10.2.60/32 --action deliver --next-hop 10.10.2.4 --name ncrest2 --output json | jq -c '{name,zone:.zone.name,destination,next_hop:.next_hop.address}'
for x in "poc-s2d-bm-spike-02 poc-s2d-bm-pa-2 201 10.10.11.11 poc-s2d-bm-n1-pa" "poc-s2d-bm-spike-02 poc-s2d-bm-pa-2 201 10.10.11.12 poc-s2d-bm-n1-pa2" \
         "s2d-bm-n2 poc-s2d-bm-pa-3 202 10.10.12.11 poc-s2d-bm-n2-pa" "s2d-bm-n2 poc-s2d-bm-pa-3 202 10.10.12.12 poc-s2d-bm-n2-pa2"; do
  set -- $x
  ibmcloud is bare-metal-server-network-interface-create $1 --subnet $2 --interface-type vlan --name $5 --address $4 \
    --auto-delete false --ip-name $5-ip --security-groups $SG --vlan $3 --allow-interface-to-float false \
    --allow-ip-spoofing false --vpc poc-s2d-bm-vpc --output json | jq -c '{name,vlan,mac_address,ip:.primary_ip.address,status}'
done
```

```text
{"name":"poc-s2d-bm-n1-pa","vlan":201,"mac_address":"02:00:02:DF:07:2A","ip":"10.10.11.11","status":"available"}
{"name":"poc-s2d-bm-n2-pa","vlan":202,"mac_address":"02:00:02:D9:7E:A3","ip":"10.10.12.11","status":"available"}
{"name":"poc-s2d-bm-n1-pa2","vlan":201,"mac_address":"02:00:04:DF:07:2A","ip":"10.10.11.12","status":"available"}
{"name":"poc-s2d-bm-n2-pa2","vlan":202,"mac_address":"02:00:04:D9:7E:A3","ip":"10.10.12.12","status":"pending"}
```
<!-- ev: pa-vpc -->

Three VLAN interfaces were `available` at once. In the lab, `poc-s2d-bm-n2-pa2` stayed `pending` for four hours, and nothing reached its address. List the interfaces after a minute and look at the `status` column; this listing, taken after the fix, shows both interfaces healthy:

```sh
ibmcloud is bare-metal-server-network-interfaces s2d-bm-n2 --output json | jq -c '.[]|select(.interface_type=="vlan")|{name,ip:.primary_ip.address,status}'
```

```text
{"name":"poc-s2d-bm-n2-pa","ip":"10.10.12.11","status":"available"}
{"name":"poc-s2d-bm-n2-pa2","ip":"10.10.12.12","status":"available"}
```

Delete any VLAN interface that is not `available` and create it again on the same reserved address with `--rip` and the reserved address's ID. The reserved address survives the delete because it was created with `--auto-delete false`. `ibmcloud is subnet-reserved-ips poc-s2d-bm-pa-3 --output json | jq -c '.[]|{name,id,address}'` lists the IDs:

```sh
ibmcloud is bare-metal-server-network-interface-create s2d-bm-n2 --subnet poc-s2d-bm-pa-3 --interface-type vlan --name poc-s2d-bm-n2-pa2 \
  --rip <reserved IP ID> --security-groups $SG --vlan 202 --allow-interface-to-float false --allow-ip-spoofing false \
  --vpc poc-s2d-bm-vpc --output json | jq -c '{name,vlan,mac_address,ip:.primary_ip.address,status}'
```

```text
{"name":"poc-s2d-bm-n2-pa2","vlan":202,"mac_address":"02:00:05:D9:7E:A3","ip":"10.10.12.12","status":"available"}
```
<!-- ev: pa-recreate -->

The new interface was `available` within 15 seconds. Do not test a provider VLAN interface with a host adapter of your own: in the lab, an interface that had carried a test adapter's MAC address passed no traffic for the provider host adapter that took its address later, until it was deleted and created again.

The console shows the same interfaces on node 1's **Networking** tab:

![Node 1's network interfaces in the IBM Cloud console: the PCI interface on poc-s2d-bm-subnet-2 at 10.10.1.4 with allowed VLANs 100 and 201, the provider VLAN interfaces poc-s2d-bm-n1-pa (10.10.11.11) and poc-s2d-bm-n1-pa2 (10.10.11.12) of type VLAN (201) on poc-s2d-bm-pa-2, and the VLAN (100) interfaces poc-s2d-bm-sdn-gw-nic and poc-s2d-bm-vm-02-nic.](images/26/console-node1-sdn-interfaces.png)

## Step 3: Prepare the REST address, its name and its access group

The Network Controller answers REST calls on an address that belongs to the `ApiService` cluster role. A cluster role that fails over between two subnets needs one address in each subnet, so reserve `10.10.1.60` in node 1's subnet and `10.10.2.60` in node 2's, and route each address to the node in its own subnet, as chapter 16 step 4 did for the cluster IPs. IP spoofing is already on from chapter 16 step 3. The routes in the default table cover traffic from every zone of the VPC; the route in the transit gateway ingress table covers traffic that arrives from the transit gateway (VPN clients and other VPCs), in the zone of the destination. Run this from your workstation:

```sh
SN=$(ibmcloud is subnet poc-s2d-bm-subnet-2 --output json | jq -r .id)
DEF=$(ibmcloud is vpc-routing-tables poc-s2d-bm-vpc --output json | jq -r '.[]|select(.is_default).id')
RT=$(ibmcloud is vpc-routing-tables poc-s2d-bm-vpc --output json | jq -r '.[]|select(.name=="poc-s2d-bm-tgw-ingress").id')
ibmcloud is subnet-reserved-ip-create $SN --address 10.10.1.60 --name poc-s2d-bm-nc-rest --output json | jq -c '{name,address,owner}'
for z in eu-de-1 eu-de-2 eu-de-3; do
  ibmcloud is vpc-routing-table-route-create $VPC $DEF --zone $z --destination 10.10.1.60/32 --action deliver --next-hop 10.10.1.4 --name ncrest-$z --output json | jq -c '{name,zone:.zone.name,destination,next_hop:.next_hop.address}'
done
ibmcloud is vpc-routing-table-route-create $VPC $RT --zone eu-de-2 --destination 10.10.1.60/32 --action deliver --next-hop 10.10.1.4 --name ncrest --output json | jq -c '{name,zone:.zone.name,destination,next_hop:.next_hop.address}'
```

```text
{"name":"poc-s2d-bm-nc-rest","address":"10.10.1.60","owner":"user"}
{"name":"ncrest-eu-de-1","zone":"eu-de-1","destination":"10.10.1.60/32","next_hop":"10.10.1.4"}
{"name":"ncrest-eu-de-2","zone":"eu-de-2","destination":"10.10.1.60/32","next_hop":"10.10.1.4"}
{"name":"ncrest-eu-de-3","zone":"eu-de-3","destination":"10.10.1.60/32","next_hop":"10.10.1.4"}
{"name":"ncrest","zone":"eu-de-2","destination":"10.10.1.60/32","next_hop":"10.10.1.4"}
```
<!-- ev: rest-vpc -->

The same commands for the second address print one line for the reserved address and one for each route. Check that `ncrest2-eu-de-1`, `ncrest2-eu-de-2` and `ncrest2-eu-de-3` list `10.10.2.4` as the next hop, and that `ncrest2` is in zone `eu-de-3`.
<!-- ev: rest-vpc-2 -->

A VPC route has one fixed next hop, so each address keeps its own route to the node in its subnet. Only the address in the owner's subnet is online, so no route changes when the role moves (chapter 30). A VPC route also does not apply inside a subnet: computers in `10.10.1.0/24`, such as the domain controller, could not reach `10.10.1.60`.

The transit gateway ingress table in the console lists the REST route `ncrest` and the two cluster IP routes from chapter 16 step 4; the screenshot was taken before the second address and its route `ncrest2` existed:

![The routing table poc-s2d-bm-tgw-ingress in the IBM Cloud console, traffic source Transit gateway, with three routes in state Stable: cip1 10.10.1.50/32 in eu-de-2 to 10.10.1.4, cip2 10.10.2.50/32 in eu-de-3 to 10.10.2.4, and ncrest 10.10.1.60/32 in eu-de-2 to 10.10.1.4.](images/26/console-tgw-ingress-routes.png)

On the domain controller, create the group whose members may call the REST interface:

```powershell
New-ADGroup -Name NC-REST-Clients -GroupScope Global -GroupCategory Security
Add-ADGroupMember -Identity NC-REST-Clients -Members Administrator
```

`Get-ADGroupMember NC-REST-Clients` listed `Administrator`.
<!-- ev: rest-ad -->

Do not create a DNS record for `poc-s2d-bm-nc` and do not register an `HTTP/` service name for it. The cluster's network name registers the DNS record when it comes online (step 5), and a static record stops that update. An `HTTP/` name on a node's computer account makes Kerberos fail when the other node answers.

## Step 4: Install the Network Controller role and SDN Express

On each node, install the Network Controller role and its management tools, then the SDN Express module from the PowerShell Gallery:

```powershell
Install-WindowsFeature -Name NetworkController -IncludeManagementTools | Format-Table Success, RestartNeeded, ExitCode
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
Install-PackageProvider -Name NuGet -MinimumVersion 2.8.5.201 -Force | Out-Null
Set-PSRepository -Name PSGallery -InstallationPolicy Trusted
Install-Module -Name SDNExpress -Force
Get-Module -ListAvailable SDNExpress | Format-Table Name, Version
```

```text
Success RestartNeeded ExitCode
------- ------------- --------
   True            No  Success

Name       Version
----       -------
SdnExpress 1.1.250
```
<!-- ev: role -->

The install reported no restart needed. Restart each node anyway, one at a time, so that the role's components load: drain the node, restart it, resume it when it is back, and wait for Storage Spaces Direct to finish its repair before the other node. From node 2, for node 1:

```powershell
Suspend-ClusterNode -Name poc-s2d-bm-spik -Drain -Wait | Format-Table Name, State, DrainStatus
Restart-Computer -ComputerName poc-s2d-bm-spik -Force
```

When node 1 answers again:

```powershell
Resume-ClusterNode -Name poc-s2d-bm-spik -Failback Immediate | Format-Table Name, State
Get-StorageJob | Format-Table Name, JobState, PercentComplete
Get-VirtualDisk | Format-Table FriendlyName, HealthStatus, OperationalStatus
```

```text
Name            State
----            -----
poc-s2d-bm-spik    Up

FriendlyName      HealthStatus OperationalStatus
------------      ------------ -----------------
S2D-CSV           Healthy      OK
poc-s2d-bm-vol-02 Healthy      OK
```
<!-- ev: restart -->

Node 1 was `Up` and both volumes were `Healthy` with no storage jobs left. Do the same for node 2 from node 1.

## Step 5: Install the Network Controller on the cluster

On node 1, create the folder for the controller's database on the shared volume and install the controller as cluster groups. `RestIPAddress` is the address from step 3, `ClusterNetworkName` is the cluster network of node 1's subnet (`Get-ClusterNetwork` lists each network's name and address), and the REST certificate is created for the REST name:

```powershell
New-Item -ItemType Directory C:\ClusterStorage\S2D-CSV\SDN -Force | Out-Null
$p = @{
  PackagePath = 'C:\Windows\NetworkController'
  DatabasePath = 'C:\ClusterStorage\S2D-CSV\SDN'
  RestIPAddress = '10.10.1.60/24'
  ClusterAuthentication = 'X509'
  ClusterNetworkName = 'Cluster Network 1'
  RestName = 'poc-s2d-bm-nc.poc-s2d-bm.local'
  ClientAuthentication = 'Kerberos'
  RestClientSecurityGroup = 'POC-S2D-BM\NC-REST-Clients'
  RestCertificateSubjectName = 'poc-s2d-bm-nc.poc-s2d-bm.local'
}
Install-NetworkControllerOnFailoverCluster @p
Get-ClusterGroup | Format-Table Name, OwnerNode, State
```

```text
Name                                 OwnerNode         State
----                                 ---------         -----
ApiService                           poc-s2d-bm-spik  Online
ControllerService                    poc-s2d-bm-spik  Online
FirewallService                      poc-s2d-bm-spik  Online
FnmService                           poc-s2d-bm-spik  Online
GatewayManager                       poc-s2d-bm-spik  Online
ServiceInsertion                     poc-s2d-bm-spik  Online
SlbManagerService                    poc-s2d-bm-spik  Online
VSwitchService                       poc-s2d-bm-spik  Online
```
<!-- ev: fcnc -->

The install took 2.4 minutes. The listing leaves out the cluster's other groups; the eight controller groups were `Online` on node 1. Failover Cluster Manager shows them as roles of type Generic Service:

![Failover Cluster Manager, Roles view of S2D-BM-CLUSTER sorted by type: VSwitchService, GatewayManager, SlbManagerService, ServiceInsertion, FirewallService, ControllerService, ApiService and FnmService, all Generic Service roles Running on poc-s2d-bm-spik, above the cluster's VM roles.](images/26/failover-cluster-nc-groups.png)

Run `Install-NetworkControllerOnFailoverCluster` directly on a node. SDN Express 1.1.250's own script, `SDNExpress.ps1` with `UseFCNC = 1`, stopped with "Parameter set cannot be resolved using the specified named parameters".

### Add the REST address for node 2's subnet

The install gives `ApiService` one address, `10.10.1.60`, which can come online only on a node with an adapter in node 1's cluster network. Add a second address in node 2's network and let the network name depend on either one. A multi-subnet cluster name works the same way. Microsoft's guide to deploying the controller on a failover cluster describes no multi-subnet method, so this is the general cluster method applied to the controller's network name. Run this on node 1:

```powershell
Add-ClusterResource -Name 'IPv4 Address 10.10.2.60' -ResourceType 'IP Address' -Group ApiService |
  Set-ClusterParameter -Multiple @{ Network = 'Cluster Network 2'; Address = '10.10.2.60'; SubnetMask = '255.255.255.0'; EnableDhcp = 0 }
Set-ClusterResourceDependency -Resource 'poc-s2d-bm-nc' -Dependency '[IPv4 Address 10.10.1.60] or [IPv4 Address 10.10.2.60]'
Start-ClusterResource -Name 'IPv4 Address 10.10.2.60'
```

`Start-ClusterResource` reports an error on node 1, because node 1 has no adapter in `Cluster Network 2`. Run it anyway: it sets the resource's persistent state to online, and without it the first move to node 2 fails (chapter 30).
<!-- ev: second-address -->

The certificate of the REST name is bound to `10.10.1.60:443` only. Bind it to the second address on both nodes, with the same certificate hash and application ID as the existing binding. Run it through `cmd /c`, because PowerShell reads the braces of the application ID as a script block:

```powershell
$thumb = (Get-NetworkControllerOnFailoverCluster).RestCertificateThumbPrint
cmd /c netsh http show sslcert ipport=10.10.1.60:443
cmd /c "netsh http add sslcert ipport=10.10.2.60:443 certhash=$thumb appid={b5b426bf-443d-4a78-b479-63b85cf03d04} certstorename=MY"
```

Run the same `add` command on node 2. The first `cmd` line shows the existing binding's application ID. Then register the name with the cluster's own DNS update and read the result:

```powershell
Get-ClusterResource poc-s2d-bm-nc | Update-ClusterNetworkNameResource
Get-ClusterResource poc-s2d-bm-nc | Get-ClusterParameter -Name StatusDNS
```

`StatusDNS` is `0` when the update succeeded. If a static record for `poc-s2d-bm-nc` exists from an earlier build, the zone refuses the cluster's update (`StatusDNS` 9005): delete the record and run the update again. If an `HTTP/poc-s2d-bm-nc.poc-s2d-bm.local` service name exists on a node's computer account, remove it with `setspn -D HTTP/poc-s2d-bm-nc.poc-s2d-bm.local POC-S2D-BM-SPIK`.
<!-- ev: rest-binding-dns-spn -->

## Step 6: Register both nodes as Network Controller hosts

On node 2, load SDN Express, get the controller's certificate for the hosts, and add each node. `Add-SDNExpressHost` installs and starts the host agent, turns on the SDN extension of the virtual switch and creates the server object in the controller. `$cred` is the domain administrator's credential, and `$pw` is its password as a secure string; `-CertificatePassword` protects the certificate file that the function copies between nodes.

```powershell
Import-Module 'C:\Program Files\WindowsPowerShell\Modules\SdnExpress\1.1.250\SDNExpress.psm1' -Force
$hosts = @('poc-s2d-bm-spik','s2d-bm-n2')
$rest = 'poc-s2d-bm-nc.poc-s2d-bm.local'
$cert = Get-NetworkControllerHostCert -ComputerNames $hosts -RestName $rest -Credential $cred
foreach ($h in $hosts) {
  Add-SDNExpressHost -ComputerName $h -RestName $rest -NCHostCert $cert -Credential $cred -VirtualSwitchName vSwitch-External -IsFC $true -AddToFcCluster $false -CertificatePassword $pw -NCNodes $hosts
}
Get-Service NcHostAgent -ComputerName $hosts | Format-Table MachineName, Name, Status
```

```text
MachineName     Name         Status
-----------     ----         ------
s2d-bm-n2       NcHostAgent Running
poc-s2d-bm-spik NcHostAgent Running
```
<!-- ev: hosts -->

Both host agents were `Running`:

![The Services console on node 1 with NC Host Agent selected: description Network Controller Host Agent, status Running, startup type Automatic.](images/26/services-nchostagent.png)

`Get-NetworkControllerServer -ConnectionUri https://poc-s2d-bm-nc.poc-s2d-bm.local` listed two servers. `-NCNodes` names the cluster nodes that run the controller, because a cluster deployment has no controller VMs.

## Step 7: Give each node its provider subnet

Create the two provider subnets in the controller's `HNVPA` logical network, with their VLAN IDs, gateways and address pools, then attach each subnet to its node's server object. The pools hold exactly the two addresses of each node's VLAN interfaces from step 2. Run this on node 2:

```powershell
Import-Module 'C:\Program Files\WindowsPowerShell\Modules\SdnExpress\1.1.250\SDNExpress.psm1' -Force
$rest = 'poc-s2d-bm-nc.poc-s2d-bm.local'; $u = "https://$rest"
Add-SDNExpressVirtualNetworkPASubnet -RestName $rest -AddressPrefix 10.10.11.0/24 -VLANID 201 -DefaultGateways 10.10.11.1 -IPPoolStart 10.10.11.11 -IPPoolEnd 10.10.11.12 -Servers poc-s2d-bm-spik.poc-s2d-bm.local
Add-SDNExpressVirtualNetworkPASubnet -RestName $rest -AddressPrefix 10.10.12.0/24 -VLANID 202 -DefaultGateways 10.10.12.1 -IPPoolStart 10.10.12.11 -IPPoolEnd 10.10.12.12 -Servers s2d-bm-n2.poc-s2d-bm.local
$map = @{ 'poc-s2d-bm-spik.poc-s2d-bm.local' = '10.10.11.0_24'; 's2d-bm-n2.poc-s2d-bm.local' = '10.10.12.0_24' }
foreach ($srv in Get-NetworkControllerServer -ConnectionUri $u) {
  $m = $srv.Properties.Connections[0].ManagementAddresses[0]
  $ls = Get-NetworkControllerLogicalSubnet -ConnectionUri $u -LogicalNetworkId HNVPA -ResourceId $map[$m]
  $nic = $srv.Properties.NetworkInterfaces[0]
  if ($nic.Properties.LogicalSubnets.ResourceRef -contains $ls.ResourceRef) { "$m already has $($ls.ResourceRef)"; continue }
  $nic.Properties.LogicalSubnets += $ls
  New-NetworkControllerServer -ConnectionUri $u -ResourceId $srv.ResourceId -Properties $srv.Properties -Force -PassInnerException | Out-Null
  "$m <- $($ls.ResourceRef)"
}
```

```text
poc-s2d-bm-spik.poc-s2d-bm.local <- /logicalnetworks/HNVPA/subnets/10.10.11.0_24
s2d-bm-n2.poc-s2d-bm.local <- /logicalnetworks/HNVPA/subnets/10.10.12.0_24
```
<!-- ev: pa-subnets -->

Each node's server object now lists its zone's provider subnet. The loop is needed because `Add-SDNExpressVirtualNetworkPASubnet` in SDN Express 1.1.250 creates the subnets but attaches them to no server: its verbose output says "Found 0 servers." for both.

## Step 8: Check the controller and the hosts

Read the servers' state from the controller on node 2. Node 2 does not own `ApiService`; a REST call from the node that owns it returned 401, so run REST checks from the other node:

```powershell
Get-NetworkControllerServer -ConnectionUri https://poc-s2d-bm-nc.poc-s2d-bm.local | ForEach-Object { "{0} state={1} {2}" -f $_.Properties.Connections[0].ManagementAddresses[0], $_.Properties.ConfigurationState.Status, (($_.Properties.ConfigurationState.DetailedInfo | ForEach-Object Code) -join ',') }
```

```text
poc-s2d-bm-spik.poc-s2d-bm.local state=Warning HostNotConnectedToController
s2d-bm-n2.poc-s2d-bm.local state=Warning HostNotConnectedToController
```
<!-- ev: host-warning -->

Both servers showed `Warning` with `HostNotConnectedToController`, and they stayed that way in the lab even after chapter 27's VMs passed traffic and their network interfaces showed `Success`. A trace of the host's HTTP service showed the controller calling `https://<host>/hostAgent/VSwitchRunningState` and receiving an empty answer; why the answer was empty is not known. In the lab the warning did not stop the virtual network; judge the deployment by the VM network interfaces' state in chapter 27.

`Get-ProviderAddress` on a node returns nothing at this point. The host agent creates the provider host adapters and takes the provider addresses only when the first SDN VM starts on that node, in chapter 27.

## If it fails

- **Pings larger than 1472 bytes time out in step 1:** the other node's adapter is still at 1500 bytes. Run the jumbo frame task of chapter 16 step 6 on both nodes.
- **A REST call fails with an authentication error (401):** run it from the node that does not own `ApiService`, and check that no node's account holds the HTTP service name: `setspn -L POC-S2D-BM-SPIK` must not list `HTTP/poc-s2d-bm-nc.poc-s2d-bm.local`.
- **A provider subnet is attached to no server:** run the attach loop in step 7 again; it skips a server that already has its subnet.

## Next steps

Leave the controller, the provider network and its VPC objects in place. The lab's resources are removed together in the last chapter of the series.

Next: [Connect Hyper-V VMs across zones with an SDN virtual network](27-connect-hyper-v-vms-across-zones-with-sdn.md).

## Where these come from

- Plan a Software Defined Network infrastructure, Microsoft Learn: [https://learn.microsoft.com/en-us/azure/azure-local/concepts/plan-software-defined-networking-infrastructure-23h2](https://learn.microsoft.com/en-us/azure/azure-local/concepts/plan-software-defined-networking-infrastructure-23h2)
- Network Controller on Failover Clustering, Microsoft Learn: [https://learn.microsoft.com/en-us/windows-server/networking/sdn/technologies/network-controller/network-controller-failover-clustering](https://learn.microsoft.com/en-us/windows-server/networking/sdn/technologies/network-controller/network-controller-failover-clustering)
- Deploy Network Controller on Failover Clustering, Microsoft Learn: [https://learn.microsoft.com/en-us/windows-server/networking/sdn/deploy/deploy-network-controller-failover-clustering](https://learn.microsoft.com/en-us/windows-server/networking/sdn/deploy/deploy-network-controller-failover-clustering)
- Deploy a Software Defined Network infrastructure using scripts (SDN Express), Microsoft Learn: [https://learn.microsoft.com/en-us/windows-server/networking/sdn/deploy/deploy-a-software-defined-network-infrastructure-using-scripts](https://learn.microsoft.com/en-us/windows-server/networking/sdn/deploy/deploy-a-software-defined-network-infrastructure-using-scripts)
- Networking overview for Bare Metal Servers on VPC, IBM Cloud Docs: [https://cloud.ibm.com/docs/vpc?topic=vpc-bare-metal-servers-network](https://cloud.ibm.com/docs/vpc?topic=vpc-bare-metal-servers-network)
