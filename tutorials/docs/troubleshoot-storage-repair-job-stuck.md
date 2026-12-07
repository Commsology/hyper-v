# Why is a storage repair job stuck at Suspended?

<!-- evidence: executed -->

A storage repair job stays Suspended at 0% and a volume stays Degraded after a node is drained or its drives are retired. This page gives the causes and fixes.

![Failover cluster with Storage Spaces Direct: nodes 1, 2 and 3 contribute drives to the pool, node 3 is paused or has retired drives, the pool holds the two-way volume S2D-CSV and the three-way volume S2D-3WAY, and the repair jobs stay Suspended at 0%.](images/ts/troubleshoot-storage-repair-job-stuck.drawio.svg)

The diagram shows where the symptom appears. Callout 1 is node 3, paused after a drain or with all four drives retired. Callout 2 is the pool, whose drives are in maintenance mode so that repair does not run. Callout 3 is `S2D-CSV`, a two-way mirror that reads `Warning` and `Degraded` with one available copy of some data. Callout 4 is `S2D-3WAY`, a three-way mirror that needs a third node for its third copy. Callout 5 is the repair jobs, which stay `Suspended` at 0%. [Download the editable diagram](images/ts/troubleshoot-storage-repair-job-stuck.drawio.svg).

## Terms used in this page

- **Storage job:** a background task of the storage pool, such as a repair or an optimise. `Get-StorageJob` lists them.
- **Drain:** moving the VMs and roles off a node so that it can be serviced. `Suspend-ClusterNode -Drain` does it.
- **Storage maintenance mode:** the state of a node's drives while the node is drained. A repair does not run while drives are in it.
- **Retired drive:** a drive whose `Usage` is `Retired`, so that the pool moves its data to other drives.
- **Two-way and three-way mirror:** a volume that keeps two or three copies of its data on different nodes.
- **Health service:** the Windows Server service that watches Storage Spaces Direct and reports faults.

## What's happening

`Get-StorageJob` lists the repair jobs of the pool, and `Get-VirtualDisk` lists the health of each volume:

```powershell
Get-StorageJob | Format-Table Name,JobState,PercentComplete -AutoSize
Get-VirtualDisk | Format-Table FriendlyName,ResiliencySettingName,NumberOfDataCopies,HealthStatus,OperationalStatus -AutoSize
```

On the lab cluster, two situations left repair jobs in the `Suspended` state at 0%:

- After `Suspend-ClusterNode -Drain` and `Remove-ClusterNode -CleanUpDisks -Force` on node 3, the jobs `S2D-CSV-Repair` and `ClusterPerformanceHistory-Repair` stayed `Suspended` for more than 12 minutes. The node stayed `Paused`, its drives showed `In Maintenance Mode`, and `S2D-CSV` showed `Warning` and `Degraded`. The Health service reported "Parts of the virtual disk have one available copy of data". <!-- ev: drain -->
- After all four drives of node 3 were set to `Retired`, the repair jobs `S2D-3WAY-Repair` and `ClusterPerformanceHistory-Repair` stayed `Suspended` at 0% for more than 10 minutes. `Remove-PhysicalDisk` for the four drives did not complete. <!-- ev: retire -->

On a healthy cluster no repair job is listed, and every volume reads `Healthy` and `OK`. <!-- ev: healthy -->

## Why it's happening

A drain puts the node's drives into storage maintenance mode, and a repair does not run while the drives of the node are in that mode. A two-way volume has one copy of some data for as long as the node is out, and the Health service reports it. <!-- ev: drain -->

A three-way volume needs a third node to hold its third copy. With all four drives of node 3 retired, only two nodes could hold copies, so the repair of a three-way volume could not finish. The two-way volumes were repaired in the same run. <!-- ev: retire -->

## How to fix it

1. Read the jobs, the volumes and the node states:

   ```powershell
   Get-StorageJob | Format-Table Name,JobState,PercentComplete -AutoSize
   Get-VirtualDisk | Format-Table FriendlyName,NumberOfDataCopies,HealthStatus,OperationalStatus -AutoSize
   Get-ClusterNode | Format-Table Name,State,StatusInformation -AutoSize
   Get-PhysicalDisk | Format-Table DeviceId,Usage,OperationalStatus,AllocatedSize -AutoSize
   ```

2. If a node is `Paused` after a drain, resume it. On the lab cluster, all volumes were `Healthy` and `OK` about a minute after the command, and the repair jobs completed:

   ```powershell
   Resume-ClusterNode -Name POC-S2D-BM-N3 -Failback NoFailback
   ```

   `-Failback NoFailback` keeps the VMs on the nodes they moved to. <!-- ev: resume -->

3. If the drives of a node are `Retired` and a three-way volume exists, set each retired drive back to automatic use. On the lab cluster this stopped the evacuation, the pool started its own `Optimize` job, and that job moved data back to the drives of node 3:

   ```powershell
   Set-PhysicalDisk -InputObject $disk -Usage AutoSelect
   ```

   `$disk` is one retired drive from `Get-PhysicalDisk`. <!-- ev: autoselect -->

4. To take a node out for a rebuild, shut it down and evict it without `-CleanUpDisks`, as in [chapter 39](39-replace-a-drive-and-rebuild-a-node-in-the-cluster.md). The design requirements `HV-STO-REQD-010` and `HV-STO-REQD-011` in the [reference architecture](reference-architecture.md#storage) record this.

A repair job that shows `Completed` at 100% needs no action. On the lab cluster, `Repair-VirtualDisk -FriendlyName S2D-3WAY -AsJob` on a healthy volume completed after 5 seconds with nothing to repair. <!-- ev: nothing-to-repair -->

## Next steps

- Read [Replace a drive and rebuild a node in the Hyper-V cluster](39-replace-a-drive-and-rebuild-a-node-in-the-cluster.md) for the tested way to take a node out.
- Read [Why does a cluster volume show redirected I/O?](troubleshoot-csv-redirected-io.md) if volumes show a redirected state.

## Where these come from

- The lab's own runs on the three-node cluster, recorded in the evidence file of this page. No vendor page was cited for these causes.
- The design requirements `HV-STO-REQD-010` and `HV-STO-REQD-011` in the [reference architecture](reference-architecture.md#storage).
