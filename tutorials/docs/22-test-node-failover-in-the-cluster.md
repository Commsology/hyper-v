# Test an unplanned node failover in a Hyper-V cluster

<!-- evidence: executed where=S2D-BM-CLUSTER lab, eu-de date=2026-11-26 -->

Cut node 2 off the network for 7 minutes, watch the Hyper-V cluster fail its VM over to node 1, and check that node 2 rejoins and storage is healthy.

Time: 30 minutes. This is the third chapter of the series "Run VMs on the lab". By the end you will have:

- read the cluster's resiliency settings that set how long it waits before a failover;
- cut node 2's only network adapter for 420 seconds with a scheduled task, while node 2 ran the VM;
- watched from node 1 as the cluster isolated node 2 and then failed the VM over to node 1;
- read the cluster events that record each stage;
- checked that node 2 rejoined, that storage was healthy and that the VM restarted.

![Four panels from left to right: both nodes Up, node 2 isolated at 07:28:02, the VM failed over to node 1 at 07:32:02, and node 2 Up again at 07:35:03.](images/22/node-failover.drawio.svg)

The diagram shows the four states of the test. Callout 1 is the healthy cluster before the cut (steps 1 and 2). Callout 2 is node 2 isolated, with its VM unmonitored and the role still owned by node 2, after the cut starts. Callout 3 is the scheduled tasks on node 2 that cut and restore its network (step 4). Callout 4 is events 1135, 1673 and 1681 at 07:28:02 (step 6). Callout 5 is event 1682 at 07:32:02, 240 seconds later, the value of `ResiliencyDefaultPeriod` (steps 3 and 6). Callout 6 is node 2 Up again at 07:35:03 (step 7). Callout 7 is the VM uptime that shows the VM restarted on node 1 (step 8). [Download the editable diagram](images/22/node-failover.drawio.svg).
<!-- ev: diagram -->

## Before you begin

- Chapter 20 is done. The VM `poc-s2d-bm-vm-01` is a cluster role and is running. Chapter 21 is done, so you know the move commands.
- You are signed in to node 1, `poc-s2d-bm-spik`, as the domain administrator of `poc-s2d-bm.local` in PowerShell run as administrator.
- You can run commands on node 2, `s2d-bm-n2`, from node 1 with `Invoke-Command`. The cut in this chapter applies to node 2 only. Do not run it on node 1.
- Node 2 has one network adapter, named `Ethernet`. The cut disables it, so any session that reaches node 2 over the network ends for 7 minutes.

## Terms used in this tutorial

- **Failover:** the process in which the remaining nodes of a cluster take over the work of a node that failed. This definition is Microsoft's.
- **Isolated:** the state of a node that has left the active cluster membership but still hosts its VM roles. Microsoft's page says "The node is no longer in an active membership" and "The node continues to host the VM role".
- **Unmonitored:** the state of a VM that the cluster service no longer monitors, because its node is isolated.
- **Resiliency period:** the time the cluster lets a VM run on an isolated node before it fails the VM over. The cluster property `ResiliencyDefaultPeriod` sets it, in seconds.
- **Scheduled task:** a Windows job that the Task Scheduler runs at a set trigger. A task that runs as `SYSTEM` keeps running when the network session that registered it ends.

## Why this chapter does not stop the cluster service

`Stop-Service ClusSvc -Force` on node 2 did not cause a failover. The cluster drained node 2 first: events 1828 and 1641 (reason `node drain`) were logged, and Hyper-V live-migrated the VM to node 1 with a blackout of 0.4 seconds. The VM did not restart.
<!-- ev: drain-events -->

Ending the `clussvc` process on node 2 with `Stop-Process -Force` did not cause a failover either. Node 2 was `Down` for 15 seconds and rejoined by itself, and the VM role stayed owned by node 2.
<!-- ev: kill-clussvc -->

In both cases node 2 could still talk to the network, so the cluster did not see a node that was lost. A failover needs the other nodes to lose contact with node 2 while node 2 stays up.

## Step 1: Check that the cluster and the storage are healthy

Record the state before the test. A failover test on a cluster that is already unhealthy gives results that cannot be read.

