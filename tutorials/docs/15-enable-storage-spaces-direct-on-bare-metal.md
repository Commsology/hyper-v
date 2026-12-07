# Enable Storage Spaces Direct on IBM Cloud bare metal

<!-- evidence: blocked reason="step 8 ran on 27 November 2026 as separate commands with other volume names; the rebuild runs it as written" -->

Check the NVMe drives, enable Storage Spaces Direct, restart each node once, wait for the pool, and create mirrored and nested resiliency volumes.

Chapter 15 of the series.

By the end of this chapter you will have:

- confirmed that both nodes run Datacenter edition and report their data drives as NVMe and poolable, with no Intel VMD controller;
- enabled Storage Spaces Direct (S2D) on `S2D-BM-CLUSTER`;
- restarted each node once so that the cluster storage driver claims the drives;
- a healthy storage pool named `S2D on S2D-BM-CLUSTER`;
- a 500 GB two-way mirror volume mounted at `C:\ClusterStorage\S2D-CSV` on both nodes;
- a nested two-way mirror volume and a nested mirror-accelerated parity volume, created to see their size on the pool.

This chapter does not create virtual machines. Chapter 20 does.

![Four NVMe data drives in each node form one pool of 8 drives and 55.88 TB; the lab volume S2D-CSV is a two-way mirror of 500 GB; a nested two-way mirror volume took 402 GB and a nested mirror-accelerated parity volume took 327 GB for 100 GB each.](images/15/platform-storage-volumes.drawio.svg)

The diagram shows what this chapter builds. Callout 1 is the four poolable NVMe data drives in each node; the boot drive is not pooled. Callout 2 is the pool, which holds all eight drives. Callout 3 is the lab volume `S2D-CSV`, a two-way mirror that chapters 20 to 27 use. Callout 4 is the nested volumes of step 8, which keep four copies of the data. [Download the editable diagram](images/15/platform-storage-volumes.drawio.svg).

## Before you begin

- Chapter 14 is done. The cluster `S2D-BM-CLUSTER` exists, has a file share witness and has no sites.
- You have an SSH session on the domain controller with `$DomainCred`, `$Node1IP` and `$Node2IP` set as in chapter 14. Steps that read a node directly run in an SSH session on that node.

## Terms used in this tutorial

- **Storage Spaces Direct (S2D):** a Windows Server feature that pools the local drives of the cluster nodes into one shared storage pool.
- **Storage pool:** a group of physical drives from which virtual disks are created.
- **Virtual disk and two-way mirror:** a virtual disk is storage that the pool presents to the cluster. In a two-way mirror every block exists on two nodes, so one node can fail without data loss.
- **Nested resiliency:** a Storage Spaces Direct resiliency type for two-server clusters. A nested two-way mirror keeps four copies of the data, two on each server, so the volume survives a drive failure while the other server is down. Nested mirror-accelerated parity keeps a small mirror part and a larger parity part.
- **Storage tier:** a template that says how much redundancy a volume part has. Windows Server 2025 ships the tiers `NestedMirrorOnSSD` and `NestedParityOnSSD`.
- **CSV (cluster shared volume):** a volume that every node of the cluster reads and writes at the same time. Windows mounts it under `C:\ClusterStorage`.
- **ReFS:** the Resilient File System, a Windows file system. `CSVFS_ReFS` is a CSV that holds ReFS.
- **Intel VMD (Volume Management Device):** an Intel controller that can sit between NVMe drives and Windows. With a driver such as `iaVROC` loaded, earlier lab runs could create an S2D pool but no virtual disk.
- **`clusbflt`:** the cluster storage bus filter driver. It claims the local drives for S2D.
- **Storage bus cache:** a cache that S2D builds on the fastest drive type when a node has more than one type. An all-NVMe node has none.

## Why this check comes first

Microsoft lists these requirements: S2D needs Windows Server Datacenter Edition; the drives are direct-attached SATA, SAS or NVMe drives; the NVMe driver is the Microsoft-provided `stornvme.sys`; and the same number and type of drives are in every server. Microsoft also marks as not supported "RAID controller cards that don't support direct pass through of SAS physical storage devices".

On `bx3d-metal-48x256` with IBM's Datacenter image the data drives passed these checks. Earlier runs on the `bx2d` profile showed an Intel VMD controller, and virtual disk creation failed there. The drive check in step 2 and step 3 tells you which case you have before you enable anything.

