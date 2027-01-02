# Understand the Hyper-V S2D lab on IBM Cloud bare metal


Learn what the Hyper-V and Storage Spaces Direct lab on IBM Cloud bare metal builds, its parts, how the servers bill, and which chapter builds which part.

Chapter 00 of the series.

By the end of this chapter you will know:

- the design of the lab and the role of each server;
- the hardware of a node and how much pooled storage the lab has;
- how the servers bill, and where to read their price;
- what each chapter builds, and what the lab does not cover.

This chapter runs no commands.

![The lab in eu-de: a workstation reaches the VPC through the VPN server and the transit gateway, node 1 and the domain controller sit in eu-de-2, node 2 sits in eu-de-3, and the two nodes form one cluster whose pool holds the volume S2D-CSV.](images/00/lab-overview.drawio.svg)

The diagram shows the lab that chapters 10 to 15 build. Callout 1 is the access path: your workstation, the client-to-site VPN server, the transit gateway `tgw-de` and its connection to the VPC `poc-s2d-bm-vpc`. Callout 2 is the three zones, each with a `/24` subnet and a public gateway; `eu-de-1` holds no server. Callout 3 is the domain controller `s2d-bm-dc` at `10.10.1.6`, in the zone of node 1. Callout 4 is the failover cluster `S2D-BM-CLUSTER` with the cluster addresses `10.10.1.50` and `10.10.2.50`. Callout 5 is the pool `S2D on S2D-BM-CLUSTER`, built from the eight NVMe data drives, and the volume `S2D-CSV`. Callout 6 is the security group `poc-s2d-bm-sg`, which allows inbound traffic from `10.0.0.0/8` on every server. [Download the editable diagram](images/00/lab-overview.drawio.svg).

## Terms used in this tutorial

- **Hyper-V:** the Windows Server role that runs virtual machines (VMs).
- **Failover cluster:** a group of Windows servers (nodes) that run clustered roles together. If a node fails, its roles restart on another node.
- **Storage Spaces Direct (S2D):** a Windows Server feature that pools the local drives of the cluster nodes into shared storage.
- **Bare metal server:** a physical server that IBM Cloud dedicates to one customer. IBM's page says that a customer "fully manage[s] the physical resources of a bare metal server until it is decommissioned".
- **VSI (virtual server instance):** a virtual machine in an IBM Cloud VPC.
- **VPC (Virtual Private Cloud):** a private network that IBM Cloud deploys to one region and that can span its zones.
- **Zone:** one data centre of a region. The lab uses the zones `eu-de-2` and `eu-de-3` of the region `eu-de`.
- **Active Directory domain controller:** the server that holds the domain's accounts. A Windows failover cluster needs a domain.
- **Witness:** an extra vote in the cluster's quorum, held outside the nodes.

## What the lab is

The lab starts as a two-node Hyper-V failover cluster whose VMs live on storage that the two nodes share through S2D. It runs on IBM Cloud VPC in the region `eu-de`. Chapter 17 adds a third node, and the chapters from 19 onward run on three nodes.

| Part | What it is | Where |
|---|---|---|
| Node 1 | Bare metal server `bx3d-metal-48x256`, Windows Server 2025 Datacenter, `10.10.1.4` | `eu-de-2`, subnet `10.10.1.0/24` |
| Node 2 | The same profile and image, `10.10.2.4` | `eu-de-3`, subnet `10.10.2.0/24` |
| Domain controller | VSI `bx2-4x16`, Windows Server 2025 Standard, `10.10.1.6`; hosts the DNS, the domain `poc-s2d-bm.local` and the witness share | `eu-de-2` |
| Network | One VPC with a `/24` subnet in each of the three zones, one security group, a public gateway per zone and a transit gateway connection | `eu-de` |
| Cluster | `S2D-BM-CLUSTER`, with the addresses `10.10.1.50` and `10.10.2.50` | Both nodes |
| Storage | The pool `S2D on S2D-BM-CLUSTER` and the volume `S2D-CSV`, a 500 GB two-way mirror | Both nodes |

Caption: Parts of the lab and where they run.

The lab has no floating IP addresses. You reach every server through a client-to-site VPN and a transit gateway.

Text description of the design: the nodes sit in two subnets in two zones. The domain controller sits in the subnet of node 1. Every server uses one security group that allows traffic from `10.0.0.0/8`. Each node's four NVMe data drives form one pool. The pool presents the volume to both nodes.

## What a node has

The profile `bx3d-metal-48x256` has two sockets with 24 cores each and 256 GiB of memory. It has one 480 GB NVMe boot drive and four 7,680 GB NVMe data drives, and offers network speeds from 10,000 to 200,000 Mbps. Two nodes give eight data drives and a pool of 55.88 TiB (61.44 TB).

 A two-way mirror keeps two copies of every block, so the usable space is about half of the pool. The lab's own report listed 27.95 TiB.

Microsoft's S2D requirements list a minimum of two servers and say that every server needs the same number and types of drives. They also say that S2D needs Windows Server Datacenter edition.

## What the lab costs

IBM bills a bare metal server from the moment it is provisioned. IBM's page says: "Your billing charges accrue from provision to cancellation, and are billed in arrears." Powering a bare metal server off does not stop the billing: "Suspend billing is not supported for dedicated bare metal servers." Deleting the server stops it.

