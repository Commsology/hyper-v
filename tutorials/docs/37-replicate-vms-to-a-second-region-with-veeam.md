# Replicate Hyper-V VMs to a second region with Veeam VBR

<!-- evidence: executed -->

Replicate Hyper-V VMs from eu-de to a host in eu-es with Veeam VBR, fail over with a new address, fail back, and read the recovery times that were measured.

Chapter 37 of the series.

By the end of this chapter you will have:

- a DR host in `eu-es` registered in VBR, and a replica job with two re-IP rules that replicated two VMs from the `eu-de` cluster to it;
- a failover of the Windows replica that gave it an `eu-es` address, and a failback that returned the original address;
- a failover plan and a permanent failover, and the times that each step took;
- an account of what decides the age of the data in a replica.

![In the region eu-de, the VBR server runs the job vbr-hv-repl-dr, and the cluster S2D-BM-CLUSTER holds the VMs vbr-hv-win01-fb and vbr-hv-clu-lin01. A transit gateway connects the region to eu-es. In eu-es the DR host POC-S2D-BM-DR01 holds the replicas vbr-hv-win01-fb_dr, which has the address 10.10.50.5 after failover, and vbr-hv-clu-lin01_dr, which failed over with a re-IP warning. A VPC VLAN interface carries the address of the Windows replica. Arrows show replication, failover and failback with their times.](images/37/second-region-replication.drawio.svg)

The diagram shows the design. Callout 1 is the replication from the cluster to the DR host (steps 1 and 2). Callout 2 is the failover of the replica in `eu-es` (steps 3 to 5). Callout 3 is the failback to the original VM (step 6). The Windows replica ended with `Success` and the Linux replica ended with `Warning`. [Download the editable diagram](images/37/second-region-replication.drawio.svg). <!-- ev: diagram -->

## Before you begin

- You finished [chapter 36](36-back-up-and-restore-a-clustered-vm-with-veeam.md): the VBR server `vbr131-ga-srv-01`, the cluster `S2D-BM-CLUSTER` and the domain administrator credential exist.
- A Windows VM on the cluster with a fixed address. The lab uses `vbr-hv-win01-fb` (Windows Server 2025) with `10.10.1.34`, and the Linux VM `vbr-hv-clu-lin01`, found under the cluster with `Find-VBRHvEntity`.
- A DR host in `eu-es` joined to the domain: `POC-S2D-BM-DR01.poc-s2d-bm.local` at `10.10.50.4`, with Hyper-V, the external switch `vSwitch-External` with VLAN 100, and storage on `D:`. Its VPC `poc-s2d-bm-dr-vpc` is attached to the transit gateway `tgw-de`, and its Windows firewall allows TCP 135, 445, 2500-3300, 6160-6170 and 49152-65535 from `10.0.0.0/8`.
- A VPC VLAN interface on the DR host for the Windows replica: VLAN 100, MAC `02:00:04:93:E2:50`, address `10.10.50.5`, gateway `10.10.50.1`. An interface cannot move between regions, so the replica needs its own. The lab owner created it.
- PowerShell 7 on the VBR server, with the module `Veeam.Backup.PowerShell` loaded and a connection to the VBR server open.

## Terms used in this tutorial

- **DR host:** a standalone Hyper-V host in a second region that holds replicas. If the first region fails, the replicas start there.
- **Replica:** a second copy of a VM on another host. VBR keeps it in step with the source VM by replication runs.
- **Replica job:** a VBR job that copies the changes of a source VM to its replica on each run.
- **Replica restore point:** the state of the replica as of one run. VBR stores it as a Hyper-V checkpoint of the replica VM.
- **Planned failover:** a failover that first brings the replica up to date and powers off the source VM, so that no changes made before the power-off are lost.
- **Unplanned failover:** a failover that starts a replica from its latest restore point without contacting the source VM. It is for a source that has failed.
- **Failback:** the move from the replica back to the original VM. VBR copies the changes made on the replica to the original VM and powers it on.
- **Commit failback:** the step that finishes a failback, after you have checked that the original VM works.
- **Permanent failover:** a failover that makes the replica the production VM. VBR removes it from replication, so it can no longer fail back.
- **Failover plan:** a list of replicas that VBR fails over together, in a set boot order, with a delay after each VM.
- **Re-IP rule:** a rule in a replica job that maps a source IP address to a new one. At failover VBR writes the new address into the Windows replica before it starts. At failback it writes the old address back.
- **VPC VLAN interface:** an IBM Cloud bare metal network interface that carries one VLAN for one MAC address. A VM on the host is reachable only with that MAC.
- **Transit gateway:** an IBM Cloud router between VPCs, here across `eu-de` and `eu-es`.
- **RTO:** the recovery time objective, the time from the loss of a service to its return.
- **RPO:** the recovery point objective, the age of the newest data that survives the loss.

