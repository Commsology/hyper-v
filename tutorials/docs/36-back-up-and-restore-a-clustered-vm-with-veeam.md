# Back up and restore a clustered Hyper-V VM with Veeam VBR

<!-- evidence: executed -->

Back up a clustered VM with Veeam VBR through a node drain and a live migration, then restore it to another node or over itself.

Chapter 36 of the series.

By the end of this chapter you will have:

- the cluster `S2D-BM-CLUSTER` added to VBR as one object, with VBR able to look up and reach the nodes;
- a backup job, `vbr-hv-clu`, that backed up the clustered VM `vbr-hv-clu-lin01` through the on-host proxy of the node that owned it;
- the results of backing up while the node was drained and while the VM live-migrated;
- a restore to the other node as a new clustered VM, and a restore over the original VM;
- the behaviour of the next backup after a restore, and of a node added to the cluster.

![The VBR server in the vbr131-lab-vpc VPC runs the job vbr-hv-clu to a repository. In the cluster S2D-BM-CLUSTER in the poc-s2d-bm-vpc VPC, the VM vbr-hv-clu-lin01 moves from the node poc-s2d-bm-spik to the node s2d-bm-n2 during a node drain and during a live migration. Three restores are shown: to the other node with a new VM ID, over the original VM, and to another node with the original VM ID.](images/36/backup-and-restore.drawio.svg)

The diagram shows the backup and the restores. Callout 1 is the backup of the VM through the on-host proxy of the node that owns it (steps 3 to 5). Callouts 2 and 3 are the drain and the live migration that moved the VM from the first node to the second (steps 4 and 5). Callout 4 is the restore to the other node (step 6). Callout 5 is the restore over the original VM (step 7). The restore without a number is the restore that keeps the VM ID on another node, described after the steps. [Download the editable diagram](images/36/backup-and-restore.drawio.svg). <!-- ev: diagram -->

## Before you begin

- You finished [chapter 14](14-join-the-nodes-and-create-a-failover-cluster.md): the cluster `S2D-BM-CLUSTER` has its nodes, the shared volume `S2D-CSV` and clustered VMs.
- A VBR server in a VPC joined to the cluster's VPC by a transit gateway, and a Windows repository on it. The lab uses `vbr131-ga-srv-01` at `10.251.0.4` in the VPC `vbr131-lab-vpc` (`10.251.0.0/24`, `eu-de-3`), VBR 13.1 build 13.1.2.57, the transit gateway `tgw-de` and the repository `vbr131-hv-repo` at `E:\Backups\hv`. Installing VBR is outside this series.
- The domain administrator credential for `poc-s2d-bm.local`, stored in VBR as `$domainAdmin`.
- A clustered VM to back up. The lab uses `vbr-hv-clu-lin01`, a Linux VM with a 40 GB and a 5 GB disk on `C:\ClusterStorage\S2D-CSV`.
- PowerShell 7 on the VBR server, with the module `Veeam.Backup.PowerShell` loaded and a connection to the VBR server open.
- Agreement from whoever runs the cluster: a node drain moves every clustered role, not only the test VM.

## Terms used in this tutorial

- **VBR:** Veeam Backup & Replication, the backup product and its server.
- **Repository:** the storage where VBR keeps backup files. Here it is a folder on the VBR server.
- **Restore point:** one backup of a VM at one time.
- **On-host proxy:** the Hyper-V host that runs the VM reads the VM's disks for VBR. VBR picks the host that owns the VM when the backup starts.
- **Node drain:** pausing a failover cluster node so that the cluster live-migrates its clustered roles, such as VMs, to the other nodes.
- **Live migration:** moving a running Hyper-V VM to another host with a pause of about a second.
- **Cluster role:** the cluster's record of a VM, which lets the cluster restart or move it. A VM without one runs only on its host.
- **VM ID:** the identifier that Hyper-V gives a VM. A VBR restore keeps the VM ID of the backed-up VM unless told otherwise.
- **CBT:** changed block tracking, the list of blocks that changed since the last run. VBR reads only the listed blocks.
- **NRPT:** the Name Resolution Policy Table, a Windows setting that sends DNS lookups for a named domain to a chosen DNS server.

## Step 1: Make the backup server reach the cluster by name

VBR looks up each cluster node by its short name, such as `poc-s2d-bm-spik`, and connects to the cluster name first. Two things on the VBR server make that work. An NRPT rule sends every lookup for the lab domain to the lab DNS server, and the domain in the DNS suffix search list turns a short name into `poc-s2d-bm-spik.poc-s2d-bm.local`. Read both on the VBR server:

```powershell
Get-DnsClientNrptRule | Select-Object Namespace, NameServers
(Get-DnsClientGlobalSetting).SuffixSearchList
```

