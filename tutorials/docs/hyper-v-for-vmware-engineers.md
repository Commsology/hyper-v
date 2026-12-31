# Map VMware vSphere concepts to Hyper-V on IBM Cloud VPC


Match vSphere terms to Hyper-V, Failover Clustering and Storage Spaces Direct, and see where the IBM Cloud VPC design differs. The mapping is approximate.

This page is for engineers who know VMware vSphere and need to read the rest of this site. Each section names the Hyper-V feature that does a similar job, states what differs, and links the page that holds the design and the test results. The pages it links are the source of every design fact. This page repeats none of their procedures.

The mapping tables are an approximate mapping for orientation. A Hyper-V feature that sits in a row next to a vSphere feature does a similar job, and does not behave in the same way. Where a difference changes a decision, the section says so and cites Microsoft.

## Architecture diagram

![The reference architecture: an IBM Cloud VPC in one region with two bare metal Hyper-V nodes, one in each of two zones, joined in a failover cluster with a Storage Spaces Direct pool; a management subnet in a third zone with the domain controller, witness, file server, Windows Admin Center, SCVMM and backup servers; per-VM VLAN interfaces, an SDN virtual network and an appliance VM for VM networking; and access through a client VPN and transit gateway.](images/ra/hyper-v-vpc-bare-metal-ra.drawio.svg)

The diagram shows the design that the rest of this page compares with vSphere. The tutorials start with two bare metal servers, one in each of two zones, and [chapter 17](17-add-a-third-node-to-the-cluster.md) adds a third. The servers form one failover cluster and pool their local NVMe drives into shared storage. A management subnet in a third zone holds the servers that run the domain, the witness and the management tools. [Download the editable diagram](images/ra/hyper-v-vpc-bare-metal-ra.drawio.svg). The [reference architecture](reference-architecture.md) describes every part of it.

## Terms used in this page

- **Cluster shared volume (CSV):** a volume that every cluster node reads and writes at the same time. One node owns each volume and coordinates its metadata.
- **Failover Clustering:** the Windows Server feature that groups servers into a cluster and restarts a failed server's roles, including VMs, on the other servers.
- **Generation 1 and generation 2 VM:** the two Hyper-V VM types. Generation 1 boots with BIOS and generation 2 boots with UEFI.
- **Live migration:** the Hyper-V feature that moves a running VM from one host to another.
- **Quorum and witness:** the majority of votes that a cluster needs to stay online, and the file share or disk that holds a vote when the nodes are too few to form a majority.
- **S2D (Storage Spaces Direct):** the Windows Server feature that pools the local drives of cluster nodes into shared storage.
- **SCVMM (System Center Virtual Machine Manager):** Microsoft's tool to manage Hyper-V hosts, clusters and VMs.
- **SDN (software-defined network):** the Windows Server feature that creates virtual networks for VMs. Its control plane is the Network Controller.
- **Switch Embedded Teaming (SET):** the Hyper-V virtual switch feature that teams physical network adapters inside the switch.
- **VHDX:** the virtual disk file format of Hyper-V.
- **VLAN interface:** an IBM Cloud VPC network interface of type VLAN on a bare metal server, with its own VLAN ID, subnet, address and security groups.
- **WAC (Windows Admin Center):** Microsoft's browser-based management tool for Windows servers and clusters.

## What differs most from a vSphere cluster

Five differences change the design more than any other.

