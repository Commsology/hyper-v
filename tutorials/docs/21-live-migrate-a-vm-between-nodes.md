# Live-migrate a running VM between Hyper-V cluster nodes

<!-- evidence: executed where=S2D-BM-CLUSTER lab, eu-de date=2026-11-26 -->

Move the running VM poc-s2d-bm-vm-01 to the other Hyper-V cluster node with live migration, then read the cluster state and events that record the move.

Time: 30 minutes. This is the second chapter of the series "Run VMs on the lab". By the end you will have:

- moved the running VM from node 1 to node 2 with `Move-ClusterVirtualMachineRole`;
- a log of the cluster role's owner and state taken during the move;
- the Hyper-V events for the move, including the blackout time;
- moved the VM back to node 1.

![The cluster role poc-s2d-bm-vm-01 moves from node 1 to node 2 in 5.8 seconds while its disk stays at the same path on S2D-CSV, and the VM then moves back.](images/21/live-migration.drawio.svg)

The diagram shows the move. Callout 1 is the role on node 1 before the move (step 1). Callout 2 is the live migration setting of node 1 (step 2). Callout 3 is the VM disk on the shared volume, at the same path before and after the move (step 3). Callout 4 is the log of the role's owner and state, with the three states Online, Pending and Online (steps 4 and 6). Callout 5 is the live migration to node 2 (step 5). Callout 6 is the Hyper-V events on the two nodes (step 8). Callout 7 is the move back to node 1 (step 9). [Download the editable diagram](images/21/live-migration.drawio.svg).
<!-- ev: diagram -->

## Before you begin

- Chapter 20 is done. The VM `poc-s2d-bm-vm-01` is a cluster role and is running.
- You are signed in to a node as the domain administrator of `poc-s2d-bm.local` in PowerShell run as administrator, with a password logon. Cluster commands then run locally and need no second hop.
- Both nodes are `Up`.

## Terms used in this tutorial

- **Live migration:** a Hyper-V feature that moves a running VM from one host to another without perceived downtime. In a cluster, the move is a change of the VM's role owner.
- **Cluster role owner:** the cluster node that currently runs a role. The VM runs on its role's owner.
- **Migration type:** the parameter of `Move-ClusterVirtualMachineRole` that chooses between live migration and the options that pause, save or turn off the VM first.
- **Blackout time:** the period, reported in a Hyper-V event, in which the VM was unavailable during the move.
- **CredSSP:** the authentication method that the node uses for live migration in this lab. `Get-VMHost` reports it.

## Step 1: Find the node that runs the VM

Read the owner of the VM's role. Step 5 moves the VM to the other node.

```powershell
Get-ClusterGroup poc-s2d-bm-vm-01 | Format-Table Name, OwnerNode, State
```

```text
Name             OwnerNode        State
----             ---------        -----
poc-s2d-bm-vm-01 poc-s2d-bm-spik Online
```
<!-- ev: owner-before -->

Node 1, `poc-s2d-bm-spik`, owned the role, and it was `Online`.

Failover Cluster Manager shows the owner under **Roles**, in the **Owner Node** column. The picture shows the lab today, after step 9 moved the VM back: node 1 owns the role. After step 5 the same column reads `s2d-bm-n2`. The lab was not moved again for this picture.

![Failover Cluster Manager, Roles (18): the role poc-s2d-bm-vm-01 is Running with owner node poc-s2d-bm-spik, which is node 1. The Move action is in the Actions pane.](images/21/console-fcm-roles-owner.png)

## Step 2: Check that the node allows live migration

`Get-VMHost` reports the node's live migration settings. Live migration must be enabled on both nodes.

```powershell
Get-VMHost | Format-List VirtualMachineMigrationEnabled, VirtualMachineMigrationAuthenticationType, VirtualMachineMigrationPerformanceOption, MaximumVirtualMachineMigrations
```

```text
VirtualMachineMigrationEnabled            : True
VirtualMachineMigrationAuthenticationType : CredSSP
VirtualMachineMigrationPerformanceOption  : Compression
MaximumVirtualMachineMigrations           : 1
```
<!-- ev: host-settings -->

