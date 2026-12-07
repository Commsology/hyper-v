# Tune live migration and Storage QoS on the Hyper-V cluster

<!-- evidence: executed -->

Time live migration with each transport, cap it with an SMB limit, run migrations in parallel and create a Storage QoS policy on the shared interface.

Chapter 32 of the series.

By the end of this chapter you will have:

- timed live migrations of a 4 GB VM with the Compression, SMB and TCP/IP transport options;
- capped live migration to 1 Gbps with an SMB bandwidth limit and timed the result;
- found which setting allows migrations to run in parallel;
- created a Storage QoS policy and attached it to a VM's disk.

Each node has one 100 Gbps interface, and storage mirror writes, live migration, VM traffic and backup share it (`HV-NET-REQD-001`). This chapter changes the settings that decide how much of it live migration uses. Every setting is put back at the end of the steps.

![Three kinds of traffic share one 100 Gbps node interface: S2D mirror writes, live migration, and VM and backup traffic. Four settings shape it: the live migration transport, the SMB bandwidth limit, the parallel migration limits and the Storage QoS policy.](images/32/shared-interface.drawio.svg)

The diagram shows the traffic on one node interface and the settings in this chapter. Callout 1 is the live migration transport (step 2). Callout 2 is the SMB bandwidth limit (step 3). Callout 3 is the parallel migration limits (step 4). Callout 4 is the Storage QoS policy (step 5). [Download the editable diagram](images/32/shared-interface.drawio.svg). <!-- ev: diagram -->

## Before you begin

- You finished [chapter 21](21-live-migrate-a-vm-between-nodes.md): the cluster has VMs and live migration works.
- Use VMs that belong to you. The commands move and re-configure VMs and change cluster-wide settings.
- You can reach the nodes in an SSH session with CredSSP, as in [chapter 14](14-join-the-nodes-and-create-a-failover-cluster.md).

## Terms used in this tutorial

- **Live migration transport:** the way a host copies a running VM's memory to another host. The options are TCP/IP, Compression and SMB.
- **SMB bandwidth limit:** a limit set per traffic category on SMB traffic. The category `LiveMigration` applies to live migration that uses the SMB transport.
- **Storage QoS policy:** a rule that sets a minimum and a maximum number of IOPS for a VM's virtual disks. A `Dedicated` policy applies to each disk on its own; an `Aggregated` policy shares one range over all disks that use it.

## Step 1: Read the current settings

```powershell
Get-VMHost | Select VirtualMachineMigrationPerformanceOption,MaximumVirtualMachineMigrations
(Get-Cluster).MaximumParallelMigrations
```

On the lab cluster the host option reads `Compression`, the host limit reads `1` and the cluster setting reads `1`. <!-- ev: settings -->

## Step 2: Compare the transport options

Move one VM back and forth between two nodes in the same zone, three times for each option. Set the option on every node before each series.

```powershell
foreach ($n in 'POC-S2D-BM-SPIK','S2D-BM-N2','POC-S2D-BM-N3') { Set-VMHost -ComputerName $n -VirtualMachineMigrationPerformanceOption SMB }
(Measure-Command { Move-ClusterVirtualMachineRole -Name poc-s2d-bm-vm-01 -Node POC-S2D-BM-N3 -MigrationType Live }).TotalSeconds
```

For a VM with 4 GB of memory, the migrations took 4.9, 5.5 and 5.6 seconds with Compression, 6.5, 7 and 8.6 seconds with SMB, and 7.9, 8 and 9.2 seconds with TCP/IP. <!-- ev: transports --> Microsoft's host network guide for Azure Local, a different product, names SMB with RDMA for 5 Gbps or more of available bandwidth and Compression below that ([Host network requirements](https://learn.microsoft.com/en-us/azure/azure-local/concepts/host-network-requirements)). The nodes have no RDMA (`HV-NET-REQD-002`), and Compression was the fastest option here.

Do not use a function named `Mv` in your own scripts: `mv` is an alias of `Move-Item` and wins over a function of that name.

## Step 3: Cap live migration with an SMB bandwidth limit

The limit is a Windows feature, `FS-SMBBW`, which is available but not installed on the nodes. Install it on every node, set the limit, and use the SMB transport, because the limit applies to the SMB traffic category.

