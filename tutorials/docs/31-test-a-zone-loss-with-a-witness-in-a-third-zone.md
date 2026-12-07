# Test a zone loss with a witness in a third zone

<!-- evidence: blocked reason="the witness VSI, domain join, share and power-off commands as run were not saved" -->

Build a file share witness in a third zone for a Hyper-V cluster on IBM Cloud, power off one zone's node, and read how the cluster and its VMs behave.

Time: 90 minutes. Chapter 31 of the series, after chapter 17 (the third node) and chapter 22 (an unplanned node failover). By the end you will have:

- a file share witness on a small Windows VSI in `eu-de-1`, the zone that holds no cluster node;
- a share that only the cluster's computer account and the domain administrators can use;
- the cluster's witness moved to that share without a leftover witness resource;
- a hard power-off of node 1, the only node in `eu-de-2`, with a timeline from the cluster's own output;
- a check of the cluster IP across the transit gateway while a node other than the routed node owns it;
- node 1 powered on again and the storage volumes healthy.

![Votes by zone for the cluster of three nodes with the witness in eu-de-1. All nodes up: node 1 in eu-de-2 and nodes 2 and 3 in eu-de-3 hold one vote each and the witness holds none. After eu-de-2 fails, tested: node 1 holds no vote, nodes 2 and 3 and the witness hold the votes and the cluster stays online. After eu-de-3 fails, calculated: node 1 holds one of three votes and the cluster stops.](images/31/zone-loss-votes.drawio.svg)

The diagram shows the votes before the test, in the test and in the case that was calculated and not run. Callout 1 is the witness, which holds a vote only while an even number of nodes vote (step 4). Callout 2 is the dynamic weights read in the test: node 1 from 1 to 0 and the witness from 0 to 1 (step 7). Callout 3 is the loss of `eu-de-3`, which is calculated from Microsoft's quorum table and was not run (the section "What the test did not cover"). The domain controller is in `eu-de-2` and stayed up, because the test powered off one node and not the zone. [Download the editable diagram](images/31/zone-loss-votes.drawio.svg).
<!-- ev: diagram -->

## Terms used in this tutorial

- **Witness:** a vote in a cluster's quorum that is held by something other than a node. This chapter uses a file share witness, an SMB share on a server outside the cluster.
- **Quorum:** the majority of votes that a cluster needs to stay online. If the surviving part of the cluster cannot count more than half of the votes, the cluster stops.
- **Dynamic quorum and dynamic weight:** the failover clustering behaviour that changes which nodes and which witness hold a vote as nodes leave or return. The dynamic weight of a node or the witness is the number of votes it holds now.
- **CNO (cluster name object):** the Active Directory computer account of the cluster. Here it is `S2D-BM-CLUSTER$`. The witness share grants it access.
- **Isolated:** the state of a node that has left the active cluster membership but still hosts its VM roles. Chapter 22 defines it.
- **Resiliency period:** the time a cluster waits before it restarts the VMs of an isolated node on other nodes. Here it is `ResiliencyDefaultPeriod`, 240 seconds, with `ResiliencyLevel` `AlwaysIsolate`.
- **Cluster Group:** the cluster's core group. It owns the cluster name and the cluster IP address resources, one address in each node subnet.
- **/32 route:** a VPC route for one IP address. A route has one fixed next hop, so the route sends the address to one node.

## Before you begin

- Chapters 10 to 17 are done. The cluster `S2D-BM-CLUSTER` has three nodes: `poc-s2d-bm-spik` in `eu-de-2` (10.10.1.4), and `s2d-bm-n2` (10.10.2.4) and `POC-S2D-BM-N3` (10.10.2.10) in `eu-de-3`. The domain controller `s2d-bm-dc` (10.10.1.6) is in `eu-de-2`.
- Chapters 20 and 22 are done, so clustered VMs run and you know the resiliency settings.
- The shell from chapters 10 to 12 still has `IBMCLOUD_HOME`, `VPC`, `SN1`, `SG`, `K` and `userdata.ps1` set, and `STD_IMG` holds the Standard image ID of chapter 13, step 1.
- You have an SSH session on the domain controller as in chapter 14, with `$DomainCred = Get-Credential 'POC-S2D-BM\Administrator'`, `$Node1IP = '10.10.1.4'` and `$Node2IP = '10.10.2.4'`. The cluster commands run through CredSSP, as in chapter 14, step 4.
- A computer outside the cluster's subnets that reaches the cluster IP across the transit gateway, such as the backup server or your workstation on the VPN, for step 8.
- A maintenance window. The test powers off node 1, and its VMs stay unavailable for about 5 minutes before they restart on the other nodes.

