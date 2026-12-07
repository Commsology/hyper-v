# Add a third node to the Hyper-V cluster on IBM Cloud

<!-- evidence: blocked reason="the steps ran as separate scripts, not as the page's commands in order; the two IBM Cloud console screenshots are not taken" -->

Add a third bare metal node to the Hyper-V failover cluster on IBM Cloud VPC, let Storage Spaces Direct claim its drives, and create a three-way mirror volume.

Chapter 17 of the series.

By the end of this chapter you will have:

- a third bare metal server, `poc-s2d-bm-node-03b`, ordered with a zone and profile fallback and in the status `running`;
- the server prepared as `POC-S2D-BM-N3`: joined to the domain, with Hyper-V, the external switch and live migration set up, and the drive check passed;
- a cluster validation report for the three nodes, and a reading of its one failure and its warnings;
- `POC-S2D-BM-N3` in `S2D-BM-CLUSTER`, with no site fault domains;
- a storage pool of 12 NVMe drives and 92.17 TB raw;
- a 200 GB three-way mirror volume, `S2D-3WAY`;
- the pool optimized by hand, and a reading of what it did;
- a live migration of a VM to the new node and back, and the quorum votes of three nodes;
- a test that took node 3 down while the three-way volume was in use.

![Three nodes in two zones: node 1 in eu-de-2, nodes 2 and 3 in eu-de-3. Each node holds four NVMe drives, and the 12 drives form one pool of 92.17 TB raw. The volume S2D-CSV is a two-way mirror and the new volume S2D-3WAY is a three-way mirror. The file share witness is on the domain controller and holds no vote while all three nodes are up.](images/17/three-node-cluster.drawio.svg)

The diagram shows the cluster after this chapter. Callout 1 is node 1 in `eu-de-2`. Callout 2 is node 2 in `eu-de-3`. Callout 3 is the new node 3, which shares `eu-de-3` with node 2, so the cluster still spans two zones (steps 1 and 5). Callout 4 is the pool, which grew from 8 drives and 61.44 TB to 12 drives and 92.17 TB when the cluster claimed the four new drives (step 6). Callout 5 is the three-way mirror volume of step 7, which keeps three copies of its data. Callout 6 is the file share witness, which stays and holds no vote while all three nodes are up (step 9). [Download the editable diagram](images/17/three-node-cluster.drawio.svg).

## Before you begin

- Chapters 10 to 16 are done. The cluster `S2D-BM-CLUSTER` has two nodes, a pool and the volume `S2D-CSV`, and at least one clustered VM from chapter 20 exists. The lab's VM is `TestVM-02`.
- The shell from chapters 10 to 12 still has `IBMCLOUD_HOME`, `SN1`, `SN2`, `SN3`, `SG`, `IMG` and `K` set, and `userdata.ps1` from chapter 12 exists.
- You have an SSH session on the domain controller `10.10.1.6` as in chapter 14, with `$DomainCred = Get-Credential 'POC-S2D-BM\Administrator'`, `$Node1IP = '10.10.1.4'`, and the node-3 address `$Node3IP = '10.10.2.10'`. The cluster commands run on node 1 through CredSSP, as in chapter 14, step 4.
- You have the file `S2DDriveGate.ps1` from the `hyper-v-s2d-bm-poc` folder of the source files of this series.

## Terms used in this tutorial

- **Three-way mirror:** a Storage Spaces Direct resiliency type that writes three copies of all data, each on a different server. It needs three servers.
- **Fault domain:** the unit that Storage Spaces Direct keeps copies apart in. With no chassis or rack settings, a fault domain is a server.
- **Site fault domain:** a fault domain that the cluster creates when nodes are in different subnets. Storage Spaces Direct treats two sites as a stretched cluster. Chapter 14, step 9 removes them.
- **Dynamic quorum:** the failover clustering behaviour that adjusts how many votes the nodes and the witness hold as nodes join or leave.
- **Dynamic weight:** the number of votes that a node or the witness holds at this moment. The assigned weight is the setting; the dynamic weight is what quorum counts.
- **`CLIUSR`:** a local account that failover clustering creates on a node when the node joins a cluster.
- **Drive gate:** the lab's check, `S2DDriveGate.ps1`, that stops the build unless every data drive reports NVMe, `CanPool` and `Healthy`, and no Intel VMD controller is present.
- **PCI interface:** the physical network interface of a bare metal server in the VPC.

## Why a third node, and which resiliency it allows

Two servers allow a two-way mirror, which keeps two copies and tolerates one failure. A third server allows a three-way mirror, which keeps three copies and tolerates two failures at the same time. Microsoft's table of resiliency types gives these figures, and its page on fault tolerance warns: "If you have more than two servers, we recommend using three-way mirroring instead." ([Fault tolerance and storage efficiency](https://learn.microsoft.com/en-us/windows-server/storage/storage-spaces/fault-tolerance)).
<!-- ev: fault-table -->

| Resiliency | Storage efficiency | Servers needed | Failures tolerated with 2 servers | Failures tolerated with 3 servers |
|---|---|---|---|---|
| Two-way mirror | 50.0% | 2 | 1 | 1 |
| Three-way mirror | 33.3% | 3 | Not possible | 2 |

Caption: Mirror resiliency on a two-server and a three-server cluster. Source: Microsoft Learn, Fault tolerance and storage efficiency.

Efficiency is the share of the raw capacity that holds data. The pool's raw capacity is 92.17 TB with three nodes. At 50.0% a two-way mirror can hold up to 46.08 TB, and at 33.3% a three-way mirror can hold up to 30.72 TB. Those are upper limits that ignore metadata and any capacity left free. Two nodes with a two-way mirror (61.44 TB raw, up to 30.72 TB) hold as much as three nodes with a three-way mirror.
<!-- ev: capacity-arithmetic -->

