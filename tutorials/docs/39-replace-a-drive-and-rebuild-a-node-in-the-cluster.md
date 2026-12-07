# Replace a drive and rebuild a node in the Hyper-V cluster

<!-- evidence: executed -->

Retire and re-add a drive in the Storage Spaces Direct pool, then rebuild a Hyper-V cluster node on IBM Cloud with reinitialize, keeping its data drives.

Chapter 39 of the series.

By the end of this chapter you will have:

- retired a drive of node 3, waited for the repair jobs, removed it from the pool, added it back and rebalanced the pool;
- stopped node 3, evicted it from the cluster and reinitialized its bare metal server with IBM's Windows image;
- joined the rebuilt host to the domain under its original name and added it back to the cluster;
- four volumes that report `Healthy` and `OK` after each path, and a reading of what each path exposed.

![The pool of 12 drives holds four volumes across three nodes. Path A replaces a drive of node 3 in four steps. Path B rebuilds node 3 in five steps. The timeline of path B runs from the stop of the node at 08:34 to healthy volumes at 09:15.](images/39/drive-and-node-rebuild.drawio.svg)

The diagram shows the cluster and the two paths. Callout 1 is node 1, callout 2 is node 2 and callout 3 is node 3, which both paths change. Path A is steps 1 to 4: the drive is retired, the volumes are repaired, the drive is removed from the pool and then added back. Path B is steps 5 to 9: the node is stopped and evicted, the server is reinitialized, the host joins the domain, the host is prepared and the node is added to the cluster. The timeline is the clock of the lab run. [Download the editable diagram](images/39/drive-and-node-rebuild.drawio.svg). <!-- ev: diagram -->

## Before you begin

- You finished [chapter 17](17-add-a-third-node-to-the-cluster.md): the cluster `S2D-BM-CLUSTER` has three nodes (`poc-s2d-bm-spik`, `s2d-bm-n2` and `POC-S2D-BM-N3`), a pool of 12 drives named `S2D on S2D-BM-CLUSTER`, and the volumes `S2D-CSV`, `poc-s2d-bm-vol-02` and `S2D-3WAY`. The lab also had a fourth volume, `ClusterPerformanceHistory`, which is another three-way volume.
- You have an SSH session on the domain controller `10.10.1.6` with `$DomainCred` and `$Node1IP` set as in chapter 17. The cluster commands run on node 1 through CredSSP, as in [chapter 14](14-join-the-nodes-and-create-a-failover-cluster.md), step 4.
- For path B, the shell from chapters 10 to 12 has `IBMCLOUD_HOME` and the key id set, and the user data file from [chapter 12](12-order-bare-metal-nodes-with-windows-datacenter.md), step 3, exists.
- Cloud bare metal drives cannot be swapped by the customer. Path A therefore re-adds the same drive, which exercises the same commands as a replacement drive.
- Path B restarts node 3 and leaves the cluster on two nodes for about 40 minutes. The VMs run on nodes 1 and 2 meanwhile.

## Terms used in this tutorial