The NRPT rule has the namespaces `.poc-s2d-bm.local` and `poc-s2d-bm.local` and the name server `10.10.1.6`. The search list is `poc-s2d-bm.local`. Without the suffix, adding the cluster failed with `Failed to resolve host name or IP address poc-s2d-bm-spik`. <!-- ev: bkp-dns -->

The cluster has one IP address for each node subnet, `10.10.1.50` and `10.10.2.50`. Through `tgw-de` they were not reachable at first, and adding the cluster failed with `Failed to connect to cluster ... The RPC server is unavailable`. The lab owner allowed IP spoofing on the node network interfaces, so that a node can answer for the cluster IP. The owner also added a `/32` route for each cluster IP to its node, in the VPC default routing table and in a transit gateway ingress routing table. The VBR security group allows TCP 2500-3300, 6160-6170 and 10001-10006 inbound from `10.10.0.0/16`, the ports that Veeam's data movers and services use. <!-- ev: bkp-network -->

## Step 2: Add the cluster to VBR

```powershell
Import-Module Veeam.Backup.PowerShell
Add-VBRHvCluster -Name S2D-BM-CLUSTER.poc-s2d-bm.local -Credentials $domainAdmin
```

The command succeeded. In the console, **Backup Infrastructure > Managed Servers > Microsoft Hyper-V** lists the cluster with the type `Microsoft Hyper-V cluster`. <!-- ev: bkp-add -->

![Managed Servers, Microsoft Hyper-V, listing the standalone host poc-s2d-bm-repl and the cluster S2D-BM-CLUSTER](images/36/53-hyper-v-managed-servers.png)

**Inventory** lists the nodes. Expand **Microsoft Hyper-V > Hyper-V Clusters > S2D-BM-CLUSTER** to see `poc-s2d-bm-spik` and `s2d-bm-n2`, and the cluster's VMs on the right. <!-- ev: bkp-add -->

![Inventory tree with the cluster S2D-BM-CLUSTER, its two nodes and the standalone host](images/36/53-hyper-v-cluster-nodes.png)

## Step 3: Back up the clustered VM

Create a job for the VM and run it. The job is a Hyper-V backup job with the repository `vbr131-hv-repo`.

```powershell
$vm = Find-VBRHvEntity -Name vbr-hv-clu-lin01
Add-VBRHvBackupJob -Name vbr-hv-clu -Entity $vm -BackupRepository (Get-VBRBackupRepository -Name vbr131-hv-repo)
Start-VBRJob -Job (Get-VBRJob -Name vbr-hv-clu)
```

VBR found the VM through the cluster, as `S2D-BM-CLUSTER.poc-s2d-bm.local\vbr-hv-clu-lin01`. The first run was a full backup that took 2 minutes and read the disks through `poc-s2d-bm-spik (onhost)`, the node that owned the VM. <!-- ev: bkp-first -->

## Step 4: Drain the node and back up

Run the drain in a session on a cluster node. Run remotely with `-Cluster`, the command returned in 2 seconds, did nothing and warned that some failover clustering cmdlets do not work remotely. Then run the backup job, and resume the node.

```powershell
# on a cluster node:
Suspend-ClusterNode -Name poc-s2d-bm-spik -Drain -Wait
# on the VBR server, while the node is paused:
Start-VBRJob -Job (Get-VBRJob -Name vbr-hv-clu)
# on a cluster node:
Resume-ClusterNode -Name poc-s2d-bm-spik -Failback Immediate
```

The drain took 260 seconds and moved all eight VM roles to `s2d-bm-n2`. `vbr-hv-clu-lin01` moved with a pause of 1.3 seconds. With the node paused, an incremental backup ended with `Success` in 70 seconds, through `s2d-bm-n2 (onhost)`, with changed block tracking. <!-- ev: bkp-drain -->

After the resume, with `-Failback Immediate`, five of the eight VM roles were back on `poc-s2d-bm-spik` after 10 minutes and three stayed on `s2d-bm-n2`. No VM role had preferred owners. `Move-ClusterVirtualMachineRole -Node poc-s2d-bm-spik -MigrationType Live` moved each of the three back in 3 to 4 seconds. <!-- ev: bkp-failback -->

## Step 5: Live-migrate the VM during a backup

Start an active full backup, wait until the task log shows `Hard disk 2`, and then move the VM to the other node. The command for the move runs on a cluster node.

```powershell
Start-VBRJob -Job (Get-VBRJob -Name vbr-hv-clu) -FullBackup -RunAsync
# when the task log shows "Hard disk 2", on a cluster node:
Move-ClusterVirtualMachineRole -Name vbr-hv-clu-lin01 -Node poc-s2d-bm-spik -MigrationType Live
```

