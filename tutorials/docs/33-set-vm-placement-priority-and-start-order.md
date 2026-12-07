# Set VM placement, priority and start order on the cluster

<!-- evidence: executed -->

Set anti-affinity, a preferred owner, a priority and a start order for clustered VMs, and read the cluster's resiliency and VM balancing settings.

Chapter 33 of the series.

By the end of this chapter you will have:

- read the resiliency, quarantine and VM balancing settings of the cluster;
- kept two VMs on different nodes with an anti-affinity class name and seen where the cluster places them;
- set a preferred owner and seen the node that a move without a target picks;
- set a priority and a start order between two VMs with cluster group sets.

![A clustered VM, a generation 2 VM with static memory, has four kinds of setting: an anti-affinity class that keeps partner VMs on different nodes, a preferred owner that names the node a move picks, a priority and group set that order the start, and the cluster's resiliency and balancing settings.](images/33/placement-settings.drawio.svg)

The diagram shows the settings in this chapter. Callout 1 is the anti-affinity class (step 2). Callout 2 is the preferred owner (step 3). Callout 3 is the priority and the group set (step 4). Callout 4 is the resiliency and balancing settings (step 1). [Download the editable diagram](images/33/placement-settings.drawio.svg). <!-- ev: diagram -->

## Before you begin

- You finished [chapter 20](20-create-a-highly-available-vm.md): the cluster has clustered VMs. This chapter uses two of them, `poc-s2d-bm-vm-01` and `poc-s2d-bm-vm-02`, on different nodes.
- Use VMs that belong to you. The steps move VMs and change their cluster settings.
- You can reach the nodes in an SSH session with CredSSP, as in [chapter 14](14-join-the-nodes-and-create-a-failover-cluster.md).

## Terms used in this tutorial

- **Anti-affinity class name:** a label on a clustered role. The cluster tries to keep roles with the same label on different nodes. Microsoft calls it a "soft" block ([Cluster affinity](https://learn.microsoft.com/en-us/windows-server/failover-clustering/cluster-affinity)).
- **Preferred owner:** the node that the cluster picks for a role when you do not name one.
- **Priority:** a number on a clustered role. 3000 is High, 2000 is Medium, 1000 is Low and 0 is No auto start.
- **Cluster group set:** a collection of clustered roles with a start order between collections. A set can depend on another set, and has a startup delay.
- **VM resiliency:** the cluster's handling of a node that is isolated from the rest: how long its VMs keep running and when the node is quarantined.
- **Node fairness:** the cluster's automatic balancing of VMs across nodes. Microsoft calls it VM load balancing.

## Step 1: Read the cluster settings

```powershell
Get-Cluster | Select ResiliencyLevel,ResiliencyDefaultPeriod,QuarantineThreshold,QuarantineDuration,AutoBalancerMode,AutoBalancerLevel
Get-VMHost | Select NumaSpanningEnabled
```

On the lab cluster the values are `AlwaysIsolate`, 240 seconds, a quarantine threshold of 3 and a duration of 7200 seconds, `AutoBalancerMode` 2 and `AutoBalancerLevel` 1, and NUMA spanning `True`. Microsoft describes mode 2 as balancing "upon machine join and every 30 minutes", and level 1 as moving a VM when a host is more than 80 percent loaded ([VM load balancing](https://learn.microsoft.com/en-us/windows-server/failover-clustering/vm-load-balancing-overview)). The cluster can therefore move VMs without a command. <!-- ev: settings -->

Create VMs as generation 2: Microsoft recommends it, and a VM's generation cannot be changed after it is created ([Generation 1 or 2](https://learn.microsoft.com/en-us/windows-server/virtualization/hyper-v/plan/should-i-create-a-generation-1-or-2-virtual-machine-in-hyper-v)). The lab's VMs are generation 2 with 2 vCPU and 4096 MB of static memory. Microsoft states that "You can't use Virtual NUMA and dynamic memory features at the same time" ([Processor performance](https://learn.microsoft.com/en-us/windows-server/administration/performance-tuning/role/hyper-v-server/processor-performance)).

## Step 2: Keep two VMs on different nodes

Give both VMs the same anti-affinity class name. Move the second VM to the node that holds the first, then move it again without naming a node.

```powershell
foreach ($v in 'poc-s2d-bm-vm-01','poc-s2d-bm-vm-02') { (Get-ClusterGroup $v).AntiAffinityClassNames = [string[]]'HvPair' }
Move-ClusterVirtualMachineRole -Name poc-s2d-bm-vm-02 -Node S2D-BM-N2 -MigrationType Live
Move-ClusterVirtualMachineRole -Name poc-s2d-bm-vm-02 -MigrationType Live
(Get-ClusterGroup poc-s2d-bm-vm-02).OwnerNode.Name
```

The first move succeeded and put both VMs on `s2d-bm-n2`. The move without a node put `poc-s2d-bm-vm-02` on `poc-s2d-bm-spik`, the node that holds neither VM. <!-- ev: antiaffinity --> The class name does not stop a move that names a node. Microsoft describes a hard block as the cluster property `ClusterEnforcedAntiAffinity` set to 1, which was not tested.

Remove the class name when you finish: `(Get-ClusterGroup <VM>).AntiAffinityClassNames = $null`.

## Step 3: Set a preferred owner

```powershell
Set-ClusterOwnerNode -Group poc-s2d-bm-vm-01 -Owners POC-S2D-BM-N3
Move-ClusterVirtualMachineRole -Name poc-s2d-bm-vm-01 -MigrationType Live
(Get-ClusterGroup poc-s2d-bm-vm-01).OwnerNode.Name
```

`poc-s2d-bm-vm-01` was on `s2d-bm-n2`; the move without a node put it on `POC-S2D-BM-N3`, the preferred owner. <!-- ev: preferred --> A preferred owner chooses the node of a move that names none. Failover after the loss of a node was not tested with a preferred owner.

Clear the setting with an empty string. `-Owners @()` and `-Owners $null` leave the old value in place:

```powershell
Set-ClusterOwnerNode -Group poc-s2d-bm-vm-01 -Owners ''
```

## Step 4: Set a priority and a start order

Give one VM High priority and the other Low, put each VM in its own group set, and make the second set depend on the first.

```powershell
(Get-ClusterGroup poc-s2d-bm-vm-01).Priority = 3000
(Get-ClusterGroup poc-s2d-bm-vm-02).Priority = 1000
New-ClusterGroupSet -Name HvTier1; New-ClusterGroupSet -Name HvTier2
Add-ClusterGroupToSet -Name HvTier1 -Group poc-s2d-bm-vm-01
Add-ClusterGroupToSet -Name HvTier2 -Group poc-s2d-bm-vm-02
Add-ClusterGroupSetDependency -Name HvTier2 -Provider HvTier1
Get-ClusterGroupSet -Name HvTier1,HvTier2 | Format-Table Name,GroupNames,ProviderNames,StartupDelayTrigger,StartupDelay
```

The priorities read 3000 and 1000. The table shows `HvTier2` with the provider `HvTier1`, and both sets with `StartupDelayTrigger` `Delay` and `StartupDelay` 20. <!-- ev: groupsets --> The start order was not tested with a cold start or a node failure.

Remove the dependency and the sets when you finish. `Remove-ClusterGroupSet` takes `-Name` and has no `-Force` parameter:

```powershell
Remove-ClusterGroupSetDependency -Name HvTier2 -Provider HvTier1
Remove-ClusterGroupFromSet -Name HvTier1 -Group poc-s2d-bm-vm-01; Remove-ClusterGroupFromSet -Name HvTier2 -Group poc-s2d-bm-vm-02
Remove-ClusterGroupSet -Name HvTier1; Remove-ClusterGroupSet -Name HvTier2
(Get-ClusterGroup poc-s2d-bm-vm-01).Priority = 2000; (Get-ClusterGroup poc-s2d-bm-vm-02).Priority = 2000
```

## If it fails

- **A preferred owner stays set after `-Owners @()`:** clear it with `-Owners ''`.
- **`Remove-ClusterGroupSet` reports an unknown parameter:** use `-Name` only.
- **A VM moves without a command:** node fairness moved it. Set `(Get-Cluster).AutoBalancerMode` to 0 to stop it; this was not tested.

## Next steps

The commands in this chapter remove every setting they add, except the cluster's own resiliency and balancing values, which the chapter only reads.

Next: [Add and grow a volume in S2D](23-add-and-grow-a-volume-in-s2d.md).

## Where these come from

- Microsoft Learn: [Cluster affinity](https://learn.microsoft.com/en-us/windows-server/failover-clustering/cluster-affinity).
- Microsoft Learn: [Virtual machine load balancing](https://learn.microsoft.com/en-us/windows-server/failover-clustering/vm-load-balancing-overview).
- Microsoft Learn: [Generation 1 or 2 virtual machines](https://learn.microsoft.com/en-us/windows-server/virtualization/hyper-v/plan/should-i-create-a-generation-1-or-2-virtual-machine-in-hyper-v).