1. **The hypervisor is built into Windows Server.** Microsoft describes Hyper-V as a type-1 hypervisor built into Windows Server and Windows ([Hyper-V on Windows Server](https://learn.microsoft.com/en-us/windows-server/virtualization/hyper-v/hyper-v-on-windows-server)). The host is a Windows Server that the design joins to a domain and patches like any other Windows host. [Licensing and cost](reference-licensing-and-cost.md) prices the licence on IBM Cloud.
2. **No product plays the part of vCenter by default.** The cluster is managed with PowerShell, Failover Cluster Manager and Windows Admin Center, and optionally SCVMM. [Management plane](#management-plane) names what each does.
3. **Storage and compute are one cluster.** Storage Spaces Direct runs on the same nodes as the VMs, so a node failure takes away compute and a share of storage together.
4. **IBM supports the operating system image, not the Hyper-V configuration.** IBM's stock Windows image FAQ states that "troubleshooting or supporting the Hyper-V configuration is not supported" ([FAQ for Microsoft Windows Server stock images](https://cloud.ibm.com/docs/vpc?topic=vpc-windows-server-stock-images-faq)). [Limits and support](reference-limits-and-support.md) lists who supports what.
5. **The VPC, not the hypervisor, owns the physical network.** A VM reaches the VPC through a VPC VLAN interface or an SDN appliance. [VM networking](#vm-networking) describes both.

## Concept mapping

The table maps platform terms. The last column names the page of this site that deals with the Hyper-V side.

| VMware term | Hyper-V term | What differs | Where |
|---|---|---|---|
| ESXi host | Hyper-V role on a Windows Server host | The host is a full Windows Server OS that uses CPU and memory of its own. | [Compute](reference-architecture.md#compute) |
| vCenter Server | Windows Admin Center, Failover Cluster Manager, PowerShell, SCVMM | Several tools share the work that vCenter does. | [Management plane](#management-plane) |
| vSphere cluster | Failover cluster | The cluster is a Windows Server feature that the nodes form themselves. | [Chapter 14](14-join-the-nodes-and-create-a-failover-cluster.md) |
| vSphere HA | Failover Clustering restart of a clustered VM | A clustered VM is a cluster role. | [Chapter 22](22-test-node-failover-in-the-cluster.md) |
| vMotion | Live migration | Hyper-V moves a running VM between hosts. | [Chapter 21](21-live-migrate-a-vm-between-nodes.md) |
| vSAN | Storage Spaces Direct | S2D runs inside Windows Server on the cluster nodes. | [Chapter 15](15-enable-storage-spaces-direct-on-bare-metal.md) |
| Datastore | Cluster shared volume | Every node mounts the volume at `C:\ClusterStorage`. | [Storage](#storage) |
| VMDK | VHDX | Both are a virtual disk file. | [Chapter 20](20-create-a-highly-available-vm.md) |
| VMware Tools | Hyper-V integration services | Guest components that connect the VM to the host. | [Chapter 24](24-install-a-windows-guest-without-the-console.md) |
| Content Library | SCVMM library | Needs SCVMM. | [Management plane](#management-plane) |

Caption: Approximate mapping of VMware platform terms to Hyper-V terms.

The networking terms follow.

| VMware term | Hyper-V term | What differs | Where |
|---|---|---|---|
| Standard switch | Hyper-V virtual switch | One switch per host. | [VM networking](#vm-networking) |
| Distributed switch | No equivalent in Hyper-V alone | Each host has its own switch. SCVMM and SDN configure switches from one place. | [Chapter 26](26-deploy-the-network-controller-on-the-cluster.md) |
| NIC teaming policy | Switch Embedded Teaming | The design has one PCI interface per node, so it forms no team. | [Physical and VPC network](reference-architecture.md#physical-and-vpc-network) |
| Port group VLAN | VLAN ID on the VM adapter | On IBM Cloud, each VLAN ID also needs a VPC VLAN interface. | [Chapter 25](25-connect-a-hyper-v-vm-to-the-vpc-with-a-vlan-interface.md) |
| NSX overlay segment | SDN virtual network with VXLAN | Built on the Network Controller. | [Chapter 27](27-connect-hyper-v-vms-across-zones-with-sdn.md) |
| NSX Edge | SDN gateway or an appliance VM | The design uses an appliance VM with Windows NAT. | [VM networking](reference-architecture.md#vm-networking) |

Caption: Approximate mapping of VMware networking terms to Hyper-V terms.

## Hosts and VMs

A Hyper-V VM has a generation, a memory mode and disks in the VHDX format. Each setting in this section differs from vSphere in a way that matters when you create the first VM.

**Generation.** Microsoft recommends generation 2 VMs unless the guest OS, the disk or the boot method needs generation 1, and states that a VM's generation cannot be changed after the VM is created. A generation 2 VM has a maximum boot volume of 64 TB, and a generation 1 VM has 2 TB for a VHDX ([Generation 1 or 2 VM](https://learn.microsoft.com/en-us/windows-server/virtualization/hyper-v/plan/should-i-create-a-generation-1-or-2-virtual-machine-in-hyper-v)). 

**Memory.** Hyper-V reserves memory for the management host OS, and for the cluster services when the host is in a failover cluster. Dynamic Memory lets a VM's memory change between a minimum and a maximum ([Dynamic Memory overview](https://learn.microsoft.com/en-us/windows-server/virtualization/hyper-v/dynamic-memory)). The reserve counts against the 256 GiB of a `bx3d-metal-48x256` node. The design sizes the cluster so that one node can run every VM; [Size the cluster](reference-architecture.md#size-the-cluster) gives the checks. 

**Checkpoints.** A Hyper-V checkpoint is the nearest match for a vSphere snapshot. [Microsoft's checkpoint page](https://learn.microsoft.com/en-us/windows-server/virtualization/hyper-v/checkpoints) describes its types. No chapter of this site creates a checkpoint.

**VMs created without a console.** A Windows guest can be built from the ISO with DISM and an unattend file, started, and managed with PowerShell Direct. [Chapter 24](24-install-a-windows-guest-without-the-console.md) builds a VM that way.

## Networking

A Hyper-V virtual switch lives on one host, so the design creates one external switch on each node and attaches the VM and host adapters to it. The VPC sees the node as one PCI interface that carries every tagged VLAN.

[![One bare metal node: VMs and an appliance VM on the Hyper-V external switch, host and SDN provider virtual adapters, one 100 Gbps PCI interface, four NVMe drives, and the VPC VLAN interfaces, security groups and routes attached to the node in its zone.](images/ra/ra-host-networking.drawio.svg)](images/ra/ra-host-networking.drawio.svg)

The diagram shows one node. Callout 1 is the single PCI interface, which shares its 100 Gbps between storage, live migration, VM and backup traffic. Callout 2 is the external switch with the VM adapters, the host adapter and the SDN provider adapters. Callout 3 is the VPC side: one VLAN interface for each VM adapter and each provider address, with the security groups and routes. [Download the editable diagram](images/ra/ra-host-networking.drawio.svg).

Four facts differ from a vSphere design on physical NICs:

- **One interface carries everything.** IBM states that "The bandwidth is shared by all the network interfaces on the server", so the design gives each node one PCI interface and builds no team of adapters ([Networking overview for Bare Metal Servers on VPC](https://cloud.ibm.com/docs/vpc?topic=vpc-bare-metal-servers-network)). Design requirement `HV-NET-REQD-001` records this.
- **There is no RDMA.** On both nodes `Get-NetAdapterRdma` listed no physical adapter, so storage traffic between the nodes uses TCP (`HV-NET-REQD-002`).
- **Jumbo frames are set on the host adapter.** The design sets the jumbo packet value to 9014, which gives an MTU of 9000 (`HV-NET-REQD-005`).
- **Security groups replace host firewall zones.** A VPC security group applies to a server's interface, and a VLAN interface has its own security groups. The design allows inbound traffic from `10.0.0.0/8` only (`HV-SEC-REQD-001`).

[Physical and VPC network](reference-architecture.md#physical-and-vpc-network) and [Security](reference-architecture.md#security) hold the requirements with their justification.

### VM networking

A VM gets a network in one of two ways, and the choice decides whether the VM can move between zones.

[![The two VM networking patterns: a VM on a per-VM VLAN interface in one zone, and VMs on an SDN virtual network across two zones with an appliance VM that reaches the VPC.](images/ra/ra-vm-networking.drawio.svg)](images/ra/ra-vm-networking.drawio.svg)

Callout 1 is the per-VM VLAN interface: the VM has a VPC address and VPC security group rules, and keeps its address only on nodes in one zone. Callout 2 is the SDN virtual network: VMs keep their addresses on nodes in both zones, and VXLAN carries the traffic between the nodes. Callout 3 is the appliance VM that connects the virtual network to the VPC. [Download the editable diagram](images/ra/ra-vm-networking.drawio.svg).

An NSX overlay and a Hyper-V SDN virtual network both encapsulate VM traffic between hosts. The Windows SDN stack is a different product with its own Network Controller, and [Microsoft's SDN page](https://learn.microsoft.com/en-us/windows-server/networking/sdn/software-defined-networking) describes it. Chapters [25](25-connect-a-hyper-v-vm-to-the-vpc-with-a-vlan-interface.md), [26](26-deploy-the-network-controller-on-the-cluster.md) and [27](27-connect-hyper-v-vms-across-zones-with-sdn.md) build each pattern. [Limits and support](reference-limits-and-support.md#design-limits) lists what each pattern cannot do: the SDN design has one appliance VM and one Network Controller REST address. Microsoft's page also states that "SDN isn't supported on stretched (multi-site) clusters." The two nodes are in different zones and subnets, and the design removes the automatic sites, so whether Microsoft counts this cluster as stretched is not settled. Ask Microsoft before a production use. 

## Storage

Storage Spaces Direct pools the local NVMe drives of the nodes. Microsoft states that it combines the internal drives of 2 to 16 servers into one pool, with cache, tiers and resiliency configured automatically ([Storage Spaces Direct overview](https://learn.microsoft.com/en-us/windows-server/storage/storage-spaces/storage-spaces-direct-overview)). 

[![The storage view: eight NVMe drives, four on each node, form one Storage Spaces Direct pool of 61.44 TB; reserved capacity of one drive per node; three resiliency types with their copies and usable capacity; and cluster shared volumes owned by one node each.](images/ra/ra-storage.drawio.svg)](images/ra/ra-storage.drawio.svg)

Callout 1 is the eight local NVMe drives. Callout 2 is the pool of 61.44 TB raw, with one drive per node held back as reserved capacity. Callout 3 is the three resiliency types and the usable capacity of each on this pool. Callout 4 is the cluster shared volumes, each owned by one node. [Download the editable diagram](images/ra/ra-storage.drawio.svg).

These points differ from vSAN. Each links the design requirement that holds the justification.

- **Resiliency is a property of each volume.** A volume is a two-way mirror, a nested two-way mirror or nested mirror-accelerated parity. On this pool they give 23.04 TB, 11.52 TB and 16.1 to 18.4 TB usable. The design uses nested resiliency for production volumes (`HV-STO-REQD-002`).
- **Reserved capacity stays in the pool.** The design leaves one capacity drive per node unallocated (`HV-STO-REQD-003`).
- **A volume has an owner node.** I/O from the other node passes through the owner over the network. From the node that did not own the volume, a mixed 4K test gave 39 percent fewer IOPS than from the owner (`HV-STO-REQD-007`).
- **There is no stretched-cluster feature in use.** The nodes sit in different subnets, so the cluster creates one site per subnet, and the design removes those sites before S2D is enabled. Storage Replica is not used (`HV-STO-REQD-004`).
- **The witness is a file share, not an appliance.** A two-node cluster needs a witness. [Availability](#availability) covers it.

[Storage](reference-architecture.md#storage) holds the requirements and [Chapter 23](23-add-and-grow-a-volume-in-s2d.md) adds and grows a volume. The drive check, the node restart after enabling S2D and the pool build are in [chapter 15](15-enable-storage-spaces-direct-on-bare-metal.md).

## Availability

A failover cluster keeps the VMs running when a node fails and decides which part of a split cluster stays online with a vote count.

**Restart after a node failure.** When a node is cut off, the cluster waits for the resiliency period before it restarts that node's VMs on the other node. The period defaults to 240 seconds, and in the lab the VM restarted on node 1 exactly 240 seconds after node 2 was removed from the cluster (`HV-AVL-REQD-001`). [Chapter 22](22-test-node-failover-in-the-cluster.md) runs the test.

**Quorum.** A cluster stays online while it holds a majority of votes, and each node and the witness hold one vote. The two-node design puts one node in each of two zones and the file share witness on a VSI in a third zone, so the loss of any one zone leaves two of three votes (`HV-AVL-REQD-004`, `HV-AVL-REQD-005`). The cluster that was tested has three nodes: node 1 in `eu-de-2` and nodes 2 and 3 in `eu-de-3`. Only the loss of the zone of node 1 was tested ([chapter 31](31-test-a-zone-loss-with-a-witness-in-a-third-zone.md)).

[![Three panels of the cluster's votes by zone with three nodes in two zones and a witness in a third: the loss of eu-de-2 with node 1, tested, leaves nodes 2 and 3 and the witness; the loss of eu-de-3 with nodes 2 and 3, calculated, leaves one of three votes and stops the cluster; the loss of the witness zone, calculated, leaves all three node votes.](images/ra/ra-zone-failure.drawio.svg)](images/ra/ra-zone-failure.drawio.svg)

Callout 1 is the loss of `eu-de-2`, the zone of node 1, which was tested: node 1 was powered off, nodes 2 and 3 and the witness kept the cluster online, and the VMs restarted on the other nodes 4 minutes 33 seconds after the power-off. Callout 2 is the loss of `eu-de-3`, the zone of nodes 2 and 3: the two node votes go at once, the witness gets no vote in time, and the cluster stops. It is calculated from Microsoft's quorum table and was not tested. One node in each of three zones avoids it. Callout 3 is the loss of the witness's zone, `eu-de-1`: the witness holds no vote while three nodes are up, so the cluster keeps three of three node votes. It was not tested. The domain controller is in `eu-de-2` and stayed up in the test. [Download the editable diagram](images/ra/ra-zone-failure.drawio.svg).

**Cluster addresses.** An on-premises cluster address moves between nodes without network changes. In a VPC, a route has one fixed next hop, so the design gives each cluster IP and the Network Controller REST address one address in each node subnet and one /32 route to the node in that subnet. Only the address in the owner's subnet is online, so no route changes on a failover (`HV-AVL-REQD-006`). 

**Live migration.** Microsoft states that live migration moves running VMs between hosts without perceived downtime, and that since Windows Server 2016 it works without Failover Clustering ([Live migration overview](https://learn.microsoft.com/en-us/windows-server/virtualization/hyper-v/manage/live-migration-overview)). [Chapter 21](21-live-migrate-a-vm-between-nodes.md) moves a VM between the nodes. 

**Load balancing.** The cluster in this design has no feature that moves VMs to balance load. SCVMM has dynamic optimization, which live-migrates VMs and VHDs within a host cluster to balance load ([Dynamic optimization and power optimization](https://learn.microsoft.com/en-us/system-center/vmm/vm-optimization)). The same page states that VMM does not support site-aware or stretched clusters, and does not consider site fault domains when it calculates optimization. Whether dynamic optimization works on this cluster was not tested. 

**Backup and replication.** The design backs up the cluster with Veeam Backup & Replication and replicates VMs to a standalone Hyper-V host. The requirements are in [Backup and replication](reference-architecture.md#backup-and-replication). [Chapter 37](37-replicate-vms-to-a-second-region-with-veeam.md) replicates VMs from `eu-de` to a host in `eu-es`, fails them over and fails one back. The loss of the `eu-de` region itself was not tested.

## Management plane

Four tools share the work of vCenter. Each row states what the design uses it for.

| Tool | What it does | State in this design |
|---|---|---|
| PowerShell | Creates and changes VMs, the cluster, storage and networks. | The chapters use it for every step. |
| Failover Cluster Manager | Shows cluster roles, nodes, networks and storage in a desktop console. | Chapters 25 to 27 show it in screenshots. |
| Windows Admin Center | A browser console for servers, clusters and VMs. | Installed on a management VSI; managing the cluster in the browser is not tested. |
| SCVMM | A management server for the fabric, VM templates, networks and dynamic optimization. | Manages the cluster and a standalone host, models VLAN 100 as a VM network, creates and live-migrates a highly available VM ([chapter 28](28-manage-the-cluster-with-scvmm.md)). Templates and dynamic optimization are not tested. |

Caption: Management tools and their state in this design.

Microsoft describes Windows Admin Center as "a browser-based management product for Windows Server infrastructure" with an Administration Mode for servers and clusters, and a Virtualization Mode for large-scale Hyper-V environments ([Windows Admin Center overview](https://learn.microsoft.com/en-us/windows-server/manage/windows-admin-center/overview)). It describes VMM as software that "can add, provision, and manage Hyper-V and VMware virtualization hosts and clusters" ([System Center VMM overview](https://learn.microsoft.com/en-us/system-center/vmm/overview)). 

[Chapter 28](28-manage-the-cluster-with-scvmm.md) is the tested SCVMM procedure; SCVMM templates and dynamic optimization are not tested. SCVMM needs System Center licences, which [Licensing and cost](reference-licensing-and-cost.md#system-center-and-scvmm) prices.

Two management facts differ from vCenter. Cluster commands sent from the domain controller to a node failed with "Access is denied" until CredSSP was used (`HV-MGT-REQD-002`). Management servers must sit in a subnet that holds no cluster IP (`HV-MGT-REQD-007`). [Management and operations](reference-architecture.md#management-and-operations) holds both.

## Daily operations

The table maps common vSphere tasks to the Hyper-V task of this design.

| vSphere task | Hyper-V task | Where |
|---|---|---|
| Enter maintenance mode | Drain the node: the cluster moves its roles and VMs to the other node. | [Chapter 22](22-test-node-failover-in-the-cluster.md) |
| Patch hosts with Lifecycle Manager | Cluster-Aware Updating in self-updating mode. | [Management and operations](reference-architecture.md#management-and-operations) |
| Add datastore capacity | Add or grow a volume in the pool. | [Chapter 23](23-add-and-grow-a-volume-in-s2d.md) |
| Run a command in a VM | Use PowerShell Direct from the host. | [Chapter 24](24-install-a-windows-guest-without-the-console.md) |
| Clone from a template | Copy a prepared VHDX, or use an SCVMM template. | Not tested: chapter 28 creates a VM from a blank disk, not a template |

Caption: Approximate mapping of vSphere tasks to Hyper-V tasks.

On 9 December 2026 Cluster-Aware Updating installed a cumulative update on all three nodes, one node at a time. A VM with a VPC address on a VLAN interface was unreachable while it ran on another node.

## Licensing and support

Windows Server Datacenter on IBM Cloud bare metal is charged by the hour through the stock image, and Microsoft licenses every Windows guest under a Datacenter host. [Licensing and cost](reference-licensing-and-cost.md) prices the lab and a sized cluster, and lists the three points that IBM must confirm in writing. [Limits and support](reference-limits-and-support.md) lists the Microsoft hardware certification rules and the support split.

## Moving VMs from VMware

[Chapter 38](38-move-a-vm-from-vsphere-to-hyper-v-with-veeam.md) moves VMware vSphere VMs to Hyper-V with Veeam Backup & Replication. One run moved a Windows Server 2022 VM onto a cluster node and registered it as a cluster role.

Microsoft documents one route: the SCVMM Convert Virtual Machine wizard. Its page states that the VMware VM must be powered off, that VMware Tools must be uninstalled from the guest, and that VMs with virtual hard disks on an IDE bus cannot be converted ([Convert VMware VMs to Hyper-V in the VMM fabric](https://learn.microsoft.com/en-us/system-center/vmm/vm-convert-vmware)). That route needs SCVMM, which [chapter 28](28-manage-the-cluster-with-scvmm.md) builds. [Chapter 38](38-move-a-vm-from-vsphere-to-hyper-v-with-veeam.md#convert-with-scvmm-2025-instead-of-veeam) records a conversion onto a cluster node with this route. The converted VM was not started, so the guest after the conversion is not recorded. 

## Next steps

This page creates no resource, so nothing needs cleaning up.

- Read the [reference architecture](reference-architecture.md) for the design and its requirements.
- Build the lab, starting with [Understand the Hyper-V S2D lab](00-understand-the-hyper-v-s2d-lab.md).
- Read [Limits and support](reference-limits-and-support.md) before you plan a production use.

## Where these come from

- Hyper-V on Windows Server, Microsoft Learn: [https://learn.microsoft.com/en-us/windows-server/virtualization/hyper-v/hyper-v-on-windows-server](https://learn.microsoft.com/en-us/windows-server/virtualization/hyper-v/hyper-v-on-windows-server)
- Generation 1 or 2 VM, Microsoft Learn: [https://learn.microsoft.com/en-us/windows-server/virtualization/hyper-v/plan/should-i-create-a-generation-1-or-2-virtual-machine-in-hyper-v](https://learn.microsoft.com/en-us/windows-server/virtualization/hyper-v/plan/should-i-create-a-generation-1-or-2-virtual-machine-in-hyper-v)
- Dynamic Memory overview, Microsoft Learn: [https://learn.microsoft.com/en-us/windows-server/virtualization/hyper-v/dynamic-memory](https://learn.microsoft.com/en-us/windows-server/virtualization/hyper-v/dynamic-memory)
- Live migration overview, Microsoft Learn: [https://learn.microsoft.com/en-us/windows-server/virtualization/hyper-v/manage/live-migration-overview](https://learn.microsoft.com/en-us/windows-server/virtualization/hyper-v/manage/live-migration-overview)
- Storage Spaces Direct overview, Microsoft Learn: [https://learn.microsoft.com/en-us/windows-server/storage/storage-spaces/storage-spaces-direct-overview](https://learn.microsoft.com/en-us/windows-server/storage/storage-spaces/storage-spaces-direct-overview)
- Manage cluster quorum, Microsoft Learn: [https://learn.microsoft.com/en-us/windows-server/failover-clustering/manage-cluster-quorum](https://learn.microsoft.com/en-us/windows-server/failover-clustering/manage-cluster-quorum)
- Dynamic optimization and power optimization in VMM, Microsoft Learn: [https://learn.microsoft.com/en-us/system-center/vmm/vm-optimization](https://learn.microsoft.com/en-us/system-center/vmm/vm-optimization)
- Windows Admin Center overview, Microsoft Learn: [https://learn.microsoft.com/en-us/windows-server/manage/windows-admin-center/overview](https://learn.microsoft.com/en-us/windows-server/manage/windows-admin-center/overview)
- System Center VMM overview, Microsoft Learn: [https://learn.microsoft.com/en-us/system-center/vmm/overview](https://learn.microsoft.com/en-us/system-center/vmm/overview)
- Convert VMware VMs to Hyper-V in the VMM fabric, Microsoft Learn: [https://learn.microsoft.com/en-us/system-center/vmm/vm-convert-vmware](https://learn.microsoft.com/en-us/system-center/vmm/vm-convert-vmware)
- Software Defined Networking, Microsoft Learn: [https://learn.microsoft.com/en-us/windows-server/networking/sdn/software-defined-networking](https://learn.microsoft.com/en-us/windows-server/networking/sdn/software-defined-networking)
- Networking overview for Bare Metal Servers on VPC, IBM Cloud Docs: [https://cloud.ibm.com/docs/vpc?topic=vpc-bare-metal-servers-network](https://cloud.ibm.com/docs/vpc?topic=vpc-bare-metal-servers-network)
- FAQ for Microsoft Windows Server stock images, IBM Cloud Docs: [https://cloud.ibm.com/docs/vpc?topic=vpc-windows-server-stock-images-faq](https://cloud.ibm.com/docs/vpc?topic=vpc-windows-server-stock-images-faq)