```powershell
Get-ClusterNode | Format-Table Name, State
Get-StoragePool -IsPrimordial $false | Format-Table FriendlyName, HealthStatus, OperationalStatus
Get-VirtualDisk | Format-Table FriendlyName, ResiliencySettingName, HealthStatus, OperationalStatus
Get-StorageJob | Format-Table Name, JobState, PercentComplete
```

```text
Name            State
----            -----
poc-s2d-bm-spik    Up
s2d-bm-n2          Up

FriendlyName          HealthStatus OperationalStatus
------------          ------------ -----------------
S2D on S2D-BM-CLUSTER Healthy      OK

FriendlyName ResiliencySettingName HealthStatus OperationalStatus
------------ --------------------- ------------ -----------------
S2D-CSV      Mirror                Healthy      OK
```
<!-- ev: baseline -->

Both nodes were `Up`, the pool and `S2D-CSV` were `Healthy`, and `Get-StorageJob` listed no jobs.

Failover Cluster Manager lists the cluster's disks under **Storage**, **Disks**. Look at **Status** and **Owner Node**. The picture was taken after chapter 23, so it also lists `poc-s2d-bm-vol-02`, owned by node 2.

![Failover Cluster Manager, Storage, Disks (2): Cluster Virtual Disk (poc-s2d-bm-vol-02) owned by s2d-bm-n2 and Cluster Virtual Disk (S2D-CSV) owned by poc-s2d-bm-spik, both Online and assigned to Cluster Shared Volume.](images/22/console-fcm-disks.png)

## Step 2: Make sure the VM runs on node 2

The test cuts node 2, so the VM must run there. If the role is on node 1, live-migrate it with the command from chapter 21.

```powershell
Move-ClusterVirtualMachineRole -Name poc-s2d-bm-vm-01 -Node s2d-bm-n2 -MigrationType Live | Format-Table Name, OwnerNode, State
Get-ClusterGroup | Where-Object GroupType -eq VirtualMachine | Sort-Object OwnerNode | Format-Table Name, OwnerNode, State
```

```text
Name             OwnerNode  State
----             ---------  -----
poc-s2d-bm-vm-01 s2d-bm-n2 Online

Name             OwnerNode        State
----             ---------        -----
TestVM-02        poc-s2d-bm-spik Online
TestVM-01        poc-s2d-bm-spik Online
poc-s2d-bm-vm-01 s2d-bm-n2       Online
```
<!-- ev: move-to-n2 -->

`poc-s2d-bm-vm-01` was `Online` on node 2. The test VMs `TestVM-01` and `TestVM-02` were on node 1.

## Step 3: Read the cluster's resiliency settings

The cluster decides when to fail a VM over from cluster properties. Read them first, so that you know how long to wait.

```powershell
Get-Cluster | Format-List ResiliencyDefaultPeriod, QuarantineThreshold, CrossSubnetThreshold, CrossSubnetDelay
```

`ResiliencyDefaultPeriod` was 240, `QuarantineThreshold` 3, `CrossSubnetThreshold` 20 and `CrossSubnetDelay` 1000. `ResiliencyDefaultPeriod` is the number of seconds the cluster lets VMs run on an isolated node. Microsoft's page lists 240 as its default. The cut in step 5 lasts 420 seconds, longer than 240 seconds plus the time the cluster needs to react.
<!-- ev: settings -->

## Step 4: Register the two scheduled tasks on node 2

Cutting node 2's only adapter ends any session that runs the command. A scheduled task runs as `SYSTEM` on node 2 itself, so it can disable the adapter, wait, and enable it again without a session. The script registers two tasks.

- `NetCut` disables the adapter `Ethernet`, waits 420 seconds and enables it again.
- `NetRestoreAtBoot` runs at startup and enables the adapter. If node 2 restarts while the adapter is disabled, this task brings the network back.

Save this script on node 2 as `C:\Windows\Temp\netcut-setup.ps1`:

