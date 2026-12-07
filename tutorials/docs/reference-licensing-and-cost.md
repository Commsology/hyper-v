# Plan Windows licensing and cost for Hyper-V on IBM Cloud

<!-- evidence: cited -->

IBM bills Windows Server Datacenter on bare metal per core, and Microsoft licenses every Windows guest under it. This page prices the lab and a cluster.

The prices on this page are IBM Cloud list prices for the `eu-de` region in US dollars, read from the [IBM Cloud Global Catalog](https://globalcatalog.cloud.ibm.com/api/v1). A month is 730 hours. Contract discounts, taxes and support plans are not included. Prices are IBM list prices at the time of writing; check the current price in the IBM Cloud catalog. Where a licensing rule is not stated in a source that was read, the page says so and names who can confirm it.

![Where Windows licences attach. The host is each Hyper-V node, with a Windows Datacenter licence of 24 cores. The guests on the node are Windows Server guests, Linux guests and applications. Management and access holds System Center, the SCVMM server and client access licences.](images/ref/reference-licensing-and-cost.drawio.svg)

The diagram shows where each licence attaches. Callout 1 is the host: IBM bills a Windows Datacenter licence for 24 cores on each node. Callout 2 is the guests: Windows Server guests are covered by the host's Datacenter licence, Linux guests use the distribution's own subscription or licence, and applications such as SQL Server are licensed separately. Callout 3 is management and access: System Center Datacenter needs 48 core licences for two nodes and is bought outside the IBM bill, the SCVMM server runs on a Windows VSI, and a client access licence is needed for every user or device, with IBM's confirmation open. [Download the editable diagram](images/ref/reference-licensing-and-cost.drawio.svg).

## Terms used in this page

- **Operating system environment (OSE):** Microsoft's term for one installed copy of an operating system, physical or virtual. A Hyper-V host is the physical OSE and each virtual machine is a virtual OSE.
- **Core licence:** a Microsoft licence for one physical processor core. Core licences are sold in packs of two cores or sixteen cores.
- **Software Assurance (SA):** a Microsoft licence add-on that adds rights such as License Mobility and licensing by virtual machine.
- **License Mobility:** a Software Assurance benefit that lets a customer run certain server applications on a partner's cloud without buying new licences.
- **Bring your own licence (BYOL):** using a licence you already own on IBM Cloud, by importing a custom image, so that IBM adds no licence charge.
- **Client access licence (CAL):** a Microsoft licence for each user or device that accesses a licensed Windows Server.
- **System Center:** Microsoft's management suite. System Center Virtual Machine Manager (SCVMM) is one of its components.
- **Pay-as-you-go licence:** a licence charged by the hour as part of the IBM Cloud bill, in this design the charge on IBM's stock Windows images.

## What IBM's Windows Datacenter image charge covers

The stock image `ibm-windows-server-2025-full-datacenter-amd64-*` carries an hourly licence charge for each processor core of the bare metal server. The IBM Cloud Global Catalog lists the charge as `part-is.image.Windows-DC-OS`, in "Virtual Processor Core-Hour", at 0.10302 US dollars for the `bx3d-metal-48x256` and `cx3d-metal-48x128` profiles in `eu-de`. <!-- ev: dc-image-charge -->

The November 2026 usage report for the lab's resource group shows the number of cores IBM bills. Each bare metal server was billed 24 core-hours for every hour it ran, under the usage metric `WINDOWS_DCE_INSTANCE_HOURS`. The profile lists 2 sockets and a core count of 24, and 48 vCPU in its name. <!-- ev: dc-image-cores -->

[Microsoft's Windows Server 2025 licensing guidance](https://www.microsoft.com/licensing/guidance/Windows-Server-2025) states that "all physical cores on the server must be licensed", with a minimum of 8 core licences per processor and 16 per server. A server with 24 licensed cores meets both minimums. <!-- ev: ms-core-rule -->

Three points are not stated in any source that was read and need confirmation:

1. Whether the 24 cores IBM bills equal the physical core count of the server. IBM's profile page gives a core count and a vCPU count and does not say how they relate. Ask IBM Cloud support.
2. Whether the IBM image charge counts as a Microsoft Datacenter licence for the guest rights in the next section. IBM documents the charge as pay-as-you-go Microsoft software. Ask IBM Cloud support to confirm in writing.
3. Whether the charge includes client access licences. Ask IBM Cloud support.

## Guest licensing

With Datacenter, [Microsoft licenses an unlimited number of Windows guests on the licensed host. Standard licenses two](https://www.microsoft.com/licensing/guidance/Windows-Server-2025). The table lists each guest type and where its licence comes from. <!-- ev: ms-guest-rights -->

| Guest | Where the licence comes from | Status |
|---|---|---|
| Windows Server guests on the cluster nodes | Microsoft: "Windows Server Datacenter provides rights to use any number of operating system environments" on the licensed host | Cited; point 2 in the image charge section needs IBM's confirmation |
| Windows Server guests on a host that runs the Standard edition | Microsoft: two OSEs per set of licences; more licences stack | Cited |
| Linux guests | The Linux distribution's own subscription or licence | Not stated in a source that was read; confirm with the distribution vendor and Microsoft |
| Applications such as SQL Server | Licensed separately from the operating system | Not covered here |

Caption: Guest licence sources on the Hyper-V cluster.

## Pay-as-you-go versus bring your own licence

IBM sells Windows through the image charge, hourly, or accepts a licence you own. [IBM documents bring your own licence for VPC](https://cloud.ibm.com/docs/vpc?topic=vpc-byol-vpc-about) as a custom image imported from IBM Cloud Object Storage, with "no additional costs" for the licence, and states that Windows BYOL images "can be used to provision an instance on a public or dedicated host". <!-- ev: ibm-byol -->

Four points limit what that gives a Hyper-V cluster:

- IBM's BYOL page lists Windows versions up to Windows Server 2022, while the VPC operating system list read on 28 November 2026 includes `windows-2025-amd64-byol`, labelled "Standard Edition - BYOL". It lists no Datacenter BYOL operating system. Storage Spaces Direct requires the Datacenter edition ([Deploy Storage Spaces Direct](https://learn.microsoft.com/en-us/windows-server/storage/storage-spaces/deploy-storage-spaces-direct)). Whether a Datacenter licence you own can be applied to a Standard-labelled BYOL image on bare metal is not stated. Ask IBM Cloud support. <!-- ev: ibm-byol-os -->
- IBM's BYOL page names virtual server instances, a public or dedicated host, and does not mention bare metal servers. The catalogue lists a zero-price `part-is.image.windowsOS-BYOL` metric on the bare metal plans. Whether BYOL is supported on bare metal needs confirmation from IBM. <!-- ev: ibm-byol-bm -->
- [Microsoft licenses by virtual machine](https://www.microsoft.com/licensing/guidance/Windows-Server-2025) only for "subscription licenses or licenses with active Software Assurance". <!-- ev: ms-per-vm -->
- [IBM's License Mobility page](https://cloud.ibm.com/docs/microsoft?topic=microsoft-microsoft-license-mobility) states that "The Windows Server operating system licenses remain assigned to customers' on-premises hardware". License Mobility does not move a Windows Server licence to IBM Cloud. It lists Microsoft System Center servers among the eligible products. <!-- ev: ibm-license-mobility -->

## System Center and SCVMM

[System Center licensing](https://www.microsoft.com/en-us/licensing/product-licensing/system-center) is per physical core of each server it manages, with the same minimums as Windows Server: 8 cores per processor and 16 per server. The two editions differ only in virtualization rights. Datacenter manages unlimited OSEs. Standard manages two. Virtual Machine Manager is included in both. <!-- ev: ms-system-center -->

For the two-node design, the managed servers are the two nodes with 24 licensed cores each, so 48 core licences in Datacenter edition. The Datacenter edition is the one that manages a host that runs many VMs. The IBM catalogue metrics read for the bare metal and VSI plans contain no System Center charge. Buy System Center through a Microsoft licensing channel and ask IBM whether any System Center licence is available on the bill. The SCVMM server runs on a Windows VSI. <!-- ev: no-sc-charge -->

## Client access licences

[Microsoft requires](https://www.microsoft.com/en-us/licensing/product-licensing/windows-server) a Windows Server CAL for "every user or device" that accesses a licensed Windows Server, for both Standard and Datacenter. Remote Desktop Services needs its own CALs. Microsoft states that a pay-as-you-go subscription does not require CALs, but that statement is about Microsoft's own subscription and not about IBM's image charge. <!-- ev: ms-cals -->

Whether a CAL is needed for users of VMs on the cluster, and whether IBM's charge replaces it, is not stated in a source that was read. Confirm both with IBM Cloud support and with your Microsoft licensing reseller.

## Support included with the licence

IBM Cloud support covers the base Windows image. [IBM's FAQ for Windows Server stock images](https://cloud.ibm.com/docs/vpc?topic=vpc-windows-server-stock-images-faq) states that for Datacenter edition "troubleshooting or supporting the Hyper-V configuration is not supported". The support page [Check limits and support for Hyper-V on IBM Cloud VPC](reference-limits-and-support.md) sets out the split. <!-- ev: ibm-support-faq -->

## What the lab costs each month

The lab runs 3 bare metal servers and 3 Windows VSIs in resource group `poc-s2d-bm-rg`: two `bx3d-metal-48x256` nodes, one `cx3d-metal-48x128` replica host, two `bx2-4x16` VSIs and one `bx2-8x32` VSI. Each bare metal server also pays a bandwidth charge, billed on the 100 Gbps (100,000 Mbps) interface speed at 0.00001661 US dollars per Mbps-hour. The table lists each item at list price. <!-- ev: lab-bill -->

| Item | Quantity | Unit price (USD per hour) | Monthly (USD) |
|---|---|---|---|
| `bx3d-metal-48x256` server | 2 | 5.003 | 7,304.38 |
| `cx3d-metal-48x128` server | 1 | 4.462 | 3,257.26 |
| Bare metal bandwidth, 100 Gbps | 3 | 1.661 | 3,637.59 |
| Windows Datacenter licence, 24 cores | 3 | 2.47248 | 5,414.73 |
| `bx2-4x16` and `bx2-8x32` VSIs | 3 | 0.23549 and 0.46981 | 686.78 |
| Windows Standard on VSIs, 16 vCPU | 16 | 0.05151 per vCPU | 601.64 |
| Block volumes, 600 GB | 600 GB | 0.00013949 per GB | 61.10 |
| Floating IPs on public gateways | 3 | 0.006 | 13.14 |
| **Total** | | | **20,976.62** |

Caption: Monthly list cost of the lab in eu-de at 730 hours.

The lab's transit gateway and client VPN server are created outside the lab ([chapter 10](10-prepare-access-for-the-hyper-v-lab.md) checks them), so they are not in the table. A running lab costs about 21,000 US dollars a month at list price. Removing the lab stops the charge, as [chapter 90](90-remove-the-hyper-v-lab-and-stop-the-bills.md) describes.

## What a sized production cluster costs each month

The sizing method in `hyper-v-s2d-bm-poc/README.md` checks storage, then memory and CPU with one node down, then network. The example is two `bx3d-metal-48x256` nodes with nested mirror-accelerated parity. <!-- ev: sizing-example -->

- **Storage:** 61.44 TB raw, 46.08 TB after the reserve of two drives, and 16.1 to 18.4 TB usable with nested mirror-accelerated parity. The example needs 24 VMs of 400 GB, which is 9.6 TB.
- **Memory and CPU:** with one node down, 24 VMs of 2 vCPU and 8 GB use 48 vCPU and 192 GB. One node has 48 vCPU and 256 GB.
- **Network:** both nodes share one 100 Gbps interface each, and there is no RDMA.

The example adds a domain controller VSI, a file share witness VSI in the third zone, and an SCVMM VSI. Access is by a transit gateway with one connection and a client VPN server with five connected clients. No server has a floating IP. The table lists the cost at list price. <!-- ev: prod-bill -->

| Item | Quantity | Unit price (USD per hour) | Monthly (USD) |
|---|---|---|---|
| `bx3d-metal-48x256` server | 2 | 5.003 | 7,304.38 |
| Bare metal bandwidth, 100 Gbps | 2 | 1.661 | 2,425.06 |
| Windows Datacenter licence, 24 cores | 2 | 2.47248 | 3,609.82 |
| `bx2-4x16` (2) and `bx2-8x32` (1) VSIs | 3 | 0.23549 and 0.46981 | 686.78 |
| Windows Standard on VSIs, 16 vCPU | 16 | 0.05151 per vCPU | 601.64 |
| Block volumes, 350 GB | 350 GB | 0.00013949 per GB | 35.64 |
| Client VPN server and 5 connections | 1 and 5 | 0.14680 and 0.01223 | 151.82 |
| Transit gateway, 1 connection | 1 | 40 per connection | 40.00 |
| **Total** | | | **14,855.14** |

Caption: Monthly list cost of the sized two-node production cluster in eu-de.

The total is about 14,900 US dollars a month, or about 620 US dollars for each of the 24 VMs. The catalogue states no billing period for the transit gateway charge of 40 US dollars per connection. The account's November 2026 usage report charges each connection once for the month, and the table counts it as monthly.

The bare metal plans also carry reserved rates. With a one-year reservation the server is 3.25 US dollars an hour and the 100 Gbps bandwidth charge falls to 0.00001080 per Mbps-hour, which gives a total of 11,447.06 US dollars a month. With a three-year reservation the server is 2.25 US dollars an hour, the bandwidth charge is 0.000007475 per Mbps-hour, and the total is 9,502.05 US dollars a month. The licence charge has no reserved rate in the catalogue. Whether a reservation changes the bandwidth charge as the catalogue metric names suggest is not confirmed. <!-- ev: reserved-rates -->

Not in either table: VPC internet egress (0.10132 US dollars per GB for the first 9,995 GB in `eu-de`), Veeam Backup & Replication licences, System Center licences, CALs, an IBM support plan, and a second region for disaster recovery. <!-- ev: egress-rate -->

## Design requirements

The four requirements in the table record the licensing and cost decisions of the design.

| Requirement ID | Design requirement | Justification | Implication |
|---|---|---|---|
| HV-LIC-REQD-001 | Order the nodes with IBM's stock Windows Server 2025 Datacenter bare metal image. | - Storage Spaces Direct requires the Datacenter edition.<br>- The catalogue lists the Datacenter licence charge on the bare metal plans. | The licence is billed per hour for 24 cores on each node, 1,804.91 US dollars a month per node, for as long as the node exists. |
| HV-LIC-REQD-002 | License Windows guests under the Datacenter licence of the node that runs them. | - Microsoft: "Windows Server Datacenter provides rights to use any number of operating system environments". | IBM's confirmation that its image charge is that licence is open (see the image charge section). |
| HV-LIC-REQD-003 | License System Center for every core of every managed node, in Datacenter edition. | - Microsoft: "All physical cores on the server must be licensed" for management servers.<br>- The IBM catalogue contains no System Center charge. | 48 core licences for two nodes, bought outside the IBM bill. |
| HV-CST-REQD-001 | Price the cluster with the server, the bandwidth charge and the licence charge together. | - The usage report bills each bare metal server on three metrics: server hours, Mbps-hours and Windows Datacenter core-hours. | The bandwidth and licence charges are 45 percent of the node cost at list price. |

Caption: Licensing and cost design requirements.

## Next steps

- Read [Check limits and support for Hyper-V on IBM Cloud VPC](reference-limits-and-support.md) for what IBM and Microsoft support.
- Read [Design Hyper-V clusters on IBM Cloud VPC bare metal](reference-architecture.md) for the design that these figures price.
- Stop the charges with [Remove the Hyper-V lab and stop the bills](90-remove-the-hyper-v-lab-and-stop-the-bills.md).

## Where these come from

- [Windows Server 2025 licensing guidance](https://www.microsoft.com/licensing/guidance/Windows-Server-2025), Microsoft.
- [Windows Server licensing](https://www.microsoft.com/en-us/licensing/product-licensing/windows-server), Microsoft.
- [System Center licensing](https://www.microsoft.com/en-us/licensing/product-licensing/system-center), Microsoft.
- [Deploy Storage Spaces Direct](https://learn.microsoft.com/en-us/windows-server/storage/storage-spaces/deploy-storage-spaces-direct), Microsoft.
- [Bring your own license](https://cloud.ibm.com/docs/vpc?topic=vpc-byol-vpc-about), IBM Cloud.
- [Licensed Mobility through Microsoft Software Assurance](https://cloud.ibm.com/docs/microsoft?topic=microsoft-microsoft-license-mobility), IBM Cloud.
- [FAQ for Microsoft Windows Server stock images](https://cloud.ibm.com/docs/vpc?topic=vpc-windows-server-stock-images-faq), IBM Cloud.
- [IBM Cloud Global Catalog](https://globalcatalog.cloud.ibm.com/api/v1), for every price.
- The lab's own sizing method in `hyper-v-s2d-bm-poc/README.md`.