Live migration was enabled on node 1 (`True`), with CredSSP authentication, the `Compression` performance option and one migration at a time.

## Step 3: Check where the VM's disk is

The disk file of a clustered VM must be on the cluster's shared disk, so that either node can open it. Check where the VM's disk is.

```powershell
Get-VMHardDiskDrive -VMName poc-s2d-bm-vm-01 | Format-Table Path
```

```text
Path
----
C:\ClusterStorage\S2D-CSV\poc-s2d-bm-vm-01\poc-s2d-bm-vm-01.vhdx
```
<!-- ev: disk-before -->
<!-- ev: disk-on-shared -->
<!-- ev: lm-def -->

The disk path was on `C:\ClusterStorage\S2D-CSV`, the shared volume.

## Step 4: Start a log of the role's owner and state

The cluster role changes state while the VM moves. Start a background job that writes the owner and state to a file every 300 milliseconds, so that you can read the changes afterwards.

```powershell
$vm  = 'poc-s2d-bm-vm-01'
$log = 'C:\Windows\Temp\poll21.csv'
$job = Start-Job -ArgumentList $vm, $log -ScriptBlock {
    param($vm, $log)
    while ($true) {
        $g = Get-ClusterGroup $vm
        "{0},{1},{2}" -f (Get-Date -Format HH:mm:ss.fff), $g.OwnerNode.Name, $g.State | Add-Content $log
        Start-Sleep -Milliseconds 300
    }
}
```

The command printed nothing. The job ran in the background of the session.

## Step 5: Live-migrate the VM to the other node

`Move-ClusterVirtualMachineRole` with `-MigrationType Live` moves the VM to the node named in `-Node`. The command returns when the move is complete. `Measure-Command` times it.

```powershell
$src = (Get-ClusterGroup $vm).OwnerNode.Name
$dst = (Get-ClusterNode | Where-Object Name -ne $src).Name
$start = Get-Date
$t = Measure-Command { Move-ClusterVirtualMachineRole -Name $vm -Node $dst -MigrationType Live | Format-Table Name, OwnerNode, State | Out-String | Write-Output }
"move took $([math]::Round($t.TotalSeconds,1)) s"
Stop-Job $job; Remove-Job $job
```

```text
move took 5.8 s
```
<!-- ev: move -->
<!-- ev: move-cmd -->

The move to node 2, `s2d-bm-n2`, took 5.8 seconds.

## Step 6: Read the log of the move

Print the log, keeping only the lines where the owner or the state changed from the line before.

```powershell
$prev = ''
Get-Content $log | ForEach-Object { $k = ($_ -split ',',2)[1]; if ($k -ne $prev) { $_; $prev = $k } }
```

```text
07:05:54.672,poc-s2d-bm-spik,Online
07:05:55.710,poc-s2d-bm-spik,Pending
07:05:59.718,s2d-bm-n2,Pending
07:06:01.188,s2d-bm-n2,Online
```
<!-- ev: poll -->

The role stayed on node 1 and `Online`, went `Pending` for 5.5 seconds, changed owner to `s2d-bm-n2` while still `Pending`, and was `Online` on node 2 again.

## Step 7: Check the VM on the new node

Read the role, then the VM on node 2 and its disk.

```powershell
Get-ClusterGroup $vm | Format-Table Name, OwnerNode, State
Get-VM -ComputerName $dst -Name $vm | Format-Table Name, ComputerName, State, Uptime, Status
Get-VMHardDiskDrive -VMName $vm -ComputerName $dst | Format-Table Path
```

```text
Name             OwnerNode  State
----             ---------  -----
poc-s2d-bm-vm-01 s2d-bm-n2 Online

Name             ComputerName   State Uptime           Status
----             ------------   ----- ------           ------
poc-s2d-bm-vm-01 S2D-BM-N2    Running 00:00:04.4040000 Operating normally

Path
----
C:\ClusterStorage\S2D-CSV\poc-s2d-bm-vm-01\poc-s2d-bm-vm-01.vhdx
```
<!-- ev: owner-after -->

