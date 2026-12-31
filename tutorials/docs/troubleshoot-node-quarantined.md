# Why is a cluster node quarantined and not rejoining?


A node shows `Down` with the status `Quarantined` and its Cluster Service stays stopped. This page says why, and how to bring it back without waiting.

![Failover cluster S2D-BM-CLUSTER. Node 3's Cluster Service ends three times in an hour. The cluster quarantines the node, with a threshold of 3 and a duration of 7200 seconds. The roles of node 3 restart on node 2. The administrator clears the quarantine with Start-ClusterNode.](images/ts/troubleshoot-node-quarantined.drawio.svg)

The diagram shows the sequence. Callout 1 is node 3, whose Cluster Service ends three times in an hour. Callout 2 is the quarantine, set by the cluster properties `QuarantineThreshold` (3) and `QuarantineDuration` (7200 seconds). Callout 3 is node 2, where the roles of node 3 restart. Callout 4 is the administrator, who clears the quarantine with `Start-ClusterNode -ClearQuarantine`. [Download the editable diagram](images/ts/troubleshoot-node-quarantined.drawio.svg).

## Terms used in this page

- **Quarantine:** a state in which the cluster keeps a node out of the cluster, with its Cluster Service stopped, because the service failed too often.
- **Cluster Service (`ClusSvc`):** the Windows service that makes a server a cluster node.
- **Role:** a clustered workload, such as a VM, that the cluster restarts on another node when its node fails.

## What's happening

`Get-ClusterNode` shows the state, and `StatusInformation` shows the reason:

```powershell
Get-ClusterNode | Format-Table Name,State,StatusInformation -AutoSize
Get-Cluster | Format-List QuarantineThreshold,QuarantineDuration
```

On the lab cluster the properties read `QuarantineThreshold` 3 and `QuarantineDuration` 7200. After the Cluster Service of node 3 was ended three times within 56 seconds, node 3 rejoined for about 30 seconds, then its service stopped. The node read `Down` with the status `Quarantined`, and the two VM roles that it owned restarted on node 2. 

The System event log of the node shows two events:

- Event 7024 from the Service Control Manager: "The operation failed because the requested cluster node has been quarantined".
- Event 7031: the Cluster Service "terminated unexpectedly. It has done this 4 time(s). The following corrective action will be taken in 7155000 milliseconds: Restart the service." That is about 1 hour 59 minutes, so the node would have come back on its own after the quarantine duration. 

## Why it's happening

The cluster counts how often a node's Cluster Service fails. When the count reaches `QuarantineThreshold` within an hour, the cluster quarantines the node for `QuarantineDuration` seconds and does not let it rejoin. The node then cannot take roles back until the time is over or an administrator clears the quarantine. In the lab run each failure was caused on purpose, by ending the `clussvc` process. A real quarantine has a cause that is still there, such as a crashing driver or a damaged cluster database, and clearing the quarantine does not remove it. 

## How to fix it

1. Find out why the service failed. Read the System event log of the node for events from `FailoverClustering` and the Service Control Manager, and run `Get-ClusterLog -Node <name> -TimeSpan 120` for the cluster log. Do not skip this step: a node that is cleared while the cause remains is quarantined again after three more failures.
2. Clear the quarantine and start the node. On the lab cluster the node read `Joining` at once and `Up` with the status `Normal` within 10 seconds:

   ```powershell
   Start-ClusterNode -Name POC-S2D-BM-N3 -ClearQuarantine
   ```

3. Move the roles back. The roles that restarted on node 2 stayed there after the node returned. Live-migrate each one back:

   ```powershell
   Move-ClusterVirtualMachineRole -Name TestVM-01 -Node POC-S2D-BM-N3 -MigrationType Live
   ```

   On the lab cluster both roles were back on node 3 and `Online` after this command. 

Do not raise `QuarantineThreshold` to avoid the state. The threshold is what stops a node that keeps failing from taking its roles down with it each time it rejoins.

## Next steps

- Read [Why do VM roles not come back to a node after a drain?](troubleshoot-roles-after-a-drain.md) for the planned way to take a node out and bring its roles back.
- Read [Test node failover in the cluster](22-test-node-failover-in-the-cluster.md) for what the cluster does when a node fails once.

## Where these come from

- The lab's own run on the three-node cluster on 9 December 2026, recorded in the evidence file of this page. No vendor page was cited for these causes.