## Step 1: Check the edition on both nodes

Read the edition of each node from the domain controller.

```powershell
foreach ($ip in $Node1IP, $Node2IP) {
    Invoke-Command -ComputerName $ip -Credential $DomainCred -ScriptBlock { (Get-WindowsEdition -Online).Edition }
}
```

```text
ServerDatacenter
ServerDatacenter
```
<!-- ev: edition -->

The output shows `ServerDatacenter` for both nodes. A node that shows `ServerStandard` cannot run S2D.

## Step 2: Check the data drives

In an SSH session on a node, list the physical disks. Look at `BusType`, `CanPool` and `HealthStatus`.

```powershell
Get-PhysicalDisk | Sort-Object DeviceId | Select-Object DeviceId, FriendlyName, BusType, MediaType, CanPool, CannotPoolReason, HealthStatus, @{n='SizeTB';e={[math]::Round($_.Size/1TB,2)}} | Format-Table -AutoSize
```

```text
DeviceId FriendlyName              BusType MediaType CanPool CannotPoolReason      HealthStatus SizeTB
-------- ------------              ------- --------- ------- ----------------      ------------ ------
0        M.2 NVMe 2-Bay RAID Kit   NVMe    SSD         False Insufficient Capacity Healthy        0.44
1        Micron_7450_MTFDKCC7T6TFR NVMe    SSD          True                       Healthy        6.99
2        Micron_7450_MTFDKCC7T6TFR NVMe    SSD          True                       Healthy        6.99
3        Micron_7450_MTFDKCC7T6TFR NVMe    SSD          True                       Healthy        6.99
4        Micron_7450_MTFDKCC7T6TFR NVMe    SSD          True                       Healthy        6.99
```
<!-- ev: drives -->

The output shows the boot drive (`DeviceId 0`, 0.44 TB, `CanPool False`) and four data drives with `BusType NVMe`, `CanPool True` and `HealthStatus Healthy`. Both nodes printed the same list before S2D was enabled. The lab's drive check requires on each node at least four data drives, each `NVMe`, poolable and healthy.

## Step 3: Check that no Intel VMD controller exists

Search the PCI devices for the Intel VMD device IDs `28C0` and `201D`, and list the storage drivers.

```powershell
Get-PnpDevice -PresentOnly | Where-Object { $_.InstanceId -match 'VEN_8086&DEV_(28C0|201D)' } | Select-Object Status, Class, FriendlyName, InstanceId
Get-CimInstance Win32_SystemDriver | Where-Object { $_.Name -match 'iaVROC|iaStor|stornvme|vmd' } | Select-Object Name, State, StartMode | Format-Table -AutoSize
```

```text
Name        State   StartMode
----        -----   ---------
iaStorAVC   Stopped Manual
iaStorV     Stopped Manual
iaVROC      Stopped Manual
stornvme    Running Boot
stornvmeofi Stopped Manual
```
<!-- ev: vmd -->

The first command prints nothing, which means no VMD device is present. In the second list, `stornvme` is `Running` and `iaVROC` is `Stopped`. If the first command prints a device, do not enable S2D: the data drives are behind VMD.

## Step 4: Enable Storage Spaces Direct

Enable S2D from the domain controller through CredSSP, as a background job with a 15-minute limit. The command waits until the cluster storage driver has claimed the drives and a pool exists.

```powershell
$enableJob = Invoke-Command -ComputerName $Node1IP -Credential $DomainCred -Authentication Credssp -AsJob -ScriptBlock {
    Enable-ClusterStorageSpacesDirect -Confirm:$false
}
Wait-Job $enableJob -Timeout 900 | Out-Null
Receive-Job $enableJob
```

```text
Timeout reached while waiting for disks to be claimed
```
<!-- ev: enable-timeout -->

The job did not finish. In the run it ended with this message and no pool existed. The cluster storage driver `clusbflt` had not claimed the data drives. Microsoft's guide describes the command: it "puts the storage system into the Storage Spaces Direct mode", creates a pool with a name like "S2D on Cluster1", and configures the caches. Its section on enabling S2D does not mention a restart. Step 5 shows what fixed it here.

## Step 5: Restart each node once

Before S2D was enabled, the node's `ClusBflt` log held these entries at boot:

```text
2026-11-26T03:29:05 3 Disk 4 is not claimed by clusbflt, Status The request is not supported.
2026-11-26T03:29:05 3 Disk 3 is not claimed by clusbflt, Status The request is not supported.
2026-11-26T03:29:05 3 Disk 2 is not claimed by clusbflt, Status The request is not supported.
2026-11-26T03:29:04 3 Disk 1 is not claimed by clusbflt, Status The request is not supported.
```
<!-- ev: not-claimed -->

Stop the job on the domain controller. Then restart node 2 from an SSH session on node 2, and wait until it is `Up` in the cluster. Do the same for node 1. Restart one node at a time.

```powershell
Stop-Job $enableJob
```

```powershell
Restart-Computer -Force
```

The SSH session on node 2 ends. When node 2 answers SSH again, read its `ClusBflt` log since its last boot, in a new SSH session on node 2, and the state of the nodes:

```powershell
$b = (Get-CimInstance Win32_OperatingSystem).LastBootUpTime
Get-WinEvent -LogName Microsoft-Windows-FailoverClustering-ClusBflt/Operational | Where-Object TimeCreated -gt $b | Format-Table TimeCreated,Id,Message -Wrap
Get-ClusterNode | Format-Table Name,State -AutoSize
```

```text
TimeCreated            Id Message
-----------            -- -------
11/26/2026 6:01:27 AM   2 Disk 2 is claimed by clusbflt
11/26/2026 6:01:27 AM 101 Path 15 (attributes=0x2128, type=0x0) was created for device 2
11/26/2026 6:01:27 AM 101 Path 14 (attributes=0x20A8, type=0x0) was created for device 2
11/26/2026 6:01:26 AM   1 Disk 2 has arrived
11/26/2026 6:01:26 AM   2 Disk 4 is claimed by clusbflt
(more events omitted)

Name            State
----            -----
poc-s2d-bm-spik    Up
s2d-bm-n2          Up
```
<!-- ev: claimed -->

The output shows entries with `Id 2` and the text `claimed by clusbflt`, one for each data drive, among other events (the listing here is cut after the first rows), and both nodes `Up`. Then repeat the restart in an SSH session on node 1, with the same `Restart-Computer -Force` command.

After node 1 restarts, node 2 owns the cluster's core group. Cluster commands from the domain controller keep working because of the CredSSP setup in chapter 14.

## Step 6: Wait for the storage pool

After the restarts, the cluster's health service builds the pool without another enable call. Read the pool from a node, in an SSH session on the node.

```powershell
Get-StoragePool -IsPrimordial $false | Format-Table FriendlyName,HealthStatus,OperationalStatus,@{n="SizeTB";e={[math]::Round($_.Size/1TB,2)}} -AutoSize
Get-ClusterStorageSpacesDirect | Format-List State,CacheState,CacheModeSSD,CacheModeHDD
```

```text
FriendlyName          HealthStatus OperationalStatus SizeTB
------------          ------------ ----------------- ------
S2D on S2D-BM-CLUSTER Healthy      OK                 55.88

WARNING: 2026/11/26-06:47:36.994 Node poc-s2d-bm-spik: No disks found to be used for cache
WARNING: 2026/11/26-06:47:37.012 Node s2d-bm-n2: No disks found to be used for cache

State        : Enabled
CacheState   : Enabled
CacheModeSSD : WriteOnly
CacheModeHDD : ReadWrite
```
<!-- ev: pool -->

The output shows the pool `S2D on S2D-BM-CLUSTER` with `HealthStatus Healthy`, `OperationalStatus OK` and a size of 55.88 TB, which is the eight 6.99 TB data drives of the two nodes, and S2D `State Enabled`. The cache warning is expected on nodes with one drive type: there is no second, faster type to use as cache. If `Get-StoragePool` prints nothing, wait and run it again, and check that step 5 ran on both nodes.

Failover Cluster Manager shows the pool under **Storage**, **Pools**. Look at **Health Status** and **Operational Status**, and at the **Pool Name** in the details pane. The cluster resource is named `Cluster Pool 1`; the pool name `S2D on S2D-BM-CLUSTER` is the name that `Get-StoragePool` reports. The picture was taken after chapter 30, so **Used Space** includes the volumes of later chapters.

![Failover Cluster Manager, Storage, Pools: Cluster Pool 1, Online, Healthy, OK, owned by poc-s2d-bm-spik. The details pane shows Pool Name S2D on S2D-BM-CLUSTER, eight physical disks, Free Space 55.0 TB and Used Space 916 GB.](images/15/console-fcm-pool.png)