```powershell
$ErrorActionPreference = 'Stop'
# Safety net: if the node reboots while the adapter is disabled, enable it at startup.
$a1 = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument '-NoProfile -Command "Enable-NetAdapter -Name Ethernet -Confirm:$false"'
Register-ScheduledTask -TaskName 'NetRestoreAtBoot' -Action $a1 -Trigger (New-ScheduledTaskTrigger -AtStartup) -User 'SYSTEM' -RunLevel Highest -Force | Out-Null
# The cut: disable the only adapter for 420 seconds, then enable it again.
$cmd = '"cut $(Get-Date -Format o)" | Add-Content C:\Windows\Temp\netcut.log; Disable-NetAdapter -Name Ethernet -Confirm:$false; Start-Sleep -Seconds 420; Enable-NetAdapter -Name Ethernet -Confirm:$false; "restored $(Get-Date -Format o)" | Add-Content C:\Windows\Temp\netcut.log'
$a2 = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -Command $cmd"
Register-ScheduledTask -TaskName 'NetCut' -Action $a2 -User 'SYSTEM' -RunLevel Highest -Force | Out-Null
"tasks registered"
```

Run it on node 2 from node 1:

```powershell
Invoke-Command -ComputerName s2d-bm-n2 -FilePath C:\Windows\Temp\netcut-setup.ps1
```

The script registered both tasks. The log file `C:\Windows\Temp\netcut.log` was not written in the test, because the quoting of the `-Command` text dropped the two log commands. The adapter disable and enable worked.
<!-- ev: tasks -->

## Step 5: Start the cut and watch from node 1

Start the `NetCut` task on node 2. This is the last command you can send to node 2 until the cut ends.

```powershell
Invoke-Command -ComputerName s2d-bm-n2 -ScriptBlock { Start-ScheduledTask -TaskName NetCut }
```

Then poll from node 1 every 15 seconds and print a line only when the state changes. The loop reads each node's state, the VM role and the VM resource.

```powershell
$prev = ''
while ($true) {
    $n = Get-ClusterNode | ForEach-Object { "$($_.Name)=$($_.State)" }
    $g = Get-ClusterGroup poc-s2d-bm-vm-01
    $r = Get-ClusterResource 'Virtual Machine poc-s2d-bm-vm-01'
    $line = "{0} | group={1} owner={2} | resource={3}" -f ($n -join ' '), $g.State, $g.OwnerNode.Name, $r.State
    if ($line -ne $prev) { "{0} {1}" -f (Get-Date -Format HH:mm:ss), $line; $prev = $line }
    Start-Sleep 15
}
```

The loop printed three lines. Press Ctrl+C when node 2 is `Up` again.

```text
07:29:01 poc-s2d-bm-spik=Up s2d-bm-n2=Down | group=Online owner=s2d-bm-n2 | resource=Online
07:32:11 poc-s2d-bm-spik=Up s2d-bm-n2=Down | group=Online owner=poc-s2d-bm-spik | resource=Online
07:35:03 poc-s2d-bm-spik=Up s2d-bm-n2=Up | group=Online owner=poc-s2d-bm-spik | resource=Online
```
<!-- ev: watch -->

At 07:29:01 node 2 was `Down` and the VM role still showed node 2 as owner. At 07:32:11 the role was owned by node 1 and `Online`. At 07:35:03 node 2 was `Up`. The VM role stayed with node 2 for about 4 minutes after the cut and then moved to node 1.

## Step 6: Read the cluster events

The `System` log on node 1 records each stage with an event ID. Read the Failover Clustering events from 07:28 to 07:33.

```powershell
Get-WinEvent -FilterHashtable @{LogName='System'; ProviderName='Microsoft-Windows-FailoverClustering'; StartTime='2026-11-26 07:28:00'; EndTime='2026-11-26 07:33:00'} |
    Sort-Object TimeCreated |
    ForEach-Object { "{0} {1} {2}" -f $_.TimeCreated.ToString('HH:mm:ss'), $_.Id, ($_.Message -replace '\s+',' ') }
```

Set `StartTime` and `EndTime` to a window around your own cut. The test showed these lines, with long messages cut:

```text
07:28:01 1127 Cluster network interface 'poc-s2d-bm-spik - Ethernet' for cluster node 'poc-s2d-bm-spik' on network 'Cluster Network 1' failed.
07:28:01 1130 Cluster network 'Cluster Network 1' is down. None of the available nodes can communicate using this network.
07:28:02 1135 Cluster node 's2d-bm-n2' was removed from the active failover cluster membership. The Cluster service on this node may have stopped. This could also be due to the node having lost communication...
07:28:02 1681 Virtual machines on node 's2d-bm-n2' have entered an unmonitored state. The virtual machines health will be monitored again once the node returns from an isolated state or may failover ...
07:28:02 1673 Cluster node 's2d-bm-n2' has entered the isolated state.
07:32:02 1680 Cluster node 's2d-bm-n2' has exited the isolated state.
07:32:02 1682 Virtual machine 'poc-s2d-bm-vm-01' which was unmonitored on the isolated node ... has been failed over to another node. The health of the virtual machine is once again being monitored.
```
<!-- ev: events -->