The lab measured the cost of each type on the pool. The 200 GB three-way volume of step 7 took 645,855,707,136 bytes (601.5 GiB) of the pool, which is about three times its size plus metadata. The 300 GB two-way volume `poc-s2d-bm-vol-02` took 645,318,836,224 bytes, about two times its size.
<!-- ev: footprint -->

## Three facts about this third node

- **The zone:** the third node is in the same zone as `s2d-bm-n2`, `eu-de-3`. The cluster has three nodes in two zones, and node 3 is in the host subnet of node 2, `10.10.2.0/24`.
- **The profile:** the node is `mx3d-metal-48x512`, not `bx3d-metal-48x256`, because `bx3d` had no capacity in any zone. A mixed profile works when the CPU model matches. Node 3 has two Intel Xeon Gold 6426Y processors with 12 cores each, the same as node 2, and the same Windows build, 10.0.26100.33828. Microsoft says that processor compatibility mode "enables virtual machine migration between hosts with different processor capabilities", and that its "Compatible across other hosts with the same CPU manufacturer" option sets the VM's CPU features to a minimum so that a running VM can move to hosts with the same CPU manufacturer ([Configure processor compatibility in Hyper-V virtual machines](https://learn.microsoft.com/en-us/windows-server/virtualization/hyper-v/configure-processor-compatibility-mode)). Node 3 has 511.7 GB of memory against 255.7 GB on the other nodes; a VM sees only the memory assigned to it, not the memory of its host. The drives are the same: four Micron 7450 7.68 TB NVMe drives and a 480 GB boot drive.
- **The zone as a single point:** a zone with two nodes is a single point for those two nodes. If `eu-de-3` fails, nodes 2 and 3 fail together. Node 1 then holds one of the three node votes. The witness holds no vote while three nodes are up (step 9), so the cluster has one vote of three, loses quorum and stops. The pool also loses two of its three fault domains, which is more than any mirror tolerates. If `eu-de-2` fails instead, nodes 2 and 3 hold two of three votes and the cluster stays up. So this layout survives the loss of node 1's zone but not the loss of `eu-de-3`. A three-node cluster that survives the loss of any one zone needs one node in each of three zones. In this lab `eu-de-1` had no capacity for any profile tried. The [zone-failure behaviour](reference-architecture.md#zone-failure-behaviour) section of the reference architecture shows the votes by zone for two nodes.
<!-- ev: cpu-memory -->

## Step 1: Order the server with a zone and profile fallback

Order the server as in chapter 12, step 4: the same Datacenter image, the same user-data, the metadata service, and the security group on the PCI interface. A zone or profile with no capacity accepts the order and then fails with `cannot_start_capacity`. This loop tries each profile in each zone, deletes a failed server, and stops at the first server that reaches `running`.

```sh
for prof in bx3d-metal-48x256 bx3d-metal-64x256 mx3d-metal-48x512; do
  for pair in "eu-de-1 $SN1" "eu-de-2 $SN2" "eu-de-3 $SN3"; do
    set -- $pair; z=$1; sub=$2
    id=$(ibmcloud is bare-metal-server-create --name poc-s2d-bm-node-03b --zone $z --profile $prof \
      --image $IMG --keys $K --pnic-subnet $sub --pnic-sgs $SG \
      --user-data @userdata.ps1 --metadata-service true \
      --resource-group-name poc-s2d-bm-rg --output json | jq -r .id)
    [ -n "$id" ] && [ "$id" != null ] || { echo "create failed in $z"; continue; }
    echo "ordered $prof in $z: $id"
    while true; do
      j=$(ibmcloud is bare-metal-server $id --output json 2>/dev/null) || { sleep 60; continue; }
      st=$(jq -r .status <<<"$j")
      if [ "$st" = running ]; then echo "RUNNING $z $id $(jq -r .primary_network_interface.primary_ip.address <<<"$j")"; break 3; fi
      if [ "$st" = failed ]; then
        echo "FAILED in $z: $(jq -r '[.status_reasons[]?.code]|join(",")' <<<"$j")"
        ibmcloud is bare-metal-server-delete $id -f >/dev/null 2>&1
        until ! ibmcloud is bare-metal-server $id --output json >/dev/null 2>&1; do sleep 20; done
        break
      fi
      sleep 60
    done
  done
done
```

```text
ordered mx3d-metal-48x512 in eu-de-1: <server-id>
FAILED in eu-de-1: cannot_start_capacity
ordered mx3d-metal-48x512 in eu-de-2: <server-id>
FAILED in eu-de-2: cannot_start_capacity
ordered mx3d-metal-48x512 in eu-de-3: <server-id>
RUNNING eu-de-3 <server-id> 10.10.2.10
```
<!-- ev: order -->

The output shows `cannot_start_capacity` for `mx3d-metal-48x512` in `eu-de-1` and `eu-de-2`, and then `RUNNING` in `eu-de-3` with the address `10.10.2.10`. The profiles `bx3d-metal-48x256` and `bx3d-metal-64x256` failed in all three zones in the lab, so the first lines of your output show those failures. Windows needs several more minutes after `running` to run the user-data; SSH answered about 8 minutes after the server was created.

The IBM Cloud console lists the server under **VPC infrastructure**, **Compute**, **Bare metal servers**, with the region set to Frankfurt (eu-de). Look at the first row: `poc-s2d-bm-node-03b` has the status `Running`, the profile `mx3d-metal-48x512` and the reserved IP `10.10.2.10`.

![IBM Cloud console, Bare metal servers for VPC, region Frankfurt (eu-de): poc-s2d-bm-node-03b with status Running, profile mx3d-metal-48x512 and reserved IP 10.10.2.10, above the other three servers of the VPC poc-s2d-bm-vpc.](images/17/console-bm-list.png)

IBM keeps the name of a deleted server reserved for a while. In the lab a new order with the name `poc-s2d-bm-node-03` was refused with "provided name is not unique" for more than 10 minutes after the delete, so the order uses `poc-s2d-bm-node-03b`.
<!-- ev: name-reserved -->

