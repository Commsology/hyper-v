# Create the VPC network for Hyper-V across zones

<!-- evidence: executed -->

Create a VPC with a subnet in each of the three eu-de zones, a security group, public gateways, reserved cluster IPs and a transit gateway connection.

Chapter 11 of the series.

By the end of this chapter you will have:

- created the `poc-s2d-bm-vpc` VPC with manual address prefixes;
- created one address prefix, one public gateway and one subnet in each of `eu-de-1`, `eu-de-2` and `eu-de-3`;
- created a security group that allows traffic from `10.0.0.0/8`;
- connected the VPC to your transit gateway;
- reserved the cluster addresses `10.10.1.50` and `10.10.2.50`.

This chapter does not order servers. Chapter 12 does.

The [Terraform configuration](https://github.com/commsology/hyper-v/tree/main/hyper-v-s2d-bm-poc/terraform) builds the same VPC, security groups, subnets and cluster IPs from variables, locally or in IBM Cloud Schematics.
<!-- ev: terraform -->

![The VPC poc-s2d-bm-vpc holds one address prefix, one subnet and one public gateway in each of eu-de-1, eu-de-2 and eu-de-3, a reserved cluster IP in eu-de-2 and eu-de-3, one security group, and a connection to tgw-de.](images/11/vpc-network.drawio.svg)

The diagram shows the VPC that this chapter creates. Callout 1 is the VPC with manual address prefix management (step 1). Callout 2 is the address prefix in each zone (step 2). Callout 3 is the public gateway of each zone (step 3). Callout 4 is the subnet of each zone, `10.10.0.0/24`, `10.10.1.0/24` and `10.10.2.0/24` (step 4). Callout 5 is the security group `poc-s2d-bm-sg` (step 5). Callout 6 is the connection to the transit gateway `tgw-de` (step 6). Callout 7 is the reserved cluster addresses `10.10.1.50` and `10.10.2.50` (step 7). The dashed boxes are the servers that chapters 12 and 13 create. [Download the editable diagram](images/11/vpc-network.drawio.svg).
<!-- ev: diagram -->

## Before you begin

- Chapter 10 is done. The `IBMCLOUD_HOME` folder and the `poc-s2d-bm-rg` resource group exist, and the shell variables `RG` (the resource group ID) and `TGW_ID` (the transit gateway ID) are still set. Run all steps in the same shell.
- The `jq` command is installed.

## Terms used in this tutorial

- **Address prefix:** an IP range, in CIDR form, that a VPC owns in one zone. A subnet's range must lie inside one address prefix of its zone.
- **Manual address prefix management:** the VPC setting under which IBM creates no default address prefixes. You add them yourself.
- **Subnet:** a range of IP addresses inside one zone of a VPC. Servers get their private address from a subnet.
- **Public gateway:** a VPC resource that lets the servers of the subnets attached to it connect to the internet.
- **Security group:** a set of stateful rules that allow traffic to and from the servers it is attached to.
- **Reserved IP:** an address in a subnet that you set aside, so that no server receives it.

## Why the lab uses one subnet per zone

A subnet belongs to one zone. Chapter 12 shows that bare metal capacity differs by zone, so the lab creates a subnet in every zone and orders servers wherever capacity exists. The lab's two nodes ended up in `eu-de-2` and `eu-de-3`. The address plan gives each zone its own `/24`:

| Zone | Address prefix and subnet | Used for |
|---|---|---|
| `eu-de-1` | `10.10.0.0/24` | No server in the lab |
| `eu-de-2` | `10.10.1.0/24` | Node 1, the domain controller |
| `eu-de-3` | `10.10.2.0/24` | Node 2 |

Caption: Address plan of the lab.

The VPC uses manual address prefix management because it joins a transit gateway. IBM's addressing guide says:

> When you create VPC instances that you intend to interconnect by using IBM Cloud Transit Gateway, avoid selecting **Default address prefixes**. Create your VPC instances with nonoverlapping prefixes for successful connectivity.

## Step 1: Create the VPC

Create the VPC in the `poc-s2d-bm-rg` resource group with manual address prefix management. Store the ID in a variable.

```sh
VPC=$(ibmcloud is vpc-create poc-s2d-bm-vpc --address-prefix-management manual \
  --resource-group-id $RG --output json | jq -r .id)
ibmcloud is vpc $VPC
```

```text
Getting vpc poc-s2d-bm-vpc under account <redacted> as user <redacted>...

ID                                             <vpc-id>
Name                                           poc-s2d-bm-vpc
CRN                                            crn:v1:bluemix:public:is:eu-de:a/<redacted>::vpc:<vpc-id>
Status                                         available
Classic access                                 false
Created                                        2026-11-26T07:26:10+00:00
Resource group                                 ID                                 Name
                                               <resource-group-id>                poc-s2d-bm-rg

Default network ACL                            ID                                          Name
                                               <acl-id>                                    <generated-name>

Default security group                         ID                                          Name
                                               <sg-id>                                     <generated-name>

Default routing table                          ID                                          Name
                                               <routing-table-id>                          <generated-name>
```
<!-- ev: vpc -->

The output shows `Status available`. IBM generates the names of the three default resources. The listing continues with the service endpoint addresses and the DNS settings, which this series does not change.

## Step 2: Create one address prefix per zone

With manual prefix management the VPC has no address prefixes, so create one for each zone.

```sh
ibmcloud is vpc-address-prefix-create poc-s2d-bm-prefix   $VPC eu-de-1 10.10.0.0/24
ibmcloud is vpc-address-prefix-create poc-s2d-bm-prefix-2 $VPC eu-de-2 10.10.1.0/24
ibmcloud is vpc-address-prefix-create poc-s2d-bm-prefix-3 $VPC eu-de-3 10.10.2.0/24
ibmcloud is vpc-address-prefixes $VPC
```

```text
Listing address prefixes of vpc poc-s2d-bm-vpc under account <redacted> as user <redacted>...
ID                Name                  CIDR block     Zone      Has subnets   Is default   Created
<prefix-id>       poc-s2d-bm-prefix     10.10.0.0/24   eu-de-1   true          false        2026-11-26T07:26:17+00:00
<prefix-id>       poc-s2d-bm-prefix-2   10.10.1.0/24   eu-de-2   true          false        2026-11-26T07:27:46+00:00
<prefix-id>       poc-s2d-bm-prefix-3   10.10.2.0/24   eu-de-3   true          false        2026-11-26T08:21:54+00:00
```
<!-- ev: prefixes -->

The output lists three prefixes, one per zone, and `Is default` is `false` for each. The `Has subnets` column shows `true` after step 4. The VPC page in the console lists the same prefixes under **Address prefixes**, with the zone of each. Look at the `IP range` and `Location` columns. The two extra ranges, `10.10.11.0/24` and `10.10.12.0/24`, are the provider network prefixes of chapter 26.

![The overview of the VPC poc-s2d-bm-vpc in the IBM Cloud console. The Address prefixes list shows 10.10.0.0/24 in eu-de-1, 10.10.1.0/24 and 10.10.11.0/24 in eu-de-2, and 10.10.2.0/24 and 10.10.12.0/24 in eu-de-3. The Routing tables list shows poc-s2d-bm-tgw-ingress with 4 routes and the default table with 12 routes and 5 attached subnets.](images/11/console-vpc-prefixes-routing-tables.png)

The same panel lists the routing tables. Chapter 16 creates their routes.

## Step 3: Create a public gateway in each zone

A public gateway serves one zone. IBM's page says: "A public gateway enables a subnet and all its attached virtual server instances to connect to the internet. By default, subnets do not have access to the public internet." Create one per zone.

```sh
PGW1=$(ibmcloud is public-gateway-create poc-s2d-bm-pgw   $VPC eu-de-1 --resource-group-id $RG --output json | jq -r .id)
PGW2=$(ibmcloud is public-gateway-create poc-s2d-bm-pgw-2 $VPC eu-de-2 --resource-group-id $RG --output json | jq -r .id)
PGW3=$(ibmcloud is public-gateway-create poc-s2d-bm-pgw-3 $VPC eu-de-3 --resource-group-id $RG --output json | jq -r .id)
ibmcloud is public-gateways --resource-group-name poc-s2d-bm-rg
```

```text
Listing public gateways in resource group poc-s2d-bm-rg and region eu-de under account <redacted> as user <redacted>...
ID             Name               Status      Floating IP     VPC              Zone      Resource group
<pgw-id>       poc-s2d-bm-pgw     available   <floating-ip>   poc-s2d-bm-vpc   eu-de-1   poc-s2d-bm-rg
<pgw-id>       poc-s2d-bm-pgw-2   available   <floating-ip>   poc-s2d-bm-vpc   eu-de-2   poc-s2d-bm-rg
<pgw-id>       poc-s2d-bm-pgw-3   available   <floating-ip>   poc-s2d-bm-vpc   eu-de-3   poc-s2d-bm-rg
```
<!-- ev: pgw -->

The output lists three gateways with `Status available`. Each gateway holds one floating IP address that IBM assigns.

## Step 4: Create a subnet in each zone

Create each subnet with the CIDR of its zone's prefix and attach the zone's public gateway.

```sh
SN1=$(ibmcloud is subnet-create poc-s2d-bm-subnet   $VPC --ipv4-cidr-block 10.10.0.0/24 --zone eu-de-1 --pgw $PGW1 --resource-group-id $RG --output json | jq -r .id)
SN2=$(ibmcloud is subnet-create poc-s2d-bm-subnet-2 $VPC --ipv4-cidr-block 10.10.1.0/24 --zone eu-de-2 --pgw $PGW2 --resource-group-id $RG --output json | jq -r .id)
SN3=$(ibmcloud is subnet-create poc-s2d-bm-subnet-3 $VPC --ipv4-cidr-block 10.10.2.0/24 --zone eu-de-3 --pgw $PGW3 --resource-group-id $RG --output json | jq -r .id)
ibmcloud is subnets --resource-group-name poc-s2d-bm-rg
```

```text
Listing subnets in resource group poc-s2d-bm-rg and region eu-de under account <redacted> as user <redacted>...
ID          Name                  Status      Subnet CIDR    Addresses   ACL               Public Gateway     VPC              Zone      Resource group
<subnet-id> poc-s2d-bm-subnet     available   10.10.0.0/24   251/256     <generated-name>  poc-s2d-bm-pgw     poc-s2d-bm-vpc   eu-de-1   poc-s2d-bm-rg
<subnet-id> poc-s2d-bm-subnet-2   available   10.10.1.0/24   248/256     <generated-name>  poc-s2d-bm-pgw-2   poc-s2d-bm-vpc   eu-de-2   poc-s2d-bm-rg
<subnet-id> poc-s2d-bm-subnet-3   available   10.10.2.0/24   249/256     <generated-name>  poc-s2d-bm-pgw-3   poc-s2d-bm-vpc   eu-de-3   poc-s2d-bm-rg
```
<!-- ev: subnets -->

The output lists three subnets with `Status available`. The empty `eu-de-1` subnet shows `251/256` addresses. The other two subnets show smaller counts in this listing, because it was taken after the servers existed and each server holds an address. The **Subnets** page of the console lists them too. Look at the `Location` and `IP range` columns, one row per zone.

![The Subnets list of the IBM Cloud console, filtered by poc-s2d-bm: poc-s2d-bm-subnet 10.10.0.0/24 in eu-de-1, poc-s2d-bm-subnet-2 10.10.1.0/24 in eu-de-2, poc-s2d-bm-subnet-3 10.10.2.0/24 in eu-de-3, and the provider subnets poc-s2d-bm-pa-2 and poc-s2d-bm-pa-3, all Available in the resource group poc-s2d-bm-rg.](images/11/console-subnets.png)

## Step 5: Create the security group and its rules

Create one security group for the nodes and the domain controller. The first rule allows all inbound traffic from `10.0.0.0/8`, which covers the VPC, the VPN clients and other private networks. The second allows all outbound traffic.

```sh
SG=$(ibmcloud is security-group-create poc-s2d-bm-sg $VPC --resource-group-id $RG --output json | jq -r .id)
ibmcloud is security-group-rule-add $SG inbound all --remote 10.0.0.0/8
ibmcloud is security-group-rule-add $SG outbound all
ibmcloud is security-group-rules $SG
```

```text
Listing rules of security group poc-s2d-bm-sg under account <redacted> as user <redacted>...
ID          Direction   IP version   Remote       Protocol       Local       Name
<rule-id>   inbound     ipv4         10.0.0.0/8   icmp_tcp_udp   0.0.0.0/0   <generated-name>
<rule-id>   outbound    ipv4         0.0.0.0/0    icmp_tcp_udp   0.0.0.0/0   <generated-name>
```
<!-- ev: sg -->

The output lists two rules with protocol `icmp_tcp_udp`. One rule for the whole `10.0.0.0/8` range covers VPN clients, whose source address varies. The lab used it instead of per-port rules. In the console, open **Security groups**, then `poc-s2d-bm-sg`, then the **Rules** tab. Look at the `Source` column of the inbound rule and the `Destination` column of the outbound rule.

![The Rules tab of the security group poc-s2d-bm-sg in the IBM Cloud console: one inbound rule, protocol ICMP-TCP-UDP, source type CIDR block, source 10.0.0.0/8; one outbound rule, protocol ICMP-TCP-UDP, source type Any, destination 0.0.0.0/0.](images/11/console-host-sg-rules.png)

## Step 6: Connect the VPC to the transit gateway

Create a transit gateway connection for the VPC. The command asks `Continue [y/N]?`, so the line pipes `y` into it.

```sh
CRN=$(ibmcloud is vpc $VPC --output json | jq -r .crn)
echo y | ibmcloud tg connection-create $TGW_ID --name poc-s2d-bm-vpc \
  --network-type vpc --network-id "$CRN"
ibmcloud tg connections $TGW_ID --output json | jq -r '.[] | select(.name=="poc-s2d-bm-vpc") | [.name,.network_type,.status] | @tsv'
```

```text
poc-s2d-bm-vpc	vpc	attached
```
<!-- ev: tgw -->

The output shows the connection `poc-s2d-bm-vpc` with the status `attached`. Your VPN clients now reach `10.10.0.0/16` through the transit gateway.

## Step 7: Reserve the cluster IP addresses

A Windows cluster across two subnets needs one IP address in each subnet. Reserve `10.10.1.50` in the `eu-de-2` subnet and `10.10.2.50` in the `eu-de-3` subnet, so that no server takes them first. Chapter 14 gives these addresses to the cluster.

```sh
ibmcloud is subnet-reserved-ip-create $SN2 --address 10.10.1.50 --name s2d-cluster-ip-1
ibmcloud is subnet-reserved-ip-create $SN3 --address 10.10.2.50 --name s2d-cluster-ip-2
ibmcloud is subnet-reserved-ips $SN3
```

```text
Listing reserved IPs of subnet poc-s2d-bm-subnet-3 under account <redacted> as user <redacted>...
ID          Name                              Address       Auto delete   Owner      Target          Target type
<id>        ibm-network-address               10.10.2.0     false         provider   -               -
<id>        ibm-default-gateway               10.10.2.1     false         provider   -               -
<id>        ibm-dns-address                   10.10.2.2     false         provider   -               -
<id>        ibm-reserved-address              10.10.2.3     false         provider   -               -
<id>        <generated-name>                  10.10.2.4     true          user       <nic-id>        network_interface
<id>        s2d-cluster-ip-2                  10.10.2.50    false         user       -               -
<id>        ibm-broadcast-address             10.10.2.255   false         provider   -               -
```
<!-- ev: reserved-ips -->

The output lists `s2d-cluster-ip-2` at `10.10.2.50` with `Owner user` and no target. The row at `10.10.2.4` is node 2, which exists after chapter 12.

## If it fails

- **`ibmcloud is subnet-reserved-ip-create` prints `No resource found with ID or name`:** the first argument was not a subnet ID. The run passed a string that held the ID and the address together. Pass only the subnet ID, and give the address with `--address`.
- **A subnet create command is refused:** the subnet's CIDR must lie inside an address prefix of the same zone. Check the output of `ibmcloud is vpc-address-prefixes $VPC`.

## Next steps

The teardown chapter of the series removes this network. It is not yet published.

Next: [Order bare metal nodes with the Windows Datacenter image](12-order-bare-metal-nodes-with-windows-datacenter.md).

## Where these come from

- IBM Cloud Docs: [VPC addressing plan design](https://cloud.ibm.com/docs/vpc?topic=vpc-vpc-addressing-plan-design).
- IBM Cloud Docs: [About public gateways](https://cloud.ibm.com/docs/vpc?topic=vpc-about-public-gateways).
