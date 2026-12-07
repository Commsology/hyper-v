# Validate the Hyper-V failover cluster with Test-Cluster

<!-- evidence: executed -->

Run the complete cluster validation on the three-node cluster, read the result and learn the cause of its seven warnings.

Chapter 19 of the series.

By the end of this chapter you will have:

- run `Test-Cluster` with all test categories and saved its report;
- read the report's overall result and the result of the `Storage` category;
- a table of the seven warnings with the cause of each in this design.

This chapter changes nothing on the cluster. The tests read the nodes' state.

![Test-Cluster runs on one node of the failover cluster and reads the state of all three nodes. It saves the report full-validation, whose result is seven warnings and no failed test.](images/19/validate-the-failover-cluster.drawio.svg)

[Download the diagram](images/19/validate-the-failover-cluster.drawio.svg) to open and edit it in draw.io.

Grey labels were set up in earlier chapters. Bold labels are created in this chapter.

1. `Test-Cluster` with every category, started on one node (Step 1).
2. The report `full-validation`, saved on the node (Step 1).
3. The result: seven warnings, no failed test (Step 2).
<!-- ev: diagram -->

## Before you begin

- You finished [chapter 15](15-enable-storage-spaces-direct-on-bare-metal.md): the cluster has a healthy S2D pool, and its nodes are up.
- You can start an SSH session on a node and reach the other nodes with CredSSP, as in [chapter 14](14-join-the-nodes-and-create-a-failover-cluster.md).

## Terms used in this tutorial

- **Cluster validation:** the set of `Test-Cluster` tests that check a failover cluster's hardware, network, storage and settings.
- **Test category:** a group of validation tests. `Cluster Configuration`, `Inventory`, `Network`, `System Configuration`, `Storage Spaces Direct`, `Hyper-V Configuration` and `Storage` are categories.
- **HadUnselectedTests:** a result flag that says the run left out some test categories.

## Step 1: Run the complete validation

