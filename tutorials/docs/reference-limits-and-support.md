# Check limits and support for Hyper-V on IBM Cloud VPC

<!-- evidence: cited -->

IBM supports the Windows image on bare metal and does not support the Hyper-V configuration. This page lists who supports what, and the limits of the design.

Microsoft supports a failover cluster only when its hardware is certified and its validation tests pass. IBM Cloud VPC sets further limits on interfaces and zones. This page states each one with its source, and marks the points that need confirmation from IBM or Microsoft.

![Limits shown at the level they apply to: cluster, node and VM. The cluster holds the Storage Spaces Direct size, the pool limit, the witness, the Network Controller REST role and the SDN appliance VM. Each node holds the capacity, interface, RDMA and bare metal capacity limits. A VM on a VLAN interface stays in one zone.](images/ref/reference-limits-and-support.drawio.svg)

The diagram nests the limits by where they apply. Callout 1 is the cluster: 2 to 16 servers, 4 PB per pool, the witness in the zone of node 1, one Network Controller REST role on one node at a time, and one SDN appliance VM in one zone. Callout 2 is each node: 400 TB of raw capacity per server with at least 4 NVMe drives, 8 PCI interfaces with one 100 Gbps interface shared by all traffic, 25 network interfaces (128 with the CLI or API), no RDMA, and no guarantee of bare metal capacity in a zone. Callout 3 is the VM: a VM on a per-VM VLAN interface moves only between nodes in one zone, and each VM adapter on a VLAN interface uses one network interface. [Download the editable diagram](images/ref/reference-limits-and-support.drawio.svg).

## Terms used in this page

- **Windows Server Catalog:** Microsoft's list of hardware certified for each Windows Server version.
- **Software-Defined Data Center (SDDC) qualification:** an additional qualification in the Windows Server Catalog, "Standard" or "Premium", for servers and network adapters used with Storage Spaces Direct.
- **Cluster validation:** the `Test-Cluster` tests that check a failover cluster's hardware and settings.
- **RDMA (remote direct memory access):** a network feature that moves data between servers without using the host CPU for each transfer.
- **PCI interface:** a physical network interface of an IBM Cloud bare metal server.
- **VLAN interface:** a virtual network interface that IBM Cloud VPC ties to a PCI interface through a VLAN ID.
- **Witness:** a file share or disk that holds one vote in the cluster's quorum, so that a two-node cluster keeps a majority when one node fails.
- **Network Controller:** the Hyper-V Software Defined Networking service that manages virtual networks.

## What Microsoft supports