## Step 1: Register the DR host

```powershell
$c = Get-VBRCredentials | ? Name -eq 'POC-S2D-BM\Administrator'
Add-VBRHvHost -Name 'POC-S2D-BM-DR01.poc-s2d-bm.local' -Credentials $c -Description '<description>'
```

Before the command, the VBR server reached `10.10.50.4` on TCP 445 and 135. VBR added the host in 251 seconds as `Microsoft Windows Server 2025 Datacenter`. The command printed `Failed to discover available updates` and `Server has been saved with warnings, missing updates`. <!-- ev: dr-host -->

## Step 2: Create the replica job with two re-IP rules

The first rule maps the Windows VM's `eu-de` address to its `eu-es` address. The second rule maps a test range, to show that a job holds more than one rule.

```powershell
$r1 = New-VBRHvReplicaReIpRule -SourceIp '10.10.1.34' -SourceMask '255.255.255.0' -TargetIp '10.10.50.5' -TargetMask '255.255.255.0' -TargetGateway '10.10.50.1' -DNS '10.10.1.6' -Description '<description>'
$r2 = New-VBRHvReplicaReIpRule -SourceIp '192.168.59.*' -SourceMask '255.255.255.0' -TargetIp '192.168.60.*' -TargetMask '255.255.255.0' -TargetGateway '192.168.60.1' -DNS '192.168.60.2' -Description '<description>'
$j = Add-VBRHvReplicaJob -Name vbr-hv-repl-dr -Entity $vms -Server $dr -Path 'D:\Hyper-V\Replicas' -Suffix '_dr' -Description '<description>'
Set-VBRHvReplicaJob -Job $j -EnableReIp -ReIpRule $r1,$r2
Start-VBRJob -Job $j
```

`$vms` holds `vbr-hv-win01-fb` and `vbr-hv-clu-lin01`, and `$dr` is the host from step 1. The job showed `UseReIP: True` and both rules. The first run ended with `Success` in 4 minutes 52 seconds. The Linux VM (6.5 GB used) took 2 minutes 41 seconds and the Windows VM (23.6 GB used) 4 minutes 15 seconds. The bottleneck was `Network` for both. <!-- ev: dr-job -->

A replica job can also build its replicas from backups in a repository instead of reading the full VM from the source, with the parameter `-RepositorySeed` of `Add-VBRHvReplicaJob`. In a separate test in one region, a two-VM job with seeding built the replicas of a 45 GB and a 50 GB VM in 3 minutes 52 seconds and 8 minutes 19 seconds, and the first pass from the running VMs then sent only changes. <!-- ev: dr-seed -->

## Step 3: Fail over in the second region

```powershell
$r = Get-VBRReplica | ? JobName -eq 'vbr-hv-repl-dr'
$rp = Get-VBRRestorePoint -Backup $r | ? Name -eq 'vbr-hv-win01-fb' | Sort CreationTime | Select -Last 1
Start-VBRHvReplicaFailover -RestorePoint $rp -Reason '<reason>'
```

The Windows failover ended with `Success` in 57 seconds. Its log shows `Applied re-IP rule [10.10.1.34]: 10.10.1.34 was changed to 10.10.50.5 (Microsoft Hyper-V Network Adapter)`. The Linux failover ended with `Warning` at `Applying re-IP rules`, because re-IP applies to Windows guests, and the replica started. The source VMs kept running, because the failover was unplanned and VBR did not contact them. <!-- ev: dr-fo -->