Microsoft supports a cluster only when its configuration passes all validation tests ([Create a failover cluster](https://learn.microsoft.com/en-us/windows-server/failover-clustering/create-failover-cluster)). `Test-Cluster` with no `-Include` runs every category: `Cluster Configuration`, `Hyper-V Configuration`, `Inventory`, `Network`, `Storage`, `Storage Spaces Direct` and `System Configuration`. Start it on a node as a local administrator, in an SSH session, and keep the session open until it ends. A run started as a detached process ends when the SSH session closes and writes no report. The run takes about 4 minutes.

```powershell
Test-Cluster -ReportName C:\ProgramData\linux-test\validation\full-validation
```

The report's `Overall Result` reads:

```text
Testing has completed successfully. The configuration appears to be suitable for clustering. However, you should review the report because it may contain warnings which you should address to attain the highest availability.
```
<!-- ev: test-cluster -->

The report has no `HadUnselectedTests` text, because the run left out no category. No test failed. Seven tests reported `Warning`, ten reported `Not Applicable`, and the others reported `Success`. The results by category were:

| Category | Result |
|---|---|
| Cluster Configuration | Warning |
| Hyper-V Configuration | Warning |
| Inventory | Success |
| Network | Warning |
| Storage | Not Applicable (4 tests `Success`, 10 `Not Applicable`) |
| Storage Spaces Direct | Success (12 tests) |
| System Configuration | Warning |

Caption: Results by category of the complete validation.

### The Storage category

The `Storage` category ran for 5 seconds. Ten of its 14 tests reported `Not Applicable` with the text "No disks were found on which to perform cluster validation tests." The four others (`List Disks`, `List Disks To Be Validated`, `Validate CSV Network Bindings` and `Validate CSV Settings`) reported `Success`. The tests found no disks because the data disks belong to Storage Spaces Direct: the report lists each 6.98 TB NVMe drive with "Disk has a Storage Spaces Partition", and the boot disk with "Cannot cluster a disk with a System Partition". The Storage Spaces Direct category tests those disks instead.

## Step 2: Read the seven warnings

Microsoft defines a warning as an aspect that "can still function" but may not meet its recommended configuration ([Create a failover cluster](https://learn.microsoft.com/en-us/windows-server/failover-clustering/create-failover-cluster)). Open the report and find each test by name. The table gives the report's text and the cause in this design.

| Test | What the report says | Cause in this design |
|---|---|---|
| Validate Resource Status | Seven resources are `Offline`, two clustered roles use a non-standard health check interval, and the cluster name lacks Create Computer Objects permission on `CN=Computers`. | Each cluster IP address role has one address in each subnet and only the address in the owner's subnet is online. Two VMs and their configuration resources, `vbr-hv-clu-lin01-n2` and `-n3`, and the VM `hv-mig-win01` were offline; the reason for the two `vbr-hv-clu-lin01` VMs was not found. `hv-mig-win01` was powered off. The reason for the health check interval of `route-failover-core` and `route-failover-rest`, and for the permission message, was not found. |
| List Hyper-V Virtual Machine Information | The configuration resources of `vbr-hv-clu-lin01-n2` and `-n3` are offline. | Cause not found. `Get-VM` on the three nodes listed no VM of those names. |
| Validate Cluster Network Configuration | Each interface has `DHCP Enabled True`; `Cluster Network 1` "has inconsistent MTU settings". | VPC assigns the nodes' addresses by DHCP. Node 3 has an MTU of 1500 and the other two nodes 9000, because chapter 16 set jumbo frames on nodes 1 and 2 and chapter 17 did not set them on node 3. |
| Validate Multiple Subnet Properties | `HostRecordTTL` is 1200; the suggested value for multi-site clusters is 300. | The nodes are in subnets in two zones. |
| Validate Network Communication | Each node pair is reachable "by only one pair of network interfaces". | Each node has one network interface. |
| Validate QOS Settings Configuration | DCB Willing is `Disabled` on node 3 and `Enabled` on the other nodes; node 3 has 0 traffic classes and the others 1; no QoS rule exists for Failover Clustering, SMB or SMB Direct. | The design defines no DCB QoS. Why the DCB settings differ between node 3 and the other nodes was not found. |
| Validate Software Update Levels | KB2267602, a Microsoft Defender Antivirus intelligence update, is missing on `s2d-bm-n2` (version 1.463.570.0), and all three nodes, `poc-s2d-bm-spik`, `s2d-bm-n2` and `POC-S2D-BM-N3`, have updates pending a reboot. | The report lists nothing missing on `poc-s2d-bm-spik` and `POC-S2D-BM-N3`. The earlier run of [chapter 17](17-add-a-third-node-to-the-cluster.md) reported the update missing on `POC-S2D-BM-N3` and `s2d-bm-n2`, so the nodes that lack it differ between runs. |

Caption: Validation warnings and their causes.

The warnings about the single interface and the DHCP addresses follow from the single 100 Gbps interface of the profile (`HV-NET-REQD-001`). The report states no action for them. <!-- ev: test-cluster-warnings -->

## If it fails

- **A test reports `Failed`:** open the report, read the test's message and fix the setting it names before you create VMs. A failed test makes Microsoft's support statement not apply.
- **The command asks for credentials or reports "Access is denied":** run it from a session that uses CredSSP to a node, as in chapter 14.

## Next steps

The run changed nothing, so nothing needs cleaning up. [Reference: limits and support](reference-limits-and-support.md) states what the result means for Microsoft support.

Next: [Prepare the VPC and Hyper-V hosts for VM networking](16-prepare-the-vpc-and-hosts-for-vm-networking.md).

## Where these come from

- Microsoft Learn: [Create a failover cluster](https://learn.microsoft.com/en-us/windows-server/failover-clustering/create-failover-cluster).
- Microsoft Learn: [Deploy Storage Spaces Direct on Windows Server](https://learn.microsoft.com/en-us/windows-server/storage/storage-spaces/deploy-storage-spaces-direct).
