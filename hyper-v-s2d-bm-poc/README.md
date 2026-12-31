# Hyper-V + Storage Spaces Direct on IBM Cloud Bare Metal

S2D on VPC bare metal servers with local NVMe storage.

**Status (26 Nov 2026): S2D works on `bx3d-metal-48x256` with IBM's stock
Windows Server 2025 Datacenter bare metal image.** A two-node cluster built a
55.9 TB pool and a mirrored cluster shared volume, ran two VMs from it, and
passed live migration, a node drain, and an unplanned node failover (network cut). See `BM-TEST-JOURNAL.md` Test 20 and
`results/2026-11-26-dc-spike/stage2-report.txt`. No custom image is needed.
The old image-build scripts are in `archive/`.

## Why Bare Metal?

S2D virtual disks **do not work on VPC VirtIO SCSI** — the Spaceport miniport
driver cannot present new SCSI LUNs through the paravirtual VirtIO bus. Pool
creation works but `New-VirtualDisk` always fails with "Object Not Found".

Bare metal servers have **real physical NVMe SSDs** (no VirtIO layer). S2D
natively supports the NVMe bus type, so the blocker is resolved.

## Architecture

The nodes go in the first zone that has capacity, so they may end up in one
zone or in two. Each zone that holds a server gets its own subnet
`10.10.N.0/24` (`eu-de-1` is N=0, `eu-de-2` is N=1, `eu-de-3` is N=2). The
domain controller VSI is in node 1's subnet.

```
  VPC: poc-s2d-bm-vpc  (address prefixes managed by hand)

  Zone eu-de-1, subnet 10.10.0.0/24        Zone eu-de-2, subnet 10.10.1.0/24
  (public gateway attached)                (only if a node is placed here)
  ┌─────────────────────┐                  ┌─────────────────────┐
  │ poc-s2d-bm-node-01  │                  │ poc-s2d-bm-node-02  │
  │ bx3d-metal-48x256   │                  │ (or in the same     │
  └─────────────────────┘                  │  subnet as node 1)  │
  ┌─────────────────────┐                  └─────────────────────┘
  │ poc-s2d-bm-dc-01    │   AD + DNS + file share witness
  │ bx2-4x16 (VSI)      │
  └─────────────────────┘
  Cluster IP: 10.10.0.50                   Cluster IP: 10.10.1.50

  Access: VPN -> Transit Gateway -> VPC (optional, --tgw)
```

- **2 bare metal nodes** (`bx3d-metal-48x256`): 48 vCPU, 256 GB RAM, 4x 7.68 TB NVMe, 200 Gbps.
  Image: IBM's stock `ibm-windows-server-2025-full-datacenter-amd64-*` (newest available).
- **1 VSI** (`bx2-4x16`): Active Directory + DNS. Image: IBM's stock
  `ibm-windows-server-2025-full-standard-amd64-*`. With `--mgmt-zone` it sits in a
  management subnet, and with `--witness-vsi` a second VSI (`bx2-2x8`) in that subnet holds the
  file share witness.
- **Storage**: S2D pool from 8 NVMe drives (4 per node). `configure-and-test.ps1` creates the
  volume as a nested two-way mirror by default (`-VolumeResiliency TwoWayMirror` keeps the
  earlier two-way mirror).
- **Network**: one VPC, one subnet per zone in use, two security groups that allow
  `10.0.0.0/8` inbound: `<prefix>-sg` for the hosts and `<prefix>-vm-sg` for the VLAN interfaces
  of VMs. A public gateway is attached to each subnet. `--mgmt-zone` adds a management
  subnet (`--mgmt-cidr`, default `10.10.20.0/24`) in a zone that holds no node; it holds no
  cluster IP.
- **Platform settings**: the VLAN allow list (`--allowed-vlans`, default `100,201,202`) and IP
  spoofing on both nodes' PCI interfaces; one `/32` route per cluster IP to its node in every
  zone of the default routing table and, with `--tgw`, in a transit gateway ingress table
  (`<prefix>-tgw-ingress`). Creating IP spoofing needs the `IP Spoofing Operator` role.
  `configure-and-test.ps1` adds the external switch `vSwitch-External`, jumbo frames (9014),
  the file-sharing firewall group, and a witness share that only the cluster computer
  account and Administrators can reach.