## Why the witness is in a third zone

A cluster needs more than half of its votes to stay online. Three nodes hold three votes. Microsoft's table of quorum outcomes says that three nodes with a witness survive one node failure, and survive one failure and then another, but not two simultaneous failures ([Understand cluster and pool quorum](https://learn.microsoft.com/en-us/windows-server/storage/storage-spaces/quorum)).
<!-- ev: quorum-doc -->

Microsoft's page on the file share witness says the share "Should be physically separate from the cluster nodes or cluster sites" ([Configure a file share witness](https://learn.microsoft.com/en-us/windows-server/failover-clustering/file-share-witness)). The nodes are in `eu-de-2` and `eu-de-3`, so the witness goes in `eu-de-1`. A zone is a separate data centre, so a failure that takes a zone down does not take the witness down with a node.
<!-- ev: fsw-doc -->

The witness does not always vote. Microsoft's page says: "If there are an odd number of votes, the witness doesn't have a vote. If there's an even number of votes, the witness has a vote." With three nodes up the witness holds no vote. It holds one once a node has left the cluster and two nodes remain.

The layout is two nodes in `eu-de-3` and one in `eu-de-2`, because `eu-de-1` had no bare metal capacity. The loss of `eu-de-3` removes two node votes at the same instant, so the witness does not get a vote in time and the cluster stops (callout 3 in the diagram). One node in each of three zones survives the loss of any one zone. The chapter tests the loss of the zone with one node.
<!-- ev: layout-calculation -->

## Step 1: Create the witness VSI in the third zone

Order a small VSI in the subnet of `eu-de-1` from the Standard image. A witness only holds a share and a 512-byte log file, so Standard edition and the profile `bx2-2x8` are enough. The command uses `--ms true` for the metadata service, as in chapter 13.

```sh
out=$(ibmcloud is instance-create poc-s2d-bm-witness-01 $VPC eu-de-1 bx2-2x8 $SN1 \
  --image $STD_IMG --keys $K --sgs $SG \
  --user-data @userdata.ps1 --ms true \
  --resource-group-name poc-s2d-bm-rg --output json)
WIT=$(echo "$out" | jq -r .id)
ibmcloud is instance $WIT --output json | jq -c '{name,profile:.profile.name,zone:.zone.name,status,ip:.primary_network_interface.primary_ip.address,image:.image.name}'
```

```text
{"name":"poc-s2d-bm-witness-01","profile":"bx2-2x8","zone":"eu-de-1","status":"running","ip":"10.10.0.12","image":"ibm-windows-server-2025-full-standard-amd64-19"}
```
<!-- ev: witness-vsi -->

The output shows the status `running`, the zone `eu-de-1` and the address `10.10.0.12`. The witness VSI was in the subnet that chapter 11 created in `eu-de-1`, which holds no cluster node.

The IBM Cloud console shows the same under **VPC infrastructure**, **Compute**, **Virtual server instances**, with the region set to Frankfurt (eu-de). Look at the first row: `poc-s2d-bm-witness-01` is `Running`, has the profile `bx2-2x8` and the reserved IP `10.10.0.12`, and is in the VPC `poc-s2d-bm-vpc`. The list does not show the zone; the `zone` field of the `ibmcloud is instance` output does.

![IBM Cloud console, Virtual server instances for VPC, region Frankfurt (eu-de): poc-s2d-bm-witness-01 with status Running, profile bx2-2x8 and reserved IP 10.10.0.12 in the VPC poc-s2d-bm-vpc.](images/31/console-witness-vsi.png)

## Step 2: Join the witness VSI to the domain

The share's permissions name the cluster's computer account, so the server that hosts the share must be in the same domain. Microsoft says: "The SMB file share must be hosted on a Windows server joined to the same Active Directory forest as the cluster." Open an SSH session on the witness VSI as the local `Administrator`, point its DNS at the domain controller, and join it. The server restarts.

```powershell
$adapter = Get-NetAdapter | Where-Object { $_.Status -eq 'Up' } | Select-Object -First 1
Set-DnsClientServerAddress -InterfaceIndex $adapter.ifIndex -ServerAddresses 10.10.1.6
Add-Computer -NewName POC-S2D-BM-WIT -DomainName poc-s2d-bm.local -Credential (Get-Credential 'POC-S2D-BM\Administrator') -Restart -Force
```
<!-- ev: witness-join -->

