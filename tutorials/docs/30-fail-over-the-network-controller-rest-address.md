# Fail over the Hyper-V Network Controller REST address

Move the Network Controller's ApiService role between two nodes in different VPC zones, and check that its REST address and DNS name follow the role.

Time: 30 minutes. This is the last chapter of the series "Run VMs on the lab". By the end you will have:

- recorded the health of the Network Controller before the move;
- moved the `ApiService` cluster role from node 1 to node 2, where it came online on its second address;
- checked that the REST name resolved to the new address and that REST answered from a computer that does not own the role;
- moved the role back and compared the health with the record.

![ApiService moves from node 1 in eu-de-2 to node 2 in eu-de-3. Each node subnet has its own REST address, 10.10.1.60 for node 1 and 10.10.2.60 for node 2. The network name depends on either address, so the address in the owner's subnet comes online and the network name registers it in DNS. The VPC routes each address to the node in its subnet, so no route changes.](images/30/rest-address-failover.drawio.svg)

The diagram shows the lab in this chapter. Callout 1 is the move of `ApiService` to node 2, which brings `IPv4 Address 10.10.2.60` online and takes `10.10.1.60` offline. Callout 2 is the DNS record that the network name registers for the online address. Callout 3 is the set of VPC routes: each address has its own routes to the node in its subnet, in the default routing table and in the transit gateway ingress table, and none of them changes. [Download the editable diagram](images/30/rest-address-failover.drawio.svg).

## Before you begin

- Chapter 26 is done, including the second REST address in step 5. `ApiService` has two IP address resources, `IPv4 Address 10.10.1.60` and `IPv4 Address 10.10.2.60`, and the network name `poc-s2d-bm-nc` depends on one or the other.
- You are signed in to node 1, `poc-s2d-bm-spik`, as the domain administrator of `poc-s2d-bm.local` in PowerShell run as administrator, and you can run commands on node 2, `s2d-bm-n2`, from node 1.
- No other work is using the Network Controller. While `ApiService` is offline, REST calls fail and changes to virtual networks wait.
- Do not drain a node for this test. A drain moves every clustered role, including every VM.

## Terms used in this page

- **ApiService:** the cluster role (a Generic Service role) that answers the Network Controller's REST calls. The other Network Controller roles are not needed to answer REST.
- **IP Address resource:** a cluster resource that brings one IP address online on the node that owns the role. It can come online only on a node that has an adapter in the address's cluster network.
- **Network Name resource:** the cluster resource that registers a DNS name for the IP address that is online. With `RegisterAllProvidersIP` set to 0 it registers one address.
- **Or dependency:** a dependency written as `[A] or [B]`. The resource comes online when either A or B is online. A cluster uses it to hold one address per subnet.
- **Non-owner:** a computer other than the node that runs `ApiService`. In the lab, a REST call from the owner node returned 401, so REST checks run from the other node.

## Why the VPC routes do not move

The VPC routes each REST address to the node in that address's subnet. `10.10.1.60` is routed to node 1 and `10.10.2.60` to node 2, in the default routing table of every zone and in the transit gateway ingress table. Only one address is online at a time, the one in the owner's subnet, so a route never has to change when the role moves. The console shows the routes and the reserved addresses.

The default routing table lists the routes in every zone. Look at the `Destination` and `Next hop` columns of the rows `ncrest-*` and `ncrest2-*`: `10.10.1.60/32` goes to `10.10.1.4` and `10.10.2.60/32` to `10.10.2.4`.

![The default routing table of poc-s2d-bm-vpc in the IBM Cloud console, page 1 of 2, all routes Stable with action Deliver: the rows cip1-* and cip2-* for the cluster IPs, ncrest-eu-de-1, -2 and -3 for 10.10.1.60/32 to 10.10.1.4, and ncrest2-eu-de-1 for 10.10.2.60/32 to 10.10.2.4.](images/30/console-default-routes-ncrest.png)

![Page 2 of the default routing table: ncrest2-eu-de-2 and ncrest2-eu-de-3 for 10.10.2.60/32 to 10.10.2.4, both Stable with action Deliver.](images/30/console-default-routes-ncrest2.png)

The transit gateway ingress table lists one `ncrest` route in `eu-de-2` and one `ncrest2` route in `eu-de-3`. The table's `Traffic source` is `Transit gateway`.

![The routing table poc-s2d-bm-tgw-ingress in the IBM Cloud console, traffic source Transit gateway, 4 routes, all Stable with action Deliver: cip1 10.10.1.50/32 in eu-de-2 to 10.10.1.4, cip2 10.10.2.50/32 in eu-de-3 to 10.10.2.4, ncrest 10.10.1.60/32 in eu-de-2 to 10.10.1.4, and ncrest2 10.10.2.60/32 in eu-de-3 to 10.10.2.4.](images/30/console-tgw-ingress-routes.png)

Each REST address is also a reserved IP in the subnet of its zone, on the **Reserved IPs** tab of the subnet. Look at the `Address` column. The status `Unbound` means that no network interface in the VPC uses the address; Windows gives it to the cluster resource.

![The Reserved IPs tab of poc-s2d-bm-subnet-2 in the IBM Cloud console, filtered by nc-rest: poc-s2d-bm-nc-rest, status Unbound, address 10.10.1.60.](images/30/console-reserved-ip-nc-rest.png)

![The Reserved IPs tab of poc-s2d-bm-subnet-3, filtered by nc-rest: poc-s2d-bm-nc-rest-2, status Unbound, address 10.10.2.60.](images/30/console-reserved-ip-nc-rest-2.png)

## Step 1: Record the health of the Network Controller

Run this on node 1 before the test. It lists the roles, the replicas and the DNS record, and it is the record that step 5 compares against:

```powershell
Get-ClusterGroup ApiService | Get-ClusterResource | Format-Table Name, ResourceType, State
Get-NetworkControllerOnFailoverClusterReplica | Format-Table ServiceName, NodeName, Status
Resolve-DnsName poc-s2d-bm-nc.poc-s2d-bm.local -Type A | Format-Table Name, IPAddress, TTL
```

The output shows `ApiService`, `IPv4 Address 10.10.1.60` and `poc-s2d-bm-nc` `Online`, and `IPv4 Address 10.10.2.60` `Offline`. Each of the eight Network Controller replicas shows `Ready` on node 1.
<!-- ev: baseline -->

From node 2, which does not own the role, read the controller's state over REST. Node 2 is the non-owner, and a call from the owner returns 401:

```powershell
foreach ($ep in 'servers','virtualNetworks','networkInterfaces') {
  $r = Invoke-WebRequest -UseBasicParsing -UseDefaultCredentials -Uri "https://poc-s2d-bm-nc.poc-s2d-bm.local/networking/v1/$ep"
  "$ep http $($r.StatusCode) items $(($r.Content | ConvertFrom-Json).value.Count)"
}
```

```text
servers http 200 items 2 states Succeeded/Warning,Succeeded/Warning
virtualNetworks http 200 items 1 states Succeeded/
networkInterfaces http 200 items 3 states Succeeded/Success,Succeeded/Success,Succeeded/Success
```
<!-- ev: rest-health -->

The output shows both servers with provisioning state `Succeeded` and configuration state `Warning`. The warning is `HostNotConnectedToController`, the same warning as in chapter 26 step 8. The virtual network and the three network interfaces are `Succeeded`.

## Step 2: Move ApiService to node 2

Move only `ApiService`, and time the move. The cluster takes the address in node 1's subnet offline and brings the address in node 2's subnet online:

```powershell
$sw = [Diagnostics.Stopwatch]::StartNew()
Move-ClusterGroup -Name ApiService -Node s2d-bm-n2 | Out-Null
"move took {0:N1} s" -f $sw.Elapsed.TotalSeconds
$g = Get-ClusterGroup ApiService
"group $($g.State) on $($g.OwnerNode)"
Get-ClusterGroup ApiService | Get-ClusterResource | ForEach-Object { "res $($_.Name) $($_.State)" }
```

```text
move took 7.6 s
group Online on s2d-bm-n2
res ApiService Online
res IPv4 Address 10.10.1.60 Offline
res IPv4 Address 10.10.2.60 Online
res poc-s2d-bm-nc Online
```
<!-- ev: move-to-node2 -->

The role came online on node 2 with `10.10.2.60`, in 7.6 seconds in this run. Other runs took 5.4 and 8.1 seconds. The replica of `ApiService` showed `Ready` on node 2 and the seven other replicas stayed `Ready` on node 1.

## Step 3: Check the name and REST on node 2's address

The cluster registers the name's DNS record when the network name comes online. Read the record and the network name's DNS status, then test REST from node 1, which is now the non-owner:

```powershell
Resolve-DnsName poc-s2d-bm-nc.poc-s2d-bm.local -Type A -Server 10.10.1.6 | Format-Table Name, IPAddress, TTL
Get-ClusterResource poc-s2d-bm-nc | Get-ClusterParameter -Name StatusDNS, HostRecordTTL
```

The output shows `10.10.2.60` with a TTL of 1200 seconds and `StatusDNS` of `0`. `StatusDNS` 0 means the update succeeded. A client that cached the old record can keep using `10.10.1.60` until its TTL ends.
<!-- ev: dns-move -->

From node 1, which is now the non-owner, run the REST loop of step 1 again. After the service name fix at the end of this chapter, the calls returned HTTP 200 with the same counts and states as before the move. From the workstation outside the cluster, `10.10.2.60` answered on port 443 with a 401, which shows that the address is routed and the service answers; a call without Kerberos credentials is refused.
<!-- ev: rest-node2 -->

## Step 4: Move ApiService back and compare

Move the role back and run the checks of step 1 again:

```powershell
$sw = [Diagnostics.Stopwatch]::StartNew()
Move-ClusterGroup -Name ApiService -Node poc-s2d-bm-spik | Out-Null
"move took {0:N1} s" -f $sw.Elapsed.TotalSeconds
Get-ClusterGroup ApiService | Get-ClusterResource | ForEach-Object { "res $($_.Name) $($_.State)" }
```

```text
move took 7.1 s
res ApiService Online
res IPv4 Address 10.10.1.60 Online
res IPv4 Address 10.10.2.60 Offline
res poc-s2d-bm-nc Online
```
<!-- ev: move-back -->

The record resolved to `10.10.1.60` again. From node 2, REST returned HTTP 200 with two servers (`Succeeded` and `Warning`), one virtual network and three network interfaces, all in the states of step 1. The replicas were `Ready`.

## If ApiService does not come online on node 2

The first move in the lab failed. The cluster logged `IPv4 Address 10.10.1.60` as `CannotComeOnlineOnThisNode` after 5 seconds, failed `ApiService` over to node 1, and never tried `10.10.2.60`. The cause was that the new address resource had never been started, so its persistent state was `Offline`. Start it once on node 1, where the call reports an error because node 1 has no adapter in the address's network; the error is expected and sets the persistent state:

```powershell
Start-ClusterResource -Name 'IPv4 Address 10.10.2.60'
```

<!-- ev: first-move-failed -->

## If the name or REST fails on node 2

Three problems appeared after the role came online on node 2, and each has a fix that chapter 26 step 5 now includes:

- **The name still resolved to `10.10.1.60`.** A static A record from an earlier build owned the name. The zone accepts only secure updates, so the cluster's update failed with `StatusDNS` 9005. Delete the static record, then run `Get-ClusterResource poc-s2d-bm-nc | Update-ClusterNetworkNameResource`.
- **REST on `10.10.2.60` presented node 2's own certificate.** The certificate binding of the HTTP service existed only for `10.10.1.60:443`. Add the same binding for `10.10.2.60:443` on both nodes.
- **REST returned 401 whenever node 2 served it.** The service name `HTTP/poc-s2d-bm-nc.poc-s2d-bm.local` was registered on node 1's computer account. Remove it with `setspn -D`; the network name's computer object holds `HOST/` names that cover it.
<!-- ev: three-fixes -->

## An alternative for a single-address design

If you keep one REST address in one subnet and move a route instead of an address, a script in a Generic Script cluster resource can set the route's next hop after the role moves. The repository holds one in `hyper-v-s2d-bm-poc/route-failover/`, with its tests and a plan. It was built and unit-tested, and it was installed on both nodes in a dry run. It was not run against a moving role and was not needed for the design in this chapter. Its identity is the IAM trusted profile `hv-route-failover`, which has no API key. Under **Manage access** > **Trusted profiles**, the profile's **Access** tab lists one policy. Look at the `Resources` and `Role` columns: the role `Hyper-V route mover` applies to the VPC `poc-s2d-bm-vpc`.

![The Access tab of the trusted profile hv-route-failover in the IBM Cloud console: one access policy for VPC Infrastructure Services, resources VPC ID string equals poc-s2d-bm-vpc, role Hyper-V route mover. The profile has no access groups other than Public Access.](images/30/console-trusted-profile-access.png)

## Next steps

Next: [Remove the Hyper-V lab and stop the bills](90-remove-the-hyper-v-lab-and-stop-the-bills.md). It removes the lab, including the reserved address `poc-s2d-bm-nc-rest-2`, its routes and the cluster resources.

## Where these come from

No vendor page is cited. The steps and output come from the lab's own run. The route script named in the last section is in `hyper-v-s2d-bm-poc/route-failover/`.