## Step 2: Set the allowed VLANs and IP spoofing on the PCI interface

Give the PCI interface of the new server the same settings as the other nodes (chapter 16, steps 1 and 3). The update replaces the whole list of allowed VLAN IDs, so send all three. VLAN 100 carries the VMs of chapter 25, and VLANs 201 and 202 carry the SDN provider network of chapter 26. List the interface first to read its generated name.

```sh
ibmcloud is bare-metal-server-network-interfaces poc-s2d-bm-node-03b --output json | jq -c '.[]|{name,interface_type,allowed_vlans}'
ibmcloud is bare-metal-server-network-interface-update poc-s2d-bm-node-03b <node-3-pci-interface-name> --name <node-3-pci-interface-name> --allowed-vlans 100,201,202 --allow-ip-spoofing true --output json | jq -c '{name,allowed_vlans,allow_ip_spoofing,status}'
```
<!-- ev: pci-vlans -->

Look at the fields of the update: `allowed_vlans` lists 100, 201 and 202, `allow_ip_spoofing` is `true`, and `status` is `available`. The PCI interface of the new server showed `pending` just after the start and `available` once Windows had booted.

In the console, open the server and select the **Networking** tab. Look at the **Allowed VLANs** column of the PCI interface, which reads `100, 201-202`, and at the **Status** column, which reads `Available`. This list does not show the IP spoofing setting; the `allow_ip_spoofing` field of the update command does.

![IBM Cloud console, poc-s2d-bm-node-03b, Networking tab: one PCI network interface in subnet poc-s2d-bm-subnet-3 with status Available, reserved IP 10.10.2.10 and allowed VLANs 100 and 201-202.](images/17/console-bm-nic-vlans.png)

## Step 3: Prepare the host

Run these blocks in an SSH session on node 3 as the local `Administrator`. They repeat the node preparation of chapters 14 and 16, in the order the lab ran them.

First point the node at the domain controller for DNS, then join it to the domain under its final name. `Get-Credential` asks for the domain administrator. The node restarts.

```powershell
$adapter = Get-NetAdapter | Where-Object { $_.Status -eq 'Up' } | Select-Object -First 1
Set-DnsClientServerAddress -InterfaceIndex $adapter.ifIndex -ServerAddresses 10.10.1.6
Resolve-DnsName poc-s2d-bm.local -Type A | Select-Object -First 2 | Format-Table -AutoSize
Add-Computer -NewName POC-S2D-BM-N3 -DomainName poc-s2d-bm.local -Credential (Get-Credential 'POC-S2D-BM\Administrator') -Restart -Force
```

```text
Name             Type TTL Section IPAddress
----             ---- --- ------- ---------
poc-s2d-bm.local A    600 Answer  10.10.1.6
```
<!-- ev: dns-join -->

The output shows the domain name resolving to `10.10.1.6`. When the node answers SSH again, check it:

```powershell
$c = Get-CimInstance Win32_ComputerSystem; "$($c.Name) domain=$($c.Domain) joined=$($c.PartOfDomain)"
```

```text
POC-S2D-BM-N3 domain=poc-s2d-bm.local joined=True
```
<!-- ev: joined -->

Install Hyper-V, Failover Clustering and the file server role, then restart the node.

```powershell
$r = Install-WindowsFeature -Name Hyper-V,Failover-Clustering,FS-FileServer,RSAT-Clustering-PowerShell,Hyper-V-PowerShell -IncludeManagementTools
$r | Select-Object Success,RestartNeeded,ExitCode | Format-Table -AutoSize
Restart-Computer -Force
```

```text
Success RestartNeeded               ExitCode
------- -------------               --------
   True           Yes SuccessRestartRequired
```
<!-- ev: features -->

After the restart, check the roles and the Hyper-V service:

```powershell
Get-WindowsFeature Hyper-V,Failover-Clustering,FS-FileServer,RSAT-Clustering-PowerShell,Hyper-V-PowerShell | Format-Table Name,InstallState -AutoSize
Get-Service vmms | Format-Table Name,Status -AutoSize
```

```text
Name                         InstallState
----                         ------------
FS-FileServer                   Installed
Hyper-V                         Installed
Failover-Clustering             Installed
RSAT-Clustering-PowerShell      Installed
Hyper-V-PowerShell              Installed

Name  Status
----  ------
vmms Running
```

Create the external switch `vSwitch-External` from a scheduled task that runs as `SYSTEM`. The address of the host moves to the new virtual adapter, which drops an SSH session that creates the switch directly (chapter 16, step 5). The task writes a log.

```powershell
$inner = @'
Start-Transcript C:\Windows\Temp\vsw.log -Force
try {
 New-VMSwitch -Name vSwitch-External -NetAdapterName Ethernet -AllowManagementOS $true -Verbose
} catch { $_ | Out-String }
Stop-Transcript
'@
Set-Content C:\Windows\Temp\vsw.ps1 $inner
$act = New-ScheduledTaskAction -Execute powershell.exe -Argument '-NoProfile -ExecutionPolicy Bypass -File C:\Windows\Temp\vsw.ps1'
$pr = New-ScheduledTaskPrincipal -UserId SYSTEM -RunLevel Highest -LogonType ServiceAccount
Register-ScheduledTask -TaskName mkvsw -Action $act -Principal $pr -Force | Out-Null
Start-ScheduledTask -TaskName mkvsw
```

Wait a minute, open a new SSH session, and read the switch, the address and the task result:

```powershell
Get-VMSwitch | Format-Table Name,SwitchType,AllowManagementOS,NetAdapterInterfaceDescription -AutoSize
Get-NetIPAddress -AddressFamily IPv4 | Format-Table InterfaceAlias,IPAddress,PrefixLength -AutoSize
Get-ScheduledTask mkvsw | Get-ScheduledTaskInfo | Format-Table LastTaskResult
```

