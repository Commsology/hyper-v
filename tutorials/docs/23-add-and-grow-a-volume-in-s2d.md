# Add and grow a volume in Storage Spaces Direct on Hyper-V

<!-- evidence: executed where=S2D-BM-CLUSTER lab, eu-de date=2026-11-26 -->

Create a 200 GB two-way mirror volume on the Hyper-V cluster's Storage Spaces Direct pool, then grow it to 300 GB by resizing its virtual disk and partition.

Time: 30 minutes. This is the fourth chapter of the series "Run VMs on the lab". By the end you will have:

- a second cluster shared volume, `poc-s2d-bm-vol-02`, formatted CSVFS_ReFS, with a two-way mirror;
- the volume mounted under `C:\ClusterStorage` on node 1;
- the volume grown from 200 GB to 300 GB;
- a pool and virtual disks that are `Healthy`.

The volume stays in place after the chapter.

![The pool S2D on S2D-BM-CLUSTER holds the volumes S2D-CSV and poc-s2d-bm-vol-02. The virtual disk of the new volume grows from 200 GB to 300 GB, then its partition, then the volume.](images/23/grow-volume.drawio.svg)

The diagram shows the chain from the pool to the volume, in two states. Callout 1 is the pool and the two volumes in it (step 1). Callout 2 is the virtual disk, a two-way mirror of 200 GB with a footprint of 401 GB (steps 2 and 3). Callout 3 is partition 2 of 200 GB; partition 1 is Reserved and is not changed (steps 4 and 5). Callout 4 is the virtual disk after the resize to 300 GB, with a footprint of 601 GB (step 6). Callout 5 is the partition, which stays at 200 GB until the resize in step 8 (steps 7 and 8). Callout 6 is the mount folder under `C:\ClusterStorage` and the sizes on both nodes (step 9). [Download the editable diagram](images/23/grow-volume.drawio.svg).
<!-- ev: diagram -->

## Before you begin

- Chapter 15 is done: the pool `S2D on S2D-BM-CLUSTER` and the volume `S2D-CSV` exist and are healthy.
- You are signed in to node 1, `poc-s2d-bm-spik`, as the domain administrator of `poc-s2d-bm.local` in PowerShell run as administrator, with a password logon.
- Steps 1 to 4 run on node 1. Step 5 onward runs on the node that owns the new volume. Step 3 shows which node that is. In the lab it was node 2, `s2d-bm-n2`, so sign in to the node that step 3 names.

## Terms used in this tutorial

- **Storage pool:** the set of physical drives that Storage Spaces Direct combines. Volumes take their space from the pool.
- **Virtual disk:** the storage object that the pool presents for one volume. It has a size and a resiliency setting.
- **Two-way mirror:** a resiliency setting that stores two copies of the data, with the copies placed on different nodes in a two-node cluster. A cluster with one or two nodes uses it by default.
- **Footprint:** the space a virtual disk takes in the pool. A two-way mirror's footprint is about twice its size.
- **CSVFS_ReFS:** the cluster shared volume file system layer over the Resilient File System (ReFS). Microsoft's [Create volumes](https://learn.microsoft.com/en-us/windows-server/storage/storage-spaces/create-volumes) page lists it as recommended for all volumes.
- **Partition:** the part of the disk that holds the file system. A volume's partition must be resized after its virtual disk grows.
- **Storage tier:** a template that a virtual disk can use to place data on different media or resiliency types. A virtual disk with tiers is resized per tier.

## Step 1: Check the free capacity in the pool

A new volume takes its size, and a mirror takes it twice, from the pool. Read the pool's size and the space already allocated.

```powershell
Get-StoragePool -IsPrimordial $false | Format-Table FriendlyName, @{n='SizeTB';e={[math]::Round($_.Size/1TB,2)}}, @{n='AllocatedTB';e={[math]::Round($_.AllocatedSize/1TB,2)}}
```

```text
FriendlyName          SizeTB AllocatedTB
------------          ------ -----------
S2D on S2D-BM-CLUSTER  55.88        0.05
```
<!-- ev: pool-capacity -->

The pool was 55.88 TB, and 0.05 TB was allocated.

## Step 2: Create the volume

`New-Volume` creates the virtual disk, the partition and the file system, and adds the volume to the cluster shared volumes in one command. `-StoragePoolFriendlyName 'S2D*'` selects the pool by name pattern. A cluster with one or two nodes gets a two-way mirror without `-ResiliencySettingName`.

```powershell
New-Volume -FriendlyName poc-s2d-bm-vol-02 -FileSystem CSVFS_ReFS -StoragePoolFriendlyName 'S2D*' -Size 200GB | Format-Table FriendlyName, FileSystem, DriveType, HealthStatus, @{n='SizeGB';e={[math]::Round($_.Size/1GB)}}, @{n='SizeRemainingGB';e={[math]::Round($_.SizeRemaining/1GB)}}
```