Microsoft ties support for a cluster to the hardware and to validation. Its failover clustering page states that "Microsoft only supports cluster solutions if the complete configuration passes all validation tests and only has certified hardware compatible with whichever version of Windows Server your cluster nodes use" ([Create a failover cluster](https://learn.microsoft.com/en-us/windows-server/failover-clustering/create-failover-cluster)). <!-- ev: ms-cluster-support -->

For Storage Spaces Direct, Microsoft's hardware page states that "Systems, components, devices, and drivers must be certified for the operating system you're using in the Windows Server Catalog". It adds: "we recommend that servers and network adapters also have the Software-Defined Data Center (SDDC) Standard and/or Software-Defined Data Center (SDDC) Premium qualifications", and it recommends buying a validated hardware and software solution ([Storage Spaces Direct hardware requirements](https://learn.microsoft.com/en-us/windows-server/storage/storage-spaces/storage-spaces-direct-hardware-requirements)). <!-- ev: ms-s2d-hardware -->

Five points are not settled by any source that was read:

1. Whether the `bx3d-metal-48x256` server, its Pensando network adapter and its Micron NVMe drives are in the Windows Server Catalog for Windows Server 2025. The catalogue was not searched. Check it, and ask IBM Cloud support which IBM bare metal profiles are certified.
2. Whether Microsoft treats IBM Cloud bare metal that is not in the Azure Local catalogue as supported hardware for Storage Spaces Direct on Windows Server. Ask Microsoft or your Microsoft support provider.
3. Whether the complete validation passes. `Test-Cluster` with every category returned an overall result of "Testing has completed successfully", with no failed test and seven tests with warnings. The `Storage` category found no disks to test, because the data disks belong to Storage Spaces Direct, and the 12 Storage Spaces Direct tests reported `Success` ([chapter 19](19-validate-the-failover-cluster.md)). Microsoft's statement requires that the configuration "passes all validation tests"; whether Microsoft counts a run with warnings, and `Not Applicable` Storage tests, as passing is not stated on that page. <!-- ev: validation-result -->
4. Whether Microsoft counts this design's two-zone cluster as a stretched cluster. Microsoft's SDN page states that "SDN isn't supported on stretched (multi-site) clusters" ([Software defined networking (SDN) in Azure Stack HCI and Windows Server](https://learn.microsoft.com/en-us/windows-server/networking/sdn/software-defined-networking)). That page is archived and lists Windows Server 2016 to 2022, not 2025. The design removes the cluster's automatic sites, so the cluster has no sites defined, but its nodes are in two zones and two subnets. Ask Microsoft before you use the SDN pattern (`HV-VMN-REQD-003`) in production. <!-- ev: ms-sdn-stretched -->
5. SCVMM dynamic optimization ignores sites. Microsoft's VMM page states that VMM "doesn't support site aware clusters or stretched clusters" for dynamic optimization ([Dynamic optimization and power optimization](https://learn.microsoft.com/en-us/system-center/vmm/vm-optimization)). With the sites removed, dynamic optimization may move a VM to the node in the other zone, and a VM on a per-VM VLAN interface then loses its address (`HV-VMN-REQD-002`). <!-- ev: ms-vmm-do-stretched -->

## What IBM supports

IBM's FAQ for Windows Server stock images states that IBM Cloud support covers the base operating system that IBM's automation installed. For the Datacenter edition it states that "troubleshooting or supporting the Hyper-V configuration is not supported", and that issues with Active Directory, Group Policy and Hyper-V "are the client's responsibility". It states that a customer who needs direct Microsoft support "needs to purchase support directly from Microsoft" ([FAQ for Microsoft Windows Server stock images](https://cloud.ibm.com/docs/vpc?topic=vpc-windows-server-stock-images-faq)). <!-- ev: ibm-support-faq -->

For a hardware fault, IBM asks for a support case. The server then enters a Maintenance state, must be powered off, cannot be started, and has no network or console access until IBM returns it in the Stopped state ([How do I fix a hardware issue?](https://cloud.ibm.com/docs/vpc?topic=vpc-bare-metal-troubleshoot-hardware-issues)). <!-- ev: ibm-hardware-case -->

## Who is responsible for what

The table splits the work between IBM, the customer and Microsoft, from the Microsoft and IBM pages quoted in the support sections. IBM's pages do not list Storage Spaces Direct or Failover Clustering by name; the table places them under "Hyper-V and similar components", which IBM's FAQ assigns to the client.

| Area | IBM | Customer | Microsoft |
|---|---|---|---|
| Bare metal hardware, firmware, data centre | Yes, by support case | Opens the case | No |
| Stock Windows image and its monthly refresh | Yes | Applies updates after install | No |
| Hyper-V, failover cluster, Storage Spaces Direct | No | Yes | Only through a Microsoft support plan |
| Active Directory, Group Policy | No | Yes | Only through a Microsoft support plan |
| VPC network, security groups, routes | Yes, the service | Configures them | No |
| Windows licence charge on the IBM image | Yes, the billing | Confirms what it covers | No |

Caption: Responsibilities for the Hyper-V cluster.

## Design limits

The limits in the table apply to the design in the [reference architecture](reference-architecture.md). The first column names the limit, and the last column names the source that states or shows it. <!-- ev: design-limits -->

| Limit | What it means | Source |
|---|---|---|
| One 100 Gbps PCI interface carries all traffic | Storage, live migration, VM and backup traffic share one interface per node. | IBM networking overview; lab |
| No RDMA | Storage traffic between the nodes uses TCP and host CPU. | Lab |
| VLAN-interface VMs keep their address in one zone | A VM that uses a per-VM VLAN interface can move only between nodes in one zone. | IBM networking overview; lab |
| The SDN appliance VM is one VM in one zone | VPC access from the SDN virtual network stops while it is down. | Lab |
| Network Controller REST runs on one node at a time | The role has one address in each node subnet and moves between the nodes without a route change. | Lab |
| The witness is in the zone of node 1 | The witness and node 1 hold two of the cluster's three votes in one zone. | Lab |

Caption: Design limits of the lab design.

### One interface and no RDMA

Each node has one 100 Gbps PCI interface. IBM states that "The bandwidth is shared by all the network interfaces on the server" and that IBM manages two redundant physical ports behind each interface, so a second PCI interface adds no redundancy ([Networking overview for Bare Metal Servers on VPC](https://cloud.ibm.com/docs/vpc?topic=vpc-bare-metal-servers-network)). <!-- ev: ibm-shared-bandwidth -->

On both nodes `Get-NetAdapterRdma` listed no physical adapter, and SMB reported every interface as `RdmaCapable False`. Microsoft lists RDMA-capable network adapters as the recommended interconnect "for high performance, at scale, or deployments of a 4+ node cluster", and a 10 Gbps adapter as the minimum for a small two-node or three-node cluster. Microsoft also recommends two or more network connections from each node ([Storage Spaces Direct hardware requirements](https://learn.microsoft.com/en-us/windows-server/storage/storage-spaces/storage-spaces-direct-hardware-requirements)). The nodes meet the minimum speed and have one connection. <!-- ev: no-rdma -->

### VLAN-interface VMs stay in one zone

A VLAN interface belongs to one subnet and one zone. A live migration of a VM with a VLAN interface to the node in the same zone moved the interface with the VM. A live migration to the node in the other zone succeeded and the VM lost its network. A cluster whose VMs use this pattern keeps both nodes in one zone. VMs that must keep their address across zones use Hyper-V Software Defined Networking instead. <!-- ev: vlan-one-zone -->

### Single point of failure in the SDN design

The appliance VM that gives the virtual network its route to the VPC is one VM in one zone, and its VLAN interface floats only within that zone. VPC access from the virtual network stops while it is down; stopping or moving it was not tested. <!-- ev: sdn-spof -->

### Cluster address routes need no change on a failover

The cluster IP addresses and the Network Controller REST address are reachable from other subnets through /32 VPC routes. A route has one fixed next hop, so each role that fails over has one address in each node subnet and one route to the node in that subnet. Only the address in the owner's subnet is online. With one REST address the `ApiService` role did not come online on node 2; with an address in each subnet it moved to node 2 and back in 5.4 to 8.1 seconds, and no route changed. A drain or a node loss, and a client that cached the old DNS record, were not tested. <!-- ev: rest-failover -->

### Witness in the zone of node 1

The cluster's file share witness is a share on the domain controller `s2d-bm-dc`, which runs in `eu-de-2`, the zone of node 1. A two-node cluster has three votes, the two nodes and the witness, and node 1 and the witness are in one zone. Microsoft states that "A two-server deployment requires a cluster witness; otherwise, if either server goes offline, the other server becomes unavailable" ([Deploy Storage Spaces Direct](https://learn.microsoft.com/en-us/windows-server/storage/storage-spaces/deploy-storage-spaces-direct)). The lab as built by chapters 10 to 15 keeps the witness on the domain controller. [Chapter 31](31-test-a-zone-loss-with-a-witness-in-a-third-zone.md) moves the witness to a VSI in a third zone and tests the loss of the zone of node 1. <!-- ev: witness-zone -->

## IBM Cloud VPC limits that apply

IBM states these limits for bare metal network interfaces ([Networking overview for Bare Metal Servers on VPC](https://cloud.ibm.com/docs/vpc?topic=vpc-bare-metal-servers-network)). <!-- ev: ibm-nic-limits -->

| Limit | Value |
|---|---|
| PCI interfaces per bare metal server | 8; the server must be stopped to add or remove one |
| Network interfaces per server, PCI and VLAN together | 25, or up to 128 with the CLI or API |
| VLAN interfaces with one VLAN ID | Must be in one subnet; IBM states a one-to-one VLAN ID and subnet mapping |
| Bare metal capacity in a zone | Not guaranteed; the create call can be accepted and the server then fail with `cannot_start_capacity` |

Caption: IBM Cloud VPC limits for bare metal network interfaces and capacity.

Each VM adapter on a per-VM VLAN interface uses one network interface. With one PCI interface and the two provider VLAN interfaces that the SDN design adds on each node, a node has room for 22 more interfaces within the limit of 25. IBM states that going over 25 with the CLI or API "can affect the performance of vMotion"; the effect on Hyper-V is not documented. On 26 November 2026 an order for a `bx3d-metal-48x256` server in `eu-de-1` and a later order in `eu-de-2` both ended in `cannot_start_capacity`, and the order in `eu-de-3` succeeded. <!-- ev: capacity-eu-de -->

## Storage Spaces Direct limits

Microsoft states the limits for Windows Server 2019 and later: a minimum of two servers and a maximum of 16, 400 TB of raw capacity per server, and 4 PB per pool ([Storage Spaces Direct hardware requirements](https://learn.microsoft.com/en-us/windows-server/storage/storage-spaces/storage-spaces-direct-hardware-requirements)). The lab has two nodes and 61.44 TB of raw capacity, 8 drives of 7.68 TB. Microsoft's minimum for all-NVMe capacity is 4 drives in each server, and each node has 4. Chapter 17 adds a third node with the same four drives. <!-- ev: s2d-limits -->

## Next steps

- Read [Design Hyper-V clusters on IBM Cloud VPC bare metal](reference-architecture.md) for the requirement that answers each limit.
- Read the lab's [chapter 25](25-connect-a-hyper-v-vm-to-the-vpc-with-a-vlan-interface.md) and [chapter 27](27-connect-hyper-v-vms-across-zones-with-sdn.md) for the two VM networking patterns.

## Where these come from

- [Create a failover cluster](https://learn.microsoft.com/en-us/windows-server/failover-clustering/create-failover-cluster), Microsoft.
- [Storage Spaces Direct hardware requirements](https://learn.microsoft.com/en-us/windows-server/storage/storage-spaces/storage-spaces-direct-hardware-requirements), Microsoft.
- [Deploy Storage Spaces Direct](https://learn.microsoft.com/en-us/windows-server/storage/storage-spaces/deploy-storage-spaces-direct), Microsoft.
- [Software defined networking (SDN) in Azure Stack HCI and Windows Server](https://learn.microsoft.com/en-us/windows-server/networking/sdn/software-defined-networking), Microsoft.
- [Dynamic optimization and power optimization](https://learn.microsoft.com/en-us/system-center/vmm/vm-optimization), Microsoft.
- [FAQ for Microsoft Windows Server stock images](https://cloud.ibm.com/docs/vpc?topic=vpc-windows-server-stock-images-faq), IBM Cloud.
- [How do I fix a hardware issue?](https://cloud.ibm.com/docs/vpc?topic=vpc-bare-metal-troubleshoot-hardware-issues), IBM Cloud.
- [Networking overview for Bare Metal Servers on VPC](https://cloud.ibm.com/docs/vpc?topic=vpc-bare-metal-servers-network), IBM Cloud.
- The lab's own results, in the chapters named in the text and in `hyper-v-s2d-bm-poc/BM-TEST-JOURNAL.md`.