After the restart, open a new session and read the name and the domain:

```powershell
hostname
(Get-CimInstance Win32_ComputerSystem).Domain
```

```text
POC-S2D-BM-WIT
poc-s2d-bm.local
```
<!-- ev: witness-state -->

The output shows the host name `POC-S2D-BM-WIT` and the domain `poc-s2d-bm.local`.

## Step 3: Create the share and set its permissions

The share holds the witness log and nothing else. Give access to the cluster's computer account `S2D-BM-CLUSTER$`, which writes the log, and to the domain administrators. Remove every other entry, including `Everyone`. Microsoft's minimum is **Change** and **Read** on the share and **Modify**, **Read & execute**, **List folder contents** and **Read** on the folder for the CNO or a group that holds it. The lab gave both accounts Full on the share and on the folder, which is more than the minimum.

```powershell
$path = 'C:\Witness'
New-Item -Path $path -ItemType Directory -Force | Out-Null
New-SmbShare -Name Witness -Path $path `
  -FullAccess 'POC-S2D-BM\S2D-BM-CLUSTER$','POC-S2D-BM\Domain Admins' `
  -Description 'Cluster quorum file share witness' | Out-Null
$acl = Get-Acl $path
$acl.SetAccessRuleProtection($true, $false)
foreach ($r in @($acl.Access)) { $acl.RemoveAccessRule($r) | Out-Null }
foreach ($id in 'NT AUTHORITY\SYSTEM','BUILTIN\Administrators','POC-S2D-BM\Domain Admins','POC-S2D-BM\S2D-BM-CLUSTER$') {
  $acl.AddAccessRule((New-Object System.Security.AccessControl.FileSystemAccessRule(
    $id, 'FullControl', 'ContainerInherit,ObjectInherit', 'None', 'Allow')))
}
Set-Acl -Path $path -AclObject $acl
Get-SmbShareAccess -Name Witness | Format-Table Name,AccountName,AccessControlType,AccessRight -AutoSize
(Get-Acl $path).Access | Format-Table IdentityReference,FileSystemRights,AccessControlType,IsInherited -AutoSize
```

```text
Name    AccountName                AccessControlType AccessRight
----    -----------                ----------------- -----------
Witness POC-S2D-BM\S2D-BM-CLUSTER$             Allow        Full
Witness POC-S2D-BM\Domain Admins               Allow        Full

IdentityReference          FileSystemRights AccessControlType IsInherited
-----------------          ---------------- ----------------- -----------
NT AUTHORITY\SYSTEM             FullControl             Allow       False
BUILTIN\Administrators          FullControl             Allow       False
POC-S2D-BM\Domain Admins        FullControl             Allow       False
POC-S2D-BM\S2D-BM-CLUSTER$      FullControl             Allow       False
```
<!-- ev: witness-share -->

The output shows two share entries, the cluster's computer account and `Domain Admins`, and four folder entries, none inherited. There is no `Everyone` entry.

## Step 4: Move the cluster's witness to the new share

Run the commands on node 1 through CredSSP. The old witness is a share on the domain controller. A direct `Set-ClusterQuorum -FileShareWitness` on a cluster that already has a file share witness failed in the lab with "The cluster resource could not be deleted since it is a core resource". It had already added and brought online a new witness resource, and it left the old witness as the quorum resource, offline. A second attempt added a third witness resource the same way.

The sequence that worked removes the witness first, deletes the leftover witness resources, and then sets the new one:

```powershell
Invoke-Command -ComputerName $Node1IP -Credential $DomainCred -Authentication Credssp -ScriptBlock {
    Set-ClusterQuorum -NoWitness
    Get-ClusterResource | Where-Object ResourceType -eq 'File Share Witness' |
        ForEach-Object { 'removing ' + $_.Name; $_ | Remove-ClusterResource -Force }
    Set-ClusterQuorum -FileShareWitness \\POC-S2D-BM-WIT\Witness
    $q = (Get-ClusterQuorum).QuorumResource
    'quorum resource: ' + $q.Name + ' | ' + ($q | Get-ClusterParameter SharePath).Value + ' | ' + $q.State
    Get-ClusterResource | Where-Object ResourceType -eq 'File Share Witness' |
        ForEach-Object { $_.Name + ' | ' + ($_ | Get-ClusterParameter SharePath).Value + ' | ' + $_.State }
    Get-ClusterNode | Format-Table Name,State,DynamicWeight -AutoSize | Out-String
    'WitnessDynamicWeight=' + (Get-Cluster).WitnessDynamicWeight
}
```
<!-- ev: witness-switch -->