![Restore session vbr-hv-win01-fb, Failover, Success: Applying re-IP rules, Applied re-IP rule 10.10.1.34 was changed to 10.10.50.5, Powering on replica VM](images/37/76-hyper-v-dr-failover-reip.png)

![Restore session vbr-hv-clu-lin01, Failover, Warning at Applying re-IP rules, then Powering on replica VM and Failover completed successfully](images/37/76-hyper-v-dr-failover-linux.png)

## Step 4: Give the replica the MAC of its VLAN interface

On the DR host, the Windows replica reported `10.10.50.5` but had the source's MAC address. A VM on a bare metal host is reachable only with the MAC of its VPC VLAN interface, so set that MAC and the VLAN on the replica's adapter. This is the same rule as `HV-VMN-REQD-009`: a replica that starts on another host needs its own VLAN interface.

```powershell
Stop-VM -Name vbr-hv-win01-fb_dr -Force
$a = Get-VMNetworkAdapter -VMName vbr-hv-win01-fb_dr
Set-VMNetworkAdapter -VMNetworkAdapter $a -StaticMacAddress '02000493E250'
Set-VMNetworkAdapterVlan -VMNetworkAdapter $a -Access -VlanId 100
Start-VM -Name vbr-hv-win01-fb_dr
```

Eleven seconds after the start, the adapter reported `10.10.50.5` with the new MAC. <!-- ev: dr-mac -->

## Step 5: Reach the replica from the VBR server

```powershell
ping.exe -n 4 10.10.50.5
Test-NetConnection 10.10.50.5 -Port 445
```

All four pings were answered in 30 ms, and TCP 445 was open. <!-- ev: dr-reach -->

## Step 6: Fail back to the original VM and commit

```powershell
Start-VBRHvReplicaFailback -RestorePoint $rp -PowerOn -Reason '<reason>'
Start-VBRHvReplicaFailback -RestorePoint $rp -Complete
```

The failback ended with `Success` in 2 minutes 9 seconds. It compared and synced both disks across the regions, powered the replica off, and logged `Applying re-IP rules` and `Microsoft Hyper-V Network Adapter updated: 10.10.1.34`. It then powered on `vbr-hv-win01-fb` on `s2d-bm-n2`. The commit ended with `Success` in 32 seconds and logged `No Veeam jobs need to be updated (failback to original location)`. The original VM kept its MAC and reported `10.10.1.34`. An undo of the Linux failover ended with `Success` in 22 seconds. <!-- ev: dr-fb -->

![Restore session vbr-hv-win01-fb, Failback, Success: Applying re-IP rules, Microsoft Hyper-V Network Adapter updated: 10.10.1.34, Powering on replica VM vbr-hv-win01-fb on host s2d-bm-n2](images/37/76-hyper-v-dr-failback.png)

![History, Replica: Failover of both VMs, Failback and Commit Failback of vbr-hv-win01-fb, and Undo Failover of vbr-hv-clu-lin01](images/37/76-hyper-v-dr-history.png)

## Step 7: Fail over several VMs with a failover plan

A failover plan starts several replicas in order. This plan starts the Linux replica first, waits 60 seconds and then starts the Windows replica. It ran on the replicas of two other VMs, `vbr-hv-clu-lin01_replica` and `vbr-hv-win01_replica`, on hosts in `eu-de`.

```powershell
$rep = Get-VBRReplica | ? JobName -eq 'vbr-hv-repl-win'
$rp = Get-VBRRestorePoint -Backup $rep | ? Name -eq 'vbr-hv-win01' | Sort CreationTime | Select -Last 1
$pl = Get-VBRRestorePoint -Backup (Get-VBRReplica | ? JobName -eq 'vbr-hv-repl') | Sort CreationTime | Select -Last 1
$o1 = New-VBRFailoverPlanObject -RestorePoint $pl -BootOrder 0 -BootDelay 60
$o2 = New-VBRFailoverPlanObject -RestorePoint $rp -BootOrder 1 -BootDelay 0
$fp = Add-VBRFailoverPlan -Name vbr-hv-fp -FailoverPlanObject $o1,$o2 -Description '<description>'
Start-VBRFailoverPlan -FailoverPlan $fp -Wait
```