A VSI differs. IBM's page says that, except for instances on dedicated hosts, billing is suspended when the instance is powered off, and that persistent storage continues to be billed.

The hourly price of `bx3d-metal-48x256` and `bx2-4x16` in `eu-de` was not available from the IBM global catalog. The catalog's pricing call for both profiles answered "Pricing not available for this object". Read the hourly price of each profile in the IBM Cloud cost estimator or on the provisioning page before you order. The lab has two bare metal servers and one VSI, and the bare metal servers bill until you delete them.

## The chapters

| Chapter | What it builds |
|---|---|
| 10 | CLI login, the resource group, an SSH key, and a check of the VPN route |
| 11 | The VPC, subnets, security group, transit gateway connection and cluster IP reservations |
| 12 | The two bare metal nodes, including what to do when a zone has no capacity |
| 13 | The domain controller and the domain `poc-s2d-bm.local` |
| 14 | Domain join, Hyper-V and clustering roles, the cluster, the witness, and removal of sites |
| 15 | The drive check, S2D, the restart of each node, the pool and the volume |
| 16 | The VPC and the hosts prepared for VM networking: VLANs, routes for the cluster IPs, IP spoofing, the external switch and jumbo frames |
| 17 | A third node, and a three-way mirror volume |
| 18 | Access groups, tags, an Activity Tracker route, a VPC flow log and a bare metal quota check |
| 19 | Cluster validation with Test-Cluster |
| 20 to 23 | Highly available VMs, live migration, node failover, and adding and growing volumes |
| 24 | A Windows guest installed without the console |
| 25 | A VM with its own VPC address through a VLAN interface |
| 26 and 27 | The Network Controller on the cluster, and VMs on an SDN virtual network across zones |
| 28 | The cluster and its VMs managed with System Center Virtual Machine Manager (SCVMM) 2025 |
| 29 | Cluster health, a Windows event on a Health Service fault, and event logs sent to IBM Cloud Logs |
| 30 | Failover of the Network Controller's REST address between zones |
| 31 | A file share witness in a third zone, and a test of the loss of one zone |
| 32 and 33 | Tuned live migration and Storage QoS, and VM placement, priority and start order |
| 34 | A second domain controller, and tests with one and with both stopped |
| 35 | A check of the security settings of the hosts |
| 36 to 38 | Backup and restore with Veeam VBR, replication to a second region, and a move of a vSphere VM to Hyper-V |
| 39 | A drive replaced and a node rebuilt |
| 40 and 41 | Host metrics, and VM metrics and logs, sent to IBM Cloud Monitoring and Logs |
| 42 to 44 | A virtual TPM and BitLocker for a VM, Secure Boot and BitLocker on the hosts, and hardening scripts for Windows and Linux VMs |
| 90 | Deletion of every resource of the lab, in dependency order |

Caption: Chapters of the series.

Chapters 10 to 15 teach the build by hand. The folder `hyper-v-s2d-bm-poc`, which you can download from this page as <a href="../hyper-v-s2d-bm-poc.tar.gz">hyper-v-s2d-bm-poc.tar.gz</a> or get from the public repository at <https://github.com/commsology/hyper-v>, also holds a script path.

The script `hyper-v-s2d-bm-poc/configure-and-test.ps1` runs chapters 13 to 15 and the VM tests in 12 phases. Phases 1 to 11 build and test the cluster, and phase 12 applies the Safe tier of the host hardening script (`-SkipHardening` skips it). The last run of the script, on 26 November 2026, ended with the result PASS. The script has changed since that run and has not run from end to end in its present form. The node restarts after the S2D enable (phase 7) and the hardening (phase 12) are newer than the run.

The provisioning script `provision.sh` creates the VPC, the two nodes from the stock Windows Server 2025 Datacenter image and the domain controller, so it replaces chapters 11 to 13 for the servers.

## What the lab does not cover

- Windows Admin Center (WAC) in daily use. The lab installed WAC 3.0.0.6 on a management VSI, and its sign-in page answered from an administrator's workstation. Nobody signed in, added the cluster or installed WAC on a node.
- Parts of patching with Cluster-Aware Updating (CAU). On 9 December 2026 a run installed a cumulative update on all three nodes, restarted one node at a time and moved the clustered VMs by live migration. The VM with a VPC address on node 1's VLAN interface was unreachable for 9 minutes 37 seconds while it ran on other nodes. The firmware step, and a node that does not return during a run, were not tested.

## Next steps

Nothing in this chapter creates a resource, so nothing needs cleaning up.

Next: [Prepare access for the Hyper-V lab on IBM Cloud VPC](10-prepare-access-for-the-hyper-v-lab.md).

## Where these come from

- IBM Cloud Docs: [About Bare Metal Servers for VPC](https://cloud.ibm.com/docs/vpc?topic=vpc-about-bare-metal-servers).
- Microsoft Learn: [Storage Spaces Direct hardware requirements](https://learn.microsoft.com/en-us/windows-server/storage/storage-spaces/storage-spaces-direct-hardware-requirements).
- Microsoft Learn: [Deploy Storage Spaces Direct on Windows Server](https://learn.microsoft.com/en-us/windows-server/storage/storage-spaces/deploy-storage-spaces-direct).