- **Cluster IP**: one address per node subnet (`10.10.N.50`), reserved by `provision.sh`.
  A cluster whose nodes are in two zones needs both.
- **Capacity**: bare metal capacity fails after the create call is accepted (server
  status `failed`, reason `cannot_start_capacity`). `provision.sh` deletes that server
  and tries the next zone. With `--profiles "<list>"`, node 1 tries every zone with
  each profile in turn, and node 2 then uses node 1's profile only, so both nodes have
  the same hardware for S2D.

## Sizing method

Size a two-node cluster in four checks, in this order. The numbers are for the lab's
profile, `bx3d-metal-48x256`: 48 vCPU, 256 GB of memory and four 7.68 TB NVMe data
drives per node.

1. **Storage capacity.** Raw pool = nodes x data drives x drive size. Reserve one
   capacity drive per server, up to four drives, so that a failed drive can be repaired
   in place. Then divide by the footprint of the resiliency type: two-way mirror keeps
   two copies (50 percent efficiency), nested two-way mirror keeps four (25 percent),
   and nested mirror-accelerated parity is about 35 to 40 percent.

   | Item | Lab value |
   |---|---|
   | Raw pool: 2 nodes x 4 drives x 7.68 TB | 61.44 TB (Windows shows 55.9 TiB) |
   | Reserve: 2 drives x 7.68 TB | 15.36 TB |
   | Left for volume footprints | 46.08 TB |
   | Usable with two-way mirror (50 %) | 23.04 TB |
   | Usable with nested two-way mirror (25 %) | 11.52 TB |
   | Usable with nested mirror-accelerated parity (35-40 %) | 16.1 to 18.4 TB |

   Microsoft recommends nested resiliency for production two-server clusters, because
   it tolerates two failures at a time (for example a node restarting and a drive
   failing on the other node). The lab uses two-way mirror, which tolerates one.
   Create at least one volume per node, at most 64 TB each; for backups that use VSS
   with the Volsnap provider Microsoft gives 10 TB per volume.

2. **Memory and CPU with one node down.** When one node fails or is drained for
   patching, every VM runs on the other node. The sum of all VMs' memory must fit in
   one node's 256 GB minus what the host itself uses, and the VMs' vCPU demand must
   fit in one node's 48 vCPU. Size the cluster as if it had one node.

3. **Network.** Each node has one 100 Gbps PCI interface. IBM states that the
   bandwidth is shared by all the network interfaces on the server, so storage
   replication between the nodes, live migration, VM traffic and backup share it.
   The nodes have no RDMA: the Pensando adapter offers none, and SMB reports
   `RdmaCapable False` (`results/2026-11-27-perf-baseline/rdma-nic-check.txt`).
   Every write to a two-way mirror volume also crosses the network to the other node.

4. **Measured performance.** On the lab, the network between the zones carried about
   7.2-7.5 GB/s, and the two-way mirror volume gave 450,000 4K random-read IOPS and 4 GiB/s of
   64K sequential writes from the node that owns it, with far less from the other node
   (`results/2026-11-27-perf-baseline/README.md`). Use these as a ceiling, not a VM sizing figure.

5. **Zones.** The lab's nodes are in two zones; a write waits for the other zone.
   The ping time between the lab's zones was 1 ms. A cluster whose VMs use per-VM
   VLAN interfaces keeps both nodes in one zone (tutorial chapter 25).