Here `$rp` is the latest restore point of the Windows replica `vbr-hv-win01` from the job `vbr-hv-repl-win`, and `$pl` is the latest restore point of the Linux replica from the job `vbr-hv-repl`. The plan ended with `Success` in 1 minute 41 seconds (12:53:25 to 12:55:06 UTC). Its log shows `Processing VM: vbr-hv-clu-lin01`, `Waiting 60 sec before the next VM`, `Processing VM: vbr-hv-win01` and `Failover plan executed, 2 VMs processed. Successes: 2`. `Undo-VBRFailoverPlan -FailoverPlan $fp -Wait` returned after 47 seconds and powered both replicas off. The plan's sessions are in **History > Restore > Failover Plan**. `Get-VBRRestoreSession` does not return them. <!-- ev: dr-plan -->

## Step 8: Make a failover permanent

`-Definite` makes a failover permanent. It runs on a replica that is already in failover, here after a planned failover of the Linux VM `vbr-hv-lin01` of a job in one region.

```powershell
$r = Get-VBRReplica | ? JobName -eq 'vbr-hv-repl-multi'
$rp = Get-VBRRestorePoint -Backup $r | ? Name -eq 'vbr-hv-lin01' | Sort CreationTime | Select -Last 1
Start-VBRHvReplicaFailover -RestorePoint $rp -Definite -Reason '<reason>'
```

The command returned after 22 seconds. The log shows `Starting permanent failover`, `Adding original VM vbr-hv-lin01 to exclude list of the replication job` and `Permanent failover completed`. The replica `vbr-hv-lin01_multi` kept running with no replica checkpoints, VBR listed no restore points for `vbr-hv-lin01` in the replica, and the job listed `vbr-hv-lin01` as excluded. No failback is possible afterwards. <!-- ev: dr-perm -->

![Restore session vbr-hv-lin01, Permanent Failover, Success: Adding original VM vbr-hv-lin01 to exclude list of the replication job](images/37/75-hyper-v-permanent-failover.png)

## Recovery time and data age

The table lists the times that each step took. Rows 1 to 5 ran across `eu-de` and `eu-es`. Rows 6 to 10 ran in one region and are listed because they measure steps that the cross-region run did not.

| Row | Step | Time | What ran |
|---|---|---|---|
| 1 | First replication run | 4 min 52 s | Two VMs, 30.1 GB used, `eu-de` cluster to the `eu-es` DR host |
| 2 | Unplanned failover with re-IP | 57 s | Windows replica, source still running |
| 3 | Unplanned failover with re-IP | 39 s, with a warning | Linux replica, which has no network in `eu-es` |
| 4 | Replica reports its new address | 11 s after the start | Windows replica, after the MAC change |
| 5 | Failback and commit | 2 min 9 s and 32 s | Windows replica, `eu-es` back to `eu-de` |
| 6 | Planned failover | 290 s | A 45 GB Linux VM to a standalone host in one region |
| 7 | Unplanned failover with re-IP | 38 s, undo 25 s | Windows replica on a cluster node in one region |
| 8 | Failover plan, two VMs | 1 min 41 s, undo 47 s | Two replicas, with a 60 s delay between them |
| 9 | Failback and commit | 74 s and 48 s | The Linux VM of row 6, back to its cluster node |
| 10 | Incremental run after a change | 2 min 20 s | A Windows VM to a standalone host in one region |

Caption: Times of the replication and recovery steps.

In the planned failover of row 6, the source went off at 00:28:34 and the replica came up at 00:31:01 UTC, a gap of about 2.5 minutes with no VM running. The second incremental pass ran in that gap. <!-- ev: dr-times -->

![Log of the planned failover: incremental pass, power off of the source, second incremental pass, replica powered on](images/37/55-hyper-v-planned-failover-log.png)