```text
FriendlyName FileSystem DriveType HealthStatus SizeGB SizeRemainingGB
------------ ---------- --------- ------------ ------ ---------------
             CSVFS      Fixed     Healthy         200             197
```
<!-- ev: new-volume -->
<!-- ev: new-volume-cmd -->

The volume was `CSVFS`, `Healthy`, 200 GB, with 197 GB free. The `FriendlyName` column was empty. The name `poc-s2d-bm-vol-02` is on the virtual disk, which step 3 reads.

## Step 3: Check the volume, its virtual disk and its mount point

Read the cluster shared volumes and their owners, the new virtual disk, and the folders under `C:\ClusterStorage`.

```powershell
Get-ClusterSharedVolume | Format-Table Name, State, OwnerNode
Get-VirtualDisk poc-s2d-bm-vol-02 | Format-Table FriendlyName, ResiliencySettingName, NumberOfDataCopies, @{n='SizeGB';e={[math]::Round($_.Size/1GB)}}, @{n='FootprintGB';e={[math]::Round($_.FootprintOnPool/1GB)}}, HealthStatus, OperationalStatus
Get-ChildItem C:\ClusterStorage | Format-Table Name
```

```text
Name                                      State OwnerNode
----                                      ----- ---------
Cluster Virtual Disk (poc-s2d-bm-vol-02) Online s2d-bm-n2
Cluster Virtual Disk (S2D-CSV)           Online poc-s2d-bm-spik

FriendlyName      ResiliencySettingName NumberOfDataCopies SizeGB FootprintGB HealthStatus OperationalStatus
------------      --------------------- ------------------ ------ ----------- ------------ -----------------
poc-s2d-bm-vol-02 Mirror                                 2    200         401 Healthy      OK

Name
----
poc-s2d-bm-vol-02
S2D-CSV
```
<!-- ev: check-volume -->

`poc-s2d-bm-vol-02` was `Online`, owned by node 2. Its virtual disk was a `Mirror` with 2 data copies, 200 GB, and a footprint of 401 GB in the pool. A folder with the volume's name was under `C:\ClusterStorage`.

Failover Cluster Manager shows the same volume under **Storage**, **Disks**. Select the disk, then look at **Pool Name**, **Health Status**, **Operational Status** and **Resiliency** in the details pane. The picture shows the lab after step 9.

![Failover Cluster Manager, Storage, Disks: Cluster Virtual Disk (poc-s2d-bm-vol-02) selected, Online, owner s2d-bm-n2. The details pane shows Pool Name S2D on S2D-BM-CLUSTER, Virtual Disk Name poc-s2d-bm-vol-02, Healthy, OK, Resiliency Mirror.](images/23/console-fcm-disk-detail.png)

## Step 4: Check whether the virtual disk uses storage tiers

The resize command depends on whether the virtual disk has storage tiers. Microsoft's page says that a virtual disk that returns no tiers is resized directly.

```powershell
$t = Get-VirtualDisk poc-s2d-bm-vol-02 | Get-StorageTier
"tiers returned: $(@($t).Count)"
```

```text
tiers returned: 0
```
<!-- ev: tiers -->

The virtual disk returned no tiers. Step 6 resizes it directly.

## Step 5: Read the partitions of the volume

Sign in to the node that owns the volume (node 2 in the lab). Follow the objects from the virtual disk to its partitions. Microsoft's page says the partition to resize is number 2, type `Basic`, and that the first partition is `Reserved` and must not be changed.

```powershell
Get-VirtualDisk poc-s2d-bm-vol-02 | Get-Disk | Get-Partition | Format-Table PartitionNumber, Type, @{n='SizeGB';e={[math]::Round($_.Size/1GB,1)}}
```

```text
PartitionNumber Type     SizeGB
--------------- ----     ------
              1 Reserved      0
              2 Basic       200
```
<!-- ev: partitions-before -->

Partition 2, type `Basic`, was 200 GB.

## Step 6: Grow the virtual disk to 300 GB

`Resize-VirtualDisk` sets the new size of the virtual disk. The pool needs free space for the larger footprint: Microsoft's example grows a three-way mirror from 1 TB to 2 TB and says the pool needs the difference between the two footprints free. Here the footprint grows from 401 GB to about 601 GB, and the pool had 55.88 TB.

```powershell
Get-VirtualDisk poc-s2d-bm-vol-02 | Resize-VirtualDisk -Size 300GB
Get-VirtualDisk poc-s2d-bm-vol-02 | Format-Table FriendlyName, @{n='SizeGB';e={[math]::Round($_.Size/1GB)}}, @{n='FootprintGB';e={[math]::Round($_.FootprintOnPool/1GB)}}, HealthStatus, OperationalStatus
```