```text
Name             SwitchType AllowManagementOS NetAdapterInterfaceDescription
----             ---------- ----------------- ------------------------------
vSwitch-External   External              True Pensando DSC Services Card

InterfaceAlias               IPAddress       PrefixLength
--------------               ---------       ------------
vEthernet (vSwitch-External) 10.10.2.10                24
Local Area Connection* 1     169.254.216.207           16
Loopback Pseudo-Interface 1  127.0.0.1                  8

LastTaskResult
--------------
             0
```
<!-- ev: vswitch -->

The output shows the external switch on the Pensando DSC adapter, the address `10.10.2.10` on the virtual adapter, and the task result `0`. Remove the task: `Unregister-ScheduledTask -TaskName mkvsw -Confirm:$false`.

Set live migration to use CredSSP with compression and one migration at a time, as on the other nodes, and let the domain controller pass credentials to this node (chapter 14, step 4).

```powershell
Enable-VMMigration
Set-VMHost -VirtualMachineMigrationAuthenticationType CredSSP -VirtualMachineMigrationPerformanceOption Compression -MaximumVirtualMachineMigrations 1
Enable-WSManCredSSP -Role Server -Force | Out-Null
Get-WSManCredSSP
Get-VMHost | Format-List VirtualMachineMigrationEnabled,VirtualMachineMigrationAuthenticationType,VirtualMachineMigrationPerformanceOption,MaximumVirtualMachineMigrations
```

```text
The machine is not configured to allow delegating fresh credentials.
This computer is configured to receive credentials from a remote client computer.

VirtualMachineMigrationEnabled            : True
VirtualMachineMigrationAuthenticationType : CredSSP
VirtualMachineMigrationPerformanceOption  : Compression
MaximumVirtualMachineMigrations           : 1
```
<!-- ev: live-migration-host -->

The output shows live migration enabled with CredSSP and compression, one migration at a time, and the node able to receive credentials. Node 2 printed the same values.

Last, run the drive gate. Copy `S2DDriveGate.ps1` to the node and load it. The gate returns one message for each problem, so an empty result means that S2D may use the node's drives.

```powershell
. .\S2DDriveGate.ps1
Get-PhysicalDisk | Format-Table FriendlyName,BusType,Size,CanPool,HealthStatus,CannotPoolReason -AutoSize
"VMD: " + @(Get-PnpDevice -PresentOnly | Where-Object InstanceId -match 'VEN_8086&DEV_201D').Count
$in = Get-S2DDriveGateInput
$f = @(Get-S2DDriveGateFailures -Disks $in.Disks -VmdControllers $in.VmdControllers)
"GATE FAILURES: $($f.Count)"; $f
```

```text
FriendlyName              BusType          Size CanPool HealthStatus CannotPoolReason
------------              -------          ---- ------- ------------ ----------------
Micron_7450_MTFDKCC7T6TFR NVMe    7681501126656    True Healthy
Micron_7450_MTFDKCC7T6TFR NVMe    7681501126656    True Healthy
M.2 NVMe 2-Bay RAID Kit   NVMe     480036519936   False Healthy      Insufficient Capacity
Micron_7450_MTFDKCC7T6TFR NVMe    7681501126656    True Healthy
Micron_7450_MTFDKCC7T6TFR NVMe    7681501126656    True Healthy

VMD: 0
GATE FAILURES: 0
```
<!-- ev: drive-gate -->