## Step 7: Create the mirrored volume

Create a 500 GB two-way mirror volume in the pool. It keeps two copies and tolerates one failure at a time, either one server or one drive. Chapters 20 to 27 use this volume as the lab's storage. `New-Volume` creates the virtual disk, the partition and the file system, and adds the volume to the cluster shared volumes. Microsoft says: "This single cmdlet automatically creates the virtual disk, partitions, and formats it. It creates the volume with a matching name and adds it to cluster shared volumes". The volume is thin provisioned.

```powershell
Invoke-Command -ComputerName $Node1IP -Credential $DomainCred -Authentication Credssp -ScriptBlock {
    New-Volume -StoragePoolFriendlyName 'S2D on S2D-BM-CLUSTER' `
        -FriendlyName 'S2D-CSV' -FileSystem CSVFS_ReFS `
        -Size (500 * 1GB) -ResiliencySettingName Mirror -ProvisioningType Thin
}
```

```text
PSComputerName       : 10.10.1.4
AllocationUnitSize   : 4096
DriveType            : 3
FileSystem           : CSVFS
FileSystemLabel      : S2D-CSV
FileSystemType       : 32769
Size                 : 536803803136
SizeRemaining        : 531968966656
```
<!-- ev: new-volume -->

The output shows a volume with the label `S2D-CSV`, the file system `CSVFS` and a size of 536,803,803,136 bytes. The object has more properties than these; the lines shown are a selection of them.

## Step 8: Create nested resiliency volumes and read their size

