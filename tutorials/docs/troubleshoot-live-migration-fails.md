# Why does a live migration of a Hyper-V VM fail?

<!-- evidence: executed -->

Move-ClusterVirtualMachineRole fails with "Migration failed" or "A cluster network is not available for this operation". This page gives three causes and fixes.

![A live migration from a source node to a destination node, with three causes of failure: an empty list of networks for live migration on the source node, a per-VM VLAN interface that belongs to one server and one zone, and missing guardian certificates on the destination node.](images/ts/troubleshoot-live-migration-fails.drawio.svg)

The diagram shows the components that a live migration depends on. Callout 1 is the list of networks for live migration, `MigrationNetworkOrder`; when it is empty the error reads "A cluster network is not available for this operation". Callout 2 is the `Shielded VM Local Certificates` store of the destination node; a VM with a virtual TPM fails there with event 21026 when the guardian certificates are missing. Callout 3 is the per-VM VLAN interface, which belongs to one server and one zone, so a VM that moves to another zone loses its network. [Download the editable diagram](images/ts/troubleshoot-live-migration-fails.drawio.svg).

## Terms used in this page

- **Live migration:** moving a running VM from one node to another without stopping it.
- **MigrationNetworkOrder:** the cluster setting of the `Virtual Machine` resource type that lists the networks live migration may use.
- **Core group (`Cluster Group`):** the cluster group that holds the cluster's own resources.
- **Virtual TPM (vTPM):** a virtual Trusted Platform Module that gives a VM encryption keys.
- **Guardian certificates:** the certificates that protect the keys of a VM with a virtual TPM; each node that runs the VM needs them.
- **VLAN interface:** a virtual network interface that IBM Cloud VPC ties to one bare metal server and one zone.

## What's happening

`Move-ClusterVirtualMachineRole -MigrationType Live` returns an error and the VM stays on the source node:

```powershell
Move-ClusterVirtualMachineRole -Name poc-s2d-bm-vm-02 -Node s2d-bm-n2 -MigrationType Live
Get-WinEvent -LogName Microsoft-Windows-Hyper-V-VMMS-Admin -MaxEvents 20 | Where-Object Id -eq 21026 | Format-List TimeCreated, Message
```

On the lab cluster the error text read "A cluster network is not available for this operation" in one case and "Migration failed. Please check the event log for related events." in two others. The VM stayed `Online` on the source node each time. <!-- ev: symptom -->

## Why it's happening

The lab recorded three causes. The error text identifies the first. Hyper-V event 21026 in `Microsoft-Windows-Hyper-V-VMMS-Admin` identifies the second.

- **The list of networks for live migration was empty.** Creating the external virtual switch made the cluster log its network interfaces as failed. The core group `Cluster Group` was left `Failed`, and the `MigrationNetworkOrder` setting of the `Virtual Machine` resource type was empty. The first live migration after the switch failed with "A cluster network is not available for this operation" ([chapter 16](16-prepare-the-vpc-and-hosts-for-vm-networking.md), `HV-NET-REQD-006`). <!-- ev: network -->
- **The destination node lacked the guardian certificates of a VM with a virtual TPM.** Event 21026 read "Virtual machine migration operation for 'poc-s2d-bm-vm-02' failed at migration destination 'S2D-BM-N2'". Nodes 2 and 3 did not hold the certificates in the `Shielded VM Local Certificates` store ([chapter 42](42-secure-a-vm-with-a-virtual-tpm-and-bitlocker.md), `HV-SEC-REQD-008`). <!-- ev: vtpm -->
- **The VM sat on a per-VM VLAN interface and moved to a node in another zone.** The migration succeeded but the VM lost its network, because a VPC VLAN interface belongs to one server and one zone ([chapter 25](25-connect-a-hyper-v-vm-to-the-vpc-with-a-vlan-interface.md), `HV-VMN-REQD-002`). The page [Why can't a Hyper-V VM reach the VPC after a move?](troubleshoot-vm-cannot-reach-the-vpc.md) covers it. <!-- ev: zone -->

A fourth failure had no cause on the lab cluster. `TestVM-02` had an adapter on a private virtual switch that existed only on the source node. The migration failed with "Migration failed. Please check the event log for related events.", `Compare-VM -DestinationHost` reported no incompatibility, and the VMMS Admin and Operational, High-Availability Admin, Worker Admin and FailoverClustering Operational logs held no matching events. No fix is recorded for it. <!-- ev: unresolved -->

## How to fix it

1. Read the settings that the migration depends on, on the source node:

   ```powershell
   Get-VMHost | Format-List VirtualMachineMigrationEnabled,VirtualMachineMigrationAuthenticationType,VirtualMachineMigrationPerformanceOption,MaximumVirtualMachineMigrations
   Get-ClusterResourceType -Name 'Virtual Machine' | Get-ClusterParameter -Name MigrationNetworkOrder | Format-List Name,Value
   Get-ClusterGroup -Name 'Cluster Group' | Format-Table Name,OwnerNode,State
   ```

   On the lab cluster the host settings read `True`, `Kerberos`, `Compression` and 1, `MigrationNetworkOrder` held the two cluster network IDs, and `Cluster Group` was `Online`. <!-- ev: settings -->

2. If the error is "A cluster network is not available for this operation", start the core group and set the list of networks again:

   ```powershell
   Start-ClusterGroup -Name 'Cluster Group' | Format-Table Name, OwnerNode, State
   $ids = (Get-ClusterNetwork | Sort-Object Name | ForEach-Object { $_.Id }) -join ';'
   Get-ClusterResourceType -Name 'Virtual Machine' | Set-ClusterParameter -Name MigrationNetworkOrder -Value $ids
   ```

   On the lab cluster the group was `Online` and `MigrationNetworkOrder` held both network IDs afterwards. <!-- ev: network-fix -->

3. If event 21026 names a destination node and the VM has a virtual TPM, put the guardian's certificates, with their private keys, in the `Shielded VM Local Certificates` store of that node. [Chapter 42, step 3](42-secure-a-vm-with-a-virtual-tpm-and-bitlocker.md#step-3-copy-the-guardian-certificates-to-the-other-nodes-and-live-migrate) gives the commands. `Import-PfxCertificate` failed on nodes 2 and 3 because the store did not exist, and the .NET `X509Store` class created it. After the certificates were added, live migrations took 9, 9 and 6 seconds. <!-- ev: vtpm-fix -->

4. If the VM is on a per-VM VLAN interface, move it to the node that holds the interface, as in [Why can't a Hyper-V VM reach the VPC after a move?](troubleshoot-vm-cannot-reach-the-vpc.md). <!-- ev: zone-fix -->

## Next steps

- Read [Why can't a Hyper-V VM reach the VPC after a move?](troubleshoot-vm-cannot-reach-the-vpc.md) if the migration succeeded and the VM lost its network.
- Read [Tune live migration and Storage QoS on the Hyper-V cluster](32-tune-live-migration-and-storage-qos.md) for the live migration settings.

## Where these come from

- The lab's own runs and the Hyper-V VMMS Admin event log, recorded in the evidence file of this page. No vendor page was cited for these causes.
- The chapters named in the text: chapter 16, chapter 25 and chapter 42.
