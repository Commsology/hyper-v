# Terraform for the VPC layer of the Hyper-V lab

This folder builds the platform of `../provision.sh` with the `IBM-Cloud/ibm` provider, on a workstation or in IBM Cloud Schematics.

It creates the VPC, two security groups, the SSH key, the subnets, two bare metal nodes, the domain controller VSI, an optional witness VSI, the cluster IPs with their routes, and an optional transit gateway connection.

Differences from `provision.sh`: the zones of the two nodes are inputs (`node_zones`), so there is no capacity fallback; a zone with no capacity makes the apply fail and you change `node_zones`. There is no ledger; the Terraform state is the record, and `terraform destroy` removes the resources.

## What it creates

| Resource | Name | Count |
|---|---|---|
| VPC, manual address prefix management | `<prefix>-vpc` | 1 |
| Security groups, each with one inbound rule from `10.0.0.0/8` and one outbound rule to `0.0.0.0/0` | `<prefix>-sg`, `<prefix>-vm-sg` | 2 groups, 4 rules |
| SSH key | `<prefix>-key` | 1 |
| Address prefix, public gateway and subnet per node zone (`10.10.N.0/24`, N is the zone number minus 1) | `<prefix>-prefix-<zone>`, `<prefix>-pgw-<zone>`, `<prefix>-subnet-<zone>` | 1 each per distinct node zone |
| Bare metal nodes (stock Datacenter image, user data, metadata service, host security group, allowed VLANs, IP spoofing) | `<prefix>-node-01`, `-02` | 2 |
| Domain controller VSI (stock Standard image) | `<prefix>-dc-01` | 1 |
| Reserved cluster IP `10.10.N.50` per node zone | `<prefix>-cluster-ip-N` | 1 per distinct node zone |
| `/32` route per cluster IP in every zone of the default routing table | `<prefix>-cip-N-<zone>` | node zones x `zones` |
| Management address prefix, public gateway, subnet (with `mgmt_zone`) | `<prefix>-prefix-mgmt`, `<prefix>-pgw-mgmt-<zone>`, `<prefix>-subnet-mgmt` | 1 each |
| Witness VSI (with `witness_vsi`) | `<prefix>-witness-01` | 1 |
| Transit gateway ingress routing table, one ingress route per cluster IP, and the gateway connection (with `tgw_id`) | `<prefix>-tgw-ingress`, `<prefix>-cip-N`, `<prefix>-vpc` | 1, 1 per cluster IP, 1 |

The default two-node plan holds 25 resources. With `mgmt_zone = "auto"`, `witness_vsi = true` and a transit gateway it holds 33.

A management subnet in a zone that already holds a node reuses that zone's public gateway, because a zone takes one public gateway.

## Variables

| Variable | Default | Meaning |
|---|---|---|
| `prefix` | `poc-s2d-bm` | Name prefix of every resource |
| `region` | `eu-de` | Region |
| `resource_group` | `poc-s2d-bm-rg` | Existing resource group |
| `zones` | `["eu-de-1","eu-de-2","eu-de-3"]` | Zones that get the cluster IP routes |
| `node_zones` | `["eu-de-1","eu-de-2"]` | Zone of node 1 and node 2 |
| `node_profile` | `bx3d-metal-48x256` | Bare metal profile |
| `dc_profile`, `witness_profile` | `bx2-4x16`, `bx2-2x8` | VSI profiles |
| `win_admin_password` | none, sensitive | Administrator password written by the user data |
| `ssh_public_key` | none | Contents of the public key (RSA or ed25519) |
| `allowed_vlans` | `[100,201,202]` | VLANs allowed on the nodes' PCI interfaces |
| `mgmt_zone` | `""` | Empty, `auto` or a zone name |
| `mgmt_cidr` | `10.10.20.0/24` | Management subnet CIDR |
| `witness_vsi` | `false` | Create the witness VSI |
| `tgw_id` | `""` | Transit gateway ID |
| `node_image_id`, `dc_image_id` | `null` | Image IDs; when null the newest available image named `ibm-windows-server-2025-full-datacenter-amd64-*` and `...-full-standard-amd64-*` is used |

## Run it on a workstation

```bash
export IBMCLOUD_API_KEY=<API key>
export TF_VAR_win_admin_password='<password>'
export TF_VAR_ssh_public_key="$(cat ~/.ssh/id_rsa.pub)"
cd hyper-v-s2d-bm-poc/terraform
terraform init
terraform plan
terraform apply
```

Remove everything with `terraform destroy`.

## Run it in Schematics

1. Create a workspace from this repository with the folder `hyper-v-s2d-bm-poc/terraform`. Schematics clones the whole repository, so the template `../userdata.ps1.tmpl` is available.
2. Set the variables from the table. Mark `win_admin_password` as sensitive.
3. Generate the plan, then apply it.

## Checks

```bash
./tests/run.sh
```

This runs `terraform fmt -check`, `terraform validate` and `terraform test`. The test plans the configuration against a mocked provider and fixes the resource counts, names, rules and routes described in the section What it creates. It needs no credentials.

## What was tested

- `terraform validate` and `terraform test` pass.
- `terraform plan` against the live account in `eu-de` with the prefix `tf-plan`: 25 to add, 0 to change, 0 to destroy for the default plan; 33 to add for the full plan. No resource of the lab (`poc-s2d-bm-*`) is in either plan.
- `terraform apply` of the network only (VPC, address prefixes, public gateways, subnets, security groups with rules, SSH key; 14 resources) with the prefix `tf-test`, checked with `ibmcloud is` commands, then `terraform destroy` from the same state. The VPC `tf-test-vpc` no longer exists afterwards.
- **Not applied:** the bare metal nodes, the VSIs, the cluster IP reservations, the routes and the transit gateway connection were validated by plan only. Bare metal capacity is scarce and billed continuously, so no server was ordered. The node primary IP is read back with a data source after the servers exist; that read has not run against a real server.
- The run output is in `tutorials/evidence/runs/terraform-plan-and-apply-2026-11-30.txt`.