The cluster has no witness between the first and the third command, so do not run the sequence during a node failure. After the sequence the quorum resource was `File Share Witness` on `\\POC-S2D-BM-WIT\Witness`, `Online`, and no other witness resource was left. Look for exactly one line from the `File Share Witness` query, with the new path and the state `Online`. With all three nodes up, each node's `DynamicWeight` is 1 and `WitnessDynamicWeight` is 0.

Failover Cluster Manager shows the witness on the summary page of the cluster. Select the cluster in the tree. Look at the **Witness** line under the cluster name, and at the **File Share Witness** group in **Cluster Core Resources**, where `\\POC-S2D-BM-WIT\Witness` has the status `Online`. The **Configure** and **Navigate** sections are collapsed in the picture so that the core resources fit.

![Failover Cluster Manager, summary of cluster S2D-BM-CLUSTER: Witness is a File Share Witness on the share Witness of POC-S2D-BM-WIT, and Cluster Core Resources lists that File Share Witness with status Online.](images/31/console-fcm-witness.png)

Read the witness folder on the witness VSI. The cluster writes a folder named with a GUID that holds `Witness.log`:

```powershell
Get-ChildItem C:\Witness -Recurse | Select-Object FullName,Length | Format-Table -AutoSize
```

```text
FullName                                                                   Length
--------                                                                   ------
C:\Witness\9c6c1b3d-c544-4cc1-a7d3-36c7398ebaaa
C:\Witness\9c6c1b3d-c544-4cc1-a7d3-36c7398ebaaa\VerifyShareWriteAccess.txt 0
C:\Witness\9c6c1b3d-c544-4cc1-a7d3-36c7398ebaaa\Witness.log               512
```
<!-- ev: witness-folder -->

The output shows the cluster's folder, an empty `VerifyShareWriteAccess.txt` and `Witness.log` of 512 bytes. The cluster wrote them.

## Step 5: Check the starting state

Read the owner of every cluster group, the node states and the resiliency settings before the power-off, so you can compare them with the result.

```powershell
Invoke-Command -ComputerName $Node2IP -Credential $DomainCred -Authentication Credssp -ScriptBlock {
    Get-ClusterGroup | Format-Table Name,OwnerNode,State -AutoSize | Out-String -Width 200
    Get-ClusterNode | Format-Table Name,State,StatusInformation -AutoSize | Out-String
    Get-Cluster | Format-List ResiliencyLevel,ResiliencyDefaultPeriod,QuarantineDuration | Out-String
}
```

Look at the `OwnerNode` column: before the test, node 1 owned `Cluster Group`, `SDDC Group`, the Network Controller roles and the clustered VMs. Look at the settings: the lab's `ResiliencyLevel` was `AlwaysIsolate`, `ResiliencyDefaultPeriod` 240 and `QuarantineDuration` 7200.

Ping the nodes from the witness VSI. The witness is in another zone, so a slow path would delay the witness vote:

```powershell
foreach ($ip in '10.10.1.4','10.10.2.4','10.10.2.10') { $r = Test-Connection $ip -Count 3; "$ip avg ms: " + ($r | Measure-Object ResponseTime -Average).Average }
```

```text
10.10.1.4 avg ms: 1
10.10.2.4 avg ms: 1
10.10.2.10 avg ms: 1
```
<!-- ev: witness-ping -->

The output shows an average of 1 ms to each of the three nodes.

## Step 6: Start the monitor and power off node 1

The monitor runs on node 2, because node 1 is the node that goes down. It prints one line every 5 seconds with the state of node 1, the roles that are not `Online`, and the state of each cluster shared volume. Start it in an SSH session on the domain controller, and in a second window run the power-off from your workstation.