A two-way mirror cannot survive a drive failure while one server is down. Microsoft recommends nested resiliency on production deployments of two-server clusters ([Plan volumes](https://learn.microsoft.com/en-us/windows-server/storage/storage-spaces/plan-volumes)). `configure-and-test.ps1` creates its volume this way by default, and `-VolumeResiliency TwoWayMirror` keeps the two-way mirror. Create one volume of each nested type, 100 GB each, to read the tiers and what each costs in pool space. In an SSH session on node 1:

```powershell
Get-StorageTier | Format-Table FriendlyName, ResiliencySettingName, MediaType, NumberOfDataCopies, PhysicalDiskRedundancy -AutoSize
New-Volume -StoragePoolFriendlyName S2D* -FriendlyName nested-test-mirror -FileSystem CSVFS_ReFS -StorageTierFriendlyNames NestedMirrorOnSSD -StorageTierSizes 100GB | Out-Null
New-Volume -StoragePoolFriendlyName S2D* -FriendlyName nested-test-map -FileSystem CSVFS_ReFS -StorageTierFriendlyNames NestedMirrorOnSSD, NestedParityOnSSD -StorageTierSizes 20GB, 80GB | Out-Null
Get-VirtualDisk nested-test-* | Format-Table FriendlyName, @{n='SizeGB';e={[math]::Round($_.Size/1GB)}}, @{n='FootprintGB';e={[math]::Round($_.FootprintOnPool/1GB)}}, HealthStatus, OperationalStatus -AutoSize
```

```text
FriendlyName      ResiliencySettingName MediaType NumberOfDataCopies PhysicalDiskRedundancy
------------      --------------------- --------- ------------------ ----------------------
MirrorOnSSD       Mirror                SSD                        2                      1
NestedParityOnSSD Parity                SSD                        2                      1
Capacity          Mirror                SSD                        2                      1
NestedMirrorOnSSD Mirror                SSD                        4                      3

FriendlyName       SizeGB FootprintGB HealthStatus OperationalStatus
------------       ------ ----------- ------------ -----------------
nested-test-mirror    100         402 Healthy      OK
nested-test-map       100         327 Healthy      OK
```
<!-- ev: nested -->

The tier list shows `NestedMirrorOnSSD` with four data copies, so no `New-StorageTier` was needed. The nested two-way mirror volume of 100 GB took 402 GB of the pool, and the nested mirror-accelerated parity volume of 100 GB (20 GB mirror, 80 GB parity) took 327 GB. Both were `Healthy`. A drive failure while one node is down, the performance of nested volumes and VM workloads on them were not tested.

The two volumes are only for reading these numbers. Delete them before step 9, so that the volume check shows the lab's volume alone. Remove each volume from the cluster shared volumes, remove its cluster resource, then remove the virtual disk:

```powershell
foreach ($n in 'nested-test-mirror','nested-test-map') {
  $csv = Get-ClusterSharedVolume | Where-Object Name -match $n
  $csv | Remove-ClusterSharedVolume
  Get-ClusterResource | Where-Object Name -match $n | Remove-ClusterResource -Force
  Remove-VirtualDisk -FriendlyName $n -Confirm:$false
}
Get-VirtualDisk | Format-Table FriendlyName, HealthStatus, OperationalStatus
```

```text
FriendlyName      HealthStatus OperationalStatus
------------      ------------ -----------------
S2D-CSV           Healthy      OK
poc-s2d-bm-vol-02 Healthy      OK
```
<!-- ev: nested-delete -->

The list shows the two volumes of the lab that existed at the time, both `Healthy`. In your build the list shows `S2D-CSV` alone, because chapter 23 creates the second volume.

## Step 9: Check the volume on both nodes

Read the virtual disk and the CSV from a node, in an SSH session on the node.

```powershell
Get-VirtualDisk | Format-Table FriendlyName,ResiliencySettingName,NumberOfDataCopies,HealthStatus,OperationalStatus,@{n="SizeGB";e={[math]::Round($_.Size/1GB)}} -AutoSize
Get-ClusterSharedVolume | Format-Table Name,State,OwnerNode -AutoSize
(Get-ClusterSharedVolume).SharedVolumeInfo.FriendlyVolumeName
```

```text
FriendlyName ResiliencySettingName NumberOfDataCopies HealthStatus OperationalStatus SizeGB
------------ --------------------- ------------------ ------------ ----------------- ------
S2D-CSV      Mirror                                 2 Healthy      OK                   500

Name                            State OwnerNode
----                            ----- ---------
Cluster Virtual Disk (S2D-CSV) Online poc-s2d-bm-spik

C:\ClusterStorage\S2D-CSV
```
<!-- ev: csv -->

The output shows the virtual disk `S2D-CSV` as a `Mirror` with `NumberOfDataCopies 2`, healthy, 500 GB, and the CSV `Online`. Windows Server 2025 mounted it at `C:\ClusterStorage\S2D-CSV`, named after the volume. Microsoft's guide gives the example `c:\ClusterStorage\Volume1`. Read the path from the cluster, as the last command does, instead of assuming `Volume1`. Test the path on each node with `Test-Path C:\ClusterStorage\S2D-CSV`.

Failover Cluster Manager lists the virtual disks under **Storage**, **Disks**. Look at **Assigned To**, which reads `Cluster Shared Volume`, and at **Owner Node**. The picture was taken after chapter 23, so it also lists `poc-s2d-bm-vol-02`.

![Failover Cluster Manager, Storage, Disks (2): Cluster Virtual Disk (poc-s2d-bm-vol-02) owned by s2d-bm-n2 and Cluster Virtual Disk (S2D-CSV) owned by poc-s2d-bm-spik, both Online and assigned to Cluster Shared Volume.](images/15/console-fcm-disks.png)

## If it fails

- **Step 3 prints a VMD device:** S2D cannot create virtual disks behind Intel VMD. Order a profile whose drives are not behind VMD, such as `bx3d-metal-48x256` with the Datacenter image.
- **`Enable-ClusterStorageSpacesDirect` reports `Storage-Replica` is not installed:** the cluster has sites. Run step 9 of chapter 14 again.
- **`Timeout reached while waiting for disks to be claimed`:** restart each node once, as in step 5.
- **The `clusbflt` log shows `PrMgrImpl::SetKey ... The device is not in a valid state`:** the drives report no NVMe reservation support. The message appeared at every enable and every boot, and S2D worked anyway.

## Next steps

The two bare metal servers bill until you delete them. The volume does not change that. The teardown chapter of the series is not yet published.

Next: [Prepare the VPC and Hyper-V hosts for VM networking](16-prepare-the-vpc-and-hosts-for-vm-networking.md).

## Where these come from

- Microsoft Learn: [Deploy Storage Spaces Direct on Windows Server](https://learn.microsoft.com/en-us/windows-server/storage/storage-spaces/deploy-storage-spaces-direct).
- Microsoft Learn: [Storage Spaces Direct hardware requirements](https://learn.microsoft.com/en-us/windows-server/storage/storage-spaces/storage-spaces-direct-hardware-requirements).
- Microsoft Learn: [Drive symmetry considerations for Storage Spaces Direct](https://learn.microsoft.com/en-us/windows-server/storage/storage-spaces/drive-symmetry-considerations).
