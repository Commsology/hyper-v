# Why does a cluster volume show redirected I/O?

<!-- evidence: executed -->

A cluster shared volume reports FileSystemRedirected with the reason FileSystemReFs on every node. This page says when that is normal and when it is a fault.

![Failover cluster with a cluster shared volume, three nodes and the storage pool. Each node reports FileSystemRedirected with the reason FileSystemReFs, which is normal; BlockRedirected on a node means that node lost storage connectivity.](images/ts/troubleshoot-csv-redirected-io.drawio.svg)

The diagram shows where the state appears. Callout 1 is the cluster shared volume, formatted with ReFS; the lab cluster has three. Callout 2 is each node, which reports `FileSystemRedirected` with the reason `FileSystemReFs`, and this state is normal. Callout 3 is the storage pool; a `BlockRedirected` state on a node means that node lost storage connectivity. [Download the editable diagram](images/ts/troubleshoot-csv-redirected-io.drawio.svg).

## Terms used in this page

- **Cluster shared volume (CSV):** a volume that every node of the failover cluster can read and write at the same time.
- **Redirected I/O:** a state in which a node sends its disk requests for a volume through another node.
- **File system redirected I/O:** redirection for one whole volume, for example during a backup that takes a CSV snapshot.
- **Block redirected I/O:** redirection at the level of file blocks, for example when storage connectivity to a volume is lost.
- **ReFS (Resilient File System):** the Windows file system that the volumes use.

## What's happening

`Get-ClusterSharedVolumeState` reports the state of each volume on each node:

```powershell
Get-ClusterSharedVolumeState | Format-Table Name,Node,StateInfo,FileSystemRedirectedIOReason,BlockRedirectedIOReason
```

For all three volumes of the lab cluster, on all three nodes, the output shows `StateInfo` `FileSystemRedirected` and `FileSystemRedirectedIOReason` `FileSystemReFs`. <!-- ev: state -->

## Why it's happening

The volumes are formatted with ReFS. Microsoft states that "CSVs formatted with ReFS on SANs operate in redirected I/O mode" ([Use Cluster Shared Volumes](https://learn.microsoft.com/en-us/windows-server/failover-clustering/failover-cluster-csvs)). That sentence is about SAN storage. The same page does not describe the state of Storage Spaces Direct volumes. On the lab cluster the state read `FileSystemRedirected` with the reason `FileSystemReFs` for every volume.

`Set-ClusterSharedVolumeState -StateInfo Direct` on one volume of the lab cluster did not change the state: the output afterwards still read `FileSystemRedirected` with the reason `FileSystemReFs`.

Microsoft separates two redirected states. File system redirection is per volume, and Microsoft's examples are a backup that takes a CSV snapshot and a volume set to redirected mode by hand. Block redirection is at the file-block level, and Microsoft's example is that "storage connectivity is lost to a volume" ([Use Cluster Shared Volumes](https://learn.microsoft.com/en-us/windows-server/failover-clustering/failover-cluster-csvs)). A `BlockRedirectedIOReason` other than `NotBlockRedirected`, or a `StateInfo` of `BlockRedirected`, points to lost storage connectivity on that node.

## How to fix it

1. Read the state of every volume on every node with `Get-ClusterSharedVolumeState`.
2. If `StateInfo` is `FileSystemRedirected` with `FileSystemRedirectedIOReason` `FileSystemReFs` and the volume is `Online`, no action is needed.
3. If `StateInfo` reads `BlockRedirected`, check the node's connection to the pool: run `Get-StorageSubSystem -FriendlyName Cluster* | Get-StorageHealthReport` and `Get-PhysicalDisk` on that node, and the node's state with `Get-ClusterNode`. A block redirected state was not produced on the lab cluster, so the fix is not tested.

## Next steps

- Read [Why is a storage repair job stuck at Suspended?](troubleshoot-storage-repair-job-stuck.md) if a volume is also `Degraded`.
- Read [Check limits and support for Hyper-V on IBM Cloud VPC](reference-limits-and-support.md) for the limits of the storage design.

## Where these come from

- [Use Cluster Shared Volumes in a failover cluster](https://learn.microsoft.com/en-us/windows-server/failover-clustering/failover-cluster-csvs), Microsoft.
- The lab's own runs of `Get-ClusterSharedVolumeState` and `Set-ClusterSharedVolumeState`, recorded in the evidence file of this page.