```powershell
Invoke-Command -ComputerName $Node2IP -Credential $DomainCred -Authentication Credssp -ScriptBlock {
  $before = Get-ClusterGroup | Select-Object Name,OwnerNode,State
  $wasOnline = ($before | Where-Object { $_.State -eq 'Online' }).Name
  $downAt = $null
  for ($i = 0; $i -lt 240; $i++) {
    $n = (Get-ClusterNode poc-s2d-bm-spik -ErrorAction SilentlyContinue).State
    $g = Get-ClusterGroup -ErrorAction SilentlyContinue | Where-Object { $wasOnline -contains $_.Name }
    $notOn = $g | Where-Object { $_.State -ne 'Online' }
    $csv = (Get-ClusterSharedVolume -ErrorAction SilentlyContinue | ForEach-Object { $_.Name.Replace('Cluster Virtual Disk ','') + '=' + $_.State }) -join ' '
    '{0} spik={1} notOnline={2} [{3}] {4}' -f (Get-Date -Format HH:mm:ss), $n, @($notOn).Count, (($notOn | ForEach-Object { $_.Name + ':' + $_.State }) -join ','), $csv
    if ($n -eq 'Down' -and -not $downAt) { $downAt = Get-Date }
    if ($downAt -and @($notOn).Count -eq 0 -and ((Get-Date) - $downAt).TotalSeconds -gt 20) { break }
    Start-Sleep 5
  }
}
```

Power off node 1 with a hard stop. A hard stop gives the operating system no chance to leave the cluster, which is what a zone failure does. A soft stop would be a planned shutdown.

```sh
ibmcloud is bare-metal-server-stop poc-s2d-bm-spike-02 --type hard -f
```
<!-- ev: power-off -->

The console list shows the result: the server `poc-s2d-bm-spike-02` has the status `Stopped`, and the other servers of the VPC are `Running`.

![IBM Cloud console, Bare metal servers for VPC, region Frankfurt (eu-de), filtered to the VPC poc-s2d-bm-vpc. poc-s2d-bm-spike-02 has the status Stopped; poc-s2d-bm-node-03b, poc-s2d-bm-replica and s2d-bm-n2 are Running.](images/31/console-bm-stopped.png)

The monitor's lines show node 1 `Up` with no role pending at 10:03:19, then 11 roles `Pending` at 10:03:44 and node 1 `Down` at 10:03:49:

```text
10:03:19 spik=Up notOnline=0 [] (poc-s2d-bm-vol-02)=Online (S2D-3WAY)=Online (S2D-CSV)=Online
10:03:44 spik=Up notOnline=11 [ApiService:Pending,Cluster Group:Pending,ControllerService:Pending,FirewallService:Pending,FnmService:Pending,GatewayManager:Pending,SDDC Group:Pending,ServiceInsertion:Pending,SlbManagerService:Pending,vbr-sofs:Pending,VSwitchService:Pending] (poc-s2d-bm-vol-02)=Online (S2D-3WAY)=Online (S2D-CSV)=OnlinePending
10:03:49 spik=Down notOnline=8 [ApiService:Pending,ControllerService:Pending,FirewallService:Pending,FnmService:Pending,GatewayManager:Pending,ServiceInsertion:Pending,SlbManagerService:Pending,VSwitchService:Pending] (poc-s2d-bm-vol-02)=Online (S2D-3WAY)=Online (S2D-CSV)=Online
10:03:54 spik=Down notOnline=0 [] (poc-s2d-bm-vol-02)=Online (S2D-3WAY)=Online (S2D-CSV)=Online
```
<!-- ev: monitor -->

The output is an excerpt of the monitor's output. The power-off was issued at 10:03:16 on the cluster's clock. The clock of node 2 is the time base for every time in this chapter.

## Step 7: Read the timeline

Read the node states, the votes, the volumes and the events from node 2.

```powershell
Invoke-Command -ComputerName $Node2IP -Credential $DomainCred -Authentication Credssp -ScriptBlock {
  Get-ClusterNode | Format-Table Name,State,DynamicWeight -AutoSize | Out-String
  'WitnessDynamicWeight=' + (Get-Cluster).WitnessDynamicWeight
  Get-VirtualDisk | Format-Table FriendlyName,HealthStatus,OperationalStatus -AutoSize | Out-String
  Get-ClusterNode | Format-Table Name,State,StatusInformation -AutoSize | Out-String
}
```

```text
Name            State DynamicWeight
----            ----- -------------
POC-S2D-BM-N3      Up             1
poc-s2d-bm-spik  Down             0
s2d-bm-n2          Up             1

WitnessDynamicWeight=1

FriendlyName      HealthStatus OperationalStatus
------------      ------------ -----------------
S2D-CSV           Warning      {Degraded, Incomplete}
poc-s2d-bm-vol-02 Warning      {Degraded, Incomplete}
S2D-3WAY          Warning      {Degraded, Incomplete}

Name            State StatusInformation
----            ----- -----------------
POC-S2D-BM-N3      Up            Normal
poc-s2d-bm-spik  Down          Isolated
s2d-bm-n2          Up            Normal
```
<!-- ev: after-state -->

