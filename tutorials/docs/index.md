# Build a Hyper-V cluster with S2D on IBM Cloud bare metal

These tutorials build a two-node Hyper-V failover cluster with Storage Spaces Direct (S2D) on IBM Cloud VPC bare metal and run VMs on it.

Each chapter builds on the one before, so the reader ends with one working lab: VMs that move, fail over and connect across zones.

![Reading order of the series: reference architecture and reference pages, then chapter 00, then build the lab, run VMs on the lab and operate the lab, with the scripted path as a one-run alternative.](images/ref/index-reading-order.drawio.svg)

The diagram shows the reading order. Callout 1 is the reference architecture and the reference pages on limits, licensing and the VMware map. Callout 2 is chapter 00, which describes the lab. Callout 3 holds the build chapters 10 to 17. Callout 4 holds the chapters 20 to 27 that run VMs on the lab. Callout 5 holds the chapters 28 to 31 that operate the lab. Callout 6 is the scripted path, which builds the same lab in one run. [Download the editable diagram](images/ref/index-reading-order.drawio.svg).

Chapters by part:

| Part | Chapters |
|---|---|
| Reference architecture | [Design Hyper-V clusters on IBM Cloud VPC bare metal](reference-architecture.md), [Check limits and support for Hyper-V on IBM Cloud VPC](reference-limits-and-support.md), [Plan Windows licensing and cost for Hyper-V on IBM Cloud](reference-licensing-and-cost.md), [Map VMware vSphere concepts to Hyper-V on IBM Cloud VPC](hyper-v-for-vmware-engineers.md) |
| Understand the lab | [00](00-understand-the-hyper-v-s2d-lab.md) |
| Build the lab | [10](10-prepare-access-for-the-hyper-v-lab.md), [11](11-create-the-vpc-network-across-zones.md), [12](12-order-bare-metal-nodes-with-windows-datacenter.md), [13](13-create-an-active-directory-domain-controller.md), [14](14-join-the-nodes-and-create-a-failover-cluster.md), [15](15-enable-storage-spaces-direct-on-bare-metal.md), [16](16-prepare-the-vpc-and-hosts-for-vm-networking.md), [17](17-add-a-third-node-to-the-cluster.md) |
| Run VMs on the lab | [20](20-create-a-highly-available-vm.md), [21](21-live-migrate-a-vm-between-nodes.md), [22](22-test-node-failover-in-the-cluster.md), [23](23-add-and-grow-a-volume-in-s2d.md), [24](24-install-a-windows-guest-without-the-console.md), [25](25-connect-a-hyper-v-vm-to-the-vpc-with-a-vlan-interface.md), [26](26-deploy-the-network-controller-on-the-cluster.md), [27](27-connect-hyper-v-vms-across-zones-with-sdn.md) |
| Operate the lab | [28](28-manage-the-cluster-with-scvmm.md), [29](29-monitor-the-hyper-v-cluster-and-alert-on-faults.md), [30](30-fail-over-the-network-controller-rest-address.md), [31](31-test-a-zone-loss-with-a-witness-in-a-third-zone.md) |

The scripted path builds the same lab in one run: `hyper-v-s2d-bm-poc/provision.sh`, then
`hyper-v-s2d-bm-poc/configure-and-test.ps1`, both in the download [hyper-v-s2d-bm-poc.tar.gz](hyper-v-s2d-bm-poc.tar.gz). Download it from this page and unpack it, or clone the public repository at <https://github.com/commsology/hyper-v>.
