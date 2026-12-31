# Run the Hyper-V platform: the operations calendar


This page lists each routine task of the Hyper-V platform on IBM Cloud, how often to run it, and the chapter that holds its tested procedure.

A task with no procedure in this series says so.

The frequencies are the author's suggestion for a three-node production cluster. Microsoft and IBM do not set them, except where a row says otherwise. Change them to match your own change and audit rules.

![The recurring tasks as a flow: every day, every week, every month and every quarter in sequence, and a separate group of tasks that an event triggers.](images/ref/reference-operations-calendar.drawio.svg)

The diagram shows the schedule from the shortest to the longest interval. Callout 1 is the daily tasks: read the alerts and check nodes, roles and storage. Callout 2 is the weekly tasks: review capacity and check that backups succeed. Callout 3 is the monthly tasks: patch the nodes with CAU, patch the domain controller and the witness VSI, and restore one VM from backup. Callout 4 is the quarterly tasks: live-migrate a VM and drain a node, test the loss of a zone, and test disaster recovery. Callout 5 groups the tasks that an event triggers instead of a schedule: after a change, and when a key or password changes. [Download the editable diagram](images/ref/reference-operations-calendar.drawio.svg).

## Terms used in this page

- **Runbook:** the chapter or page of this series that holds the commands of a task and the result to expect.
- **Health Service:** the Windows Server service that watches a Storage Spaces Direct cluster and raises faults. Chapter 29 reads it.
- **CAU (Cluster-Aware Updating):** a Windows Server feature that installs updates on each cluster node in turn, moving the node's VMs away first.
- **DR (disaster recovery):** running the workload from a second region after the first region is lost.

## Every day

| Task | What it does | Runbook | In this series |
|---|---|---|---|
| Read the alerts | Open the events with the source `HvMonitor` in IBM Cloud Logs, or the Application log of a node. Event `1001` is a new fault and `1002` clears it. A scheduled task on each node writes them every 5 minutes. | [Chapter 29](29-monitor-the-hyper-v-cluster-and-alert-on-faults.md), steps 4 to 9 | Tested |
| Check the nodes, roles and storage | Read the node states, the roles that are not `Online`, the storage pool, the volumes and the repair jobs. | [Chapter 29](29-monitor-the-hyper-v-cluster-and-alert-on-faults.md), steps 1 and 2 | Tested |

## Every week

| Task | What it does | Runbook | In this series |
|---|---|---|---|
| Review capacity | Read the free space of the pool and of each volume, and the memory left on each node. Grow a volume before it is full. | [Chapter 23](23-add-and-grow-a-volume-in-s2d.md), and [chapter 40](40-send-host-metrics-to-ibm-cloud-monitoring.md), step 7, for a free-space alert | Volume growth tested; the alert was created and has not fired |
| Check that backups succeed | Read the result of each backup job and the age of the newest restore point of each VM. | [Chapter 36](36-back-up-and-restore-a-clustered-vm-with-veeam.md), steps 3 to 5 | Backups tested; no scheduled check of the results |

## Every month

| Task | What it does | Runbook | In this series |
|---|---|---|---|
| Patch the nodes | Run CAU in self-updating mode, not from the domain controller. A domain controller in the same subnet as the cluster addresses cannot reach them, and CAU run from it failed with "Could not open cluster" (`HV-NET-REQD-004`). | `HV-MGT-REQD-005` in the [reference architecture](reference-architecture.md) | Tested with a cumulative update on three nodes; the firmware step is not tested |
| Patch the domain controller and the witness VSI | One at a time, outside a cluster update, so that the witness vote and the domain are never down together. | None | Not covered |
| Restore one VM from backup | Restore a VM to a test name, start it, and delete it. A backup that was never restored is not proven. | [Chapter 36](36-back-up-and-restore-a-clustered-vm-with-veeam.md), step 6 | Restore to a new name tested |

## Every quarter

| Task | What it does | Runbook | In this series |
|---|---|---|---|
| Live-migrate a VM and drain a node | Move a running VM to another node, then drain a node and resume it. | [Chapter 21](21-live-migrate-a-vm-between-nodes.md) and [chapter 22](22-test-node-failover-in-the-cluster.md) | Tested |
| Test the loss of a zone | Power off the node of one zone and read the timeline. Check that the cluster IP answers from outside the subnet. | [Chapter 31](31-test-a-zone-loss-with-a-witness-in-a-third-zone.md) | Tested once, on three nodes |
| Test disaster recovery | Fail a VM over to the second region and back. | [Chapter 37](37-replicate-vms-to-a-second-region-with-veeam.md), steps 3 to 6 | Failover and failback tested; the loss of the first region is not tested |

## After a change

| Task | What it does | Runbook | In this series |
|---|---|---|---|
| Validate the cluster | Run the cluster validation tests after a hardware, network or storage change. | [Chapter 19](19-validate-the-failover-cluster.md) | Tested |
| Add a node | Add a node to the cluster and check the pool and the quorum. | [Chapter 17](17-add-a-third-node-to-the-cluster.md) | Tested |

## When a key or password changes

| Task | What it does | Runbook | In this series |
|---|---|---|---|
| Replace the ingestion key of the Logging agent | The agent signs in to IBM Cloud Logs with an ingestion API key that sits in the settings of the agent service on each node. Create a new key, put it on both nodes, restart the service, and delete the old key. | [Chapter 29](29-monitor-the-hyper-v-cluster-and-alert-on-faults.md), steps 7 and 8 | Install tested; replacement not tested |
| Rotate the domain and local administrator passwords | Change them on the domain controller and on each node. | None | Not covered |

The route script of [chapter 31](31-test-a-zone-loss-with-a-witness-in-a-third-zone.md) has no key to rotate. It signs in with a trusted profile (`HV-AVL-REQD-006`).

## Next steps

- Read [Monitor a Hyper-V S2D cluster and alert on faults](29-monitor-the-hyper-v-cluster-and-alert-on-faults.md) for the daily checks and the alerts.
- Read [Design Hyper-V clusters on IBM Cloud VPC bare metal](reference-architecture.md) for the requirements that the monthly patching row cites.

## Where these come from

- The chapters and reference architecture rows named in each row of the tables, which hold the tested procedure and its result.