Sources: [Plan volumes on Azure Local and Windows Server clusters](https://learn.microsoft.com/en-us/windows-server/storage/storage-spaces/plan-volumes)
(reserve capacity, resiliency efficiency, nested resiliency, volume count and size),
read 27 November 2026; [Networking overview for Bare Metal Servers on VPC](https://cloud.ibm.com/docs/vpc?topic=vpc-bare-metal-servers-network)
(shared bandwidth).

## Prerequisites

- `ibmcloud` CLI with the VPC and transit gateway (`tg`) plugins, logged in
- `jq`
- `bash` 5 (tested with 5.2). With the `bash` 3.2 that macOS ships, `provision.sh` writes a password that contains a single quote wrongly, and some tests fail
- An existing resource group
- Bare metal server quota in the region (`bx3d-metal-48x256`)
- An SSH public key file
- VPN or transit gateway access to the VPC, to reach the DC

## Quick Start

### 1. Provision

```bash
./provision.sh --rg poc-s2d-bm-rg --ssh-pubkey ~/.ssh/id_rsa.pub \
    --win-password '<password>' --tgw <tgw-id>

# Preview mode (reads only, creates nothing):
./provision.sh --dry-run --rg poc-s2d-bm-rg --ssh-pubkey ~/.ssh/id_rsa.pub \
    --win-password '<password>'
```

Options: `--region` (default `eu-de`), `--zones "eu-de-1 eu-de-2 eu-de-3"`
(try order), `--prefix` (default `poc-s2d-bm`), `--profile`
(default `bx3d-metal-48x256`), `--profiles "<list>"` (profiles to try in order,
for example `"bx3d-metal-48x256 bx3d-metal-64x256"`), `--tgw` (optional),
`--allowed-vlans`, `--mgmt-zone <zone|auto>`, `--mgmt-cidr`, `--witness-vsi`. The full platform is
`--tgw <id> --mgmt-zone auto --witness-vsi`; without `--mgmt-zone` the domain controller sits in
node 1's subnet. The password can also come
from the environment variable `WIN_ADMIN_PASSWORD`.

A bare metal server takes 15 to 35 minutes to start. The script waits up to 60
minutes for each one. Every resource it creates is written to
`results/<date>/ledger.jsonl`. The password is never written there.

At the end it prints the node IPs, the DC IP and the exact
`configure-and-test.ps1` command, including `-ClusterIP`.

### 2. Configure and validate

Connect to the VPN, copy `configure-and-test.ps1`, `S2DDriveGate.ps1`, `PlatformSettings.ps1`, `ClusterCredSsp.ps1` and the `hardening`
folder to the DC, and run the command that `provision.sh` printed:

```powershell
powershell -ExecutionPolicy Bypass -File configure-and-test.ps1 `
    -Node1IP <node1-ip> -Node2IP <node2-ip> `
    -AdminPassword '<password>' -ClusterIP <ip-per-node-subnet>
```

The script runs 12 phases: AD setup, domain join, feature install, cluster
creation, S2D enablement, CSV creation, test VM deployment, and HA failover
validation. Phase 11 writes a validation report. If phases 1 to 11 passed, phase 12
applies the Safe tier of `hardening/harden-host.ps1` to both nodes; `-SkipHardening`
skips it.

### 3. Teardown

```bash
./teardown.sh --ledger results/<date>/ledger.jsonl          # prints the plan
./teardown.sh --ledger results/<date>/ledger.jsonl --yes    # deletes
```

It deletes only what the ledger lists and skips anything already deleted. The
order is: VSIs and bare metal servers (stopped first), data volumes, the custom
routes of each VPC's default routing table and any custom routing tables,
reserved IPs (only after the servers, because IBM Cloud refuses to delete one
that is bound to an interface), the transit gateway connection, subnets (public
gateway detached first), public gateways, address prefixes, security groups, the
VPC and the SSH key. VLAN interface rows are removed with their bare metal
server, so they are only marked deleted. It never deletes the resource group.
Run it again after a failure: it only repeats what is left.

### 4. Rebuild on the same servers (when capacity is short)

Bare metal capacity can run out, so a rebuild can keep the two servers and
re-initialise them instead of ordering new ones. IBM Cloud then reinstalls the
image with new user data and keeps the server, its network interface and its
zone. A server cannot be moved to another subnet or VPC, so its subnet, VPC,
public gateway, security group and SSH key must stay too.

```bash
# 1. Delete everything except the servers and what they depend on
./teardown.sh --ledger results/<date>/ledger.jsonl --keep-servers          # plan
./teardown.sh --ledger results/<date>/ledger.jsonl --keep-servers --yes

# 2. Re-initialise the servers and rebuild the rest
./provision.sh --rg poc-s2d-bm-rg --ssh-pubkey ~/.ssh/id_rsa.pub \
    --win-password '<password>' --reuse-servers "<node1-name-or-id> <node2-name-or-id>"
```

`--keep-servers` deletes the DC, the cluster IPs, volumes, custom routes and
routing tables, VLAN interfaces on the servers, and subnets and gateways the
servers do not use. It keeps the transit gateway connection unless you also give
`--delete-tgw`.

`--reuse-servers` reads both servers first (it stops with an error, having
changed nothing, if one is missing, is in another resource group, or the two are
in different VPCs). For each server it stops it (hard) if running, runs
`bare-metal-server-initialization-replace` with the newest stock Datacenter
image, the SSH key and the rendered user data, starts it and waits for
`running`. It reuses the servers' VPC, subnets and security group, and the key
`<prefix>-key` if it exists; it creates the DC and the cluster IPs. The new
ledger lists the servers as `reused-bare-metal-server`, which `teardown.sh`
never deletes. To remove the servers later, run teardown on the original ledger
without `--keep-servers`.

### Tests

```bash
./tests/test-provision.sh
```

Runs both scripts against a fake `ibmcloud` (`tests/fake-ibmcloud/`). It never
calls IBM Cloud.

## Files

| File | Language | Purpose |
|------|----------|---------|
| `provision.sh` | Bash | VPC, two security groups, key, two nodes with zone fallback, VLAN allow list and IP spoofing, management subnet, DC and witness VSIs, cluster IPs and their routes, optional transit gateway; writes the ledger |
| `terraform/` | Terraform | The same platform as `provision.sh` for the IBM provider, for a workstation or Schematics; see `terraform/README.md` |
| `userdata.ps1.tmpl` | PowerShell | User-data template (admin password, RDP, WinRM, SSH). `provision.sh` fills in the password and public key at run time |
| `teardown.sh` | Bash | Delete resources from the ledger, in dependency order (servers are stopped first) |
| `configure-and-test.ps1` | PowerShell | AD, cluster, S2D, test VMs, HA validation |
| `S2DDriveGate.ps1` | PowerShell | Drive checks used by `configure-and-test.ps1` |
| `PlatformSettings.ps1` | PowerShell | Witness access, volume resiliency, switch and jumbo task scripts used by `configure-and-test.ps1` |
| `console-capture.sh` | Bash + Python | Capture serial console text or VNC screenshot from a BM server for boot troubleshooting |
| `ClusterCredSsp.ps1` | PowerShell | The hosts CredSSP may delegate to (the nodes only, never a wildcard), used by `configure-and-test.ps1` |
| `tests/` | Bash, PowerShell | `test-provision.sh` with a fake `ibmcloud`; `S2DDriveGate.Tests.ps1`, `PlatformSettings.Tests.ps1`, `ClusterCredSsp.Tests.ps1` |
| `results/` | Text | Evidence and ledgers from runs |
| `BM-TEST-JOURNAL.md` | Markdown | Full test history |
| `archive/` | Mixed | Custom-image builders and VMD investigation, kept for history |
| `README.md` | Markdown | This file |

## Naming Convention

All resources use prefix `poc-s2d-bm`: `poc-s2d-bm-vpc`, `poc-s2d-bm-sg`,
`poc-s2d-bm-key`, `poc-s2d-bm-node-01`, `poc-s2d-bm-node-02`, `poc-s2d-bm-dc-01`,
and per zone `poc-s2d-bm-prefix-<zone>`, `poc-s2d-bm-pgw-<zone>`,
`poc-s2d-bm-subnet-<zone>`.

## Known Considerations

- **Cost**: `bx3d-metal-48x256` is significantly more expensive than VSIs.
  No suspend billing: bare metal is billed continuously while provisioned.
- **Capacity**: eu-de-1 and eu-de-2 both had no capacity on 26 Nov 2026. Expect
  the zone fallback to run.
- **Bare metal image**: the `full-datacenter` stock image is for bare metal only.
  It cannot be used for VSIs, which is why the DC uses the Standard image.
- **Network drivers**: Bare metal uses a Pensando DSC (SmartNIC) with PCI device
  `1dd8:1002`, a native ionic Ethernet controller (not VirtIO). The stock image
  already has the driver.
- **Drive claim**: after S2D is enabled the nodes need one reboot before the
  drives are claimed. `configure-and-test.ps1` does this (Phase 7); that scripted
  path has not yet run end to end.

## Console Troubleshooting

Use `console-capture.sh` to capture serial console output or a VNC screenshot
from a bare metal server — useful for diagnosing boot failures before the OS is
reachable over the network.

```bash
# Serial console text (15 seconds of output)
./console-capture.sh <server-name-or-id>
./console-capture.sh poc-s2d-bm-node-01 --seconds 30

# VNC screenshot
./console-capture.sh <server-name-or-id> --vnc
./console-capture.sh poc-s2d-bm-node-01 --vnc --output boot-screen.png
```

Requires: `pip install websockets vncdotool`