The output shows node 1 `Down` with the status `Isolated` and a dynamic weight of 0, nodes 2 and 3 `Up` with a weight of 1, and the witness with a weight of 1. The cluster stayed online with the votes of node 2, node 3 and the witness. All three volumes showed `Warning` with `Degraded` and `Incomplete`, and the cluster shared volumes stayed `Online`.

In Failover Cluster Manager, open **Nodes**. Node `poc-s2d-bm-spik` has the status `Down` and a current vote of 0, and the other two nodes are `Up` with a current vote of 1.

![Failover Cluster Manager, Nodes (3): POC-S2D-BM-N3 and s2d-bm-n2 are Up with current vote 1; poc-s2d-bm-spik is Down with assigned vote 1 and current vote 0.](images/31/console-fcm-node-down.png)

The cluster moved its roles to nodes 2 and 3 within seconds. The events log shows event 1641, "Clustered role ... is moving from cluster node ...", for the Network Controller roles and the backup server's roles at 10:03:43, and every role that was `Online` before the test was `Online` again by about 10:03:54.

The VMs did not move at that time. The monitor for the VMs shows them listed `Online` on node 1 until 10:07:44:

```powershell
Invoke-Command -ComputerName $Node2IP -Credential $DomainCred -Authentication Credssp -ScriptBlock {
  for ($i = 0; $i -lt 100; $i++) {
    $g = Get-ClusterGroup | Where-Object { $_.GroupType -eq 'VirtualMachine' -and $_.Name -notmatch '-n2$|-n3$' }
    (Get-Date -Format HH:mm:ss) + ' ' + (($g | ForEach-Object { $_.Name + ':' + $_.OwnerNode.Name + '/' + $_.State }) -join ' ')
    if (-not ($g | Where-Object { $_.OwnerNode.Name -eq 'poc-s2d-bm-spik' -or $_.State -ne 'Online' })) { break }
    Start-Sleep 5
  }
}
```

```text
10:07:38 poc-s2d-bm-vm-01:spik/Online poc-s2d-bm-vm-02:spik/Online SCVMM hv-vmm-01 Resources:spik/Online sdn-vm-a:spik/Online sdn-vm-b:spik/Online TestVM-01:spik/Online TestVM-02:spik/Online vbr-hv-clu-lin01:spik/Online
10:07:44 poc-s2d-bm-vm-01:s2d-bm-n2/Pending poc-s2d-bm-vm-02:N3/Pending SCVMM hv-vmm-01 Resources:s2d-bm-n2/Pending sdn-vm-a:N3/Pending sdn-vm-b:s2d-bm-n2/Pending TestVM-01:N3/Pending TestVM-02:N3/Pending vbr-hv-clu-lin01:N3/Pending
10:07:49 poc-s2d-bm-vm-01:s2d-bm-n2/Online poc-s2d-bm-vm-02:N3/Online SCVMM hv-vmm-01 Resources:s2d-bm-n2/Online sdn-vm-a:N3/Online sdn-vm-b:s2d-bm-n2/Online TestVM-01:N3/Online TestVM-02:N3/Online vbr-hv-clu-lin01:N3/Online
```
<!-- ev: vm-restart -->

The output shows the VMs on node 1 until 10:07:38, `Pending` on node 2 and node 3 at 10:07:44, and `Online` there at 10:07:49. The wait is the resiliency period: the node was `Isolated` with `ResiliencyLevel` `AlwaysIsolate`, so the cluster kept the VMs on node 1 until `ResiliencyDefaultPeriod`, 240 seconds, had passed. Chapter 22 shows the same wait after a network cut.

| Time | What happened |
|---|---|
| 10:03:16 | The hard power-off was issued through the IBM Cloud API. |
| 10:03:30 | The other nodes missed node 1's heartbeats. |
| 10:03:42 to 10:03:43 | Node 1 was marked `Down` with the status `Isolated`, and the core roles moved. |
| About 10:03:54 | The core and Network Controller roles were `Online` on nodes 2 and 3. |
| 10:07:44 | The VMs restarted on nodes 2 and 3, 240 seconds after the roles moved. |
| 10:07:49 | The VMs were `Online`, 4 minutes 33 seconds after the power-off. |

Caption: Timeline of the power-off of node 1, from the cluster's clock on node 2.
<!-- ev: timeline -->

