# Performance baseline of the two-zone S2D lab, 27 November 2026

Cluster S2D-BM-CLUSTER: two `bx3d-metal-48x256` nodes, node 1 in eu-de-2 and node 2 in eu-de-3, Windows
Server 2025 Datacenter, one 100 Gbps Pensando PCI interface each, host virtual adapter at MTU 9000, four
RSS queues on the physical adapter. Volume `S2D-CSV`: two-way mirror, CSVFS_ReFS, owned by node 1.
Tools: Microsoft DiskSpd 2.3 and NTttcp 5.40 from Microsoft's GitHub releases (both Microsoft-signed),
removed afterwards. Raw output: `rdma-nic-check.txt`, `ntttcp-runs.txt`, `diskspd-runs.txt`.

## Network, node 1 to node 2 across zones (NTttcp, 16 threads)

| Run (UTC) | Length | Throughput | Average frame | Sender CPU | Retransmits |
|---|---|---|---|---|---|
| 08:29 | 60 s | 7,539 MB/s (about 60 Gbit/s) | 8,941 bytes | 11.6 % | 70,026 |
| 08:38 (host settings baseline) | 30 s | 7,314 MB/s | 8,906 bytes | 11.3 % | 22,772 |
| 09:04 (after the settings tests) | 30 s | 7,172 MB/s | 8,916 bytes | 12.0 % | 35,109 |

Caption: Network throughput between the zones.

Ping between the nodes: 1 ms average. No RDMA: `Get-NetAdapterRdma` lists no physical adapter, and SMB
reports every interface as `RdmaCapable False`.

## Storage (DiskSpd, 60 s, 10 s warm-up, caching off, 50 GB file on S2D-CSV)

| Test | From | IOPS | MB/s | Average latency | 99th percentile | CPU |
|---|---|---|---|---|---|---|
| 4K random read, 8 threads x 32 | node 1 (owner) | 450,384 | 1,759 | 0.035 ms | 0.049 ms | 17 % |
| 4K random 70/30 read/write, 8 x 32 | node 1 (owner) | 301,148 | 1,176 | read 0.063 ms, write 0.588 ms | read 0.144 ms, write 0.836 ms | 21 % |
| 64K sequential read, 4 x 16 | node 1 (owner) | 196,239 | 12,265 | 0.138 ms | 0.217 ms | 9 % |
| 64K sequential write, 4 x 16 | node 1 (owner) | 65,130 | 4,071 | 0.748 ms | 1.858 ms | 13 % |
| 4K random 70/30 read/write, 8 x 32 | node 2 (not owner) | 182,908 | 714 | read 1.184 ms, write 1.884 ms | read 2.387 ms, write 3.606 ms | 19 % |

Caption: Storage results. MB/s is DiskSpd's MiB/s.

Reads on the owner come from its local copy; every write also goes to the copy on the other node, in
the other zone. From node 2, which does not own the volume, the same mixed test gave 39 percent fewer IOPS
and about six times the latency: ReFS cluster shared volumes send I/O from a non-owner node through the
owner over the network.

## Limits of this baseline

- One run per test, on one volume, at one time of day. A Veeam test session used the lab at the same
  time (its VMs were on an SMB share and on node 1).
- The nodes are in two zones; a cluster in one zone would see shorter write latency.
- Synthetic load only; no VM workload was measured.
