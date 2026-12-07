# Why can't a Hyper-V VM reach the VPC after a move?

<!-- evidence: executed -->

A VM on a per-VM VLAN interface shows a 169.254 address and cannot reach the VPC after it moves to another node. This page gives the cause and fix.

![Two zones. In zone eu-de-2, node 1 holds the VLAN interface poc-s2d-bm-vm-02-nic with the address 10.10.1.20. In zone eu-de-3, node 3 runs the VM poc-s2d-bm-vm-02 after a live migration, and the VM shows 169.254.14.93 and not 10.10.1.20.](images/ts/troubleshoot-vm-cannot-reach-the-vpc.drawio.svg)

The diagram shows why the address is lost. Callout 1 is node 1 in `eu-de-2`, the node that holds the VLAN interface. Callout 2 is the VLAN interface `poc-s2d-bm-vm-02-nic`, which holds `10.10.1.20`. Callout 3 is node 3 in `eu-de-3`, where the VM runs after the move. Callout 4 is the VM, which shows `169.254.14.93` because the interface belongs to node 1 and its zone. [Download the editable diagram](images/ts/troubleshoot-vm-cannot-reach-the-vpc.drawio.svg).

## Terms used in this page

- **VLAN interface:** a virtual network interface that IBM Cloud VPC ties to one bare metal server and one zone.
- **Per-VM VLAN interface:** a VLAN interface that gives one VM its own VPC address.
- **Automatic private address (169.254.x.x):** the address Windows assigns to an adapter when it gets no address from the network.
- **Live migration:** moving a running VM from one node to another without stopping it.
- **Zone:** an independent data centre of an IBM Cloud region, such as `eu-de-2`.

## What's happening

The VM's network adapter reports an automatic private address instead of the address of its VPC VLAN interface:

```powershell
(Get-VMNetworkAdapter -VMName poc-s2d-bm-vm-02 -ComputerName POC-S2D-BM-N3).IPAddresses
```

The output on the lab cluster showed `169.254.14.93` and an IPv6 link-local address, and no `10.10.1.20`. A ping to `10.10.1.20` from node 1 returned `False`. <!-- ev: symptom -->

## Why it's happening

A VPC VLAN interface belongs to one bare metal server and one zone ([Networking overview for Bare Metal Servers on VPC](https://cloud.ibm.com/docs/vpc?topic=vpc-bare-metal-servers-network)). The interface `poc-s2d-bm-vm-02-nic` for this VM is on node 1, `poc-s2d-bm-spike-02` in `eu-de-2`, and the VM was running on node 3 in `eu-de-3`. `ibmcloud is bare-metal-server-network-interfaces <server>` lists the interfaces of a server with their VLAN, MAC address and address. A VM on a node in another zone gets no address from the interface (`HV-VMN-REQD-002`). <!-- ev: cause -->

## How to fix it

1. Find the node that holds the VLAN interface: compare the VM adapter's MAC address with the MAC addresses in `ibmcloud is bare-metal-server-network-interfaces` for each node.
2. Move the VM to that node with live migration:

   ```powershell
   Move-ClusterVirtualMachineRole -Name poc-s2d-bm-vm-02 -Node POC-S2D-BM-SPIK -MigrationType Live
   ```

3. Disconnect and reconnect the VM's network adapter so that the guest asks for an address again:

   ```powershell
   Disconnect-VMNetworkAdapter -VMName poc-s2d-bm-vm-02 -ComputerName POC-S2D-BM-SPIK
   Connect-VMNetworkAdapter -VMName poc-s2d-bm-vm-02 -ComputerName POC-S2D-BM-SPIK -SwitchName vSwitch-External
   ```

4. Read the addresses again. The output shows `10.10.1.20`, and a ping to it returns `True`.

On the lab cluster the VM had no VPC address for 7 minutes after the move, and had `10.10.1.20` 10 seconds after the adapter was reconnected. <!-- ev: fix --> The VLAN ID and the switch of the adapter were unchanged by the reconnect. After the move, `poc-s2d-bm-vm-02` stays on node 1; the cluster's node fairness can move it again (`HV-CMP-REQD-008`).

## Next steps

- Read [Connect a Hyper-V VM to the VPC with a VLAN interface](25-connect-a-hyper-v-vm-to-the-vpc-with-a-vlan-interface.md) for the pattern and its limit.
- Read [Connect Hyper-V VMs across zones with an SDN network](27-connect-hyper-v-vms-across-zones-with-sdn.md) for VMs that must keep their address across zones.

## Where these come from

- [Networking overview for Bare Metal Servers on VPC](https://cloud.ibm.com/docs/vpc?topic=vpc-bare-metal-servers-network), IBM Cloud.
- The lab's own run of the move and the reconnect, recorded in the evidence file of this page.