Open **Roles** after the VMs are back. No role is on node 1: the virtual machines `TestVM-01` and `TestVM-02` and the file server role `vbr-sofs` show `Running` with the owner `POC-S2D-BM-N3`, and the Network Controller roles show `Running` on `s2d-bm-n2`. The two `Saved` virtual machines were not running before the test.

![Failover Cluster Manager, Roles (20), scrolled to the end of the list: TestVM-01, TestVM-02 and vbr-sofs are Running with owner POC-S2D-BM-N3; sdn-vm-b, ServiceInsertion and SlbManagerService are Running on s2d-bm-n2; two virtual machines are Saved.](images/31/console-fcm-roles.png)

## Step 8: Check the cluster IP from outside the subnets

The VPC routes the cluster IP to one node. Each cluster IP has a /32 route in the default routing table and in the transit gateway ingress routing table. List the routes of the ingress table and read the `next_hop` of each cluster IP:

```sh
ibmcloud is vpc-routing-table-routes poc-s2d-bm-vpc poc-s2d-bm-tgw-ingress --output json | jq -r '.[]|[.name,.destination,.next_hop.address,.zone.name,.lifecycle_state]|@tsv'
```

```text
cip1	10.10.1.50/32	10.10.1.4	eu-de-2	stable
cip2	10.10.2.50/32	10.10.2.4	eu-de-3	stable
ncrest	10.10.1.60/32	10.10.1.4	eu-de-2	stable
ncrest2	10.10.2.60/32	10.10.2.4	eu-de-3	stable
```
<!-- ev: routes -->

The output shows that `10.10.2.50/32` goes to `10.10.2.4`, which is `s2d-bm-n2`. No route names `10.10.2.10`, which is `POC-S2D-BM-N3`, both nodes are in the same subnet, and a route has one next hop.

The console shows the same routes. Open the VPC `poc-s2d-bm-vpc`, then **Routing tables**, then `poc-s2d-bm-tgw-ingress`. Look at the row `cip2`: the destination is `10.10.2.50/32` and the next hop is `10.10.2.4`.

![IBM Cloud console, routing table poc-s2d-bm-tgw-ingress with traffic source Transit gateway and four routes. Route cip2 has destination 10.10.2.50/32, zone eu-de-3, action Deliver and next hop 10.10.2.4.](images/31/console-tgw-ingress-routes.png)

After the power-off, `Cluster Group` was owned by `POC-S2D-BM-N3`. From a computer outside the cluster's subnets, test the cluster IP of the subnet in `eu-de-3`:

```powershell
Test-NetConnection 10.10.2.50 -Port 445 -InformationLevel Quiet
```
<!-- ev: cluster-ip -->

With `Cluster Group` on `POC-S2D-BM-N3` the cluster IP `10.10.2.50` was not reachable across the transit gateway from the backup server, and the Veeam backup of `vbr-hv-clu-lin01` failed while it was unreachable. The result is the one to expect from the routes: the address is online on node 3, and the VPC sends the traffic to node 2. Move `Cluster Group` to the node that the route names, and test again:

```powershell
Invoke-Command -ComputerName $Node2IP -Credential $DomainCred -Authentication Credssp -ScriptBlock {
  Move-ClusterGroup 'Cluster Group' -Node s2d-bm-n2 | Format-Table Name,OwnerNode,State -AutoSize | Out-String
}
Test-NetConnection 10.10.2.50 -Port 445 -InformationLevel Quiet
```

After the move the cluster IP was reachable again, and the Veeam backup of `vbr-hv-clu-lin01` succeeded in 75 seconds with node 1 still down. Changed block tracking survived the crash failover.

**Repeat the test with the route script.** The route script moves the routes of a cluster IP to the node that owns it. With the script installed as a resource of `Cluster Group`, the same failure ended differently. Before the power-off of node 1, `Cluster Group` was on node 1. Node 1 was stopped at 18:21:22 UTC. `Cluster Group` came online on `POC-S2D-BM-N3` at 18:21:59, 37 seconds later, and the script set the four `10.10.2.50/32` routes to `10.10.2.10` at 18:22:02, in 3.7 seconds. About 6 minutes after the power-off, ports 445 and 5985 of `10.10.2.50` answered from the domain controller, which is in another subnet. The cluster IP did not need a manual move.
<!-- ev: route-after-loss -->