Event 1135 removed node 2 from the cluster membership at 07:28:02. Events 1673 and 1681 marked node 2 as isolated and its VMs as unmonitored at the same second. Event 1682 failed the VM over at 07:32:02, exactly 240 seconds later, which is the `ResiliencyDefaultPeriod` from step 3. Microsoft's page says that when the isolated node keeps having communication failures, the VM "is failed over to a suitable node in the cluster, and the node is now moved to a Down state."
<!-- ev: resiliency-source -->

## Step 7: Check that node 2 rejoined and storage is healthy

After 420 seconds the `NetCut` task enabled the adapter, and node 2 rejoined the cluster without a command from you. Read the nodes, the storage jobs and the virtual disks.

```powershell
Get-ClusterNode | Format-Table Name, State
Get-StorageJob
Get-VirtualDisk | Format-Table FriendlyName, HealthStatus, OperationalStatus
```

Both nodes were `Up` at 07:35:03. `Get-StorageJob` showed no running job. `S2D-CSV` and `poc-s2d-bm-vol-02` were `Healthy` and `OK`, so the mirror needed no repair after the 7-minute outage.
<!-- ev: after-cut -->

## Step 8: Check that the VM restarted

A failover restarts the VM on the new node. A live migration does not. Read the VM's uptime on node 1.

```powershell
Get-VM poc-s2d-bm-vm-01 | Format-Table Name, State, Uptime
```

The VM was `Running` with an uptime of 3 minutes 15 seconds, read at about 07:35:17. That puts its start at about 07:32:02, the time of event 1682, so the VM restarted on node 1.
<!-- ev: restart -->

## Step 9: Remove the scheduled tasks

Both tasks stay on node 2 until you unregister them. Remove them so that the lab keeps no unused tasks.

```powershell
Invoke-Command -ComputerName s2d-bm-n2 -ScriptBlock { Unregister-ScheduledTask -TaskName NetCut, NetRestoreAtBoot -Confirm:$false; Get-ScheduledTask -TaskName NetCut, NetRestoreAtBoot -ErrorAction SilentlyContinue }
```

Both tasks were unregistered after the test.
<!-- ev: cleanup -->

## If it fails

- **Node 2 stays `Down` after 7 minutes.** The `NetCut` task enables the adapter after 420 seconds. Check on the console of node 2 that the adapter `Ethernet` is enabled, and that the `NetCut` task finished.
- **The VM role is still on node 2 after 4 minutes.** The cluster fails the VM over only after the resiliency period of step 3. Check `ResiliencyDefaultPeriod` again, and wait for event 1682.

## Next steps

The VM `poc-s2d-bm-vm-01` is on node 1 and the two tasks are gone, so nothing else needs clean-up.

- [Add and grow a volume in Storage Spaces Direct](23-add-and-grow-a-volume-in-s2d.md) creates a second volume on the pool and makes it larger.

## Where these come from

- Failover Clustering, Microsoft Learn: [https://learn.microsoft.com/en-us/windows-server/failover-clustering/failover-clustering-overview](https://learn.microsoft.com/en-us/windows-server/failover-clustering/failover-clustering-overview)
- Virtual Machine Compute Resiliency in Windows Server 2016, Microsoft Community Hub: [https://techcommunity.microsoft.com/blog/failoverclustering/virtual-machine-compute-resiliency-in-windows-server-2016/372027](https://techcommunity.microsoft.com/blog/failoverclustering/virtual-machine-compute-resiliency-in-windows-server-2016/372027)
- Move-ClusterVirtualMachineRole, Microsoft Learn: [https://learn.microsoft.com/en-us/powershell/module/failoverclusters/move-clustervirtualmachinerole](https://learn.microsoft.com/en-us/powershell/module/failoverclusters/move-clustervirtualmachinerole)