- **Retired drive:** a physical disk whose `Usage` is `Retired`. The pool keeps the drive but writes no new data to it, and a repair moves the data it holds to other drives.
- **Repair job:** the storage job that `Repair-VirtualDisk` starts to restore every copy of a volume's data.
- **Storage maintenance mode:** the state of a node's drives while the node is paused with a drain. Storage Spaces Direct suspends repairs that need those drives.
- **Evict:** remove a node from a failover cluster with `Remove-ClusterNode`.
- **Reinitialize:** the IBM Cloud action `bare-metal-server-initialization-replace`, which installs an image again on the boot disk of a bare metal server. IBM describes it in [Managing bare metal servers for VPC](https://cloud.ibm.com/docs/vpc?topic=vpc-managing-bare-metal-servers), section "Reinitialize".
- **Three-way mirror:** a resiliency type that keeps three copies of the data, each on a different node (chapter 17).

## Step 1: Retire the drive

Retiring a drive tells the pool to stop using it, without removing it. The lab retired drive 3001 on node 3, which held 64.8 GB of data.

```powershell
Invoke-Command -ComputerName $Node1IP -Credential $DomainCred -Authentication Credssp -ScriptBlock {
    $disk = Get-PhysicalDisk | Where-Object DeviceId -eq '3001'
    Set-PhysicalDisk -InputObject $disk -Usage Retired
    Get-PhysicalDisk | Where-Object DeviceId -eq '3001' | Format-Table DeviceId,Usage,HealthStatus,AllocatedSize -AutoSize | Out-String
    Get-VirtualDisk | Format-Table FriendlyName,HealthStatus,OperationalStatus -AutoSize | Out-String
}
```

The `Usage` column of the drive changed to `Retired` and its `HealthStatus` stayed `Healthy`. All volumes stayed `Healthy` and `OK`. <!-- ev: drive-retire -->

## Step 2: Repair the volumes

A retired drive still holds data. Repair each volume so that the pool copies that data to the other drives before the drive leaves the pool.

```powershell
Invoke-Command -ComputerName $Node1IP -Credential $DomainCred -Authentication Credssp -ScriptBlock {
    Get-VirtualDisk | ForEach-Object { Repair-VirtualDisk -FriendlyName $_.FriendlyName -AsJob | Out-Null }
    Start-Sleep -Seconds 10
    Get-StorageJob | Format-Table Name,JobState,PercentComplete -AutoSize | Out-String
    Get-PhysicalDisk | Where-Object DeviceId -eq '3001' | Format-Table DeviceId,Usage,AllocatedSize -AutoSize | Out-String
}
```

The lab ran the repair for all four volumes. At the first check, about 10 seconds later, every repair job showed `Completed`. The allocated size on the retired drive had fallen from 64.8 GB to 1.3 GB, and the volumes stayed `Healthy` and `OK`. Run `Get-StorageJob` again until no repair job is `Running` before the next step. <!-- ev: drive-repair -->

## Step 3: Remove the drive from the pool

Removing a drive takes it out of the pool's membership. Do this only after the repair jobs of step 2 finished.

```powershell
Invoke-Command -ComputerName $Node1IP -Credential $DomainCred -Authentication Credssp -ScriptBlock {
    $pool = Get-StoragePool -FriendlyName 'S2D on S2D-BM-CLUSTER'
    $disk = Get-PhysicalDisk | Where-Object DeviceId -eq '3001'
    Remove-PhysicalDisk -StoragePool $pool -PhysicalDisks $disk
    Get-StorageJob | Format-Table Name,JobState,PercentComplete -AutoSize | Out-String
    Get-PhysicalDisk | Where-Object DeviceId -eq '3001' | Format-Table DeviceId,CanPool,Usage,HealthStatus -AutoSize | Out-String
}
```

The command returned, and a `RemovePhysicalDisk` job showed `Completed`. The pool then held 11 disks of the Micron model. The drive reported `CanPool` `True`, `Usage` `Auto-Select` and `HealthStatus` `Healthy`. <!-- ev: drive-remove -->

## Step 4: Add the drive back and rebalance the pool

The drive was still outside the pool 45 seconds after step 3, so the lab added it by hand. It then rebalanced the pool, because the re-added drive held no data.

```powershell
Invoke-Command -ComputerName $Node1IP -Credential $DomainCred -Authentication Credssp -ScriptBlock {
    $pool = Get-StoragePool -FriendlyName 'S2D on S2D-BM-CLUSTER'
    $disk = Get-PhysicalDisk | Where-Object DeviceId -eq '3001'
    Add-PhysicalDisk -StoragePool $pool -PhysicalDisks $disk
    Optimize-StoragePool -FriendlyName 'S2D on S2D-BM-CLUSTER' -AsJob | Out-Null
    Start-Sleep -Seconds 30
    Get-StorageJob | Format-Table Name,JobState,PercentComplete -AutoSize | Out-String
}
```

The pool showed 12 pooled disks after the add. The optimize job reached 68% and then 100%, and took 132 seconds in total. A job named `S2D-3WAY-Regeneration` showed 10% during the run. Afterwards the re-added drive held 58.3 GB and the other drives held 65 to 191 GB, and all volumes were `Healthy` and `OK`. <!-- ev: drive-rebalance -->

## Why the rebuild treats node 3 as failed

The lab first tried two ways to empty node 3 before the rebuild. Both left volumes exposed or did not finish, so path B does not use them.

- **Drain, then evict with disk clean-up.** `Suspend-ClusterNode -Name POC-S2D-BM-N3 -Drain -Wait` took 30 seconds and moved the five VMs of node 3 to nodes 1 and 2. `Remove-ClusterNode -Name POC-S2D-BM-N3 -CleanUpDisks -Force` did not finish in more than 12 minutes. The node stayed `Paused` and its drives showed `In Maintenance Mode`. The repair jobs `S2D-CSV-Repair` and `ClusterPerformanceHistory-Repair` stayed `Suspended` at 0%. `S2D-CSV` showed `Warning` and `Degraded`, and the Health service reported "Parts of the virtual disk have one available copy of data" for about 12 minutes. `Resume-ClusterNode -Name POC-S2D-BM-N3 -Failback NoFailback` brought all volumes back to `Healthy` and `OK` within about a minute, and the repairs completed. <!-- ev: attempt-drain -->
- **Retire all four drives of node 3.** `Set-PhysicalDisk -Usage Retired` and `Repair-VirtualDisk` repaired the two-way volumes. The repairs of the three-way volumes (`S2D-3WAY-Repair`, 200.5 GB, and `ClusterPerformanceHistory-Repair`) stayed `Suspended` at 0% for more than 10 minutes, because a third copy needs a third node. `Remove-PhysicalDisk` for the four drives did not complete: they showed `Removing From Pool` and no storage job ran. `Set-PhysicalDisk -Usage AutoSelect` stopped the evacuation, and the pool started its own `Optimize` job that moved data back to the drives of node 3. The text `Removing From Pool` was still shown on those drives after the rebuild. No effect on volume health was seen. <!-- ev: attempt-retire-all -->

## Step 5: Stop node 3 and evict it from the cluster

Path B treats the node as failed. The node is shut down, and then removed from the cluster without disk clean-up, so that the pool keeps the data on its drives. Drain the node first so that its VMs move to nodes 1 and 2.

```powershell
Invoke-Command -ComputerName $Node1IP -Credential $DomainCred -Authentication Credssp -ScriptBlock {
    Suspend-ClusterNode -Name POC-S2D-BM-N3 -Drain -Wait
    Stop-Computer -ComputerName POC-S2D-BM-N3 -Force
    Start-Sleep -Seconds 45
    Get-ClusterNode | Format-Table Name,State -AutoSize | Out-String
    Remove-ClusterNode -Name POC-S2D-BM-N3 -Force
    Get-VirtualDisk | Format-Table FriendlyName,HealthStatus,OperationalStatus -AutoSize | Out-String
}
```

The drain took 10 seconds. The ibmcloud command `ibmcloud is bare-metal-server-stop poc-s2d-bm-node-03b --type soft` still reported `running` after 10 minutes with the node `Paused` in the cluster, so the lab used `Stop-Computer` from node 1. The node showed `Down` within 45 seconds, and the server showed `stopped` in under a minute after that. Check the server with:

```sh
ibmcloud is bare-metal-server poc-s2d-bm-node-03b --output json | jq -r .status
```

With node 3 evicted, `S2D-CSV` showed `Warning` and `Degraded`, `S2D-3WAY` showed `Warning` and `Incomplete`, `ClusterPerformanceHistory` showed `Warning` and `Degraded` with `Incomplete`, and `poc-s2d-bm-vol-02` showed `Healthy` and `OK`. All VMs stayed online on nodes 1 and 2. The file share witness gave the quorum. <!-- ev: node-stop-evict -->

## Step 6: Reinitialize the server

Reinitialize installs the image again on the boot disk. In the lab, the data on the four secondary drives was kept. Pass the user data again, or the server has no SSH key and no password set (chapter 12, step 3).

```sh
ibmcloud is bare-metal-server-initialization-replace poc-s2d-bm-node-03b \
  --image <ibm-windows-server-2025-full-datacenter-amd64-7 image id> \
  --keys <key id> --user-data @userdata.ps1
```

The server status was `reinitializing`. The server answered SSH about 20 minutes after the command, at 08:56 for a command given at 08:36. <!-- ev: node-reinit -->

## Step 7: Join the domain under the original name

The rebuilt host came up with the name `poc-s2d-bm-node`, the first 15 characters of the server name. Active Directory still held the computer account `POC-S2D-BM-N3` from the first build. `Add-Computer -NewName POC-S2D-BM-N3 -DomainName poc-s2d-bm.local` joined the host under the wrong name and then failed with "The account already exists". The fix was to leave the domain, rename the host while it was in a workgroup, restart, and join without a new name. The join then reused the existing account. Run these blocks on the host as the local `Administrator`.

```powershell
$adapter = Get-NetAdapter | Where-Object { $_.Status -eq 'Up' } | Select-Object -First 1
Set-DnsClientServerAddress -InterfaceIndex $adapter.ifIndex -ServerAddresses 10.10.1.6,10.10.0.13
Remove-Computer -WorkgroupName WORKGROUP -Credential (Get-Credential 'POC-S2D-BM\Administrator') -Force -Restart
```

When the host answers SSH again, rename it and restart, then join:

```powershell
Rename-Computer -NewName POC-S2D-BM-N3 -Restart -Force
```

```powershell
Add-Computer -DomainName poc-s2d-bm.local -Credential (Get-Credential 'POC-S2D-BM\Administrator') -Restart -Force
```

The first `Remove-Computer` is needed only if the host already joined under the wrong name. A host that has not joined starts at the `Rename-Computer` block. The wrong first attempt created the account `poc-s2d-bm-node` in Active Directory, and the lab owner deletes it by hand. After the last restart, `Get-CimInstance Win32_ComputerSystem` reports the name `POC-S2D-BM-N3` and `PartOfDomain` `True`. <!-- ev: node-join -->

## Step 8: Prepare the host

Install the roles and set up Hyper-V as in chapter 17, step 3. That step creates the external switch `vSwitch-External` from a scheduled task that runs as `SYSTEM`, because the host's address moves to the new virtual adapter and drops an SSH session that creates the switch directly. The role install and the live migration settings are:

```powershell
Install-WindowsFeature -Name Hyper-V,Failover-Clustering,FS-FileServer,RSAT-Clustering-PowerShell,Hyper-V-PowerShell -IncludeManagementTools
Restart-Computer -Force
```

After the restart and after the switch exists, set live migration and let the domain controller pass credentials to the host:

```powershell
Enable-VMMigration
Set-VMHost -VirtualMachineMigrationAuthenticationType CredSSP -VirtualMachineMigrationPerformanceOption Compression -MaximumVirtualMachineMigrations 1
Enable-WSManCredSSP -Role Server -Force | Out-Null
Get-VMSwitch | Format-Table Name,SwitchType,AllowManagementOS -AutoSize
Get-PhysicalDisk | Where-Object Model -like '*Micron*' | Format-Table DeviceId,CanPool,CannotPoolReason,HealthStatus -AutoSize
```

The role install returned `Success` `True` with a restart needed. The switch `vSwitch-External` was `External` with `AllowManagementOS` `True`, and the virtual adapter held the address `10.10.2.10`. The four Micron drives showed `CanPool` `False`, `CannotPoolReason` `Discovery Disabled` and `HealthStatus` `Healthy`. <!-- ev: node-prep -->

## Step 9: Add the node to the cluster

Adding the node lets Storage Spaces Direct claim the four drives again.

```powershell
Invoke-Command -ComputerName $Node1IP -Credential $DomainCred -Authentication Credssp -ScriptBlock {
    Add-ClusterNode -Name POC-S2D-BM-N3 -Cluster S2D-BM-CLUSTER -ErrorAction Stop | Out-Null
    Get-ClusterNode | Format-Table Name,State -AutoSize | Out-String
    Get-PhysicalDisk | Where-Object Model -like '*Micron*' | Format-Table DeviceId,Usage,HealthStatus,AllocatedSize -AutoSize | Out-String
    Get-VirtualDisk | Format-Table FriendlyName,HealthStatus,OperationalStatus -AutoSize | Out-String
    Get-StorageJob | Format-Table Name,JobState -AutoSize | Out-String
    Get-ClusterFaultDomain | Format-Table Name,Type -AutoSize | Out-String
}
```

`Add-ClusterNode` took 81 seconds. Node 3 was `Up`, and the pool claimed the four drives with their data: each held 58 to 59 GB. One minute later all four volumes were `Healthy` and `OK`, no storage job ran, the Health service reported no fault, and the cluster had no site fault domains. A live migration of `TestVM-01` to node 3 took 5 seconds, and a live migration back to node 1 worked. The run took from the stop of the node at 08:34 to healthy volumes at about 09:15. <!-- ev: node-add -->

## What to expect

- **Draining a node first leaves two-way volumes with one copy.** A drain puts the node's drives into storage maintenance mode, and that mode suspends repairs. A two-way volume then has one copy of some data for as long as the node is out, and the Health service reports it.
- **A three-way volume cannot be emptied from one node's drives in a three-node cluster.** A third copy needs a third node, so the repair of the volume stays suspended and `Remove-PhysicalDisk` does not complete. Retiring all of a node's drives therefore does not finish.
- **Reinitialize keeps the data drives, so the pool takes them back.** The boot disk is the only disk the image replaces. When the node rejoins, the pool finds its data on the four drives, and no rebuild of the volumes is needed.
- **The old computer account makes joining under a new name fail.** Active Directory keeps the account of a node that was reinitialized. Joining with `-NewName` tries to create the account again and fails, so the host must carry the original name before it joins.

## Next steps

To clean up, delete the stray computer account `poc-s2d-bm-node` in Active Directory if a join under the wrong name created it.

The design requirements for this chapter, `HV-STO-REQD-009` to `HV-STO-REQD-012`, are in the [Storage](reference-architecture.md#storage) section of the reference architecture.

Next: [Remove the Hyper-V lab and stop the bills](90-remove-the-hyper-v-lab-and-stop-the-bills.md).

## Where these come from

- IBM Cloud Docs: [Managing Bare Metal Servers for VPC](https://cloud.ibm.com/docs/vpc?topic=vpc-managing-bare-metal-servers).
- No Microsoft documentation page is cited. The Storage Spaces Direct and failover cluster commands are from the lab run.