```text
FriendlyName      SizeGB FootprintGB HealthStatus OperationalStatus
------------      ------ ----------- ------------ -----------------
poc-s2d-bm-vol-02    300         601 Healthy      OK
```
<!-- ev: resize-vdisk -->
<!-- ev: footprint-rule -->

The virtual disk was 300 GB with a footprint of 601 GB, and `Healthy`.

## Step 7: Check that the partition has not grown yet

The partition does not grow with the virtual disk. Read the partition and the largest size it supports.

```powershell
$p = Get-VirtualDisk poc-s2d-bm-vol-02 | Get-Disk | Get-Partition | Where-Object PartitionNumber -Eq 2
$p | Format-Table PartitionNumber, Type, @{n='SizeGB';e={[math]::Round($_.Size/1GB,1)}}
$sup = $p | Get-PartitionSupportedSize
"SizeMax GB: $([math]::Round($sup.SizeMax/1GB,1))"
```

```text
PartitionNumber Type  SizeGB
--------------- ----  ------
              2 Basic    200


SizeMax GB: 300
```
<!-- ev: partition-max -->

Partition 2 was still 200 GB, and the largest supported size was 300 GB.

## Step 8: Grow the partition to its largest size

`Resize-Partition` with the maximum supported size makes the partition fill the virtual disk. Microsoft's page says the volume and the cluster shared volume then follow automatically.

```powershell
$p | Resize-Partition -Size $sup.SizeMax
Get-VirtualDisk poc-s2d-bm-vol-02 | Get-Disk | Get-Partition | Format-Table PartitionNumber, Type, @{n='SizeGB';e={[math]::Round($_.Size/1GB,1)}}
```

```text
PartitionNumber Type     SizeGB
--------------- ----     ------
              1 Reserved      0
              2 Basic       300
```
<!-- ev: resize-partition -->

Partition 2 was 300 GB.

## Step 9: Check the size of the volume on both nodes

Read the shared volume's size from the cluster, then read the file system volumes on the other node.

```powershell
Get-ClusterSharedVolume | Select-Object Name, @{n='SizeGB';e={[math]::Round($_.SharedVolumeInfo.Partition.Size/1GB,1)}}, @{n='FreeGB';e={[math]::Round($_.SharedVolumeInfo.Partition.FreeSpace/1GB,1)}} | Format-Table
Invoke-Command -ComputerName poc-s2d-bm-spik -ScriptBlock { Get-Volume | Where-Object FileSystem -eq CSVFS | Format-Table DriveType, FileSystem, HealthStatus, @{n='SizeGB';e={[math]::Round($_.Size/1GB,1)}}, @{n='RemainingGB';e={[math]::Round($_.SizeRemaining/1GB,1)}} }
```

```text
Name                                     SizeGB FreeGB
----                                     ------ ------
Cluster Virtual Disk (poc-s2d-bm-vol-02)  299.9  296.6
Cluster Virtual Disk (S2D-CSV)            499.9  487.8

DriveType FileSystem HealthStatus SizeGB RemainingGB
--------- ---------- ------------ ------ -----------
Fixed     CSVFS      Healthy       499.9       487.8
Fixed     CSVFS      Healthy       299.9       296.6
```
<!-- ev: csv-size -->

The cluster reported `poc-s2d-bm-vol-02` at 299.9 GB with 296.6 GB free, and node 1 listed two `CSVFS` volumes, 499.9 GB and 299.9 GB, both `Healthy`.

## If it fails

- **`Resize-VirtualDisk` fails.** Check the free space in the pool, as in step 1. The footprint of the larger disk must fit in the pool.
- **`Get-Partition` returns nothing for the virtual disk.** The disk is visible only on the node that owns the volume. Run the command on the owner shown in step 3.
- **The volume does not appear under `C:\ClusterStorage`.** Run `Get-ClusterSharedVolume` and check that the volume is `Online`.

## Next steps

Leave `poc-s2d-bm-vol-02` in place. The lab's resources, including the VM and both volumes, are removed together in the last chapter of the series.

Next: [Install a Windows guest in a Hyper-V VM without the console](24-install-a-windows-guest-without-the-console.md).

## Where these come from

- Manage volumes in Azure Local and Windows Server, Microsoft Learn: [https://learn.microsoft.com/en-us/windows-server/storage/storage-spaces/manage-volumes](https://learn.microsoft.com/en-us/windows-server/storage/storage-spaces/manage-volumes)
- Create volumes on Azure Local and Windows Server clusters, Microsoft Learn: [https://learn.microsoft.com/en-us/windows-server/storage/storage-spaces/create-volumes](https://learn.microsoft.com/en-us/windows-server/storage/storage-spaces/create-volumes)
