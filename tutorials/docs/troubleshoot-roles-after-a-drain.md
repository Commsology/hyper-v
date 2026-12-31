# Why do VM roles not come back to a node after a drain?


After a node is drained and resumed, some VM roles stay on the other nodes. This page says what brings roles back and how to move the rest by hand.

![Failover cluster S2D-BM-CLUSTER. Draining node 3 live-migrates its roles TestVM-01 and TestVM-02 to node 2 with a blackout of 0.5 to 1.3 seconds. Resuming node 3 with Resume-ClusterNode -Failback Immediate returns them.](images/ts/troubleshoot-roles-after-a-drain.drawio.svg)

The diagram shows the order. Callout 1 is node 3 with the roles `TestVM-01` and `TestVM-02`. Callout 2 is `Suspend-ClusterNode -Drain`, which live-migrates the roles with a blackout of 0.5 to 1.3 seconds. Callout 3 is node 2, where the roles wait. Callout 4 is `Resume-ClusterNode -Failback Immediate`, which returns the roles after the node is resumed. [Download the editable diagram](images/ts/troubleshoot-roles-after-a-drain.drawio.svg).

## Terms used in this page

- **Drain:** moving the roles off a node so that it can be serviced. `Suspend-ClusterNode -Drain` does it.
- **Failback:** returning the roles that a drain moved to the node they came from.
- **Role:** a clustered workload. A VM role is a cluster group of the type `VirtualMachine`.
- **Live migration:** moving a running VM to another node with a blackout of about a second.

## What's happening

List the VM roles and their owners before the drain and after the resume:

```powershell
Get-ClusterGroup | Where-Object GroupType -eq VirtualMachine | Sort-Object Name | Format-Table Name,OwnerNode,State -AutoSize
```

On the lab cluster, three tests gave these results:

- Node 3 held two online roles. After `Suspend-ClusterNode -Drain -Wait` both were on node 2. After `Resume-ClusterNode -Failback Immediate` both were back on node 3 within 30 seconds. 
- Node 1 held three online roles and two offline roles. After the drain the three online roles were on nodes 2 and 3. After `Resume-ClusterNode -Failback Immediate` all five roles, the offline ones included, were owned by node 1 within 30 seconds. The offline roles never left node 1. 
- After `Suspend-ClusterNode -Drain` and a resume with no `-Failback`, both roles of node 3 were still on node 2 two minutes later. 

An earlier test on 30 November 2026 gave a worse result: after a resume with `-Failback Immediate`, five of eight roles returned after 10 minutes, and three had to be moved by hand. That shortfall did not appear in the three tests listed here, so its cause is not known. 

## Why it's happening

A drain moves the roles away. A role comes back on its own only when the node is resumed with `-Failback Immediate`; without it, the roles stay where the drain put them. Failback also depends on the cluster being able to move each role at that moment, and the lab saw one case where it did not finish for three of eight roles. 

## How to fix it

1. List the roles and compare their owners with the list from before the drain.
2. If the node is already resumed and roles are missing, move each one back with a live migration. On the lab cluster each role was back on node 3 and `Online` after the command, with a blackout of about a second:

   ```powershell
   Move-ClusterVirtualMachineRole -Name TestVM-01 -Node POC-S2D-BM-N3 -MigrationType Live
   ```

3. At the next drain, resume with the failback option, and check the owners again after 30 seconds:

   ```powershell
   Resume-ClusterNode -Name POC-S2D-BM-N3 -Failback Immediate
   ```

Not tested: setting preferred owners on the roles to force failback, and a drain of a node that holds more than five online roles.

## Next steps

- Read [Why is a cluster node quarantined and not rejoining?](troubleshoot-node-quarantined.md) for a node that does not rejoin after its Cluster Service fails.
- Read [Back up and restore a clustered VM with Veeam](36-back-up-and-restore-a-clustered-vm-with-veeam.md) for the backup behaviour around a drain.

## Where these come from

- The lab's own runs on the three-node cluster on 9 December 2026 and 30 November 2026, recorded in the evidence file of this page. No vendor page was cited for these results.
