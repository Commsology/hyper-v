# Design Hyper-V clusters on IBM Cloud VPC bare metal

<!-- evidence: executed where=S2D-BM-CLUSTER lab, eu-de date=2026-11-27 -->

The reference architecture for a two-node Hyper-V cluster with Storage Spaces Direct on IBM Cloud VPC bare metal, with its sizing and design requirements.

## Overview

This page is for architects and engineers who design a Windows Server Hyper-V cluster on IBM Cloud VPC and need the facts behind each design choice. It describes one design: two bare metal servers in a failover cluster that pools their local NVMe drives into shared storage with Storage Spaces Direct (S2D). The VMs run on that shared storage. Each design decision is a row in a design requirements table, with the facts that make it necessary and what it costs.

The design suits these use cases:

- **Run Windows Server Hyper-V VMs with high availability on IBM Cloud.** A VM restarts on the other node when a node fails, and moves between nodes with live migration.
- **Give VMs addresses on the VPC network.** A VM that needs a VPC address and VPC security group rules gets its own VPC VLAN interface.
- **Move VMs between zones and keep their address.** VMs on a Hyper-V software-defined network (SDN) virtual network keep their address when they move to a node in another zone.
- **Protect VMs with backup and replication.** The design connects Veeam Backup & Replication to the cluster.