This is a design requirement of the cluster, not a fault of the test: every address with a /32 route must be owned only by the node that the route names, or the route must follow the owner. `HV-AVL-REQD-006` in the [reference architecture](reference-architecture.md#zone-layout) states it.

## Step 9: Power node 1 on and read the recovery

Start node 1 from your workstation, then read the cluster from node 2 until node 1 is `Up` and the volumes are `Healthy`.

```sh
ibmcloud is bare-metal-server-start poc-s2d-bm-spike-02
```

```powershell
Invoke-Command -ComputerName $Node2IP -Credential $DomainCred -Authentication Credssp -ScriptBlock {
  for ($i = 0; $i -lt 60; $i++) { $n = Get-ClusterNode poc-s2d-bm-spik; if ($n.State -eq 'Up') { break }; Start-Sleep 10 }
  (Get-Date -Format HH:mm:ss) + ' spik ' + $n.State + ' ' + $n.StatusInformation
  $t0 = Get-Date
  do { Start-Sleep 30; $bad = Get-VirtualDisk | Where-Object HealthStatus -ne Healthy } while ($bad -and ((Get-Date) - $t0).TotalMinutes -lt 20)
  (Get-Date -Format HH:mm:ss) + ' repair wait ' + [int]((Get-Date) - $t0).TotalSeconds + ' s'
  Get-VirtualDisk | Format-Table FriendlyName,HealthStatus,OperationalStatus -AutoSize | Out-String
  Get-ClusterNode | Format-Table Name,State,DynamicWeight -AutoSize | Out-String
  'WitnessDynamicWeight=' + (Get-Cluster).WitnessDynamicWeight
}
```

```text
10:16:44 spik Up Normal
10:17:16 repair wait 32 s
FriendlyName      HealthStatus OperationalStatus
------------      ------------ -----------------
S2D-CSV           Healthy      OK
poc-s2d-bm-vol-02 Healthy      OK
S2D-3WAY          Healthy      OK
Name            State DynamicWeight
----            ----- -------------
POC-S2D-BM-N3      Up             1
poc-s2d-bm-spik    Up             1
s2d-bm-n2          Up             1
WitnessDynamicWeight=0
```
<!-- ev: recovery -->

The output shows node 1 `Up` with the status `Normal` at 10:16:44, which was 3 minutes after the start command, and with no quarantine. All three volumes were `Healthy` and `OK` within about 30 seconds of its return. Every node's dynamic weight went back to 1 and the witness's to 0. The VMs did not fail back to node 1, because no preferred owner is set on the VM roles. Move them with the commands of chapter 21 when you want them back on node 1.

## What the test did not cover

- **The loss of `eu-de-3`.** The calculation says the cluster stops, because two node votes go at once. It was not run, and running it would stop the cluster.
- **The loss of the domain controller with the zone.** The domain controller stayed up, because only node 1 was powered off. Losing it was not tested.
- **Two nodes failing one after the other.** Microsoft's table says three nodes with a witness survive it. It was not run.
- **A shorter resiliency period.** The VMs waited the default 240 seconds. A different value was not tested.

## If it fails

- **`Set-ClusterQuorum -FileShareWitness` says "The cluster resource could not be deleted since it is a core resource".** The cluster still has a file share witness resource as its quorum resource. Run `Set-ClusterQuorum -NoWitness`, remove the leftover `File Share Witness` resources with `Remove-ClusterResource -Force`, and set the witness again, as in step 4.
- **The witness resource does not come online.** Read the share permissions on the witness VSI as in step 3. The cluster's computer account `S2D-BM-CLUSTER$` needs write access on the share and on the folder.
- **The cluster IP does not answer while the cluster is healthy.** Read which node owns `Cluster Group` and which node the /32 route names, as in step 8. Move the group to the routed node.

## Next steps

Node 1 is `Up` and the VMs run on nodes 2 and 3. Chapter 90 deletes the lab's servers by name and does not name the witness VSI, so delete it as well when you remove the lab: `ibmcloud is instance-delete poc-s2d-bm-witness-01 -f`.

Next: [Remove the Hyper-V lab and stop the bills](90-remove-the-hyper-v-lab-and-stop-the-bills.md).

## Where these come from

- Microsoft Learn: [Configure a file share witness for Failover Clustering in Windows Server](https://learn.microsoft.com/en-us/windows-server/failover-clustering/file-share-witness).
- Microsoft Learn: [Understand cluster and pool quorum on Azure Local and Windows Server clusters](https://learn.microsoft.com/en-us/windows-server/storage/storage-spaces/quorum).