The times in the table are components of the recovery time. A recovery time for a region loss adds the time to decide to fail over, and the time for clients to reach the new address. DNS records for the VM were not changed in these runs, so clients that use a name still resolved the `eu-de` address.

The age of the data in a replica, the RPO, depends on the time since the last completed replication pass. An unplanned failover starts the replica from its latest restore point and does not contact the source, so the data is as old as that restore point. A planned failover runs one more pass before it powers off the source, so changes made before the power-off are included. Row 10 measured the data age of a replication pass in one region. A file was written in the guest at 19:38:53 UTC. The incremental run started at 19:39:20, took its crash-consistent checkpoint, the restore point, at 19:39:48, and ended with `Success` at 19:41:39. The restore point therefore held the change 55 seconds after it was made, and the pass ended 2 min 46 s after the change. The first full run of the same job took 12 minutes. No schedule ran, and no failover read the marker on the replica, so the figures give the age of one pass and not an RPO across regions. <!-- ev: dr-rpo-same-site -->

## Other results

**Re-IP wrote the address but the replica did not use it, when the adapter was not connected.** On a replica of a VM whose adapter was not connected to a switch, VBR wrote the new address to the registry key of the source adapter. Windows in the replica saw the adapter as a new device on DHCP, so the replica had no static address, although the log said `Applied re-IP rule`. In the cross-region run of step 4, after the MAC change, the replica reported the new address. <!-- ev: dr-reip-guest -->

**Several re-IP rules.** `Set-VBRHvReplicaJob -ReIpRule` adds rules and repeats the rules already in the job: after repeated calls the list held 168 rules, with three different ones. With several rules, the failover log named only the rule that matched the VM, and when two rules matched one address, the first was applied. A re-IP rule is IPv4 only. <!-- ev: dr-reip-rules -->

**Test mode of a failover plan.** `Start-VBRFailoverPlan -Test -Wait` on a plan with one Hyper-V replica had not returned after 60 minutes, and VBR created no session. <!-- ev: dr-plan-test -->

## If it fails

- **The replica reports its new address but nothing answers:** give the replica's adapter the MAC and VLAN of its VPC VLAN interface (step 4).
- **A Linux failover ends with `Warning` at `Applying re-IP rules`:** re-IP applies to Windows guests only. The replica still starts.
- **`Failed to power off replica VM ... Wmi error: '32775'` on an undo:** run the undo again. In one test the second run ended with `Success` in 21 seconds.

## Next steps

The design requirements for disaster recovery, `HV-AVL-REQD-007` to `HV-AVL-REQD-011`, are in the [Disaster recovery to a second region](reference-architecture.md#disaster-recovery-to-a-second-region) section of the reference architecture.

To clean up, delete the job `vbr-hv-repl-dr`, the replicas `vbr-hv-win01-fb_dr` and `vbr-hv-clu-lin01_dr` from `D:\Hyper-V\Replicas` on the DR host, the VLAN interface `vbr-hv-win01-dr-nic`, the failover plan `vbr-hv-fp`, and the host from VBR.

Next: [Move a VM from vSphere to Hyper-V with Veeam](38-move-a-vm-from-vsphere-to-hyper-v-with-veeam.md).

## Where these come from

- Lab record: [replication](https://github.com/neil1taylor/vbr_13_1/blob/main/evidence/55-hyper-v-replication.md), [failover plan](https://github.com/neil1taylor/vbr_13_1/blob/main/evidence/60-hyper-v-failover-plan.md), [replica seeding](https://github.com/neil1taylor/vbr_13_1/blob/main/evidence/74-hyper-v-replica-seeding.md), [permanent failover and failback](https://github.com/neil1taylor/vbr_13_1/blob/main/evidence/75-hyper-v-permanent-failover-failback.md) and [DR in a second region](https://github.com/neil1taylor/vbr_13_1/blob/main/evidence/76-hyper-v-dr-second-region.md), in the repository `neil1taylor/vbr_13_1`.
- No Veeam documentation page is cited. The commands and results are from the lab run.