```powershell
foreach ($n in 'POC-S2D-BM-SPIK','S2D-BM-N2','POC-S2D-BM-N3') {
  Invoke-Command -ComputerName $n -ScriptBlock { Install-WindowsFeature FS-SMBBW; Set-SmbBandwidthLimit -Category LiveMigration -BytesPerSecond 125MB }
}
Get-SmbBandwidthLimit
```

The last command shows the category `LiveMigration` and `131072000` bytes per second. Two migrations of the same 4 GB VM with the SMB transport and this limit took 36.8 and 36.7 seconds, against 6.5 to 8.6 seconds without it. <!-- ev: smblimit --> Microsoft's example reserves 50 percent of an adapter for SMB and gives live migration 29 percent of the remainder, and says it is an example ([Host network requirements](https://learn.microsoft.com/en-us/azure/azure-local/concepts/host-network-requirements)). Whether the limit also caps the Compression transport was not tested.

Remove the limit and the transport change when you finish:

```powershell
foreach ($n in 'POC-S2D-BM-SPIK','S2D-BM-N2','POC-S2D-BM-N3') {
  Invoke-Command -ComputerName $n -ScriptBlock { Remove-SmbBandwidthLimit -Category LiveMigration }
  Set-VMHost -ComputerName $n -VirtualMachineMigrationPerformanceOption Compression
}
```

## Step 4: Allow parallel migrations

Move three VMs of 4 GB at once, each as its own job, and time the whole set. With the host limit `MaximumVirtualMachineMigrations` set to 3 and the cluster setting at 1, the set took 19.8 seconds, the same as with the host limit at 1 (17.9 and 18.3 seconds). With the cluster setting `MaximumParallelMigrations` raised to 3 as well, it took 12.0 seconds. <!-- ev: parallel -->

```powershell
(Get-Cluster).MaximumParallelMigrations = 3
```

The migrations are queued when either limit is lower than the number of requests. Put the value back when you finish:

```powershell
(Get-Cluster).MaximumParallelMigrations = 1
```

## Step 5: Create a Storage QoS policy

Storage QoS policies are created on the cluster and attached to a VM's disks. This policy gives each disk at least 100 and at most 500 IOPS.

```powershell
$p = New-StorageQosPolicy -Name 'hv-limit-500' -PolicyType Dedicated -MaximumIops 500 -MinimumIops 100
Get-VM -Name TestVM-01 -ComputerName S2D-BM-N2 | Get-VMHardDiskDrive | Set-VMHardDiskDrive -QoSPolicyID $p.PolicyId
Get-StorageQosPolicy -Name 'hv-limit-500'
```

The policy reports the status `Ok` with `MaximumIops 500` and `MinimumIops 100`, and the attach command returns without an error. The test VM was idle, so `Get-StorageQosFlow` listed no flow for it and the IOPS limit was not measured. <!-- ev: qos --> Microsoft lists Hyper-V on Cluster Shared Volumes as a supported Storage QoS scenario; its Storage QoS page is written for Windows Server 2016 ([Storage QoS overview](https://learn.microsoft.com/en-us/windows-server/storage/storage-qos/storage-qos-overview)).

Detach and remove the policy when you finish:

```powershell
Get-VM -Name TestVM-01 -ComputerName S2D-BM-N2 | Get-VMHardDiskDrive | Set-VMHardDiskDrive -QoSPolicyID $null
Remove-StorageQosPolicy -Name 'hv-limit-500' -Confirm:$false
```

## If it fails

- **`Set-SmbBandwidthLimit` is not recognised:** install the `FS-SMBBW` feature on that node.
- **The migration time does not change with the limit:** the host uses the Compression or TCP/IP transport. Set the option to `SMB`.
- **Migrations still run one at a time:** raise `(Get-Cluster).MaximumParallelMigrations` as well as the host setting.

## Next steps

The CSV in-memory read cache setting `(Get-Cluster).BlockCacheSize` reads `0` on the lab cluster and was not changed. No test measured its effect.

Next: [Test node failover in the cluster](22-test-node-failover-in-the-cluster.md).

## Where these come from

- Microsoft Learn: [Host network requirements for Azure Local](https://learn.microsoft.com/en-us/azure/azure-local/concepts/host-network-requirements).
- Microsoft Learn: [Storage QoS overview](https://learn.microsoft.com/en-us/windows-server/storage/storage-qos/storage-qos-overview).