The move took 8 seconds, while `s2d-bm-n2` was reading 6.2 GB of the 40 GB disk. The backup ended with `Success`. VBR read the recovery checkpoint on the shared volume through `s2d-bm-n2` to the end, after the VM had moved to the other node. <!-- ev: bkp-livemig -->

![Backup session: VM recovery checkpoint, using source proxy s2d-bm-n2 (onhost)](images/36/77-backup-during-migration-proxy.png)

![Same session: Hard disk 1 (40 GB) 6.2 GB read at 113 MB/s, Hard disk 2 (5 GB) 416 MB read, processing finished](images/36/77-backup-during-migration-disks.png)

A run that started 2 minutes after the last roles moved back failed before it read any data: `Failed to expand object vbr-hv-clu-lin01. Error: Host 'S2D-BM-CLUSTER.poc-s2d-bm.local' either not a cluster or cluster services is unavailable.` The next run, 5 minutes later, worked. <!-- ev: bkp-livemig -->

![History of vbr-hv-clu: full, active full, incremental with the node paused, the failed active full and the active full during the live migration](images/36/77-cluster-backup-sessions.png)

## Step 6: Restore to the other node

`-PreserveVmID $false` gives the restored VM a new VM ID, and `-RegisterAsClusterResource` adds it to the cluster as a cluster role. The restore needs the latest restore point and the object of the node that receives the VM.

```powershell
$rp = Get-VBRRestorePoint -Backup (Get-VBRBackup -Name vbr-hv-clu) | sort CreationTime | select -Last 1
$n2 = Get-VBRServer -Type HvServer | ? { $_.Name -ceq 's2d-bm-n2' }
Start-VBRHvRestoreVM -RestorePoint $rp -Server $n2 -Path 'C:\ClusterStorage\S2D-CSV\vbr-hv-clu-lin01-n2' -VMName vbr-hv-clu-lin01-n2 `
  -PreserveVmID $false -RegisterAsClusterResource -PowerUp -NICsEnabled $false