The output shows four Micron NVMe data drives that are poolable and healthy, the 480 GB boot drive that is not poolable, no Intel VMD controller, and no gate failures. The count and type of drives match the other two nodes, which Microsoft lists as required for Storage Spaces Direct ([Drive symmetry considerations](https://learn.microsoft.com/en-us/windows-server/storage/storage-spaces/drive-symmetry-considerations)).

## Step 4: Validate the three nodes

Run cluster validation with the three nodes and the four test categories that cover the new node: storage, inventory, network and system configuration. Run it on node 1 through CredSSP from the domain controller, because a key-based SSH session carries no network credentials (chapter 14, step 5). Validation took about 1.5 minutes. The report is a file on node 1.

```powershell
Invoke-Command -ComputerName $Node1IP -Credential $DomainCred -Authentication Credssp -ScriptBlock {
    $t = Test-Cluster -Node poc-s2d-bm-spik,s2d-bm-n2,POC-S2D-BM-N3 `
        -Include "Storage Spaces Direct","Inventory","Network","System Configuration" `
        -ReportName C:\Windows\Temp\node3-validation -WarningAction SilentlyContinue -WarningVariable w
    "REPORT: " + $t.FullName
    $w | ForEach-Object { "WARN: " + $_ }
}
```

```text
WARN: System Configuration - Validate Required Services: The test reported failure..
WARN: System Configuration - Validate Software Update Levels: The test reported some warnings..
WARN: Network - Validate Cluster Network Configuration: The test reported some warnings..
WARN: Network - Validate Multiple Subnet Properties: The test reported some warnings..
WARN: Network - Validate Network Communication: The test reported some warnings..
WARN: Network - Validiate QOS Settings Configuration: The test reported some warnings..
WARN:
Test Result:
HadUnselectedTests, HadFailures, ClusterConditionallyApproved
Testing has completed for the tests you selected. One or more tests indicate that the configuration is not suitable for clustering. A cluster solution is supported by Microsoft only if you run all cluster validation tests, and all tests succeed (with or without warnings).
Test report file path: C:\Windows\Temp\node3-validation.htm
```
<!-- ev: validate -->

The output shows one failure, in `Validate Required Services`, and five tests with warnings. `HadUnselectedTests` means that the run did not include every test category. The report's text for the failure names the account: "CLIUSR is not a member of the local Users group" on the new node. The cluster service creates `CLIUSR` when a node joins a cluster, so this failure is expected before the join, and step 5 creates the account.
<!-- ev: validate-failure -->

The warnings in the report mean the following:

- **Software updates:** the Microsoft Defender Antivirus signature update KB2267602 (version 1.463.531.0) is missing on node 3 and on `s2d-bm-n2`, and all three nodes have a reboot pending.
- **`HostRecordTTL`:** the cluster name's DNS record has a TTL of 1200 seconds. The report says the suggested value for multi-site clusters is 300.
- **Network communication:** node 3 reaches node 1 by only one pair of network interfaces. The report says this path is "a single point of failure for communication within the cluster". Each node has one PCI interface.
- **Cluster network configuration:** `Cluster Network 1` has an inconsistent MTU. Chapter 16 sets jumbo frames on the external switch adapter of each node; this chapter did not set it on node 3.
- **QoS settings:** on node 3, DCB Willing is `Disabled` and there are 0 QoS traffic classes. On the other nodes DCB Willing is `Enabled` and there is 1 traffic class.
<!-- ev: validate-warnings -->

## Step 5: Add the node to the cluster

Add the node from an existing node through CredSSP, then read the nodes, the fault domains and the setting that assigns sites.

```powershell
Invoke-Command -ComputerName $Node1IP -Credential $DomainCred -Authentication Credssp -ScriptBlock {
    Add-ClusterNode -Name POC-S2D-BM-N3 -Cluster S2D-BM-CLUSTER -ErrorAction Stop | Out-Null
    Get-ClusterNode | Format-Table Name,State,NodeWeight,DynamicWeight -AutoSize | Out-String
    Get-ClusterFaultDomain | Format-Table Name,Type,ParentName -AutoSize | Out-String
    (Get-Cluster).AutoAssignNodeSite
}
```

```text
Name            State NodeWeight DynamicWeight
----            ----- ---------- -------------
POC-S2D-BM-N3      Up          1             1
poc-s2d-bm-spik    Up          1             1
s2d-bm-n2          Up          1             1
Name            Type ParentName
----            ---- ----------
POC-S2D-BM-N3   Node
poc-s2d-bm-spik Node
s2d-bm-n2       Node
0
```
<!-- ev: add-node -->

The output shows three nodes `Up` with one vote each, three fault domains of type `Node` and none of type `Site`, and `AutoAssignNodeSite` `0`. Chapter 14, step 9 sets it to `0` so that the cluster creates no sites; the new node, in the subnet of node 2, created none. Failover Cluster Manager shows the nodes under **Nodes**. Look at the **Status** column and the votes.

![Failover Cluster Manager, Nodes (3): poc-s2d-bm-spik, s2d-bm-n2 and POC-S2D-BM-N3, all with Status Up, Assigned Vote 1 and Current Vote 1.](images/17/console-fcm-nodes.png)

## Step 6: Check the claimed drives and rebalance the pool

The cluster claims the new node's drives without a restart. Read the pool, the drives of the new node, the storage jobs and the virtual disks.

```powershell
Invoke-Command -ComputerName $Node1IP -Credential $DomainCred -Authentication Credssp -ScriptBlock {
    $p = Get-StoragePool -IsPrimordial $false
    "POOL " + $p.FriendlyName + " size=" + $p.Size + " alloc=" + $p.AllocatedSize + " " + $p.HealthStatus
    Get-StorageNode | Where-Object Name -match 'N3' | ForEach-Object { "N3 disks: " + ((Get-PhysicalDisk -StorageNode $_ -PhysicallyConnected | Where-Object BusType -eq NVMe | ForEach-Object { $_.FriendlyName + "/" + $_.CanPool + "/" + $_.Usage + "/" + $_.HealthStatus }) -join '; ') }
    "pool disks: " + ($p | Get-PhysicalDisk).Count
    Get-StorageJob | Format-Table Name,JobState,PercentComplete -AutoSize | Out-String
    Get-VirtualDisk | Format-Table FriendlyName,HealthStatus,OperationalStatus -AutoSize | Out-String
}
```

```text
POOL S2D on S2D-BM-CLUSTER size=92165124390912 alloc=1074815565824 Healthy
N3 disks: Micron_7450_MTFDKCC7T6TFR/False/Auto-Select/Healthy Micron_7450_MTFDKCC7T6TFR/False/Auto-Select/Healthy Micron_7450_MTFDKCC7T6TFR/False/Auto-Select/Healthy Micron_7450_MTFDKCC7T6TFR/False/Auto-Select/Healthy
pool disks: 12
Name            JobState  PercentComplete
----            --------  ---------------
AddPhysicalDisk Completed             100
AddPhysicalDisk Completed             100
Cache update    Completed             100
AddPhysicalDisk Completed             100
AddPhysicalDisk Exception             100
AddPhysicalDisk Completed             100
AddPhysicalDisk Exception             100
AddPhysicalDisk Exception             100

FriendlyName      HealthStatus OperationalStatus
------------      ------------ -----------------
S2D-CSV           Healthy      OK
poc-s2d-bm-vol-02 Healthy      OK
```
<!-- ev: pool -->

The output shows the pool `Healthy` at 92,165,124,390,912 bytes (92.17 TB), up from 61,443,416,260,608 bytes (61.44 TB), with 12 drives, four on each node. The four drives of node 3 report `CanPool False` because they are already in the pool. Both virtual disks are `Healthy`. The drives were claimed about 2 minutes after the join, with no restart. The storage jobs list three `AddPhysicalDisk` jobs with `JobState Exception`; they ended with exception code 51003 in 0 seconds, yet every drive is in the pool, and the virtual disks are `Healthy`.
<!-- ev: pool-exception -->

Claiming the drives adds them to the pool. Microsoft's page on adding servers says that Storage Spaces Direct "automatically optimizes drive usage after you add drives or servers to the pool", that optimization "starts 15 minutes after you add a new drive to the pool", and that it "runs as a low-priority background operation, so it can take hours or days to complete". The same page says you can start it by hand with `Optimize-StoragePool`, and that its two jobs are called *Optimize* and *Rebalance* ([Adding servers or drives to Storage Spaces Direct](https://learn.microsoft.com/en-us/windows-server/storage/storage-spaces/add-nodes)). Start it by hand from node 1 and read the storage jobs:

```powershell
Invoke-Command -ComputerName $Node1IP -Credential $DomainCred -Authentication Credssp -ScriptBlock {
    Optimize-StoragePool -FriendlyName "S2D on S2D-BM-CLUSTER"
    Get-StorageJob | Format-Table Name,JobState,PercentComplete,ElapsedTime -AutoSize | Out-String
}
```

```text
Name                           JobState  PercentComplete BytesProcessed BytesTotal ElapsedTime
----                           --------  --------------- -------------- ---------- -----------
S2D on S2D-BM-CLUSTER-Optimize Completed             100                           00:00:10
S2D on S2D-BM-CLUSTER-Optimize Completed             100                           00:00:00
```
<!-- ev: rebalance -->

The optimize job completed in about 10 seconds and moved no data. The allocated space on each node's drives was the same before and after: 713.0 GB on `poc-s2d-bm-spik`, 712.3 GB on `s2d-bm-n2` and 213.3 GB on `POC-S2D-BM-N3`. The 213.3 GB on node 3 is the volume `S2D-3WAY` of step 7. The pool was about 3% used, and all three virtual disks stayed `Healthy` and `OK`. Microsoft's page gives no fill level at which the optimization moves data, so why it moved none here is not documented.

Failover Cluster Manager shows the pool under **Storage**, **Pools**. Look at the **Physical Disk Number(s)** line, which lists 12 disks, at **Health Status** and at the free and used space.

![Failover Cluster Manager, Storage, Pools (1): Cluster Pool 1, Online, Healthy, owned by s2d-bm-n2, OK. The details pane shows Pool Name S2D on S2D-BM-CLUSTER, 12 physical disk numbers (2001 to 2004, 1001 to 1004 and 3001 to 3004), Free Space 82.2 TB and Used Space 1.60 TB.](images/17/console-fcm-pool.png)

## Step 7: Create a three-way mirror volume

Create a 200 GB volume with `-PhysicalDiskRedundancy 2`, which is the setting for a three-way mirror, then read the virtual disks, the cluster shared volumes and their mount paths.

```powershell
Invoke-Command -ComputerName $Node1IP -Credential $DomainCred -Authentication Credssp -ScriptBlock {
    New-Volume -StoragePoolFriendlyName "S2D on S2D-BM-CLUSTER" -FriendlyName S2D-3WAY -FileSystem CSVFS_ReFS `
        -ResiliencySettingName Mirror -PhysicalDiskRedundancy 2 -Size 200GB -ErrorAction Stop | Out-Null
    Get-VirtualDisk | Format-Table FriendlyName,ResiliencySettingName,NumberOfDataCopies,PhysicalDiskRedundancy,Size,FootprintOnPool,HealthStatus -AutoSize | Out-String -Width 200
    Get-ClusterSharedVolume | Format-Table Name,State,OwnerNode -AutoSize | Out-String
    Get-ClusterSharedVolume | ForEach-Object { $_.SharedVolumeInfo.FriendlyVolumeName }
}
```

```text
FriendlyName      ResiliencySettingName NumberOfDataCopies PhysicalDiskRedundancy         Size FootprintOnPool HealthStatus
------------      --------------------- ------------------ ----------------------         ---- --------------- ------------
S2D-CSV           Mirror                                 2                      1 536870912000    424128020480 Healthy
poc-s2d-bm-vol-02 Mirror                                 2                      1 322122547200    645318836224 Healthy
S2D-3WAY          Mirror                                 3                      2 214748364800    645855707136 Healthy

Name                                      State OwnerNode
----                                      ----- ---------
Cluster Virtual Disk (poc-s2d-bm-vol-02) Online s2d-bm-n2
Cluster Virtual Disk (S2D-3WAY)          Online POC-S2D-BM-N3
Cluster Virtual Disk (S2D-CSV)           Online poc-s2d-bm-spik
C:\ClusterStorage\poc-s2d-bm-vol-02
C:\ClusterStorage\S2D-3WAY
C:\ClusterStorage\S2D-CSV
```
<!-- ev: three-way -->

The output shows `S2D-3WAY` as a `Mirror` with `NumberOfDataCopies 3` and `PhysicalDiskRedundancy 2`, `Healthy`, and `Online` with `POC-S2D-BM-N3` as the owner. Its size is 214,748,364,800 bytes (200 GiB) and its footprint on the pool is 645,855,707,136 bytes (601.5 GiB). It is mounted at `C:\ClusterStorage\S2D-3WAY`, named after the volume. `S2D-CSV` is thin provisioned, so its footprint is smaller than twice its size. Microsoft's page on adding servers says that two-way mirrored volumes "cannot be upgraded in-place to three-way mirroring": create a new volume and migrate the data to it.

Failover Cluster Manager lists the virtual disks under **Storage**, **Disks**. Look at **Assigned To**, which reads `Cluster Shared Volume`, and at **Owner Node**. The picture has the volume `S2D-3WAY` selected, and its details show the **Virtual Disk Name**.

![Failover Cluster Manager, Storage, Disks (3): three cluster virtual disks assigned to Cluster Shared Volume, owned by s2d-bm-n2, POC-S2D-BM-N3 and poc-s2d-bm-spik, all Online. The selected disk is Cluster Virtual Disk (S2D-3WAY): Virtual Disk Name S2D-3WAY, Health Status Healthy, Operational Status OK, Resiliency Mirror.](images/17/console-fcm-disks.png)

## Step 8: Live migrate a VM to the new node

Move a clustered VM to node 3 and back, and time each move. The lab used `TestVM-02`, a VM from chapter 20. Use a VM of your own.

```powershell
Invoke-Command -ComputerName $Node1IP -Credential $DomainCred -Authentication Credssp -ScriptBlock {
    $t = Measure-Command { Move-ClusterVirtualMachineRole -Name TestVM-02 -Node POC-S2D-BM-N3 -MigrationType Live -ErrorAction Stop | Out-Null }
    $g = Get-ClusterGroup TestVM-02; "to N3: " + [int]$t.TotalSeconds + " s, owner=" + $g.OwnerNode + " state=" + $g.State + " vm=" + (Get-VM -ComputerName POC-S2D-BM-N3 -Name TestVM-02).State
    $t = Measure-Command { Move-ClusterVirtualMachineRole -Name TestVM-02 -Node poc-s2d-bm-spik -MigrationType Live -ErrorAction Stop | Out-Null }
    $g = Get-ClusterGroup TestVM-02; "back: " + [int]$t.TotalSeconds + " s, owner=" + $g.OwnerNode + " state=" + $g.State
}
```

```text
to N3: 7 s, owner=POC-S2D-BM-N3 state=Online vm=Running
back: 4 s, owner=poc-s2d-bm-spik state=Online
```
<!-- ev: live-migration -->

The output shows the VM `Running` on `POC-S2D-BM-N3` after 7 seconds, and back on `poc-s2d-bm-spik` after 4 seconds, with the cluster group `Online` both times.

## Step 9: Check the quorum and the votes

Read the quorum configuration, the node weights, and the dynamic weight of the witness.

```powershell
Invoke-Command -ComputerName $Node1IP -Credential $DomainCred -Authentication Credssp -ScriptBlock {
    Get-ClusterQuorum | Format-List Cluster,QuorumResource,QuorumType | Out-String
    Get-ClusterNode | Format-Table Name,State,NodeWeight,DynamicWeight -AutoSize | Out-String
    "WitnessDynamicWeight=" + (Get-Cluster).WitnessDynamicWeight
}
```

```text
Cluster        : S2D-BM-CLUSTER
QuorumResource : File Share Witness
QuorumType     : Majority

Name            State NodeWeight DynamicWeight
----            ----- ---------- -------------
POC-S2D-BM-N3      Up          1             1
poc-s2d-bm-spik    Up          1             1
s2d-bm-n2          Up          1             1
WitnessDynamicWeight=0
```
<!-- ev: quorum -->

The output shows the file share witness still configured, each node with a dynamic weight of 1, and the witness with a dynamic weight of 0. Three nodes are an odd number of votes, so dynamic quorum gives the witness no vote while all three nodes are up.

The witness stays configured. Microsoft's page on quorum witnesses says: "We recommend you always configure a witness if you're using Windows Server 2012 R2 and later. Clusters in later versions of Windows Server automatically manage the witness vote and their nodes vote with Dynamic Quorum." ([Deploy a quorum witness](https://learn.microsoft.com/en-us/windows-server/failover-clustering/deploy-quorum-witness)). Chapter 14, step 8 built the witness when the cluster had two nodes.
<!-- ev: witness-doc -->

## Test a node failure on the three-way volume

Take node 3 down while the three-way volume is in use, write a file, bring the node back, and check the volume and the file. The lab ran this before the rebalance of step 6, and the rebalance later moved no data, so the two-way volumes held no data on the drives of node 3. Run the commands on node 1 through CredSSP, as in step 5.

Drain the node, so that its roles and the CSVs it owns move to other nodes. Then stop the cluster service on it, wait a minute, and read the nodes, the CSVs and the virtual disks. Write a 1 GB file of random bytes to `S2D-3WAY` and keep its hash.

```powershell
Invoke-Command -ComputerName $Node1IP -Credential $DomainCred -Authentication Credssp -ScriptBlock {
    "roles on N3: " + ((Get-ClusterGroup | Where-Object OwnerNode -eq 'POC-S2D-BM-N3' | ForEach-Object Name) -join ', ')
    $t0 = Get-Date
    Suspend-ClusterNode -Name POC-S2D-BM-N3 -Drain -Wait -ErrorAction Stop | Out-Null
    "drained in " + [int]((Get-Date)-$t0).TotalSeconds + " s"
    Stop-ClusterNode -Name POC-S2D-BM-N3 -ErrorAction Stop | Out-Null
    Start-Sleep 60
    Get-ClusterNode | Format-Table Name,State -AutoSize | Out-String
    Get-ClusterSharedVolume | Format-Table Name,State,OwnerNode -AutoSize | Out-String
    Get-VirtualDisk | Format-Table FriendlyName,HealthStatus,OperationalStatus -AutoSize | Out-String
    $f = 'C:\ClusterStorage\S2D-3WAY\nodedown-test.bin'
    $b = New-Object byte[] (1GB); (New-Object Random 7).NextBytes($b)
    $tw = Measure-Command { [IO.File]::WriteAllBytes($f,$b) }
    $h1 = (Get-FileHash $f).Hash
    "wrote 1 GB to S2D-3WAY in " + [math]::Round($tw.TotalSeconds,1) + " s, sha256=" + $h1.Substring(0,16)
    Set-Content C:\Windows\Temp\nodedown-hash.txt $h1
}
```

```text
roles on N3:
drained in 8 s
Name            State
----            -----
POC-S2D-BM-N3    Down
poc-s2d-bm-spik    Up
s2d-bm-n2          Up
Name                                      State OwnerNode
----                                      ----- ---------
Cluster Virtual Disk (poc-s2d-bm-vol-02) Online s2d-bm-n2
Cluster Virtual Disk (S2D-3WAY)          Online s2d-bm-n2
Cluster Virtual Disk (S2D-CSV)           Online poc-s2d-bm-spik
FriendlyName      HealthStatus OperationalStatus
------------      ------------ -----------------
S2D-CSV           Healthy      OK
poc-s2d-bm-vol-02 Healthy      OK
S2D-3WAY          Warning      Degraded
wrote 1 GB to S2D-3WAY in 15.2 s, sha256=E944FB2F9202A205
```
<!-- ev: node-down -->

The output shows that node 3 owned no VM roles and was drained in 8 seconds, and that the CSV `S2D-3WAY` moved to `s2d-bm-n2`. With the cluster service stopped, node 3 is `Down` and the other two nodes are `Up`. All three CSVs stay `Online`. `S2D-3WAY` is `Warning` and `Degraded`, because one of its three copies is on the stopped node. The two-way volumes stay `Healthy` and `OK`, because none of their data was on the drives of node 3. The 1 GB file was written to the three-way volume with node 3 down, in 15.2 seconds in a single stream.

Start the node, resume it so that it takes roles again, wait for the storage jobs, and check the volumes and the file hash. The last block removes the test file.

```powershell
Invoke-Command -ComputerName $Node1IP -Credential $DomainCred -Authentication Credssp -ScriptBlock {
    Start-ClusterNode -Name POC-S2D-BM-N3 -ErrorAction Stop | Out-Null
    Start-Sleep 30
    Resume-ClusterNode -Name POC-S2D-BM-N3 -ErrorAction Stop | Out-Null
    "RESUMED at " + (Get-Date -Format HH:mm:ss)
    Get-ClusterNode | Format-Table Name,State -AutoSize | Out-String
    $t0 = Get-Date
    do { Start-Sleep 30; $j = Get-StorageJob | Where-Object JobState -eq Running } while ($j -and ((Get-Date)-$t0).TotalMinutes -lt 25)
    "repair wait " + [int]((Get-Date)-$t0).TotalSeconds + " s, running jobs left: " + @($j).Count
    Get-StorageJob | Format-Table Name,JobState,PercentComplete -AutoSize | Out-String
    Get-VirtualDisk | Format-Table FriendlyName,HealthStatus,OperationalStatus -AutoSize | Out-String
    $f = 'C:\ClusterStorage\S2D-3WAY\nodedown-test.bin'
    "hash match: " + ((Get-FileHash $f).Hash -eq (Get-Content C:\Windows\Temp\nodedown-hash.txt).Trim())
    Remove-Item $f, C:\Windows\Temp\nodedown-hash.txt
}
```

```text
RESUMED at 08:37:56
Name            State
----            -----
POC-S2D-BM-N3      Up
poc-s2d-bm-spik    Up
s2d-bm-n2          Up
repair wait 32 s, running jobs left: 0
Name            JobState  PercentComplete
----            --------  ---------------
S2D-3WAY-Repair Suspended               0
FriendlyName      HealthStatus OperationalStatus
------------      ------------ -----------------
S2D-CSV           Healthy      OK
poc-s2d-bm-vol-02 Healthy      OK
S2D-3WAY          Warning      Degraded
hash match: True
```
<!-- ev: node-up -->

The output shows all three nodes `Up` after the start. The job `S2D-3WAY-Repair` was first listed as `Suspended` at 0 percent, and the volume was still `Warning` and `Degraded` 32 seconds after the resume. A poll about 3 minutes after the resume showed `S2D-3WAY` `Healthy` and `OK`, and the hash of the file matched. Read the volume again until it is `Healthy` before you rely on the third copy:

```powershell
Get-VirtualDisk S2D-3WAY | Format-Table FriendlyName,HealthStatus,OperationalStatus -AutoSize
```

The test did not take two nodes down at once on the three-way volume. The rebalance of step 6 moved no data onto node 3, so the two-way volumes held no data on node 3's drives in the test, and the test did not show how they behave when they do.

## If it fails

- **A step 1 order stays `failed` in every zone and profile:** the account has no capacity for any profile you tried. Order again later, or add a profile with the same CPU model, then check the CPU in step 3 before you join the node.
- **The PCI interface of the new server stays `pending`:** in the lab, a `cx3d-metal-48x128` server in `eu-de-2` kept its PCI interface `pending` for more than 2 hours, through a restart, a hard stop and start, and a reinitialization. It was unreachable and its VNC console was black. Delete it and order another profile.
- **Validation reports a failure other than `CLIUSR`:** open the report, `C:\Windows\Temp\node3-validation.htm` on node 1, and read the failed test before you add the node.
- **`Add-ClusterNode` fails with `Access is denied`:** run it on node 1 through CredSSP, as in step 5. A command from a key-based SSH session carries no network credentials.
- **`Get-StorageJob` lists `AddPhysicalDisk` jobs in `Exception`:** count the drives with `($p | Get-PhysicalDisk).Count`. The lab's jobs ended in exception while all 12 drives were in the pool.

## Next steps

The third server bills from the moment it is created, and powering it off does not stop the billing. IBM's page says: "Your billing charges accrue from provision to cancellation" and "Suspend billing is not supported for dedicated bare metal servers." To stop the billing, delete the server. The teardown chapter of the series is not yet published.

Next: [Create a highly available VM on a Hyper-V cluster](20-create-a-highly-available-vm.md).

## Where these come from

- Microsoft Learn: [Fault tolerance and storage efficiency](https://learn.microsoft.com/en-us/windows-server/storage/storage-spaces/fault-tolerance).
- Microsoft Learn: [Deploy a quorum witness](https://learn.microsoft.com/en-us/windows-server/failover-clustering/deploy-quorum-witness).
- Microsoft Learn: [Drive symmetry considerations for Storage Spaces Direct](https://learn.microsoft.com/en-us/windows-server/storage/storage-spaces/drive-symmetry-considerations).
- IBM Cloud Docs: [About Bare Metal Servers for VPC](https://cloud.ibm.com/docs/vpc?topic=vpc-about-bare-metal-servers).