The role was owned by `s2d-bm-n2` and the VM was `Running` there. The disk path was the same as before the move. `Uptime` showed 4.4 seconds: the counter started again on the new node, so `Uptime` does not show whether the VM restarted.

The VM's display shows whether it restarted. A restart without a key press ends at the UEFI boot summary, "The boot loader failed". The picture of the display taken on node 2 after the move, with the step 9 script of chapter 20, still showed "Select language settings" from Windows Setup.
<!-- ev: screen-after -->

## Step 8: Read the migration events

Hyper-V recorded the migration in the `Microsoft-Windows-Hyper-V-VMMS-Admin` event log on both nodes. Read the events for the VM on the source and the target.

```powershell
foreach ($n in @($src, $dst)) {
    "--- $n"
    Get-WinEvent -ComputerName $n -FilterHashtable @{LogName='Microsoft-Windows-Hyper-V-VMMS-Admin'; StartTime=$start.AddSeconds(-5)} -ErrorAction SilentlyContinue |
        Where-Object Message -like "*$vm*" | Sort-Object TimeCreated |
        ForEach-Object { "{0} {1} {2}" -f $_.TimeCreated.ToString('HH:mm:ss'), $_.Id, ($_.Message -replace '\s+',' ') }
}
```

```text
--- poc-s2d-bm-spik
07:05:55 20413 The Virtual Machine Management service initiated the live migration of virtual machine 'poc-s2d-bm-vm-01' to destination host 's2d-bm-n2' (VMID <vm-id>).
07:06:00 20415 The Virtual Machine Management service successfully completed the live migration of virtual machine 'poc-s2d-bm-vm-01' with a blackout time of 1.2 seconds (VMID <vm-id>).
--- s2d-bm-n2
07:06:00 20418 The Virtual Machine Management service successfully completed the live migration of virtual machine 'poc-s2d-bm-vm-01' (VMID <vm-id>), received from IP address: '10.10.1.4'.
```
<!-- ev: events -->

Event 20413 on node 1 started the migration. Event 20415 reported it complete with a blackout time of 1.2 seconds. Event 20418 on node 2 reported the VM received from `10.10.1.4`, node 1's address.

## Step 9: Move the VM back to node 1

Move the VM to the node it came from, so that the lab is as chapter 22 expects.

```powershell
Move-ClusterVirtualMachineRole -Name $vm -Node $src -MigrationType Live | Format-Table Name, OwnerNode, State
```

```text
Name             OwnerNode       State
----             ---------       -----
poc-s2d-bm-vm-01 poc-s2d-bm-spik Online
```
<!-- ev: move-back -->

The role returned to node 1 and was `Online`.

## If it fails

- **`Move-ClusterVirtualMachineRole` fails when run from another computer.** Microsoft's page says the cmdlet cannot run remotely without CredSSP. Run it on a node.
- **The log file in step 6 is empty.** The background job in step 4 did not start. Check `Get-Job`, and run step 4 again.

## Next steps

Nothing created in this chapter needs clean-up. The log file `C:\Windows\Temp\poll21.csv` can stay.

- [Test node failover in the Hyper-V cluster](22-test-node-failover-in-the-cluster.md) cuts node 2 off the network and watches the cluster fail the VM over to node 1.

## Where these come from

- Live Migration Overview, Microsoft Learn: [https://learn.microsoft.com/en-us/windows-server/virtualization/hyper-v/manage/live-migration-overview](https://learn.microsoft.com/en-us/windows-server/virtualization/hyper-v/manage/live-migration-overview)
- Move-ClusterVirtualMachineRole, Microsoft Learn: [https://learn.microsoft.com/en-us/powershell/module/failoverclusters/move-clustervirtualmachinerole](https://learn.microsoft.com/en-us/powershell/module/failoverclusters/move-clustervirtualmachinerole)
- Add-ClusterVirtualMachineRole, Microsoft Learn: [https://learn.microsoft.com/en-us/powershell/module/failoverclusters/add-clustervirtualmachinerole](https://learn.microsoft.com/en-us/powershell/module/failoverclusters/add-clustervirtualmachinerole)