```

The restore took 110 seconds. `vbr-hv-clu-lin01-n2` became a cluster role on `s2d-bm-n2` with a new VM ID, and its heartbeat was `OK`. The original kept running on `poc-s2d-bm-spik`. <!-- ev: bkp-restore-node -->

## Step 7: Restore over the original VM

With no `-Server`, VBR restores to the original location and replaces the running VM.

```powershell
Start-VBRHvRestoreVM -RestorePoint $rp -PowerUp
```

The restore took 133 seconds. The log shows `Original VM vbr-hv-clu-lin01 is already registered on host poc-s2d-bm-spik and will be overwritten`, `Removing the original VM` and `Registering VM as cluster resource`. The VM came back with the same VM ID, as a cluster role, on its network, with the heartbeat `OK`. <!-- ev: bkp-restore-orig -->

![Restore session log: removing the original VM, restoring both disks, registering VM as cluster resource, powering on restored VM, restore completed successfully](images/36/77-restore-over-original.png)

## Step 8: Run the next incremental backup

After the restore over the original, run the job again:

```powershell
Start-VBRJob -Job (Get-VBRJob -Name vbr-hv-clu)
```

The run ended with `Warning`. Both disks logged `Cannot use CBT: There is no change tracking data available associated with the specified change tracking identifier`, so VBR read all 45 GB through `poc-s2d-bm-spik` and wrote a 10 MB incremental. The VM had been moved by live migration and then replaced by the restore over the original, which gave it new disk files. Which of the two removed the change tracking data was not separated. <!-- ev: bkp-cbt -->

## Step 9: Add a node to the cluster

When a node joins the cluster, VBR must install its components on that node before it can back up a VM there. The lab added a third node, `POC-S2D-BM-N3`. A rescan of the cluster in VBR listed the new node as a Hyper-V server and installed nothing on it. With `vbr-hv-clu-lin01` live-migrated to the new node, the job failed in 19 seconds with `Failed to connect to host POC-S2D-BM-N3: check managed server settings and verify network connectivity`. TCP 135, 445 and 5985 answered from the VBR server, and ports 6160 and 6162, used by the Veeam services, were closed because no Veeam service ran on the node. Saving the cluster again in VBR, with its existing credential record, installed the components:

```powershell
$c = Get-VBRServer -Type HvCluster -Name 'S2D-BM-CLUSTER.poc-s2d-bm.local'
$cr = Get-VBRCredentials | ? { $_.Id -eq $c.FindCreds().Id }
Set-VBRHvCluster -Server $c -Credentials $cr
```

The command returned after 2.5 minutes. The new node then ran `VeeamTransportSvc`, `VeeamHvIntegrationSvc`, `VeeamDeploySvc` and `VeeamGuestInteraction`. The job then ended with `Success` in 2 minutes 23 seconds, with the log lines `Using source proxy POC-S2D-BM-N3 (onhost)` and `Changed block tracking is enabled`. It read 8.2 GB and transferred 4.8 GB. A restore to the new node, with the command of step 6 and the folder `C:\ClusterStorage\S2D-CSV\vbr-hv-clu-lin01-n3`, ended with `Success` in 3 minutes 19 seconds, and `vbr-hv-clu-lin01-n3` became a cluster role there with a new VM ID. <!-- ev: bkp-node3 -->

## Other results

**A restore that keeps the VM ID on another node.** The same restore as step 6 with `-PreserveVmID $true`, under the name `vbr-hv-clu-lin01-id` and without `-RegisterAsClusterResource`, ended with `Success` in 110 seconds. VBR did not remove the original. The cluster then had two running VMs with the same VM ID, one on each node, and only the original had a cluster role. The copy was turned off and deleted. <!-- ev: bkp-restore-id -->

**A restore to a new name on one host.** On the standalone host `POC-S2D-BM-REPL`, a restore of a VM to a new name on the same host, without `-PreserveVmID:$false`, ended with `Success` in 315 seconds and the log line `Removing the original VM`. The original was no longer registered in Hyper-V and its VHDX files stayed on disk. The same restore with `-PreserveVmID:$false` took 241 seconds, and the original stayed registered. <!-- ev: bkp-new-name -->

**A VM registered again after such a restore.** After the original was registered again from its disks, its 10 GB data disk came up `Offline` in the guest, and the backup job lost the VM, because the job tracks a VM by its VM ID. <!-- ev: bkp-new-name -->

**Backups after the loss of a node.** The node `poc-s2d-bm-spik` was powered off through the IBM Cloud API. The cluster restarted `vbr-hv-clu-lin01` on `POC-S2D-BM-N3` about 4.5 minutes after the power-off, and moved its core group, which holds the cluster name and the IP address `10.10.2.50`, there too. The first backup run failed in 1.5 minutes with `Failed to expand object vbr-hv-clu-lin01`, because the cluster IP did not answer from the VBR server. The VPC route for the cluster IP names `s2d-bm-n2` as its next hop, so traffic for the IP did not reach `POC-S2D-BM-N3`. After the core group was moved to `s2d-bm-n2`, the same job ended with `Success` in 75 seconds, with the node still off. It used `POC-S2D-BM-N3` as the on-host proxy, logged `Changed block tracking is enabled` and read 99 MB. <!-- ev: bkp-node-down -->

**Other restores on the standalone host.** Instant Recovery of a Linux VM started it 3 seconds after the call returned, and its migration ran with the VM up. A file restore of a Windows VM mounted in 9 seconds on the VBR server as the mount server, and the whole file restore took 40 seconds. <!-- ev: bkp-sa-restores -->

## If it fails

- **`Failed to resolve host name or IP address <node>`:** add the cluster's domain to the DNS suffix search list of the VBR server (step 1).
- **`The RPC server is unavailable` when adding the cluster:** route the cluster IPs to their nodes and allow IP spoofing on the node interfaces (step 1).
- **`Failed to expand object ... either not a cluster or cluster services is unavailable`:** run the job again after a few minutes, or check that the cluster IP answers from the VBR server.
- **`Failed to connect to host <node>` for a node added later:** save the cluster again in VBR with its credential record (step 9).

## Next steps

Chapters [37](37-replicate-vms-to-a-second-region-with-veeam.md) and [38](38-move-a-vm-from-vsphere-to-hyper-v-with-veeam.md) use the same VBR server. The design requirements for backup, `HV-BKP-REQD-007` to `HV-BKP-REQD-011`, are in the [Backup and replication](reference-architecture.md#backup-and-replication) section of the reference architecture.

To clean up, delete the cluster roles `vbr-hv-clu-lin01-n2` and `vbr-hv-clu-lin01-n3` and their folders under `C:\ClusterStorage\S2D-CSV`, and delete the job `vbr-hv-clu` with its backups.

## Where these come from

- Lab record: [Hyper-V hosts and first backup](https://github.com/neil1taylor/vbr_13_1/blob/main/evidence/53-hyper-v-hosts-and-first-backup.md), [Hyper-V restores](https://github.com/neil1taylor/vbr_13_1/blob/main/evidence/54-hyper-v-restores.md) and [cluster node drain](https://github.com/neil1taylor/vbr_13_1/blob/main/evidence/77-hyper-v-cluster-node-drain.md), in the repository `neil1taylor/vbr_13_1`.
- No Veeam documentation page is cited. The commands and results are from the lab run.