Every performance figure comes from synthetic load tests on the cluster. No VM workload was measured, so the repository holds no result for a specific application. The tutorials show how each part of the design is built. Chapters 14, 15, 16 and 90 have not run as written: they are marked blocked until the rebuild runs them. Parts of the design that no test has covered are listed in [Not tested yet](#not-tested-yet).

## Architecture diagram

![The reference architecture: an IBM Cloud VPC in one region with two bare metal Hyper-V nodes, one in each of two zones and each in its own host subnet, joined in a failover cluster with a Storage Spaces Direct pool; a management subnet in a third zone with the domain controller, witness, file server, Windows Admin Center, SCVMM and backup servers; per-VM VLAN interfaces, an SDN virtual network and an appliance VM for VM networking; a standalone replica host; and access through a client VPN and transit gateway.](images/ra/hyper-v-vpc-bare-metal-ra.drawio.svg)

The diagram shows the design. Callout 1 is the two bare metal nodes, `bx3d-metal-48x256`, one per zone, each with one PCI interface at 100 Gbps, a host security group and four NVMe drives. Callout 2 is the failover cluster and the S2D pool built from the nodes' local NVMe drives, with the cluster shared volumes, a cluster IP in each host subnet, and the /32 routes that point the cluster IPs and the Network Controller REST address at the node that owns them. Callout 3 is the management subnet in the third zone, with the domain controller, the witness, the file server, Windows Admin Center, SCVMM and the backup server. Callout 4 is VM networking: a VM on a per-VM VLAN interface with its own VM security group, an appliance VM that joins the SDN virtual network to the VPC, and VMs on the SDN virtual network across both zones. Callout 5 is the rule that the management subnet holds no cluster IP. Callout 6 is access: a client-to-site VPN and a transit gateway, with no floating IPs. The diagram shows the target design, not the lab: the lab's management VSIs share node 1's subnet and the management subnet in a third zone has not been built (`HV-MGT-REQD-007`). The lab's witness is on a VSI in a third zone, `eu-de-1` (`HV-AVL-REQD-005`), and the lab has a third node in the zone of node 2. The standalone Hyper-V host is the target of VM replicas; the Veeam tests ran it in node 1's zone and ran the backup server in a second VPC. [Download the editable diagram](images/ra/hyper-v-vpc-bare-metal-ra.drawio.svg).

## Terms used in this page

- **Bare metal server:** a physical server that IBM Cloud dedicates to one customer. The design uses two.
- **CAU (Cluster-Aware Updating):** a Windows Server feature that installs updates on each cluster node in turn, moving the node's VMs away first.
- **CBT (changed block tracking):** a record of which disk blocks changed since the last backup, so that the next backup reads only those blocks.
- **CredSSP:** a Windows authentication method that passes a user's credentials from one computer to a second one, so that the second computer can act for the user on a third.
- **CSV (cluster shared volume) and CSVFS_ReFS:** a volume that every cluster node reads and writes at the same time. CSVFS_ReFS is a CSV that uses the ReFS file system.
- **Drain:** to move all VMs and cluster roles off a node before maintenance.
- **File share witness:** an SMB share on a server outside the cluster that holds one vote in the cluster's quorum.
- **Floating VLAN interface:** a VPC VLAN interface that is not tied to one server. Any server in the same zone that allows its VLAN can use it.
- **IP spoofing:** a setting on a VPC network interface that lets the server send and receive traffic for addresses other than its own.
- **Network Controller:** the Windows Server SDN component that holds the configuration of virtual networks. Here it runs as cluster roles on the two Hyper-V nodes.
- **Nested resiliency:** an S2D volume type that keeps four copies of data on a two-node cluster, so the volume survives a node failure and a drive failure at the same time.
- **NRPT (Name Resolution Policy Table):** a Windows setting that sends DNS lookups for a named domain to a chosen DNS server.
- **PCI interface:** the network interface of a bare metal server as VPC sees it. Every interface of the server shares its bandwidth.
- **Pool:** the set of drives that S2D combines. Volumes are cut from the pool.
- **Provider address, provider network:** the addresses that the SDN hosts use to carry virtual network traffic between them. Here each is the reserved address of a VPC VLAN interface.
- **Quorum:** the majority of votes a cluster needs to stay online. Each node and the witness holds one vote.
- **RDMA (remote direct memory access):** a network feature that moves data between servers without using the host CPU for each packet.
- **Reserved capacity:** the pool space left unallocated so that S2D can repair a failed drive in place.
- **Resiliency period:** the time the cluster waits for an isolated node before it restarts that node's VMs elsewhere.
- **S2D (Storage Spaces Direct):** the Windows Server feature that pools the local drives of cluster nodes into shared storage.
- **SCVMM (System Center Virtual Machine Manager):** Microsoft's tool to manage Hyper-V hosts, clusters and VMs.
- **SDN (software-defined network):** the Windows Server feature that creates virtual networks for VMs, with Network Controller as its control plane.
- **SMB 3:** the file-sharing protocol that S2D and Hyper-V use between servers, and that file shares use.
- **SPN (service principal name):** the name under which a service is registered in Active Directory so that clients can authenticate to it with Kerberos.
- **TB and TiB:** TB is a decimal unit (10^12 bytes), which drive makers use. TiB is a binary unit (2^40 bytes), which Windows shows. 61.44 TB is 55.9 TiB.
- **Transit gateway:** the IBM Cloud service that connects VPCs and other networks, here the administrators' VPN and the backup server's VPC.
- **Two-way mirror:** an S2D volume type that keeps two copies of data, one on each node.
- **Unmanaged port profile:** a Hyper-V virtual port setting that tells an SDN host that the Network Controller does not manage the VM's adapter.
- **VBR (Veeam Backup & Replication):** the backup and replication product that the design connects to the cluster.
- **VLAN interface:** a VPC network interface of type VLAN on a bare metal server. It has its own VLAN ID, subnet, address, MAC address and security groups.
- **VMD (Intel Volume Management Device):** a controller that can sit between the CPU and NVMe drives. When it hides the drives from the Windows NVMe driver, S2D cannot build virtual disks.
- **VSI (virtual server instance):** a virtual machine in an IBM Cloud VPC.
- **VSS (Volume Shadow Copy Service):** the Windows service that gives backup software a consistent copy of a volume or share.
- **VXLAN:** the encapsulation that SDN uses to carry virtual network traffic between the hosts' provider addresses.
- **WAC (Windows Admin Center):** Microsoft's browser-based management tool for Windows servers and clusters.
- **Zone:** one data centre of an IBM Cloud region. A VPC subnet belongs to one zone.

## Views of the design

Five more diagrams show one view each. Each has a text description under it, and an editable draw.io SVG.

### Physical and host networking

![One bare metal node: VMs and an appliance VM on the Hyper-V external switch, host and SDN provider virtual adapters, one 100 Gbps PCI interface, four NVMe drives, and the VPC VLAN interfaces, security groups and routes attached to the node in its zone.](images/ra/ra-host-networking.drawio.svg)

Callout 1 is the single PCI interface that carries every tagged VLAN and shares its 100 Gbps between storage, live migration, VM and backup traffic. Callout 2 is the Hyper-V external switch, which separates VM adapters on VLAN 100, the host virtual adapter at MTU 9000, the SDN provider adapters and an optional host adapter for a separate traffic type. Callout 3 is the VPC side: one VPC VLAN interface for each VM adapter, each provider address and each separate host traffic type, with the host and VM security groups and the /32 routes. Node 2 repeats the layout in its own zone. [Download the editable diagram](images/ra/ra-host-networking.drawio.svg).

### Storage

![The storage view: eight NVMe drives, four on each node, form one Storage Spaces Direct pool of 61.44 TB; reserved capacity of one drive per node; three resiliency types with their copies and usable capacity; and cluster shared volumes owned by one node each.](images/ra/ra-storage.drawio.svg)

Callout 1 is the two nodes' local NVMe drives. Callout 2 is the pool, 61.44 TB raw, with one drive per node held as reserved capacity. Callout 3 is the three resiliency types and their usable capacity on this pool: two-way mirror 23.04 TB, nested two-way mirror 11.52 TB, nested mirror-accelerated parity 16.1 to 18.4 TB. Callout 4 is the cluster shared volumes, where the owner node serves the I/O of a volume. [Download the editable diagram](images/ra/ra-storage.drawio.svg).

### VM networking

![The two VM networking patterns: a VM on a per-VM VLAN interface in one zone, and VMs on an SDN virtual network across two zones with an appliance VM that reaches the VPC.](images/ra/ra-vm-networking.drawio.svg)

Callout 1 is the per-VM VLAN interface pattern: the VM adapter carries the VLAN ID and the interface's MAC address, and the VM keeps its address only in one zone. Callout 2 is the SDN virtual network pattern: VMs keep their address across zones, with VXLAN between the provider addresses. Callout 3 is the appliance VM, which reaches the VPC through its own VLAN interface; VPC servers see its address and cannot open connections to the VMs' virtual network addresses. [Download the editable diagram](images/ra/ra-vm-networking.drawio.svg).

### Management and identity

![The management subnet in the third zone holds the domain controller, witness, Windows Admin Center, SCVMM, backup and file servers, and connects to the failover cluster in the host subnets for domain join, witness vote, WinRM and backup; administrators arrive through a VPN and a transit gateway.](images/ra/ra-management-identity.drawio.svg)

Callout 1 is the management subnet and its servers. Callout 2 is the cluster in the host subnets, with its cluster IPs and REST address routed to the owning node. Callout 3 is administrator access through the VPN and the transit gateway, which the host security group allows from `10.0.0.0/8`. [Download the editable diagram](images/ra/ra-management-identity.drawio.svg).

### Zone-failure behaviour

![Three panels of the cluster's votes by zone with three nodes in two zones and a witness in a third: the loss of eu-de-2 with node 1, tested, leaves nodes 2 and 3 and the witness; the loss of eu-de-3 with nodes 2 and 3, calculated, leaves one of three votes and stops the cluster; the loss of the witness zone, calculated, leaves all three node votes.](images/ra/ra-zone-failure.drawio.svg)

Callout 1 is the loss of `eu-de-2`, the zone of node 1, which was tested: node 1 was powered off, nodes 2 and 3 and the witness kept the cluster online, and the VMs restarted on the other nodes 4 minutes 33 seconds after the power-off. Callout 2 is the loss of `eu-de-3`, the zone of nodes 2 and 3: the two node votes go at once, the witness gets no vote in time, and the cluster stops. It is calculated from Microsoft's quorum table and was not tested. One node in each of three zones avoids it. Callout 3 is the loss of the witness's zone, `eu-de-1`: the witness holds no vote while three nodes are up, so the cluster keeps three of three node votes. It was not tested. The domain controller is in `eu-de-2` and stayed up in the test. [Download the editable diagram](images/ra/ra-zone-failure.drawio.svg).

## Design requirements heat map

The table shows the design areas on this page, how many requirements each holds, and the open work that adds to each.

| Area | Requirements | What the area covers | Open work |
|---|---|---|---|
| Compute | `HV-CMP` (8) | Bare metal profile, image, node symmetry, size, first boot | See [Not tested yet](#not-tested-yet) |
| Storage | `HV-STO` (12) | S2D pool, resiliency, reserve, volume count and ownership, drive and node replacement | See [Not tested yet](#not-tested-yet) |
| Physical and VPC network | `HV-NET` (11) | PCI interface, RDMA, subnets, routes, jumbo frames, switch | See [Not tested yet](#not-tested-yet) |
| VM networking | `HV-VMN` (9) | Per-VM VLAN interfaces, SDN virtual networks, restored VMs | None |
| Management and operations | `HV-MGT` (28) | Domain, remote management, patching, management subnet, SCVMM, monitoring, host and VM metrics and alerts, guest events, moving VMs from VMware | See [Not tested yet](#not-tested-yet) |
| Availability | `HV-AVL` (11) | Zone layout, witness, failover timing, REST address and route behaviour, disaster recovery to a second region | See [Not tested yet](#not-tested-yet) |
| Account | `HV-ACC` (5) | Access groups, tags, audit events, flow logs, quotas | None |
| Security | `HV-SEC` (22) | Security groups, password handling, host settings, Secure Boot, Credential Guard and BitLocker on the nodes, virtual TPM, BitLocker, hardening scripts for Windows and Linux VMs | See [Not tested yet](#not-tested-yet) |
| Backup and replication | `HV-BKP` (11) | Veeam with the cluster, restores, replication to a standalone host | None |

Caption: Design areas, requirement counts and open work.

## Components

| Component | What it is in this design | Built in |
|---|---|---|
| Bare metal servers for VPC | Two `bx3d-metal-48x256` servers: 48 vCPU, 256 GiB of memory, four 7.68 TB NVMe data drives, one 100 Gbps PCI interface | [Chapter 12](12-order-bare-metal-nodes-with-windows-datacenter.md) |
| Windows Server 2025 Datacenter | IBM's stock bare metal image `ibm-windows-server-2025-full-datacenter-amd64-*` on both nodes | [Chapter 12](12-order-bare-metal-nodes-with-windows-datacenter.md) |
| Failover Clustering and Hyper-V | A two-node cluster with a file share witness; VMs are cluster roles | [Chapter 14](14-join-the-nodes-and-create-a-failover-cluster.md), [chapter 20](20-create-a-highly-available-vm.md) |
| Storage Spaces Direct | One pool from the eight NVMe drives, CSVFS_ReFS volumes | [Chapter 15](15-enable-storage-spaces-direct-on-bare-metal.md) |
| Domain controller VSI | `bx2-4x16`, Active Directory and DNS | [Chapter 13](13-create-an-active-directory-domain-controller.md) |
| Witness VSI | `bx2-2x8` in `eu-de-1`, a Windows Server Standard VSI that holds the file share witness | [Chapter 31](31-test-a-zone-loss-with-a-witness-in-a-third-zone.md); `provision.sh --witness-vsi` builds it in the management subnet |
| VPC network | One VPC; one subnet per zone for hosts; two security groups, one for hosts and one for VMs | [Chapter 11](11-create-the-vpc-network-across-zones.md) |
| Host network | VLAN allow list, IP spoofing, `/32` routes for the cluster IPs, external switch, jumbo frames | [Chapter 16](16-prepare-the-vpc-and-hosts-for-vm-networking.md) |
| Per-VM VLAN interfaces | A floating VPC VLAN interface for each VM that needs a VPC address | [Chapter 25](25-connect-a-hyper-v-vm-to-the-vpc-with-a-vlan-interface.md) |
| Hyper-V SDN | Network Controller as cluster roles, a VXLAN virtual network, provider subnets per zone, an appliance VM to the VPC | [Chapter 26](26-deploy-the-network-controller-on-the-cluster.md), [chapter 27](27-connect-hyper-v-vms-across-zones-with-sdn.md) |
| Transit gateway and client VPN | Access from administrators' workstations; no floating IPs | [Chapter 10](10-prepare-access-for-the-hyper-v-lab.md), [chapter 11](11-create-the-vpc-network-across-zones.md) |
| Standalone Hyper-V host | A host outside the cluster that receives replicas of VMs | [Chapter 25](25-connect-a-hyper-v-vm-to-the-vpc-with-a-vlan-interface.md) |
| File server VSI | A Windows VSI with an SMB 3 share; a VPC target in chapter 27 and a VM store in the Veeam tests | [Chapter 27](27-connect-hyper-v-vms-across-zones-with-sdn.md) |
| Windows Admin Center VSI | WAC on a management VSI | No chapter; run record in `hyper-v-s2d-bm-poc/results/2026-11-27-wac` |
| System Center Virtual Machine Manager | SCVMM 2025 on a management VSI | [Chapter 28](28-manage-the-cluster-with-scvmm.md) |
| Health monitoring and IBM Cloud Logs | A scheduled check on each node that writes Windows events; the Logging agent for Windows sends the events to an IBM Cloud Logs instance | [Chapter 29](29-monitor-the-hyper-v-cluster-and-alert-on-faults.md) |
| Veeam Backup & Replication | A backup server that reaches the cluster through the transit gateway | The [Veeam test project](https://github.com/neil1taylor/vbr_13_1) |

Caption: Components of the reference architecture.

## Size the cluster

Size a two-node cluster in five checks, in this order. The figures are for the profile `bx3d-metal-48x256`: 48 vCPU, 256 GiB of memory and four 7.68 TB NVMe data drives per node.

**Check 1: storage capacity.** Raw pool is nodes times data drives times drive size. Reserve capacity of one drive per server, up to four drives. Then divide by the footprint of the resiliency type: a two-way mirror keeps two copies (50 percent efficiency), nested two-way mirror keeps four (25 percent), and nested mirror-accelerated parity is about 35 to 40 percent ([Plan volumes](https://learn.microsoft.com/en-us/windows-server/storage/storage-spaces/plan-volumes)). Create at least one volume per node, at most 64 TB each. For backups that use VSS with the Volsnap provider, Microsoft gives 10 TB per volume.

| Item | Value |
|---|---|
| Raw pool: 2 nodes x 4 drives x 7.68 TB | 61.44 TB (Windows shows 55.9 TiB) |
| Reserve: 2 drives x 7.68 TB | 15.36 TB |
| Left for volume footprints | 46.08 TB |
| Usable with two-way mirror (50 percent) | 23.04 TB |
| Usable with nested two-way mirror (25 percent) | 11.52 TB |
| Usable with nested mirror-accelerated parity (35 to 40 percent) | 16.1 to 18.4 TB |

Caption: Storage capacity of the two-node pool, in decimal TB unless stated.

**Check 2: memory and CPU with one node down.** When one node fails or is drained, every VM runs on the other node. The memory of all VMs, plus the host's own use, must fit in one node's 256 GiB, and the VMs' vCPU demand must fit in one node's 48 vCPU. Microsoft lists the memory that S2D nodes need as "Memory for Windows Server, VMs, and other apps or workloads" plus "4 GB of RAM per terabyte (TB) of cache drive capacity on each server" ([Storage Spaces Direct hardware requirements](https://learn.microsoft.com/en-us/windows-server/storage/storage-spaces/storage-spaces-direct-hardware-requirements)). The host's own memory use on a running node is not measured in this repository, so measure it before sizing a production cluster.

**Check 3: network.** Each node has one 100 Gbps PCI interface. IBM states that "The bandwidth is shared by all the network interfaces on the server" ([Networking overview for Bare Metal Servers on VPC](https://cloud.ibm.com/docs/vpc?topic=vpc-bare-metal-servers-network)), so storage traffic between the nodes, live migration, VM traffic and backup share it. The nodes have no RDMA, and every write to a two-way mirror volume also crosses the network to the other node.

**Check 4: measured performance.** The next section gives the results. Use them as a ceiling, not as a figure for sizing VMs.

**Check 5: zones.** The nodes are in two zones, and a write waits for the other zone. The ping time between the zones was 1 ms. [Zone layout](#zone-layout) states what each layout changes.

The cost and licences of a sized cluster are on [Licensing and cost](reference-licensing-and-cost.md).

## Compare the bare metal profiles

Eleven bare metal profiles in the `bx3d`, `cx3d` and `mx3d` families have the same NVMe layout as the lab's profile: one 480 GB boot drive and four or eight 7.68 TB NVMe data drives, read with `ibmcloud is bare-metal-server-profile` and listed on [Bare metal server profiles](https://cloud.ibm.com/docs/vpc?topic=vpc-bare-metal-servers-profile). Only `bx3d-metal-48x256` was tested with Storage Spaces Direct (`HV-CMP-REQD-001`). The figures for the other ten are arithmetic on the profile data and the catalogue price. <!-- ev: sizing-profiles -->

| Profile | vCPU | Memory (GiB) | Data drives (7.68 TB) | Raw pool, 2 nodes (TB) |
|---|---|---|---|---|
| `bx3d-metal-48x256` | 48 | 256 | 4 | 61.44 |
| `bx3d-metal-64x256` | 64 | 256 | 4 | 61.44 |
| `bx3d-metal-192x1024` | 192 | 1024 | 8 | 122.88 |
| `cx3d-metal-48x128` | 48 | 128 | 4 | 61.44 |
| `cx3d-metal-64x128` | 64 | 128 | 4 | 61.44 |
| `mx3d-metal-16x128` | 16 | 128 | 4 | 61.44 |
| `mx3d-metal-48x512` | 48 | 512 | 4 | 61.44 |
| `mx3d-metal-64x512` | 64 | 512 | 4 | 61.44 |
| `mx3d-metal-96x1024` | 96 | 1024 | 8 | 122.88 |
| `mx3d-metal-128x1024` | 128 | 1024 | 8 | 122.88 |
| `mx3d-metal-192x2048` | 192 | 2048 | 8 | 122.88 |

Caption: Compute and storage of each profile in a two-node cluster.

The usable capacity applies the reserve of one drive per server, up to four drives (two drives for two nodes), and the footprint of each resiliency type from Check 1.

| Profile | Two-way mirror (TB) | Nested two-way mirror (TB) | Nested mirror-accelerated parity (TB) |
|---|---|---|---|
| `bx3d-metal-48x256` | 23.04 | 11.52 | 16.1 to 18.4 |
| `bx3d-metal-64x256` | 23.04 | 11.52 | 16.1 to 18.4 |
| `bx3d-metal-192x1024` | 53.76 | 26.88 | 37.6 to 43.0 |
| `cx3d-metal-48x128` | 23.04 | 11.52 | 16.1 to 18.4 |
| `cx3d-metal-64x128` | 23.04 | 11.52 | 16.1 to 18.4 |
| `mx3d-metal-16x128` | 23.04 | 11.52 | 16.1 to 18.4 |
| `mx3d-metal-48x512` | 23.04 | 11.52 | 16.1 to 18.4 |
| `mx3d-metal-64x512` | 23.04 | 11.52 | 16.1 to 18.4 |
| `mx3d-metal-96x1024` | 53.76 | 26.88 | 37.6 to 43.0 |
| `mx3d-metal-128x1024` | 53.76 | 26.88 | 37.6 to 43.0 |
| `mx3d-metal-192x2048` | 53.76 | 26.88 | 37.6 to 43.0 |

Caption: Usable capacity of a two-node cluster in decimal TB, after the reserve.

## Compare VM density and cost

The VM density example is a VM with 2 vCPU, 8 GiB of memory and 400 GB of storage. It is counted with one node down, so all VMs run on one node: the vCPU limit is the node's vCPU divided by 2 with no overcommit, the memory limit is the node's memory divided by 8 GiB with no reserve for the host, and the storage limit is the usable capacity of nested mirror-accelerated parity at 35 percent. The cluster holds the lowest of the three. The cost is the list price in `eu-de` at 730 hours for two nodes: the server, the 100 Gbps bandwidth charge, and the Windows Datacenter charge for every core of the profile, as on [Licensing and cost](reference-licensing-and-cost.md). It leaves out the management VSIs, the transit gateway and the VPN.

| Profile | VMs by vCPU, memory, storage | VMs per cluster | Two nodes, USD a month | USD a month per VM |
|---|---|---|---|---|
| `bx3d-metal-48x256` | 24 / 32 / 40 | 24 | 13,339 | 556 |
| `bx3d-metal-64x256` | 32 / 32 / 40 | 32 | 14,922 | 466 |
| `bx3d-metal-192x1024` | 96 / 128 / 94 | 94 | 38,697 | 412 |
| `cx3d-metal-48x128` | 24 / 16 / 40 | 16 | 12,549 | 784 |
| `cx3d-metal-64x128` | 32 / 16 / 40 | 16 | 14,068 | 879 |
| `mx3d-metal-16x128` | 8 / 16 / 40 | 8 | 9,848 | 1,231 |
| `mx3d-metal-48x512` | 24 / 64 / 40 | 24 | 14,760 | 615 |
| `mx3d-metal-64x512` | 32 / 64 / 40 | 32 | 16,458 | 514 |
| `mx3d-metal-96x1024` | 48 / 128 / 94 | 48 | 29,092 | 606 |
| `mx3d-metal-128x1024` | 64 / 128 / 94 | 64 | 32,647 | 510 |
| `mx3d-metal-192x2048` | 96 / 256 / 94 | 94 | 45,904 | 488 |

Caption: VM density and list cost for a VM of 2 vCPU, 8 GiB and 400 GB.

The cost per VM falls from 1,231 US dollars for `mx3d-metal-16x128` to 412 US dollars for `bx3d-metal-192x1024`. The two-node `bx3d-metal-48x256` cluster of the reference design costs 556 US dollars per VM. Memory is the limit on the `cx3d` profiles, vCPU on the `mx3d` profiles up to 128 vCPU, and storage on the two 192 vCPU profiles. The host's own memory use is not measured here, so the memory limits are upper bounds.

## Performance

The baseline ran on 27 November 2026 on the cluster with node 1 in `eu-de-2` and node 2 in `eu-de-3`, the host virtual adapter at MTU 9000, four RSS queues on the physical adapter, and a two-way mirror volume owned by node 1. It used Microsoft DiskSpd 2.3 for storage and NTttcp 5.40 for the network. The full results, with raw output, are in [the performance baseline](https://github.com/commsology/hyper-v/blob/main/hyper-v-s2d-bm-poc/results/2026-11-27-perf-baseline/README.md).

| Network test, node 1 to node 2 (NTttcp, 16 threads) | Throughput | Sender CPU |
|---|---|---|
| 60 s | 7,539 MB/s (about 60 Gbit/s) | 11.6 % |
| 30 s, host settings baseline | 7,314 MB/s | 11.3 % |
| 30 s, after the settings tests | 7,172 MB/s | 12.0 % |

Caption: Network throughput between the zones.

| Storage test (DiskSpd, 60 s, caching off) | From | IOPS | MiB/s | Average latency |
|---|---|---|---|---|
| 4K random read | node 1 (owner) | 450,384 | 1,759 | 0.035 ms |
| 4K random 70/30 read/write | node 1 (owner) | 301,148 | 1,176 | read 0.063 ms, write 0.588 ms |
| 64K sequential read | node 1 (owner) | 196,239 | 12,265 | 0.138 ms |
| 64K sequential write | node 1 (owner) | 65,130 | 4,071 | 0.748 ms |
| 4K random 70/30 read/write | node 2 (not owner) | 182,908 | 714 | read 1.184 ms, write 1.884 ms |

Caption: Storage results on one two-way mirror volume.

Reads on the owner come from its local copy, and every write also goes to the copy on the other node in the other zone. From node 2, which does not own the volume, the same mixed test gave 39 percent fewer IOPS and about six times the latency, because ReFS cluster shared volumes send I/O from a non-owner node through the owner over the network. Each result is one run on one volume at one time of day, with synthetic load. A Veeam test session used the cluster at the same time.

## Compute

| Requirement ID | Design requirement | Justification | Implication |
|---|---|---|---|
| HV-CMP-REQD-001 | Use the `bx3d` bare metal profile family with IBM's stock Windows Server 2025 Datacenter bare metal image. | - Storage Spaces Direct worked on `bx3d-metal-48x256` with the stock Datacenter image: pool, mirrored volume, clustered VMs, live migration and failover all passed.<br>- On `bx3d` the NVMe data drives are driven by `stornvme` with no Intel VMD device; on `bx2d` with custom images the drives sat behind VMD and S2D virtual disks could not be created.<br>- Storage Spaces Direct requires the Datacenter edition ([Deploy Storage Spaces Direct](https://learn.microsoft.com/en-us/windows-server/storage/storage-spaces/deploy-storage-spaces-direct)).<br>- Alternatives considered: (a) Storage Spaces Direct on VSIs with VPC block volumes: the pool formed and virtual disk creation failed, because the VSI's VirtIO SCSI bus could not present the new LUNs, so the variant was abandoned. (b) StarWind VSAN Free on bare metal and on VSIs: both ran, and were archived because S2D then worked on `bx3d`, not because they failed ([archived variants](https://github.com/neil1taylor/hyper-v/blob/main/archive/README.md)). S2D is part of the Windows Server Datacenter edition that the image already carries, and Microsoft supports it as the storage layer of a Windows Server cluster. | No custom image is built or maintained. `bx2d` profiles are not part of the design. Other `bx3d` profiles were not tested. |
| HV-CMP-REQD-002 | Use the same profile for both nodes. | - Two-way mirroring keeps one copy of all data on the drives in each server (Microsoft).<br>- Microsoft lists the same manufacturer and model for all servers, and the same number and type of drives in every server ([hardware requirements](https://learn.microsoft.com/en-us/windows-server/storage/storage-spaces/storage-spaces-direct-hardware-requirements)).<br>- When one node is down, the other must carry every VM (`HV-CMP-REQD-003`). | When a zone has no capacity for the profile, both nodes move to the next profile together. `hyper-v-s2d-bm-poc/provision.sh --profiles` in the repository does this. |
| HV-CMP-REQD-003 | Size the cluster so that one node can run every VM. | - When node 2 was cut from the network, the cluster restarted its VM on node 1.<br>- A drain moved every role to the other node.<br>- Microsoft lists a node's memory as the memory for Windows Server, VMs and other workloads, plus metadata memory for cache drives. | Each node runs at most half of its memory and vCPU in normal operation, less the host's own use. The host's own memory use was not measured. |
| HV-CMP-REQD-004 | Create every server with user data and the metadata service on. | - A server created without user data had no SSH access and no known password.<br>- The image's first-boot agent reached user data only with the metadata service turned on. | A server created without user data must be re-initialised. What the user data holds is in [Implementation notes](#implementation-notes). |

Caption: Compute design requirements for servers and cluster size.

## VM placement and start order

| Requirement ID | Design requirement | Justification | Implication |
|---|---|---|---|
| HV-CMP-REQD-005 | Create VMs as generation 2 with static memory. | - Microsoft recommends generation 2 virtual machines, and a VM's generation cannot be changed after it is created ([Generation 1 or 2](https://learn.microsoft.com/en-us/windows-server/virtualization/hyper-v/plan/should-i-create-a-generation-1-or-2-virtual-machine-in-hyper-v)).<br>- Microsoft: "You can't use Virtual NUMA and dynamic memory features at the same time" ([Processor performance](https://learn.microsoft.com/en-us/windows-server/administration/performance-tuning/role/hyper-v-server/processor-performance)).<br>- The lab's VMs are generation 2 with static memory (4096 MB) and NUMA spanning is on. | A guest that generation 2 does not support needs generation 1. The effect of dynamic memory or NUMA settings on performance was not measured. |
| HV-CMP-REQD-006 | Give VMs that must not share a node the same anti-affinity class name. | - A move that named the partner's node succeeded and put both VMs on one node.<br>- A move without a node placed the VM on the third node, not on the partner's node.<br>- Microsoft calls the class name a "soft" block, and describes a hard block as the cluster property `ClusterEnforcedAntiAffinity` ([Cluster affinity](https://learn.microsoft.com/en-us/windows-server/failover-clustering/cluster-affinity)). | A class name does not stop an administrator, SCVMM or node fairness (`HV-CMP-REQD-008`) from putting the VMs together. The hard setting was not tested. |
| HV-CMP-REQD-007 | Set a preferred owner for a VM that should run on one node when no node is named. | - After the owner was set to `POC-S2D-BM-N3`, a move without a node put the VM there from `s2d-bm-n2`.<br>- `Set-ClusterOwnerNode -Owners @()` and `-Owners $null` did not clear the setting; `-Owners ''` did. | Failover after the loss of a node with a preferred owner was not tested. For the roles that need a route, see `HV-AVL-REQD-006`. |
| HV-CMP-REQD-008 | Set a priority and, for a start order, cluster group sets with a dependency; know that node fairness can move VMs. | - Priorities 3000 and 1000 were set and read back.<br>- A set with a provider set was created for two VMs, with `StartupDelayTrigger` `Delay` and `StartupDelay` 20.<br>- The cluster reads `AutoBalancerMode` 2 and `AutoBalancerLevel` 1: Microsoft describes mode 2 as balancing on node join and every 30 minutes, and level 1 as a host more than 80 percent loaded ([VM load balancing](https://learn.microsoft.com/en-us/windows-server/failover-clustering/vm-load-balancing-overview)). | The start order was not tested with a cold start or a node failure. A VM on a per-VM VLAN interface that node fairness moves to a node in another zone loses its network (`HV-VMN-REQD-002`); switching node fairness off was not tested. The resiliency settings are those of `HV-AVL-REQD-001`: isolation `AlwaysIsolate`, 240 seconds, quarantine after 3 failures in an hour for 7200 seconds. Quarantine was not tested. |

Caption: VM placement and start order design requirements.

## Storage

| Requirement ID | Design requirement | Justification | Implication |
|---|---|---|---|
| HV-STO-REQD-001 | Build one Storage Spaces Direct pool from the nodes' local NVMe data drives and format volumes as CSVFS_ReFS. | - The pool formed from all eight drives (61.44 TB) and the volumes mounted on both nodes.<br>- Microsoft recommends ReFS for Storage Spaces Direct ([Plan volumes](https://learn.microsoft.com/en-us/windows-server/storage/storage-spaces/plan-volumes)). | Storage capacity grows only with drives in the nodes; there is no external storage in the design. |
| HV-STO-REQD-002 | Use nested resiliency for production volumes; two-way mirror only for volumes whose loss during a second failure is acceptable. | - Microsoft recommends nested resiliency on production deployments of two-server clusters ([Plan volumes](https://learn.microsoft.com/en-us/windows-server/storage/storage-spaces/plan-volumes)).<br>- Two-way mirror tolerates one failure at a time (one server or one drive).<br>- A 100 GB nested two-way mirror volume and a nested mirror-accelerated parity volume were created on the pool and were Healthy. | No nested volume has had a load test or a rebuild test: its performance and rebuild time were not measured, and the two-way mirror volume that chapters 20 to 27 use is the layout that was loaded. Nested two-way mirror stores four copies: 25 percent efficiency, 11.52 TB usable on the pool after reserve. A drive failure with one node down was not tested. Volumes cannot be converted between resiliency types. The tutorials build the lab volume `S2D-CSV` as a two-way mirror, which chapters 20 to 27 use, and [chapter 15](15-enable-storage-spaces-direct-on-bare-metal.md) creates nested volumes to read their size; `configure-and-test.ps1` creates its volume nested by default and `-VolumeResiliency TwoWayMirror` keeps the mirror. |
| HV-STO-REQD-003 | Leave one capacity drive per node unallocated in the pool. | - Microsoft recommends reserving the equivalent of one capacity drive per server, up to four ([Plan volumes](https://learn.microsoft.com/en-us/windows-server/storage/storage-spaces/plan-volumes)). | 15.36 TB of the 61.44 TB pool is not used for volumes. |
| HV-STO-REQD-004 | Remove the automatic cluster sites when the nodes are in different subnets. | - The cluster created one site per subnet, and S2D then refused to enable with "Feature 'Storage-Replica' is not installed". | The cluster is not a stretched cluster; Storage Replica is not used. |
| HV-STO-REQD-005 | Withdrawn as a requirement because it is a build step: see IMP-2 in [Implementation notes](#implementation-notes). | None. | None. |
| HV-STO-REQD-006 | Create at least one volume per node. | - Microsoft gives "a minimum of one volume per node" ([Plan volumes](https://learn.microsoft.com/en-us/windows-server/storage/storage-spaces/plan-volumes)). | The tutorials build two volumes. |
| HV-STO-REQD-007 | Run each VM on the node that owns the cluster shared volume holding its disks, with one volume per node. | - From the node that did not own the volume, a mixed 4K test gave 39 percent fewer IOPS (182,908 against 301,148) and about six times the average latency (1.39 ms against 0.22 ms) than from the owner. | VM placement and volume ownership must be kept aligned; a failover or drain breaks the alignment until roles move back. |

Caption: Storage design requirements for the pool and volumes.

## Storage operations

| Requirement ID | Design requirement | Justification | Implication |
|---|---|---|---|
| HV-STO-REQD-008 | Limit a VM's disk throughput with a Dedicated Storage QoS policy when one VM must not take the pool's IOPS from others. | - `New-StorageQosPolicy -PolicyType Dedicated -MinimumIops 100 -MaximumIops 500` created a policy with the status `Ok`, and attaching it to a VM's disks returned no error.<br>- Microsoft lists Hyper-V on Cluster Shared Volumes as a supported Storage QoS scenario in a page written for Windows Server 2016 ([Storage QoS overview](https://learn.microsoft.com/en-us/windows-server/storage/storage-qos/storage-qos-overview)). | The IOPS limit was not measured: the test VM was idle and `Get-StorageQosFlow` listed no flow. Storage QoS on this cluster's S2D volumes was not tested under load. The CSV read cache (`BlockCacheSize`) reads 0 and was not changed or measured. |
| HV-STO-REQD-009 | Retire a drive and wait for its repair jobs to complete before removing it from the pool. | - On node 3, `Set-PhysicalDisk -Usage Retired` and `Repair-VirtualDisk` for four volumes took the allocated size on the drive from 64.8 GB to 1.3 GB, with the volumes `Healthy` and `OK` throughout.<br>- `Remove-PhysicalDisk` then returned, and `Add-PhysicalDisk` plus `Optimize-StoragePool` brought the pool back to 12 disks in 132 seconds ([chapter 39](39-replace-a-drive-and-rebuild-a-node-in-the-cluster.md)). | The drive was healthy and the same drive was re-added: no real failure and no physical replacement was tested. The repair time was seen only at the first check, about 10 seconds after the start. |
| HV-STO-REQD-010 | Take a node out for a rebuild by treating it as failed: drain it, shut it down, evict it without `-CleanUpDisks`, reinitialize the server and add it back. Do not drain it and clean up its disks. | - Drain and `Remove-ClusterNode -CleanUpDisks -Force` did not finish in more than 12 minutes. The node stayed `Paused`, its repairs stayed `Suspended`, and `S2D-CSV` was `Degraded` with one copy of some data for about 12 minutes.<br>- The shutdown, eviction, reinitialize and rejoin took from 08:34 to about 09:15, and all four volumes were `Healthy` and `OK` one minute after `Add-ClusterNode` ([chapter 39](39-replace-a-drive-and-rebuild-a-node-in-the-cluster.md)). | While the node is out, the two-way volumes and the three-way volumes hold fewer copies: `S2D-CSV` was `Degraded` and `S2D-3WAY` was `Incomplete`. A second failure in that time can lose data. A hard power-off and a backup during the rebuild were not tested. |
| HV-STO-REQD-011 | In a three-node cluster, do not try to empty a node's drives while a three-way volume exists. | - The repairs of `S2D-3WAY` and `ClusterPerformanceHistory` stayed `Suspended` at 0% for more than 10 minutes after all four drives of node 3 were retired, because a third copy needs a third node.<br>- `Remove-PhysicalDisk` for the four drives did not complete ([chapter 39](39-replace-a-drive-and-rebuild-a-node-in-the-cluster.md)). | Retiring all drives of a node is not a way to take the node out. The text `Removing From Pool` stayed on the drives after the rebuild, and its cause was not found. |
| HV-STO-REQD-012 | After a reinitialize, give the host its original computer name before it joins the domain, so that the join reuses the existing computer account. | - The host came up as `poc-s2d-bm-node`. `Add-Computer -NewName POC-S2D-BM-N3` failed with "The account already exists" because the account of node 3 was still in Active Directory.<br>- Renaming in a workgroup and then joining without a new name reused the account ([chapter 39](39-replace-a-drive-and-rebuild-a-node-in-the-cluster.md)). | The failed first attempt left the account `poc-s2d-bm-node` in Active Directory, and someone has to delete it by hand. |

Caption: Storage operations design requirements.

## Physical and VPC network

| Requirement ID | Design requirement | Justification | Implication |
|---|---|---|---|
| HV-NET-REQD-001 | Give each node one PCI interface; do not add a PCI interface per traffic type. | - IBM: "The bandwidth is shared by all the network interfaces on the server", and "you don't need to create multiple PCI interfaces for redundancy" ([Networking overview for Bare Metal Servers on VPC](https://cloud.ibm.com/docs/vpc?topic=vpc-bare-metal-servers-network)). | Storage, live migration, VM and backup traffic share 100 Gbps per node. |
| HV-NET-REQD-002 | Do not plan for RDMA. | - On both nodes `Get-NetAdapterRdma` listed no physical adapter, and SMB reported every interface as `RdmaCapable False`.<br>- Microsoft lists RDMA-capable NICs as the recommended interconnect for high performance, at scale, or for four or more nodes; the minimum for two or three nodes is a 10 Gbps NIC or faster ([hardware requirements](https://learn.microsoft.com/en-us/windows-server/storage/storage-spaces/storage-spaces-direct-hardware-requirements)). | Storage traffic between the nodes uses TCP and host CPU. At 7.2 to 7.5 GB/s between the zones the sending node used 11 to 12 percent CPU, and the DiskSpd runs used 9 to 21 percent. |
| HV-NET-REQD-003 | Put one host subnet in each zone that holds a node, and one cluster IP reservation in each of those subnets. | - A subnet belongs to one zone.<br>- The cluster has one cluster IP address resource per node subnet. | The cluster name resolves to two addresses. |
| HV-NET-REQD-004 | Reserve one address in each node subnet for every role that fails over (cluster IPs, the Network Controller REST address), route each with a /32 VPC route to the node in its subnet, turn on IP spoofing on the nodes' PCI interfaces, and keep every client of those addresses in a subnet that holds none of them. | - With the routes, node 2 in the second subnet reached the cluster IP and the REST address of the first subnet by ping and RPC.<br>- A domain controller in the same subnet as those addresses reached neither; a VPC route does not apply to traffic inside a subnet. Cluster-Aware Updating from that domain controller failed with "Could not open cluster ... The RPC server is unavailable". | Only the address in the owner's subnet is online, so no route changes on a failover between subnets (`HV-AVL-REQD-006`). Tools in the same subnet address a node by name, not the cluster name. IP spoofing lets the nodes send from any address. |

Caption: Physical and VPC network design requirements for interfaces, subnets and addresses.

## Host adapters and virtual switch

| Requirement ID | Design requirement | Justification | Implication |
|---|---|---|---|
| HV-NET-REQD-005 | Set jumbo frames (jumbo packet value 9014) on the host's virtual adapter on both nodes. | - Setting the jumbo packet value to 9014 made the interface MTU 9000.<br>- Microsoft asks for an MTU of at least 1674 bytes on the physical network for SDN.<br>- The VPC path between the zones carried 9000-byte packets once both nodes were set; with one node at 1500, packets larger than 1472 bytes were lost.<br>- With jumbo frames off on both nodes, network throughput between the zones fell from about 7.3 GB/s to 2.6 GB/s and S2D 64K sequential writes from about 4.0 GiB/s to 2.1 GiB/s, with write latency up from 0.78 ms to 1.88 ms. | The setting resets the adapter; set it from a task that runs as SYSTEM. After the reset on node 1, `Cluster Group` and `ApiService` failed and stayed failed until started by hand. Large packets to the domain controller, the transit gateway and VPN clients were not tested. |
| HV-NET-REQD-006 | Create the external virtual switch in a maintenance window, then check the core cluster group and the live migration network list. | - Creating the switch left `Cluster Group` failed and `MigrationNetworkOrder` empty, and the first live migration failed. | Each node loses its network for about 10 seconds while the switch is created. |
| HV-NET-REQD-007 | Withdrawn as a requirement because it is a build step: see IMP-3 in [Implementation notes](#implementation-notes). | None. | None. |
| HV-NET-REQD-008 | When a host traffic type needs its own subnet or security group, give it a host virtual adapter on the external switch with its own VPC VLAN interface, VLAN ID and subnet per zone, a static address with no gateway, and an explicit cluster network role. | - On node 1 a host adapter on VLAN 301 with a VLAN interface's address reached its subnet gateway and, through a /32 route, node 2 in the other zone, with the server running.<br>- Failover Clustering gave the new subnet the role `Cluster` on its own, so it would carry cluster traffic unless set otherwise. | The adapter shares the PCI interface's 100 Gbps (`HV-NET-REQD-001`): it separates addressing and rules, not bandwidth. Each zone needs its own subnet and VLAN for the same traffic type. The new adapter starts at an MTU of 1500. |

Caption: Host adapter and virtual switch design requirements.

## Live migration network

| Requirement ID | Design requirement | Justification | Implication |
|---|---|---|---|
| HV-NET-REQD-009 | Keep the live migration transport at Compression. | - For a VM with 4 GB of memory, live migrations took 4.9, 5.5 and 5.6 seconds with Compression, 6.5, 7 and 8.6 seconds with SMB and 7.9, 8 and 9.2 seconds with TCP/IP, between two nodes in one zone.<br>- Microsoft's guide for Azure Local, another product, names SMB with RDMA for 5 Gbps or more and Compression below that ([Host network requirements for Azure Local](https://learn.microsoft.com/en-us/azure/azure-local/concepts/host-network-requirements)). The nodes have no RDMA (`HV-NET-REQD-002`).<br>- Alternatives considered: SMB and TCP/IP, which were slower. | The measurements use one idle 4 GB VM and 3 runs per option. A VM under memory load was not measured. |
| HV-NET-REQD-010 | To cap the bandwidth of live migration, install the `FS-SMBBW` feature on every node, set `Set-SmbBandwidthLimit -Category LiveMigration`, and use the SMB transport. | - With the SMB transport and a limit of 125 MB per second, two migrations of the 4 GB VM took 36.8 and 36.7 seconds, against 6.5 to 8.6 seconds without the limit.<br>- The limit applies to a traffic category of SMB. Microsoft's example gives live migration 29 percent of the bandwidth that remains after a 50 percent SMB reservation, and states it is an example ([Host network requirements for Azure Local](https://learn.microsoft.com/en-us/azure/azure-local/concepts/host-network-requirements)). | The cap needs the SMB transport, which was slower than Compression (`HV-NET-REQD-009`). Whether the limit also caps the Compression transport was not tested. The right value depends on the storage and VM traffic on the interface; the lab tested only 1 Gbps, and the cap is not set on the lab cluster. |
| HV-NET-REQD-011 | Raise both the host limit `MaximumVirtualMachineMigrations` and the cluster setting `MaximumParallelMigrations` to allow parallel live migrations. | - Three 4 GB VMs moved at once took 17.9 and 18.3 seconds with both settings at 1, 19.8 seconds with the host limit at 3 and the cluster setting at 1, and 12.0 seconds with both at 3. | Parallel migrations share the 100 Gbps interface with storage traffic. The lab keeps both settings at 1. Migrations of VMs under load were not measured. |

Caption: Live migration network design requirements.

## VM networking

Two patterns give a VM a network. A per-VM VLAN interface gives the VM a VPC address, but the interface belongs to one zone, so the VM keeps its network only on nodes in that zone. An SDN virtual network keeps a VM's address on nodes in any zone, but the VPC reaches the VM only through an appliance VM. `HV-AVL-REQD-004` says which pattern goes with which zone layout.

| Requirement ID | Design requirement | Justification | Implication |
|---|---|---|---|
| HV-VMN-REQD-001 | Give a VM that needs a VPC address its own floating VLAN interface, with the VM adapter tagged with the VLAN ID and set to the interface's MAC address. | - IBM: "The VLAN interface maintains its own security group rules" and "DHCP doesn't work with a custom MAC address" ([Networking overview for Bare Metal Servers on VPC](https://cloud.ibm.com/docs/vpc?topic=vpc-bare-metal-servers-network)).<br>- With the interface's MAC address the guest got its address from VPC DHCP. | One VPC VLAN interface per VM adapter. |
| HV-VMN-REQD-002 | Use per-VM VLAN interfaces only for VMs that stay on nodes in one zone: both nodes in one zone, or a VM pinned to one node in a two-zone layout. | - A live migration to a server in the same zone moved the interface with the VM and lost one ping.<br>- A live migration to the node in the other zone succeeded but the VM lost its network: a VLAN interface belongs to one subnet and one zone. | In a two-zone cluster, a VM on this pattern loses its network if it moves to the node in the other zone. A VM that must move between zones uses `HV-VMN-REQD-003`. |
| HV-VMN-REQD-003 | Use Hyper-V SDN with Network Controller on Failover Clustering for VMs that must keep their address on nodes in different zones. | - Two VMs on one VXLAN virtual network, one per zone, reached each other with no loss.<br>- Live migrations across zones took 3.8 and 5.6 seconds and kept the VM's address, with about 4 seconds of lost pings each.<br>- Alternative considered: per-VM VLAN interfaces only (`HV-VMN-REQD-002`). Rejected for VMs that move between zones, because a VLAN interface belongs to one subnet and one zone and the VM lost its network after a live migration to the other zone. | The Network Controller runs as eight cluster roles on the Hyper-V nodes; no controller VMs. Microsoft states that SDN is not supported on stretched (multi-site) clusters; whether it counts this two-zone cluster with its sites removed as stretched is not settled ([limits and support](reference-limits-and-support.md#what-microsoft-supports)). |
| HV-VMN-REQD-004 | Give the provider network one VPC subnet and VLAN ID per zone, and one VLAN interface per provider address (two per node). | - With each provider address being the reserved address of a VLAN interface, VXLAN traffic between the zones flowed.<br>- One VLAN ID belongs to one subnet, and each host agent created two provider host adapters. | Four VLAN interfaces and two subnets for a two-node cluster. |
| HV-VMN-REQD-005 | Check that every new VLAN interface is `available`, use each provider VLAN interface only for its provider adapter, and re-create an interface on the same reserved IP when its adapter's MAC address changes. | - One provider VLAN interface stayed `pending` for four hours; another, which had carried a test adapter, passed no traffic for the provider adapter until it was re-created. | Reserved IPs are created with `auto_delete false`, so that an interface can be re-created on the same address. |
| HV-VMN-REQD-006 | Reach the VPC from an SDN virtual network through an appliance VM named as next hop in the virtual subnet's route table, with Windows NAT. | - A VM on the virtual network in the other zone reached the domain controller and the file server through the appliance.<br>- Microsoft documents user-defined routes to a virtual appliance; no SDN gateway or load balancer is needed.<br>- The VPC has no route to the virtual network's addresses; with NAT, the traffic leaves with the appliance's VPC address, which the VPC knows. | The appliance is one VM in one zone, and its VLAN interface can float only within that zone: VPC access from the virtual network stops while it is down, and stopping or moving it was not tested. VPC hosts cannot open connections to the VMs' virtual network addresses. |
| HV-VMN-REQD-007 | Withdrawn as a requirement because it is a build step: see IMP-4 in [Implementation notes](#implementation-notes). | None. | None. |
| HV-VMN-REQD-008 | Withdrawn as a requirement because it is a build step: see IMP-5 in [Implementation notes](#implementation-notes). | None. | None. |
Caption: VM networking design requirements.

## Restored and replica VMs

A restored or replica copy of a VM starts as a new VM on its host.

| Requirement ID | Design requirement | Justification | Implication |
|---|---|---|---|
| HV-VMN-REQD-009 | Give a restored or replica copy of a VM that starts on a different host its own VLAN interface on that host. | - A floating VLAN interface followed a VM on live migration (chapter 25).<br>- A floating interface did not follow a Veeam-restored copy that started on another host; that host needed its own interface. Interfaces created on `POC-S2D-BM-REPL` for a replica, a SureBackup proxy and a restored copy let the backup server reach all three. | One more VLAN interface and reserved address for each copy that can start on another host. A removed and re-added adapter, or a restore over a VM, loses its port profile; give it the profile again (`IMP-4`). |

Caption: Restored and replica VM design requirements.

## Management and operations

| Requirement ID | Design requirement | Justification | Implication |
|---|---|---|---|
| HV-MGT-REQD-001 | Run Active Directory and DNS on a VSI, and use a file share on a VSI in a third zone as the cluster's witness (`HV-AVL-REQD-005`). | - Microsoft: "A two-server deployment requires a cluster witness" ([Deploy Storage Spaces Direct](https://learn.microsoft.com/en-us/windows-server/storage/storage-spaces/deploy-storage-spaces-direct)). For three or four nodes Microsoft says a witness is "strongly recommended" ([quorum](https://learn.microsoft.com/en-us/windows-server/storage/storage-spaces/quorum)).<br>- With the witness in a zone that holds no node, the loss of the zone of one node leaves the other nodes and the witness (`HV-AVL-REQD-005`). | A domain controller that is a single VSI is a single point of failure. The domain controller is in the zone of node 1, `eu-de-2`, and stayed up when node 1 was powered off, so its loss with the zone was not tested. The lab's witness is a share on a VSI in `eu-de-1`, which holds no node. Before 30 November 2026 it was a share on the domain controller; the cluster stayed online on node 1 when node 2 was cut off. |
| HV-MGT-REQD-002 | Send cluster management commands from the domain controller or a management host with CredSSP, or run them on a node. | - Cluster commands sent from the domain controller to a node failed with "Access is denied" when the other node owned the cluster, until CredSSP was used. | CredSSP delegates the administrator's credentials to the nodes. |
| HV-MGT-REQD-003 | Send Network Controller REST calls from a computer that does not own the `ApiService` role. | - A REST call from node 1, which owned `ApiService`, failed; the same call from node 2 returned both servers. | Scripts that run on a node must check which node owns `ApiService` first. The cause of the failure was not captured. |
| HV-MGT-REQD-004 | Reach the cluster only through the transit gateway and a client-to-site VPN; give no server a floating IP. | - The security groups allow `10.0.0.0/8` only, and administrators reached every node, VSI and VM through the VPN. | Management depends on the VPN service. |
| HV-MGT-REQD-005 | Patch the nodes with Cluster-Aware Updating in self-updating mode (the CAU clustered role), not from the domain controller. | - From the domain controller, CAU could not open the cluster ("The RPC server is unavailable"), because the domain controller shares a subnet with the cluster IP (`HV-NET-REQD-004`).<br>- Started from node 2, CAU added its clustered role and the run succeeded on both nodes in 6 minutes 34 seconds. | The run had no update to install, so no node was drained or restarted; a run with a cumulative update is not yet tested. The CAU role adds one clustered role. |

Caption: Management and operations design requirements for access and patching.

## Management servers and domain controllers

| Requirement ID | Design requirement | Justification | Implication |
|---|---|---|---|
| HV-MGT-REQD-006 | Run Windows Admin Center on a management VSI and connect it to the nodes by name. | - Windows Admin Center 3.0.0.6 installed silently on a VSI and its sign-in page was reachable through the client VPN.<br>- From that VSI, WinRM answered on both nodes and not on the cluster name, because the VSI shares a subnet with the cluster IP (`HV-NET-REQD-004`). | After the install the service stayed stopped and had to be started by hand. Managing the cluster in the browser was not tested. |
| HV-MGT-REQD-007 | Put every management VSI (domain controller, witness, file server, Windows Admin Center, SCVMM, backup server) in a management subnet that holds no cluster IP and no Network Controller REST address. | - A VSI in the same subnet as a cluster IP reached neither it nor the REST address; node 2 in another subnet reached both (`HV-NET-REQD-004`).<br>- Cluster-Aware Updating, Windows Admin Center and cluster commands by cluster name failed from a VSI in that subnet. | The design adds a subnet and places it in the witness's zone (`HV-AVL-REQD-005`). The lab's management VSIs share node 1's subnet, so their results show the failures this requirement avoids. `provision.sh --mgmt-zone` builds the separate subnet; the rebuild has not yet run it. |
| HV-MGT-REQD-015 | Run a second domain controller in a zone other than the first's, and give every node and domain controller both as DNS servers. | - With the first domain controller stopped, a node found the second, the cluster name resolved, all nodes, volumes and VMs stayed up, and a remote call with a new Kerberos ticket succeeded.<br>- The two domain controllers replicated with `0 / 5` failures.<br>- Before the change each node had only the first domain controller as DNS server.<br>- Alternative considered: one domain controller (the lab's earlier state); with it, the case with both stopped is the case of any outage of it. | The second domain controller is another VSI to patch and back up. The instance name `poc-s2d-bm-dc-02` became the computer name `poc-s2d-bm-dc-0`, so keep names at 15 characters or fewer. A first SSH sign-in with a domain account timed out at 15 seconds while one domain controller was down. The domain controller roles were not moved: the first still holds the PDC emulator, so its loss leaves the second without a time authority until the role is seized, which was not tested. |
| HV-MGT-REQD-016 | Set `time.adn.networklayer.com` as the time source of the domain controller that holds the PDC emulator role. | - IBM: "If the application is running in IBM Cloud VPC, set your NTP server to `time.adn.networklayer.com`" ([Synchronizing app time to the IBM Cloud NTP service](https://cloud.ibm.com/docs/infrastructure-hub?topic=infrastructure-hub-ntp-service-overview)).<br>- After the change the source read `time.adn.networklayer.com,0x8`, stratum 3, reference `161.26.0.6`, offset 0.016 seconds. Before it the source was `time.windows.com`, a public server. | The setting survived a restart of the domain controller; the source read `Local CMOS Clock` for the first minute. The nodes read `161.26.0.6` directly; why they do not take their time from the domain was not checked. |
| HV-MGT-REQD-017 | Start the domain controllers before the nodes and the services that sign in to the domain, and wait until `nltest /dsgetdc` finds one. | - With both domain controllers stopped, the nodes, volumes and VMs stayed up, but `nltest` reported `ERROR_NO_SUCH_DOMAIN`, a remote call with a new Kerberos ticket timed out, a live migration failed, and a domain account could not sign in over SSH.<br>- After both domain controllers were started, the first lookup succeeded 94 seconds after the start commands. | A full shutdown and cold start of all nodes was not run. Cluster services that need the domain at start were not tested without a domain controller. |

Caption: Management server and domain controller design requirements.

## SCVMM and monitoring

The SCVMM and monitoring requirements follow from chapters 28 and 29.

| Requirement ID | Design requirement | Justification | Implication |
|---|---|---|---|
| HV-MGT-REQD-008 | Use SCVMM 2025 to manage the cluster and standalone hosts. | - SCVMM listed the cluster and the standalone host, repaired the standalone host, created a highly available VM and live-migrated it between the nodes in 23.6 and 19 seconds.<br>- The SCVMM agent ran on every host. | SCVMM ran as an evaluation version in the lab. Microsoft states that VMM dynamic optimization does not support site-aware or stretched clusters and ignores site fault domains ([Dynamic optimization and power optimization](https://learn.microsoft.com/en-us/system-center/vmm/vm-optimization); [limits and support](reference-limits-and-support.md)); it was not tested on this cluster. Creating a VM from a template was not tested. |
| HV-MGT-REQD-009 | Model VLAN 100 in SCVMM as a VLAN-based logical network, a network site and a VM network, and keep `vSwitch-External` a standard switch. | - SCVMM placed a VM on VLAN 100 without a logical switch, and the SDN virtual network was not affected.<br>- The hosts' adapters had to be associated with the logical network; the association changes only the SCVMM database. | SCVMM does not push network settings to the hosts. A network site for the second zone, an IP pool and a conversion of `vSwitch-External` to a logical switch were not tested. |
| HV-MGT-REQD-010 | Let the SCVMM server reach the cluster name on TCP 5985, by a management subnet with no cluster IP (`HV-MGT-REQD-007`) or by a host route on the SCVMM server. | - From an SCVMM server in the subnet of the cluster IP, TCP 5985 answered on both nodes and not on the cluster name; creating a highly available VM failed.<br>- A VPC route does not apply to traffic inside a subnet (`HV-NET-REQD-004`).<br>- With a persistent route for the cluster IP through the subnet gateway, the port answered. | The host route covers one cluster IP address. It was not tested with the cluster name at the address in the other subnet. |
| HV-MGT-REQD-011 | Take a highly available VM out of the cluster before you move it to a standalone host. | - SCVMM refused to move a highly available VM to the standalone host and left it on node 1.<br>- A VLAN interface belongs to one zone, so a VM that moves to a host in the other zone loses its address (`HV-VMN-REQD-002`). | Removing the VM from the cluster through SCVMM first was not tested. |

Caption: SCVMM design requirements.

## Cluster health and logs

| Requirement ID | Design requirement | Justification | Implication |
|---|---|---|---|
| HV-MGT-REQD-012 | Alert on Health Service faults with a scheduled check on every node that writes Application events: 1001 for a new fault and 1002 for a cleared fault. Only the node that owns the `Health` resource acts. | - A capacity fault was raised and cleared; the check wrote event 1001 six minutes after the threshold changed and event 1002 on its next run after the restore.<br>- The events reached IBM Cloud Logs. | The check for a node, a CSV or a storage subsystem that is not healthy, the hand-over when `Health` moves to node 2, and a restart of a node were not tested. An alert definition in IBM Cloud Logs was not created. |
| HV-MGT-REQD-013 | Read cluster health with `Get-HealthFault`, and treat the offline `Cluster IP Address` of the other subnet as normal. | - `Debug-StorageSubSystem` is deprecated on Windows Server 2025 and returned only its deprecation warning, while `Get-HealthFault` returned the fault.<br>- In the healthy state the only cluster resource that was not online was `Cluster IP Address 10.10.2.50`. | A monitor that alerts on every cluster resource that is not online alerts on that address all the time. Performance history was not started. |
| HV-MGT-REQD-014 | Send the nodes' event logs to IBM Cloud Logs with IBM's Logging agent for Windows, a service ID with the `Sender` role on one instance, and an ingestion API key. | - The agent 1.9.1 ran on both nodes, and events from the Application channel reached the instance with the node name and `HvMonitor` as the subsystem.<br>- IBM: "The `Sender` role is required to send logs to IBM Cloud Logs", and "Trusted Profile are only supported on Virtual Servers for VPC" ([Deploying the Logging agent for Windows](https://cloud.ibm.com/docs/cloud-logs?topic=cloud-logs-agent-windows)). | The API key sits in the settings of the agent service on each node. A bare metal server can use a trusted profile for VPC API calls (`HV-AVL-REQD-006`), but the agent as tested used the key. The service stopped about 30 seconds after its first start on one node and its cause was not found. A restart after a node reboot and events from the Failover Clustering channel were not tested. |

Caption: Cluster health and logs design requirements.

## Host monitoring

| Requirement ID | Design requirement | Justification | Implication |
|---|---|---|---|
| HV-MGT-REQD-021 | Send host metrics to IBM Cloud Monitoring with the Windows exporter and the Prometheus agent on every node, and give the agent the Monitor API token of the instance, not the access key of a service key. | - The access key of the service key failed remote write (31,002 of 31,002 samples failed on node 1). The Monitor API token worked: 8,855, 4,443 and 8,342 samples sent on nodes 1, 2 and 3 with none failed.<br>- IBM requires the Monitor API token for remote write ([Prometheus remote write](https://cloud.ibm.com/docs/monitoring?topic=monitoring-prometheus_remote_write)) ([chapter 40](40-send-host-metrics-to-ibm-cloud-monitoring.md)). | The token belongs to the user who requested it. The lab sent through the public gateways; the private endpoint was not tested. List the collectors without `cs`: exporter 1.9.0 has no such collector and `windows_exporter` stayed stopped when it was named. |
| HV-MGT-REQD-022 | Alert when a service that a node needs is not running: `ClusSvc`, `vmms` and `W32Time`, with the condition `windows_service_state{state="running",name=~"(?i)ClusSvc|vmms|W32Time"} == 0` for 60 seconds. | - Stopping `w32time` on node 3 made the condition return one series with the value 0, and the event was Triggered about 2 minutes after the stop and Resolved after the service was started ([chapter 40](40-send-host-metrics-to-ibm-cloud-monitoring.md)). | No notification channel was attached, so the alert showed in the console only. The volume alert (free space under 10 percent for 5 minutes) was created and did not fire. |
| HV-MGT-REQD-023 | Show CPU, memory, free space on `C:`, received network traffic and the three services on one dashboard of the Monitoring instance. | - The dashboard, created through the Monitoring API, showed the three nodes at 0.96, 0.82 and 0.54 percent CPU and 87.12, 86.94 and 86.83 percent free space on `C:`. The services panel showed a drop to 0 during the alert test ([chapter 40](40-send-host-metrics-to-ibm-cloud-monitoring.md)). | The panels use the exporter's `logical_disk` volumes. Metrics for the cluster shared volumes under `C:\ClusterStorage` were not checked. |
| HV-MGT-REQD-024 | Do not rely on cluster performance history for history or for alerts on capacity and latency. Take history from the exporter metrics (`HV-MGT-REQD-021`). | - `Start-ClusterPerformanceHistory` created no volume and `Get-ClusterPerformanceHistory` reported that the history is not running. The Health service logged "failed to process added configuration setting System.PerformanceHistory.AutoProvision.Enabled due to 0x80070032" for each provider, and a hand-made volume did not start it.<br>- Microsoft states that collection starts after Storage Spaces Direct is enabled ([Performance history](https://learn.microsoft.com/en-us/windows-server/storage/storage-spaces/performance-history)) ([chapter 40](40-send-host-metrics-to-ibm-cloud-monitoring.md)). | The cause was not found. The history of storage latency and capacity per volume is therefore not available; see [chapter 29](29-monitor-the-hyper-v-cluster-and-alert-on-faults.md) for the Health Service faults that remain. |
| HV-MGT-REQD-025 | Take per-VM CPU, network, storage and health metrics from the hosts by adding the `hyperv` collector to the Windows exporter on every node. | - The exporter printed 2,196, 2,370 and 1,476 Hyper-V lines on the three nodes, and a CPU query listed all 11 VMs with no agent in any VM.<br>- The CPU counter is in seconds: dividing by 1e7 showed 0 for every VM, and the rate multiplied by 100 gives percent of one vCPU. The network metric also holds host adapters, so select the VM adapters with `adapter=~".+Network Adapter.+"` ([chapter 41](41-monitor-and-log-the-vms-in-the-cluster.md)). | The metrics do not hold memory, services or guest disks. Storage panels were not built. |

Caption: Host monitoring design requirements.

## Guest monitoring

| Requirement ID | Design requirement | Justification | Implication |
|---|---|---|---|
| HV-MGT-REQD-026 | Send guest metrics and events through agents inside the VM: the Windows exporter or the Linux node exporter with a Prometheus agent, and the Logging agent with a service ID that holds the `Sender` role on one Logs instance. | - A guest exporter added memory, services and logical disks: Monitoring listed `POC-S2D-BM-VM02` with 1,871 `windows_` series, and the agent sent 1,924 samples with none failed.<br>- A test event written with `eventcreate` arrived in Logs with the guest's name and `meta.platform` `windows-guest` ([chapter 41](41-monitor-and-log-the-vms-in-the-cluster.md)).<br>- In an Ubuntu 24.04 guest, Prometheus in agent mode with the node exporter sent 1,605 `node_` series, and the Logging agent delivered a test line from `/var/log/hvtest/` with the guest's name and `subsystemName` `linux-guest`. A top-level file of `/var/log` did not arrive with the default path `/var/log/**/*.log`; the cause was not isolated. | Only one Windows guest and one Linux guest were tested. A VM template with the agents, a live migration of the guest, a Linux service alert, the Linux agents after a guest restart, guest security events, private endpoints and the cost per VM were not tested. A script of about 4 KB sent with `-EncodedCommand` over SSH gave no output and exit code 0, so run guest installs from a file. |
| HV-MGT-REQD-027 | Show the VMs on one dashboard of the Monitoring instance: VM CPU and network from the hosts, and guest CPU, memory and services. | - The dashboard `Hyper-V VMs`, created through the Monitoring API, showed `poc-s2d-bm-vm-02` at 4.23 percent CPU from the host, 1.11 percent CPU in the guest and 30.41 percent memory, and the API accepted the same body a second time ([chapter 41](41-monitor-and-log-the-vms-in-the-cluster.md)). | The guest panels name one VM and one instance; another VM needs its own copy of the panels. |
| HV-MGT-REQD-028 | Alert on a stopped key service in the guest with the condition `windows_service_state{instance=~"POC-S2D-BM-VM.*",state="running",name=~"(?i)EventLog|W32Time|Winmgmt|fluent-bit"} == 0` for 60 seconds, check the alert after you create it, and wait at least 10 minutes for the event. | - After `Stop-Service w32time` in the guest, the alert fired in two tests: the event time was 2 minutes 30 seconds after the stop, but the Events page listed it only 7 to 10 minutes after the stop. The first test checked after 5 minutes and recorded a failure ([chapter 41](41-monitor-and-log-the-vms-in-the-cluster.md)).<br>- The host alert `HV-MGT-REQD-022` has no `instance` condition and fired for the same guest. | A notification channel gives the first notice sooner than the Events page. No channel was attached. The condition names Windows services and the instances `POC-S2D-BM-VM.*`, so it does not cover a Linux guest; no Linux service was stopped. |

Caption: Guest monitoring design requirements.

## Move VMs from VMware vSphere

These requirements follow from [chapter 38](38-move-a-vm-from-vsphere-to-hyper-v-with-veeam.md), which moved one Ubuntu VM with no network adapter connected from a vSphere host to a standalone Hyper-V host with Veeam Backup & Replication. A cluster node as the target was not tested. The runs are in the [Veeam test project](https://github.com/neil1taylor/vbr_13_1/blob/main/evidence/63-hyper-v-xplat.md).

| Requirement ID | Design requirement | Justification | Implication |
|---|---|---|---|
| HV-MGT-REQD-018 | Move a VM from vSphere to Hyper-V with a VBR backup of the VM, Instant Recovery to the Hyper-V host and a migration, and not with a full VM restore. | - `Start-VBRHvRestoreVM` refused the vSphere restore point with `Platform EVmware is not supported.`.<br>- Instant Recovery started the VM in 11 minutes and the migration of both disks took under 2 minutes with the VM running; the VM ran as a generation 2 VM with the heartbeat `OK`. | The conversion logged `Failed to modify disks` and the migration ended with `Warning`, although the VM ran. The cause was not looked into. A Windows VM and a cluster node as the target were not tested, and the VM was not registered as a cluster role. |
| HV-MGT-REQD-019 | Start the moved VM with its network adapters off (`-NICsEnabled $false`). | - The VM ran with the adapters off and the heartbeat `OK`. VBR warned that the network `vSwitch-External` was selected for the appliance.<br>- The VM in the test had no network, so no guest was checked over the network. | The guest's network settings after the move, and VBR's network mapping between the platforms, were not tested. |
| HV-MGT-REQD-020 | To keep a route back to vSphere, allow TCP and UDP 111, 1058 and 2049 from the subnets of the ESXi hosts to the VBR server. | - Instant Recovery to vSphere failed after 2 minutes (`Failed to add NFS datastore`) until those ports were allowed. After that the VM was converted and booted in 4.5 minutes and its migration ended with `Success` in 5 minutes. | A stale vPower NFS datastore on an ESXi host made a later Instant Recovery fail with an NFC error until the datastore was removed from the host. |
| HV-MGT-REQD-029 | When VBR moves a VM onto the cluster with Instant Recovery, add `-RegisterAsClusterResource` and do not register the role by hand. | - `Add-ClusterVirtualMachineRole` ended with `Access is denied` from a remoting session and from a task as SYSTEM.<br>- With the switch, VBR registered the VM when the migration finished, and a live migration to another node took 9 s with a 1.3 s blackout. | The VM comes up with its adapter not connected to a switch, because VBR's network mapping applies to agent computers only. Connect the adapter after the restore. |

Caption: Design requirements for moving VMs from VMware vSphere.

## Availability

| Requirement ID | Design requirement | Justification | Implication |
|---|---|---|---|
| HV-AVL-REQD-001 | Keep the cluster's resiliency period at its default (240 seconds) unless a workload needs a faster failover. | - An isolated node keeps its VMs until the resiliency period ends. The setting read 240 seconds, and the VM failed over to node 1 exactly 240 seconds after node 2 was removed from the cluster.<br>- A node that was powered off with a hard stop was marked `Down` with the status `Isolated`, with `ResiliencyLevel` `AlwaysIsolate`. Its VMs restarted on the other two nodes 4 minutes 33 seconds after the power-off, 240 seconds after the cluster moved the core roles. | A VM on an isolated or powered-off node restarts on another node only after 240 seconds, so a node failure costs the VM about 4.5 minutes. The power-off was seen once. A shorter period and a shorter cut were not tested. |
| HV-AVL-REQD-002 | Give the Network Controller REST interface one address in each node subnet, and make its network name depend on either address (`[10.10.1.60] or [10.10.2.60]`). | - With only `10.10.1.60`, the `ApiService` role did not come online on node 2.<br>- With the second address, the role moved to node 2 in 5.4 and 7.6 seconds and back in 7.1 and 8.1 seconds.<br>- The network name resolved to the address that was online (TTL 1200 seconds), and REST answered from the computer that did not own the role.<br>- After the moves the Network Controller state matched the state before the test. | The second address resource needs one `Start-ClusterResource` first; without it the first move failed back after 5 seconds. Three things each blocked REST until fixed: a static DNS record that owned the name, a missing certificate binding for the second address on each node, and the `HTTP/` service name on node 1's computer account. REST from the node that owns the role returned 401 on both nodes. A client that cached the old record waits up to the TTL. The tests moved only the `ApiService` role: a drain, a node loss and VM traffic during a move were not tested. |
| HV-AVL-REQD-003 | Judge SDN health by the VM network interfaces' state, not by the server objects' state. | - Both servers stayed `Warning` with `HostNotConnectedToController` while the VM network interfaces were `Success` and traffic flowed. | Monitoring must ignore that warning. The controller's poll of the host agent returned an empty answer; why is not known. |

Caption: Availability design requirements.

## Zone layout

The zone layout decides which part of the cluster survives the loss of a zone. These requirements set the layout. [Routes for roles that fail over](#routes-for-roles-that-fail-over) and [Zone-failure behaviour](#zone-failure-behaviour) follow.

| Requirement ID | Design requirement | Justification | Implication |
|---|---|---|---|
| HV-AVL-REQD-004 | Put the nodes in at least two zones and the witness in a third. Put one node in each zone where capacity allows, and two nodes in one zone only when a zone has no capacity for the profile. | - A cluster of three nodes with a witness survives one node failure, and one failure and then another, but not two simultaneous failures ([Understand cluster and pool quorum](https://learn.microsoft.com/en-us/windows-server/storage/storage-spaces/quorum)). Three nodes in two zones put two nodes in one zone, so the loss of that zone is two simultaneous failures: one of three votes remains and the cluster stops. This is calculated and was not tested. With one node in each zone, the loss of any one zone leaves two node votes.<br>- The loss of the zone of the single node was tested on three nodes in two zones (`eu-de-2` with node 1, `eu-de-3` with nodes 2 and 3): the cluster stayed online on nodes 2 and 3 and the witness (`HV-AVL-REQD-005`).<br>- A subnet belongs to one zone, so the layout fixes which VM networking pattern works: VMs that move between nodes keep their address in two zones only on an SDN virtual network (`HV-VMN-REQD-003`), and keep a VPC address in one zone with a per-VM VLAN interface (`HV-VMN-REQD-002`).<br>- Bare metal capacity fails after the create call is accepted (`cannot_start_capacity`), and `provision.sh` then tries the next zone. `eu-de-1` had no bare metal capacity for the lab, so the lab's third node went into `eu-de-3`. | Two zones: a write to a mirror waits for the other zone (1 ms ping), VMs that need a VPC address cannot move between the nodes, and the zone with two nodes is a single point for both. One zone: the loss of that zone stops the whole cluster, and the VLAN pattern works for moving VMs (a move to the standalone host in the same zone was tested; a move between two cluster nodes in one zone was not). A third node in a zone that already holds a node adds capacity and a third copy of the data (three-way mirror), not zone resilience. |

Caption: Zone layout requirements for the nodes.

## Witness placement

| Requirement ID | Design requirement | Justification | Implication |
|---|---|---|---|
| HV-AVL-REQD-005 | Put the file share witness on a VSI in a third zone, in a subnet that holds no cluster IP (`HV-MGT-REQD-007`), and give the cluster's computer account and the domain administrators access to the share. | - With the witness in the zone of one node, the loss of that zone removes a node vote and the witness vote together.<br>- With the witness in a third zone, `eu-de-1`, the loss of the zone of the single node left nodes 2 and 3 and the witness. After a hard power-off of node 1, node 1's dynamic weight went from 1 to 0 and the witness's from 0 to 1, the cluster stayed online, and the VMs restarted on the other nodes (`HV-AVL-REQD-001`).<br>- Microsoft: "If there are an odd number of votes, the witness doesn't have a vote. If there's an even number of votes, the witness has a vote." With three nodes up, the witness's dynamic weight read 0, and after node 1 returned it read 0 again ([quorum](https://learn.microsoft.com/en-us/windows-server/storage/storage-spaces/quorum)).<br>- Microsoft: the share "Should be physically separate from the cluster nodes or cluster sites", and the Change and Read share permissions and the Modify folder permission go to the cluster name object or a group that holds it ([Configure a file share witness](https://learn.microsoft.com/en-us/windows-server/failover-clustering/file-share-witness)).<br>- Alternative considered: a cloud witness. It needs an Azure account, a general purpose v2 storage account and port 443 open from every node to Azure Storage ([Deploy a cloud witness](https://learn.microsoft.com/en-us/windows-server/failover-clustering/deploy-cloud-witness)). Microsoft advises "If you have internet access, use a cloud witness" and a file share witness for an environment with other machines and file shares ([quorum](https://learn.microsoft.com/en-us/windows-server/storage/storage-spaces/quorum)). The design gives no server a floating IP (`HV-MGT-REQD-004`) and already runs file shares on VSIs. A cloud witness was not built or tested. A disk witness is not an option: Microsoft states it "isn't supported with Storage Spaces Direct". | The witness VSI (`poc-s2d-bm-witness-01`, `bx2-2x8`, `eu-de-1`, `10.10.0.12`) is a single server outside the cluster. Its ping time to each node was 1 ms. The witness gets a vote only after a node has left, so it does not help when two nodes fail together (`HV-AVL-REQD-004`). The lab gave the cluster's computer account and `Domain Admins` Full on the share and on the folder, more than Microsoft's minimum. To move an existing witness, run `Set-ClusterQuorum -NoWitness`, remove the leftover witness resources, and then set the new share: `Set-ClusterQuorum -FileShareWitness` run directly failed with "The cluster resource could not be deleted since it is a core resource" and left the old witness as the offline quorum resource. How the lab's witness VSI was built was not recorded, and `provision.sh --witness-vsi` and `configure-and-test.ps1 -WitnessIP` have not run. The loss of the witness's zone was not tested. |

Caption: Witness placement requirements.

## Routes for roles that fail over

A VPC route has one next hop, so the route of a cluster IP or the REST address names one node. This requirement keeps the owner of the role and the route together.

| Requirement ID | Design requirement | Justification | Implication |
|---|---|---|---|
| HV-AVL-REQD-006 | Give each cluster IP and each Network Controller REST address one /32 route per subnet, and make the node that owns the role in a subnet the node the route names: set preferred owners so that `Cluster Group` and the REST role stay on the routed node, or move the route to the owner after each failover. | - A VPC route has one fixed next hop (`HV-NET-REQD-004`).<br>- Only the address in the owner's subnet is online, so no route changed in the moves of `ApiService` between the two subnets (`HV-AVL-REQD-002`).<br>- With a second node in a subnet, the route no longer covers every owner. After node 1 was powered off, `Cluster Group` came online on `POC-S2D-BM-N3` (`10.10.2.10`), but the routes of `10.10.2.50/32` and `10.10.2.60/32` name `s2d-bm-n2` (`10.10.2.4`). The cluster IP `10.10.2.50` was unreachable across the transit gateway from the backup server, and the Veeam backup of a VM failed. After `Move-ClusterGroup` to `s2d-bm-n2` the address answered and the backup succeeded in 75 seconds with node 1 still down. | A role that runs on a node that no route names cannot be reached from outside its subnet. Preferred owners keep the role on the routed node only while that node is up, so the same failure returns when the routed node is down. A route-moving script that authenticates with a trusted profile and no API key exists in `hyper-v-s2d-bm-poc/route-failover/`. On 30 Nov 2026 it ran as a Generic Script resource in `Cluster Group` on three nodes: after a move of `Cluster Group` to `POC-S2D-BM-N3` it set the four `10.10.2.50/32` routes to `10.10.2.10` in about 4 seconds, the address answered about 15 seconds after the move began, and a move back reversed the routes. The same resource in `ApiService` updated the `10.10.2.60/32` routes, but the `ApiService` resource went to the failed state within a second on `POC-S2D-BM-N3` and the role went to node 1. The Network Controller Windows feature is installed on nodes 1 and 2 and is only available, not installed, on `POC-S2D-BM-N3`, so the REST role runs on nodes 1 and 2 only. The possible owners of the five resources of `ApiService` are set to those two nodes, and a `Move-ClusterGroup` of `ApiService` to `POC-S2D-BM-N3` is refused. After a hard power-off of node 1 with `Cluster Group` on it, `Cluster Group` came online on `POC-S2D-BM-N3` 37 seconds later, the script set the four `10.10.2.50/32` routes to `10.10.2.10` in 3.7 seconds, and the address answered on ports 445 and 5985 from the domain controller in another subnet. The first version of the resource wrapper failed with error `0x80020009` because the script host has no `WScript.Sleep`; it now waits with `Run`. |

Caption: Route design requirement.

## Zone-failure behaviour

The design places the nodes in at least two zones, and the witness and the management subnet in a third zone. The table states what each failure does, from the quorum rule and the tests that ran.

| Failure | Result in the design | Result in the lab |
|---|---|---|
| One node, network cut | The surviving node keeps quorum. The VM restarted on it 240 seconds after the cut. | As the design. |
| One node, drained | Roles and VMs move to the other node. | With one REST address, `ApiService` stayed failed on the other node. With an address in each subnet it moved in a role move; a drain was not repeated (`HV-AVL-REQD-002`). |
| Hard power-off of one node | The other nodes and the witness keep quorum. The VMs restart on them 240 seconds after the cluster moves the core roles (`HV-AVL-REQD-001`). A cluster IP is reachable only when its owner is the node its route names (`HV-AVL-REQD-006`). | Tested once on three nodes: the cluster stayed online, the core roles were online in about 38 seconds, the VMs were online on the other nodes 4 minutes 33 seconds after the power-off, and the volumes were `Degraded` and online. The cluster IP was unreachable while `Cluster Group` was on the node that no route names. |
| Loss of the zone of the only node (`eu-de-2` in the lab) | The nodes in the other zone and the witness keep the cluster online. | The power-off of node 1 is the test of this loss for the cluster. The domain controller in the zone stayed up, so its loss with the zone was not tested. |
| Loss of the zone of two nodes (`eu-de-3` in the lab) | Two node votes go at once and the witness gets no vote in time. One of three votes remains and the cluster stops (`HV-AVL-REQD-004`). One node in each zone avoids it. Calculated, not tested. | Not tested. |
| Loss of the witness zone | The witness holds no vote while three nodes are up, so the cluster keeps three of three node votes. Not tested. | Not tested. |
| Loss of the domain controller | Not tested. | Not tested. |
| Loss of the appliance VM | VMs on SDN virtual networks lose access to the VPC while it is down. Not tested. | Not tested. |

Caption: Failure behaviour of the design and of the lab.

## Disaster recovery to a second region

These requirements follow from [chapter 37](37-replicate-vms-to-a-second-region-with-veeam.md), which replicated VMs from the `eu-de` cluster to a Hyper-V host in `eu-es` with Veeam Backup & Replication through the transit gateway `tgw-de`. The tests did not take the `eu-de` region down: the failover was unplanned and the source VMs kept running. The runs are in the [Veeam test project](https://github.com/neil1taylor/vbr_13_1/blob/main/evidence/76-hyper-v-dr-second-region.md).

| Requirement ID | Design requirement | Justification | Implication |
|---|---|---|---|
| HV-AVL-REQD-007 | Replicate the VMs that must survive the loss of a region to a standalone Hyper-V host in a second region, with a Veeam replica job over the transit gateway. | - The first replication of two VMs (30.1 GB used) across regions took 4 minutes 52 seconds with no change to the job, and the network was the bottleneck.<br>- A failback across regions took 2 minutes 9 seconds and its commit 32 seconds. | The host needs its own VPC, a transit gateway attachment, a domain join and the Veeam firewall ports. An incremental run across regions was not timed, so the data age after a region loss is not known in seconds. The age of the data in a replica is the time since the last completed replication pass. |
| HV-AVL-REQD-008 | Give each Windows replica a re-IP rule from its source address to an address in the DR subnet, and give the DR host a VPC VLAN interface for that address (`HV-VMN-REQD-009`). | - Re-IP changed `10.10.1.34` to `10.10.50.5`. The replica reported the address with the source's MAC; after the MAC and VLAN of its VPC VLAN interface were set, the VBR server pinged it in 30 ms and TCP 445 was open.<br>- Failback wrote `10.10.1.34` back into the original VM. | Re-IP applies to Windows guests only: the Linux replica started with a `Warning` and no network. In a test with an adapter that was not connected, the log said the rule was applied but the replica used DHCP, so check the address inside the guest. DNS records for the VM were not changed. |
| HV-AVL-REQD-009 | Use a planned failover when the source VM can still be reached, and an unplanned failover from the latest restore point when it cannot. | - A planned failover of a 45 GB VM in one region took 290 seconds, with about 2.5 minutes between the power-off of the source and the start of the replica. A second incremental pass ran after the source was powered off.<br>- An unplanned failover with re-IP took 57 seconds across regions and 38 seconds in one region, and starts the replica from its latest restore point. | An unplanned failover has the data age of the latest restore point. The times are components of the recovery time. They exclude the decision to fail over and the time for clients to reach the new address. |
| HV-AVL-REQD-010 | Test a failover with an unplanned failover and its undo, not with the test mode of a failover plan. | - An unplanned failover took 38 seconds and its undo 25 seconds, and a failover plan of two VMs with a 60 second delay took 1 minute 41 seconds with an undo of 47 seconds.<br>- `Start-VBRFailoverPlan -Test -Wait` on a plan with one Hyper-V replica had not returned after 60 minutes and VBR created no session. | In one test the first undo of a failover failed with a power-off error (WMI 32775) and the second worked. Test mode with several VMs was not tried. |
| HV-AVL-REQD-011 | Make a failover permanent only when the original VM will not return. | - A permanent failover took 22 seconds. VBR excluded the source from the job and removed the replica's restore points.<br>- No failback is possible afterwards. | After the command the replica had no replica checkpoints and the VM was out of the replica job. |

Caption: Disaster recovery design requirements.

## Account

| Requirement ID | Design requirement | Justification | Implication |
|---|---|---|---|
| HV-ACC-REQD-001 | Give access through two access groups limited to the lab's resource group: one with Editor, Manager, Bare Metal Console Admin and Bare Metal Advanced Network Operator for the people who build the cluster, and one with Operator and Writer for the people who run VMs, each with Viewer on the resource group. | - IBM defines the platform roles Viewer, Operator, Editor and Administrator, and service roles that include Reader, Writer, Manager, Bare Metal Console Admin and Bare Metal Advanced Network Operator ([Managing IAM access for VPC](https://cloud.ibm.com/docs/vpc?topic=vpc-iam-getting-started)).<br>- IBM: "Access to a container resource doesn't automatically grant access to its subresources", so a policy on the resource group with the service `is` covers every VPC resource in it.<br>- The groups and their policies were created and listed with `ibmcloud iam access-group-policies`.<br>- Alternative considered: a policy per user. IBM lists it next to access groups; groups change one place when a person joins or leaves. | The groups hold no users until the owner adds them. The VM group's roles were not tested by a user signed in as a member. The Bare Metal Advanced Network Operator role is needed to change IP spoofing and infrastructure NAT on bare metal interfaces (`HV-NET-REQD-008`, `HV-VMN-REQD-001`). |
| HV-ACC-REQD-002 | Tag the VPC, bare metal servers and virtual server instances with `project:hyper-v`, `env:poc` and `owner:platform`. | - `ibmcloud resource tag-attach` attached the three tags to the VPC, four bare metal servers and the VSIs of the lab, and `ibmcloud resource search` listed them by tag.<br>- IBM: "Assignment of a resource to a resource group can be done only when the resource is created", so a tag is the only way to relabel an existing resource ([Managing IAM access for VPC](https://cloud.ibm.com/docs/vpc?topic=vpc-iam-getting-started)). | Tags are user tags and do not control access. Access management tags were not tested. A resource created later has no tags until someone attaches them. |
| HV-ACC-REQD-003 | Send audit events to an Object Storage bucket with an Activity Tracker Event Routing target and a route for `eu-de` and `global`. | - The target reported `Write Status success`, and the bucket held an object under the account ID and `eu-de` about a minute after the route was created.<br>- A route lists locations and targets, not resource groups, so the route carries the events of the whole account in those locations.<br>- Creating the target with flags failed with "`CosEndpoint.APIKey` is not valid"; a definition file with `service_to_service_enabled` true succeeded. | The bucket holds the events of every resource in the account, not only the lab's. The account already had a route to a Cloud Logs target and keeps it. The events were not read. The bucket has no retention or lifecycle rule. |
| HV-ACC-REQD-004 | Create one flow log collector on the VPC, writing to a single-region bucket in the VPC's region. | - IBM requires the bucket to be single-region and in the region of the target, and the authorization for flow log collectors to write to the Object Storage instance ([Creating a flow log collector](https://cloud.ibm.com/docs/vpc?topic=vpc-ordering-flow-log-collector)).<br>- The collector on `poc-s2d-bm-vpc` reached the state stable, and about a minute later the bucket held objects per interface and direction.<br>- The create command failed with a missing-authorization error when the Writer policy had a source resource group, and succeeded with the policy IBM documents. | The first objects came from a VSI interface; objects from the bare metal interfaces were not checked. The collector deletes itself when its VPC is deleted. The bucket has no retention rule. |
| HV-ACC-REQD-005 | Count the bare metal servers in every region against the quota of 25 per account before ordering, and the address prefixes and routes against the VPC quotas. | - IBM: "Bare metal servers 25 per account", address prefixes 25 per VPC, routes 200 per routing table ([Quotas and service limits](https://cloud.ibm.com/docs/vpc?topic=vpc-quotas)).<br>- On 30 Nov 2026 the account held 4 servers in `eu-de` and 1 in `eu-es`, in the regions that were counted. | A quota is raised only through an IBM support case. Regions other than the 11 counted were not listed. |

Caption: Account design requirements.

## Security

| Requirement ID | Design requirement | Justification | Implication |
|---|---|---|---|
| HV-SEC-REQD-001 | Allow inbound traffic to hosts and VMs from `10.0.0.0/8` only, with a separate security group for VM VLAN interfaces. | - Every node, VSI and VM was reached through the VPN and the transit gateway within that range.<br>- IBM: "The VLAN interface maintains its own security group rules" ([Networking overview](https://cloud.ibm.com/docs/vpc?topic=vpc-bare-metal-servers-network)). | The rule allows every TCP and UDP port and ICMP. Anything that reaches the VPC from the private range, including every network attached to the transit gateway and every VPN client, can reach SMB, RDP and WinRM on every host, VSI and VM. Narrowing the rule needs one rule per port and source; none was tested. |
| HV-SEC-REQD-002 | Keep passwords out of scripts, logs and repositories: scripts take the password as input at run time. | - `provision.sh` takes the password as a parameter or environment variable and renders it into user data only at run time; its tests check that the password is in no call log and no output.<br>- The node scripts read the password from a file copied to the node and delete the file; the run logs hold no password. | The administrator password travels in the servers' user data (`HV-CMP-REQD-004`), which the instance metadata service serves to the server, and stays valid after the build. Rotating it after the build is not built. |
| HV-SEC-REQD-003 | Keep Microsoft Defender real-time protection on, on every node. | - Real-time protection read `True` on all three nodes, with signatures 0, 0 and 6 days old.<br>- The cluster validation warned that one Defender intelligence update was missing on two nodes ([chapter 19](19-validate-the-failover-cluster.md)). | Tamper protection reads `False`. Defender exclusions for the cluster's folders and processes were not set or tested. Signature updates depend on each node's access to Microsoft's update service. |
| HV-SEC-REQD-004 | Keep Windows Firewall on for the Domain, Private and Public profiles on every node, in addition to the VPC security groups (`HV-SEC-REQD-001`). | - `Get-NetFirewallProfile` read `True` for all three profiles on all three nodes. | The rules the nodes carry were not reviewed. |
| HV-SEC-REQD-005 | Keep SMB1 off, and decide whether to require SMB signing or encryption on the nodes. | - `EnableSMB1Protocol` read `False`, `RequireSecuritySignature` `False` and `EncryptData` `False` on all three nodes.<br>- Every write to a two-way mirror volume crosses the network between the nodes (`HV-NET-REQD-001`). | Signing or encryption of the storage traffic between the nodes was not tested, so its cost on the shared 100 Gbps interface is unknown. |
| HV-SEC-REQD-006 | Close the WinRM settings that the build leaves open once the cluster is built: `AllowUnencrypted` and `Basic` authentication. Keep CredSSP while the cluster commands of this series use it. | - Before the change the nodes' WinRM service read `AllowUnencrypted` `true`, `Basic` `true` and `CredSSP` `true`; the user data sets the first two. With these on, a password sent with Basic authentication to port 5985 is not encrypted.<br>- After `AllowUnencrypted` and `Auth\Basic` were set to `false` on the service and the client of all three nodes, remote sessions between the nodes and `Test-WSMan` worked ([chapter 43](43-harden-the-hyper-v-hosts-with-secure-boot-and-bitlocker.md)). | `CredSSP` is still `true` on all three nodes; the cluster commands in this series use it from the domain controller to the nodes. Turning it off was not tested. The administrator password stays in the user data of each server (`HV-SEC-REQD-017`). |

Caption: Security design requirements for the baseline.

## Virtual TPM and guest baseline

| Requirement ID | Design requirement | Justification | Implication |
|---|---|---|---|
| HV-SEC-REQD-007 | Give a VM that holds sensitive data a virtual TPM with a local guardian, and encrypt its system drive with BitLocker using the TPM and a recovery password. | - `Enable-VMTPM` gave `poc-s2d-bm-vm-02` `TpmEnabled` `True`, and the guest showed `TpmReady` `True` after `Initialize-Tpm` ([chapter 42](42-secure-a-vm-with-a-virtual-tpm-and-bitlocker.md)).<br>- `Enable-BitLocker` failed with E_FAIL until `Initialize-Tpm` set a TPM owner; then C: read `FullyEncrypted`, `XtsAes256`, with the protectors `Tpm` and `RecoveryPassword`.<br>- After a node failover the VM started with the drive `FullyEncrypted` and no recovery prompt. | The VM is not shielded: a fully shielded VM needs a Host Guardian Service, which was not built. The recovery password is printed once when the protector is added, and the lab did not store it. Linux guests (LUKS), Credential Guard in the guest and a power-off failover were not tested. |
| HV-SEC-REQD-008 | Put the guardian's certificates, with their private keys, in the `Shielded VM Local Certificates` store of every node that may run the VM, and count every such node as able to unlock the VM's TPM. | - A live migration of the vTPM VM to node 2 failed with Hyper-V event 21026 while nodes 2 and 3 lacked the certificates.<br>- After the certificates were added on both nodes, live migrations took 9, 9 and 6 seconds across the three nodes.<br>- `Import-PfxCertificate` failed because the store exists only where `New-HgsGuardian -GenerateCertificates` created it; the .NET `X509Store` class created it. | The private keys sit on all three nodes and are not in a key vault, so any node can unlock the VM's TPM. A backup restore of a vTPM VM also needs the certificates; it was not tested. |
| HV-SEC-REQD-009 | Stop a clustered VM with `Stop-VM`, not with `Stop-ClusterGroup`, before you change its security settings. | - After `Stop-ClusterGroup`, Hyper-V no longer listed the VM, and `Set-VMKeyProtector` and `Enable-VMTPM` found nothing; the VM kept `TpmEnabled` `False`.<br>- After `Stop-VM -Force` the cluster role showed Offline, the VM stayed registered, and both commands worked. | `Stop-VM` takes the VM down at once, so the VM is unavailable until `Start-VM` runs and the role is Online. |
| HV-SEC-REQD-010 | Encrypt the saved state and live migration traffic of a vTPM VM with `Set-VMSecurity -EncryptStateAndVmMigrationTraffic $true`, set while the VM is off. | - `Get-VMSecurity` read `EncryptStateAndVmMigrationTraffic` `True` and the VM migrated in 9, 7 and 4 seconds across the three nodes, against 9, 9 and 6 seconds before.<br>- The setting needed the VM off. | The wire encryption was not captured, and one run of each was timed, so the cost in time is not established. |
| HV-SEC-REQD-011 | Set a guest baseline (SMB signing required, SMB1 off, firewall on, Defender real-time on, TLS 1.0 server off) and read it again after a live migration. | - SMB signing required read `False` before and `True` after; the firewall, Defender and SMB1 settings were already as required; the TLS 1.0 server `Enabled` value was set to 0.<br>- After live migrations across all three nodes every setting was unchanged. | No published baseline (CIS or Microsoft's) was applied. The Print Spooler does not exist in this guest, so the setting for it was not tested. |

Caption: Virtual TPM and guest baseline design requirements.

## Host hardening

| Requirement ID | Design requirement | Justification | Implication |
|---|---|---|---|
| HV-SEC-REQD-012 | Turn on Secure Boot on each bare metal node with the IBM Cloud server setting `enable_secure_boot`, while the server is stopped, on an image that supports Secure Boot. | - IBM's CLI help states that the server must be `stopped` for `bare-metal-server-update --enable-secure-boot true` and that the image must support Secure Boot or the server fails to boot.<br>- On all three nodes the update returned `enable_secure_boot` `true`, and the stock Windows Server 2025 image booted; `Confirm-SecureBootUEFI` read `True` ([chapter 43](43-harden-the-hyper-v-hosts-with-secure-boot-and-bitlocker.md)). | The setting cannot be changed from Windows. Each node needs a drain and a shutdown. Reprovisioning from an image that does not support Secure Boot fails to boot. Turning it off again was not tested. |
| HV-SEC-REQD-013 | Turn on Credential Guard on each node with the virtualization-based security registry values, after Secure Boot is on. | - `EnableVirtualizationBasedSecurity` 1, `RequirePlatformSecurityFeatures` 1 and `LsaCfgFlags` 2 were set before the shutdown; after the start `VirtualizationBasedSecurityStatus` read 2, and `SecurityServicesConfigured` and `SecurityServicesRunning` read 1 on all three nodes.<br>- The first boot with virtualization-based security took about 11 minutes to answer over SSH on node 3; the next boots took about 3 and 4 minutes.<br>- A CredSSP session and live migrations worked with Credential Guard running. | `LsaCfgFlags` 2 turns it on without the UEFI lock, so a local administrator can turn it off. The lock (`LsaCfgFlags` 1) was not tested. Defender tamper protection is still `False`. |
| HV-SEC-REQD-014 | Encrypt the boot drive of each node with BitLocker, `XtsAes256`, the TPM and a recovery password, and store the recovery password in Active Directory. | - `Get-BitLockerVolume` read `FullyEncrypted`, protection `On`, `XtsAes256`, protectors `Tpm` and `RecoveryPassword` on all three nodes.<br>- `Backup-BitLockerKeyProtector` failed with "Group policy does not permit the storage of recovery information to Active Directory" until the local `FVE` policy values were set; then Active Directory held one recovery object for each node computer account. | BitLocker covers the boot drive only, not the cluster shared volumes or the data drives. The recovery passwords are in Active Directory only, and a recovery that uses one was not tested. |
| HV-SEC-REQD-015 | Roll the hardening out one node at a time: drain the node, change it, resume it with `-Failback NoFailback`, and wait until the four volumes are `Healthy` with no storage job before the next node. | - Drains of 4 minutes 44 seconds at most moved the clustered VMs; all four volumes were `Healthy` about 15 minutes after the resume on node 3 and within about 15 minutes on node 2.<br>- Right after a resume the volumes showed `Warning` and `Degraded` with repair jobs at 0 percent, or the Health service text that the node must sync with data from other servers. | Each node takes tens of minutes. A drain moves the roles of other projects on the node. A soft stop from IBM Cloud stayed `running` after more than 10 minutes, so shut the node down from Windows. |
| HV-SEC-REQD-016 | Use the node pilot first: harden one node, run the checks and a live migration, then do the others. | - Node 3 was the pilot; Secure Boot, Credential Guard, BitLocker and WinRM read as set, and `TestVM-01` live-migrated to it in 6 seconds and back in 3 seconds before node 1 was changed. | The pilot showed the 11-minute first boot. After the hardening, the backup test project reported that a backup of the cluster succeeded once the backup server's stale DNS cache entry for the cluster name was cleared; its run record is not part of this page. |
| HV-SEC-REQD-017 | Keep the metadata service on while the route failover script reads its trusted-profile token from it, and count the administrator password in the user data as still exposed. | - The metadata service serves the user data and the token that the route failover script uses ([chapter 30](30-fail-over-the-network-controller-rest-address.md)).<br>- The user data of the three servers was not changed in the hardening run ([chapter 43](43-harden-the-hyper-v-hosts-with-secure-boot-and-bitlocker.md)). | The password is valid and readable by anything on a node that can reach the metadata service. Removing it needs another way to run the first boot script, and was not built. |

Caption: Host hardening design requirements.

## Guest hardening scripts

| Requirement ID | Design requirement | Justification | Implication |
|---|---|---|---|
| HV-SEC-REQD-018 | Harden a Windows Server guest with a table-driven script that has a check mode, prints each setting before and after the change, and applies only a Safe tier by default (`harden-windows-vm.ps1`). | - On `poc-s2d-bm-vm-02`, the first apply changed 198 of 252 Safe controls and left 52; a check afterwards read 250 of 252 passing, and a second apply changed nothing ([chapter 44](44-harden-windows-and-linux-vms.md)).<br>- The VM's BitLocker volume stayed `FullyEncrypted` with protection `On`, `WinRM`, `TermService` and the log agent stayed `Running`, and a new PowerShell Direct session opened.<br>- With the VM at `10.10.1.20`, WinRM on 5985 was reachable from node 1 and the domain controller and not from node 2, and ICMP echo answered from all three. |  The two Public-profile firewall settings are skipped while the adapter is on the Public profile, so the Safe tier ends at 250 of 252 on a workgroup guest. There is no undo script; the JSON log holds each value before the change. The Public-profile WinRM rule allows the local subnet only, so another subnet cannot reach WinRM until the profile or a rule changes. The table was not scanned by Workload Protection. |
| HV-SEC-REQD-019 | Keep the settings that can lock out a login or break a workload in opt-in groups, and name what each can break: local account policy, user rights, SMB minimum, LSA protection with UEFI lock, virtualization-based security, WinRM Basic and unencrypted traffic, and 26 services. | - A check of all groups on the lab VM read 342 controls with 42 failing, and applied none of the opt-in groups.<br>- 35 domain controller and LAPS controls are listed and never applied. | None of the opt-in writers (user rights, SMB, services, WinRM, LSA, VBS) was run on a guest. The LSA and VBS groups need a reboot and cannot be undone from the operating system. |
| HV-SEC-REQD-020 | Run the Windows VM script from a folder that only Administrators and SYSTEM can open, inside the VM, through PowerShell Direct, and delete the folder afterwards. | - The lab run copied the three files to `C:\ProgramData\VmHardeningLab` with an access list for Administrators and SYSTEM, ran from there and deleted the folder; a new session opened afterwards. | The script runs as the VM's local Administrator. A guest that is not reachable with PowerShell Direct needs another way to copy the files and run them. |
| HV-SEC-REQD-021 | Harden an Ubuntu 24.04 guest with `harden-linux-vm.sh`: key login stays possible, SSH changes are checked with `sshd -t` before the daemon reloads, and the groups that can lock out SSH or stop a workload are opt-in. | - The script ran on one Ubuntu 24.04 guest: the Safe tier changed 37 of 74 settings, a second run changed none, and a new SSH login worked after every step.<br>- Six opt-in groups were applied one at a time; the audit group was skipped because `auditd` was not installed.<br>- The script refuses `PasswordAuthentication no` without a key in `authorized_keys`, and `PermitRootLogin no` without an administrator (a `sudo` group member or a user with `ALL` in `/etc/sudoers.d`). | The script ran on one guest that had no workload, and not after a restart of the guest. No Workload Protection scan was run. |

Caption: Guest hardening script design requirements.

## Hardening checks and limits

| Requirement ID | Design requirement | Justification | Implication |
|---|---|---|---|
| HV-SEC-REQD-022 | Show a before and after count of passing controls from the VM itself, and run a Workload Protection scan after the change before counting a finding as cleared. | - The counts came from the script's own check mode, which reads the settings on the VM.<br>- No Workload Protection scan was run after the change. | A passing control in the script is not a passing finding in Workload Protection until a scan says so. |
| HV-SEC-REQD-023 | Apply the LsaUefiLock and Vbs tiers of `harden-host.ps1` on the cluster nodes, one node at a time with a drain, a reboot and a resume, and leave `AllowCustomSSPsAPs` (HC-034) unset. | - On all three nodes the Cluster Service started after the reboot, `RunAsPPL` read 1 and Credential Guard was running; all four volumes were `Healthy` within about two minutes of each resume.<br>- `AllowCustomSSPsAPs` set to 0 stopped the Cluster Service on all three nodes after a full shutdown (error 80090305). | The LSA and Vbs locks cannot be undone from the operating system. After the reboot of node 1 the SDN ApiService cluster role and a non-clustered VM needed a manual start. No Workload Protection rescan has been run after these tiers. |
| HV-SEC-REQD-024 | Limit CredSSP delegation on the management host to the cluster nodes, by short name, full name and IP address, and never to a wildcard. Set it with `Enable-WSManCredSSP -Role Client -DelegateComputer` after `Disable-WSManCredSSP -Role Client`, not by writing the policy registry keys. | - The domain controller delegated to `wsman/*` (any host) until this change; the build script now lists the nodes only (`ClusterCredSsp.ps1`).<br>- After the change, commands over CredSSP reached node 1 by IP address and by full name, node 2 by IP address, and a cluster command ran on node 3. A host that is not listed was refused.<br>- A first attempt through the registry keys was undone by `gpupdate`, which restored `wsman/*` from the local policy file; the supported cmdlets kept the list. | The nodes still accept CredSSP (`Server` role), which the cluster commands from the management host need. Delegation to a node name that is not listed fails until the name is added. |

Caption: Hardening check and limit design requirements.

## Backup and replication

The backup rows rest on the [Veeam test project](https://github.com/neil1taylor/vbr_13_1), which ran Veeam Backup & Replication 13.1.2.57 against this cluster from 26 to 30 November 2026. Rows 007 to 011 follow [chapter 36](36-back-up-and-restore-a-clustered-vm-with-veeam.md). Its chapters 53 to 56 hold the first runs: [hosts and first backup](https://github.com/neil1taylor/vbr_13_1/blob/main/evidence/53-hyper-v-hosts-and-first-backup.md), [restores](https://github.com/neil1taylor/vbr_13_1/blob/main/evidence/54-hyper-v-restores.md), [replication](https://github.com/neil1taylor/vbr_13_1/blob/main/evidence/55-hyper-v-replication.md) and [SMB 3 and off-host backup](https://github.com/neil1taylor/vbr_13_1/blob/main/evidence/56-hyper-v-smb3-offhost.md). The runs for the later rows are in [cluster node drain](https://github.com/neil1taylor/vbr_13_1/blob/main/evidence/77-hyper-v-cluster-node-drain.md), [failover plan](https://github.com/neil1taylor/vbr_13_1/blob/main/evidence/60-hyper-v-failover-plan.md), [replica seeding](https://github.com/neil1taylor/vbr_13_1/blob/main/evidence/74-hyper-v-replica-seeding.md), [permanent failover and failback](https://github.com/neil1taylor/vbr_13_1/blob/main/evidence/75-hyper-v-permanent-failover-failback.md), [disaster recovery in a second region](https://github.com/neil1taylor/vbr_13_1/blob/main/evidence/76-hyper-v-dr-second-region.md) and [restores between Hyper-V and vSphere](https://github.com/neil1taylor/vbr_13_1/blob/main/evidence/63-hyper-v-xplat.md).

The design stores VM disks on the cluster shared volumes. A VM disk can also sit on an SMB 3 share, and the Veeam tests ran VMs that way. `HV-BKP-REQD-003` and `HV-BKP-REQD-004` apply only to VMs on a share.

| Requirement ID | Design requirement | Justification | Implication |
|---|---|---|---|
| HV-BKP-REQD-001 | Back up the cluster's VMs with Veeam Backup & Replication connected to the cluster object, with the backup server in a subnet that holds no cluster IP. | - Backups and restores of clustered VMs on the CSV worked with the cluster added as one object; a clustered VM was restored as a cluster resource in 80 seconds.<br>- The cluster IPs were reachable from the backup server once routed (`HV-NET-REQD-004`); before that, VBR failed with "RPC server is unavailable". | The backup server needs a route to the cluster IPs. The Veeam tests ran it in a second VPC joined to the same transit gateway; a backup server in the management subnet was not tested. |
| HV-BKP-REQD-002 | Point the backup server's DNS at the domain controller for the cluster's domain, and put the domain in its DNS suffix list. | - VBR looks the nodes up by short name and failed with "Failed to resolve host name" until the domain was in the suffix list; an NRPT rule sent the domain's lookups to the domain controller. | One more DNS setting on a backup server outside the domain. |
| HV-BKP-REQD-003 | Use on-host proxy mode by default; add an off-host proxy only for VMs on an SMB 3 share, and add that proxy to VBR as a Windows server as well as a Hyper-V server. | - On-host mode needed no setup beyond the cluster object.<br>- The off-host proxy was refused with "Host is not a windows server" until it was also added as a Windows server; it then read the disks straight from the SMB 3 share.<br>- A full backup of the same VM took 3:00 on-host and 3:06 off-host, both limited by the source. | An off-host proxy is one more Hyper-V host to license and run. With failover to on-host turned off and no proxy free, the job fails. |
| HV-BKP-REQD-004 | For VMs on an SMB 3 share, give the Hyper-V hosts' and cluster's computer accounts Full access to the share, with the File Server VSS Agent Service on the file server. | - Backup (3:00) and restore (163 seconds) of a VM on the share worked with that access and the agent installed. | A backup without the agent was not tested. VBR warned "File shares discovery failed" when the SMB server was added; the backup still worked. |
| HV-BKP-REQD-005 | Withdrawn as a requirement because it is a restore step: see IMP-6 in [Implementation notes](#implementation-notes). | None. | None. |

Caption: Backup and replication design requirements for connection and proxies.

## Replicas and restoring clustered VMs

| Requirement ID | Design requirement | Justification | Implication |
|---|---|---|---|
| HV-BKP-REQD-006 | Replicate VMs that need a fast restart to a standalone Hyper-V host outside the cluster. | - Replication runs took about 2.5 minutes; a planned failover took 290 seconds; failback took 74 seconds and its commit 48 seconds.<br>- Alternative considered: Hyper-V Replica. It replicates every 30 seconds, 5 minutes or 15 minutes, keeps the latest recovery point or up to 24 hourly points, and needs the Hyper-V Replica Broker role on a cluster ([Hyper-V Replica overview](https://learn.microsoft.com/en-us/windows-server/virtualization/hyper-v/replication-overview)). The design replicates with Veeam because the backup server is Veeam (`HV-BKP-REQD-001`), so one console runs backup and replication. Hyper-V Replica was not built or tested, so no measured result favours either. | The first replica run after a failback reads the whole disk ("Cannot use CBT"). Unplanned failover to a cluster node in one region took 38 seconds (`HV-AVL-REQD-010`). The Veeam tests placed the host in node 1's zone, so it does not protect against the loss of that zone; replication to another region is `HV-AVL-REQD-007` and [chapter 37](37-replicate-vms-to-a-second-region-with-veeam.md). |
| HV-BKP-REQD-007 | Back up a clustered VM through the cluster object, so that the backup follows the VM when its node is drained or the VM live-migrates. | - A backup with the node paused ended with `Success` in 70 seconds through the on-host proxy of the node that then owned the VM, with changed block tracking.<br>- A live migration of 8 seconds during the read of a 40 GB disk did not fail the backup.<br>- Described in [chapter 36](36-back-up-and-restore-a-clustered-vm-with-veeam.md). | A run that started 2 minutes after the roles moved back failed before it read data (`Failed to expand object`); the run 5 minutes later worked. After a resume with `-Failback Immediate` and no preferred owners, five of eight roles came back and three had to be moved by hand. |
| HV-BKP-REQD-008 | Restore a clustered VM to another node with `-PreserveVmID $false` and `-RegisterAsClusterResource`. Restore over the original only when the original VM is to be replaced. | - A restore to the other node took 110 seconds and gave a new cluster role with a new VM ID and the heartbeat `OK`, and the original kept running.<br>- A restore over the original took 133 seconds and registered the cluster role again with the same VM ID.<br>- A restore that kept the VM ID on another node left two running VMs with one VM ID, one on each node, and VBR did not remove the original ([chapter 36](36-back-up-and-restore-a-clustered-vm-with-veeam.md)). | A restore over the original replaces the running VM. A restore with the original VM ID onto another node needs the copy removed at once. |

Caption: Replica and clustered VM restore design requirements.

## Backup after a node change

| Requirement ID | Design requirement | Justification | Implication |
|---|---|---|---|
| HV-BKP-REQD-009 | After a node joins the cluster, save the cluster again in VBR with its existing credential record before backing up a VM on that node. | - A rescan listed the new node and installed nothing, and a job with the VM on that node failed in 19 seconds (`Failed to connect to host`).<br>- `Set-VBRHvCluster` with the credential record installed the Veeam services in 2.5 minutes, and the job then ended with `Success` with the new node as on-host proxy and a restore to it took 3 minutes 19 seconds ([chapter 36](36-back-up-and-restore-a-clustered-vm-with-veeam.md)). | The network path was open before the install (TCP 135, 445 and 5985 answered); ports 6160 and 6162 stayed closed until the Veeam services ran on the node. |
| HV-BKP-REQD-010 | Plan for a full read of the VM by the first backup after a restore over the original VM. | - The first incremental run after a live migration and a restore over the original ended with `Warning`: `Cannot use CBT`. It read all 45 GB and wrote a 10 MB incremental ([chapter 36](36-back-up-and-restore-a-clustered-vm-with-veeam.md)).<br>- After a failback the first replica run also read the whole disk (`HV-BKP-REQD-006`). | The run takes as long as a full read. Whether the live migration or the restore removed the change tracking data was not separated. |
| HV-BKP-REQD-011 | After an unplanned node loss, check that the cluster IP answers from the backup server before the next backup, and move the core cluster group to the node that the VPC route names if it does not (`HV-AVL-REQD-006`). | - The first backup after a node was powered off failed in 1.5 minutes, because the route of the cluster IP named `s2d-bm-n2` and the core group had moved to another node.<br>- After the core group was moved to `s2d-bm-n2`, the same job ended with `Success` in 75 seconds with the node still off, with changed block tracking ([chapter 36](36-back-up-and-restore-a-clustered-vm-with-veeam.md)). | The backup depends on the cluster name, which depends on one route. A power-off during a backup was not tested. |
| HV-BKP-REQD-012 | Plan for a data age of one replication pass plus the time to the next restore point, not for zero. | - In one region, a change reached a restore point 55 s after it was made and the pass ended 2 min 46 s after the change.<br>- The measurement had no schedule and no failover, and ran in one region. | A cross-region data age is not established and needs a scheduled run across regions. |

Caption: Backup after a node change design requirements.

## Implementation notes

These are build and restore steps that the design requirements depend on. The tutorials and `hyper-v-s2d-bm-poc/configure-and-test.ps1` carry them out.

- **IMP-1, first boot (`HV-CMP-REQD-004`).** Pass user data with the SSH public key, the administrator password and the SSH password setting at `bare-metal-server-create` or `initialization-replace`, and set `--metadata-service true` at create. The user data writes the key to `C:\ProgramData\ssh\administrators_authorized_keys`.
- **IMP-2, restart after enabling S2D (was `HV-STO-REQD-005`).** After S2D was enabled, the storage bus driver claimed none of the drives and no pool formed until each node was restarted. Restart each node once, one at a time. The build has a maintenance window; `configure-and-test.ps1` does the restarts.
- **IMP-3, firewall group (was `HV-NET-REQD-007`).** On a standalone Hyper-V host built from IBM's stock image, the Windows Firewall group "File and Printer Sharing" was off, and a shared-nothing live migration failed with "The network path was not found" until it was on. Turn the group on for every Hyper-V host. The cluster nodes were not checked.
- **IMP-4, unmanaged port profile (was `HV-VMN-REQD-007`).** The appliance's VPC adapter got no DHCP answer until it had the unmanaged port profile. Give every VM adapter on an SDN host that the Network Controller does not manage the profile. A removed and re-added adapter, and an adapter of a VM restored over the original, lose the profile; set it again (`HV-VMN-REQD-009`).
- **IMP-5, provider subnets (was `HV-VMN-REQD-008`).** SDN Express 1.1.250 created the provider subnets but attached them to no server ("Found 0 servers."). Attach the provider subnets to the server objects with a PowerShell step after SDN Express.
- **IMP-6, restore next to the original (was `HV-BKP-REQD-005`).** A restore to a new name without `-PreserveVmID:$false` removed the original VM. Set the flag in scripts and runbooks.

## Licensing and cost

The licensing and cost of the design are on the page [Licensing and cost](reference-licensing-and-cost.md).

## Limits and support

The limits and support positions of the design are on the page [Limits and support](reference-limits-and-support.md). Microsoft's hardware page says that "Systems, components, devices, and drivers must be certified for the operating system you're using in the Windows Server Catalog" ([hardware requirements](https://learn.microsoft.com/en-us/windows-server/storage/storage-spaces/storage-spaces-direct-hardware-requirements)).

## Compliance

The design claims no compliance profile and no audit. Compliance requirements for the workloads inside the VMs, and for the IBM Cloud account, are out of the scope of this page.

## Not tested yet

These parts of the design have no test result in the repository. Each links its open issue.

- Loss of a zone: the loss of the zone with node 1 was tested by powering the node off. The loss of the zone with two nodes (calculated), the loss of the witness's zone and the loss of the domain controller with its zone were not tested. A resiliency period other than 240 seconds was not tested.
- The route-moving script after the loss of the node that the routes name, a backup job through the address after a node loss with the script in place, the Network Controller on the third node (the feature is not installed there), preferred owners that keep the roles on the routed node (`HV-AVL-REQD-006`), and a client with a cached REST record.
- The scripts and chapters that build the switch, jumbo frames, routes, IP spoofing, two security groups, the management subnet, the witness VSI, the least-privilege witness share and nested volumes are written; the rebuild runs them as written.
- SCVMM: a VM created from a template, a network site for the second zone, dynamic optimization on this cluster, a refresh while a node is down, and moving a VM out of the cluster through SCVMM.
- Cluster-Aware Updating with a real update.
- Backup and restore: Windows Server Backup and Hyper-V Replica were not built or tested, and a power-off during a backup was not tested.
- Disaster recovery: the loss of the `eu-de` region, an incremental replication run across regions, the data age in seconds and a DNS change for a failed-over VM.
- Migration from VMware vSphere: a cluster node as the target, a moved VM registered as a cluster role, a Windows VM and network mapping.
- Monitoring: the checks for a node, a CSV and a storage subsystem, the hand-over of the check when `Health` moves, an alert definition in IBM Cloud Logs, and Activity Tracker events from VPC. Metrics: cluster performance history (it did not start), metrics for the cluster shared volumes, a notification channel, the volume alert firing, the private ingest endpoint and IBM's Windows Host Overview dashboard.
- VM monitoring: a service alert for a Linux guest, the Linux agents after a guest restart, journald and syslog collection, why a top-level file of `/var/log` was not collected, more than one Windows guest, a notification channel for the guest alert, private endpoints, guest security events, the agents in a VM template, guest agents across a live migration, and the cost of guest events and series.
- Security hardening: a scan against a named benchmark, SMB signing required, CredSSP off, Defender tamper protection, Credential Guard with the UEFI lock, BitLocker on the shared volumes and data drives, a recovery that uses the stored password, a Veeam backup after the hardening, and the administrator password after the build.
- VM hardening scripts: the Linux script on any Linux machine; the Windows VM script on a domain-joined guest, on a guest that runs a workload and with any opt-in group applied; a Workload Protection scan of either guest after the change.
- VM security: a Linux guest with Secure Boot and LUKS, a shielded VM with a Host Guardian Service, Credential Guard in the guest, the guardian's keys in a key vault, backup and restore of a vTPM VM, a power-off failover, a published security baseline and a recovery that uses the stored recovery password.
- Replacing a failed drive or node: a real drive failure and a physical replacement, a hard power-off of a node, a backup during a node rebuild, the cause of the `Removing From Pool` text, SCVMM and the Network Controller after a rebuild, and the drive gate on a rebuilt node. A drive failure while one node is down, and the performance of nested volumes, belong to the same gap.
- Also untested and with no issue: VM traffic while the Network Controller is down, stopping the appliance VM, a move between two cluster nodes in one zone, large packets to the domain controller and the transit gateway, and a VM workload under load.

## Next steps

- Build the lab with the tutorials, starting with [Understand the Hyper-V S2D lab](00-understand-the-hyper-v-s2d-lab.md).
- Run the scripted build with `hyper-v-s2d-bm-poc/provision.sh` and `hyper-v-s2d-bm-poc/configure-and-test.ps1` in the source files of this series.

## Where these come from

- Plan volumes on Azure Local and Windows Server clusters, Microsoft Learn: [https://learn.microsoft.com/en-us/windows-server/storage/storage-spaces/plan-volumes](https://learn.microsoft.com/en-us/windows-server/storage/storage-spaces/plan-volumes)
- Storage Spaces Direct hardware requirements, Microsoft Learn: [https://learn.microsoft.com/en-us/windows-server/storage/storage-spaces/storage-spaces-direct-hardware-requirements](https://learn.microsoft.com/en-us/windows-server/storage/storage-spaces/storage-spaces-direct-hardware-requirements)
- Deploy Storage Spaces Direct, Microsoft Learn: [https://learn.microsoft.com/en-us/windows-server/storage/storage-spaces/deploy-storage-spaces-direct](https://learn.microsoft.com/en-us/windows-server/storage/storage-spaces/deploy-storage-spaces-direct)
- Nested resiliency for Storage Spaces Direct, Microsoft Learn: [https://learn.microsoft.com/en-us/windows-server/storage/storage-spaces/nested-resiliency](https://learn.microsoft.com/en-us/windows-server/storage/storage-spaces/nested-resiliency)
- Use network virtual appliances on a virtual network, Microsoft Learn: [https://learn.microsoft.com/en-us/windows-server/networking/sdn/manage/use-network-virtual-appliances-on-a-vn](https://learn.microsoft.com/en-us/windows-server/networking/sdn/manage/use-network-virtual-appliances-on-a-vn)
- Networking overview for Bare Metal Servers on VPC, IBM Cloud Docs: [https://cloud.ibm.com/docs/vpc?topic=vpc-bare-metal-servers-network](https://cloud.ibm.com/docs/vpc?topic=vpc-bare-metal-servers-network)
- Bare metal server profiles, IBM Cloud Docs: [https://cloud.ibm.com/docs/vpc?topic=vpc-bare-metal-servers-profile](https://cloud.ibm.com/docs/vpc?topic=vpc-bare-metal-servers-profile)
- Quotas and service limits, IBM Cloud Docs: [https://cloud.ibm.com/docs/vpc?topic=vpc-quotas](https://cloud.ibm.com/docs/vpc?topic=vpc-quotas)
- Deploying the Logging agent for Windows, IBM Cloud Docs: [https://cloud.ibm.com/docs/cloud-logs?topic=cloud-logs-agent-windows](https://cloud.ibm.com/docs/cloud-logs?topic=cloud-logs-agent-windows)
- Dynamic optimization and power optimization, Microsoft Learn: [https://learn.microsoft.com/en-us/system-center/vmm/vm-optimization](https://learn.microsoft.com/en-us/system-center/vmm/vm-optimization)
- Performance baseline results, this repository: [https://github.com/commsology/hyper-v/blob/main/hyper-v-s2d-bm-poc/results/2026-11-27-perf-baseline/README.md](https://github.com/commsology/hyper-v/blob/main/hyper-v-s2d-bm-poc/results/2026-11-27-perf-baseline/README.md)
- Veeam test records, neil1taylor/vbr_13_1: [53](https://github.com/neil1taylor/vbr_13_1/blob/main/evidence/53-hyper-v-hosts-and-first-backup.md), [54](https://github.com/neil1taylor/vbr_13_1/blob/main/evidence/54-hyper-v-restores.md), [55](https://github.com/neil1taylor/vbr_13_1/blob/main/evidence/55-hyper-v-replication.md), [56](https://github.com/neil1taylor/vbr_13_1/blob/main/evidence/56-hyper-v-smb3-offhost.md)
