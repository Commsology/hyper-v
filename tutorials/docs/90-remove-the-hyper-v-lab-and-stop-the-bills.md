# Remove the Hyper-V lab and stop the bare metal bills


Delete every resource of the Hyper-V lab in dependency order, from the servers to the resource group, then check that nothing in the lab is left to bill.

This is the last chapter of the series. By the end you will have:

- deleted both bare metal nodes and the domain controller VSI, which stops the lab's server billing;
- deleted what the later chapters added, using the table in "What the later chapters add": the third node, the witness VSI, the logging and monitoring services, and the disaster recovery host in `eu-es` with its network;
- deleted the cluster IP reservations, the transit gateway connection, the subnets, the public gateways, the address prefixes, the security group and the VPC;
- deleted the SSH key and the resource group `poc-s2d-bm-rg`;
- checked that no lab resource is left.

The transit gateway `tgw-de` and the client-to-site VPN server stay. They existed before the lab, and other networks can use them.

Deleting a bare metal server permanently removes its data. The VMs, the cluster, the Storage Spaces Direct pool and the domain go with the servers, and none of them can be recovered.

![Seven resource types in the order that the chapter deletes them: cluster IP reservations, servers, the transit gateway connection, subnets, public gateways and prefixes, security group and VPC, then the SSH key and resource group.](images/90/teardown-order.drawio.svg)

The diagram shows the deletion order from left to right; the numbers are the steps of this chapter. Step 2 deletes the cluster IP reservations. Step 3 stops and deletes the servers, which stops the server billing. Step 4 deletes the transit gateway connection. Step 5 deletes the subnets. Step 6 deletes the public gateways and the address prefixes. Step 7 deletes the security group and the VPC. Step 8 deletes the SSH key and the resource group. The transit gateway `tgw-de` and the VPN server stay. [Download the editable diagram](images/90/teardown-order.drawio.svg).

## Before you begin

- You have finished the chapters you want to run. Nothing in this chapter can be undone.
- Your shell is logged in to `eu-de` with the CLI home folder from chapter 10, and has the VPC and Transit Gateway plug-ins. `TGW_ID` holds the ID of the transit gateway from chapter 10 step 6.
- Every command runs on your workstation. No command runs on a Windows server.

## Terms used in this tutorial

- **Dependency order:** the order in which resources can be deleted. A resource that another resource uses can be deleted only after that other resource is gone. For example, a subnet cannot be deleted while a server is in it.
- **Reserved IP:** an address in a subnet that is held for one use. Chapter 11 reserved one address per node subnet for the cluster.
- **Transit gateway connection:** the link between one VPC and a transit gateway. Deleting the connection leaves the gateway in place.
- **Ledger:** the file `ledger.jsonl` that `provision.sh` writes, with one line per resource it created. `teardown.sh` reads it.

## Delete the lab with the teardown script

`provision.sh` and `teardown.sh` are in the folder `hyper-v-s2d-bm-poc` of the source files of this series. If you built the lab with `provision.sh` instead of chapters 10 to 16, `teardown.sh` deletes what the ledger lists, in the same order as steps 2 to 8 of this chapter, and stops each server before deleting it. Without `--yes` it prints its plan and deletes nothing. The ledger of the current `provision.sh` also lists the VM security group, the cluster IP routes and the transit gateway ingress table, the management subnet and the witness VSI, and the script deletes them in dependency order. The script also handles the resources of the three-node lab: the third node, the witness VSI, the disaster recovery (DR) host and its network in the region `eu-es`, and the transit gateway connection of the DR VPC. A resource in another region is deleted in a second pass. The script sets the CLI's target to that region, deletes that region's resources in the same order, and sets the target back to the first region at the end. A ledger row names its region with `region` or with a `zone`; a VLAN interface follows its server. Run it from the folder `hyper-v-s2d-bm-poc`, with the ledger of your run:

```sh
./teardown.sh --ledger results/<date>/ledger.jsonl
```

```text
==> Plan (from results/2026-11-26-dc-spike/ledger.jsonl)
  delete instance poc-s2d-bm-witness-01 (<id>)
  delete instance poc-s2d-bm-vmm (<id>)
  delete instance poc-s2d-bm-fs (<id>)
  delete instance s2d-bm-dc (<id>)
  delete bare-metal-server poc-s2d-bm-node-03b (<id>)
  delete bare-metal-server poc-s2d-bm-replica (<id>)
  delete bare-metal-server s2d-bm-n2 (<id>)
  delete bare-metal-server poc-s2d-bm-spike-02 (<id>)
  mark deleted bm-vlan-interface hv-vmm-01-nic (<id>), removed with its server
  ...
  delete volume poc-s2d-bm-vmm-boot (<id>)
  ...
  delete custom routes of the default routing table in vpc poc-s2d-bm-vpc (<id>)
  delete routing-table poc-s2d-bm-tgw-ingress (<id>)
  delete reserved-ip poc-s2d-bm-nc-rest-2 (<id>)
  ...
  delete tg-connection poc-s2d-bm-vpc (<id>)
  delete tgw-connection poc-s2d-bm-dr-vpc (<id>)
  delete subnet poc-s2d-bm-pa-3 (<id>)
  ...
  delete public-gateway poc-s2d-bm-pgw-3 (<id>)
  ...
  delete address-prefix poc-s2d-bm-pa-prefix-3 (<id>)
  ...
  delete security-group poc-s2d-bm-vm-sg (<id>)
  ...
  delete vpc poc-s2d-bm-vpc (<id>)
  delete key poc-s2d-bm-spike-key (<id>)
  keep resource-group poc-s2d-bm-rg (<id>), teardown never deletes it

==> Plan (from results/2026-11-26-dc-spike/ledger.jsonl), region eu-es
  delete bare-metal-server poc-s2d-bm-dr-01 (<id>)
  mark deleted bm-vlan-interface vbr-hv-win01-dr-nic (<id>), removed with its server
  delete custom routes of the default routing table in vpc poc-s2d-bm-dr-vpc (<id>)
  delete subnet poc-s2d-bm-dr-subnet (<id>)
  delete address-prefix poc-s2d-bm-dr-prefix-1 (<id>)
  delete security-group poc-s2d-bm-dr-sg (<id>)
  delete vpc poc-s2d-bm-dr-vpc (<id>)
  delete key poc-s2d-bm-dr-key (<id>)

Nothing deleted. Run again with --yes to delete these resources.
```

The plan in the listing is shortened: `...` marks lines left out. The full plan for this ledger lists 56 resources in two regions: 47 deletes, 9 VLAN interface rows that are only marked deleted with their server, and two lines for the custom routes of the default routing tables. It ends with `Nothing deleted`. Compare it with the listing in step 1. To delete, run the same command with `--yes`. The script writes a line to the ledger for each resource it deletes, so a second run after a failure deletes only what is left. The script does not delete the resource group: step 8 does that, and step 9 checks the result.

## What the run of 9 December 2026 showed

The lab was deleted with this chapter's order, with scripts that called the VPC API for the same steps. The run needed these changes to the steps that follow.

- **Stop each server first.** A bare metal server and a VSI both refused a delete until they were stopped. A VSI stops with `ibmcloud is instance-stop`; the API call `POST /instances/{id}/actions` with `{"type":"stop","force":false}` is the same. A forced stop is refused until a normal stop was requested.
- **A fourth bare metal server was left over.** The lab held `poc-s2d-bm-replica`, a server that step 1's inventory of 26 November did not list. Run step 1 again before you delete.
- **The services come before the resource group.** The Logs, Monitoring, App Configuration and Security and Compliance Center instances and the flow log collector sit in the group. Deleting an instance moves it to a reclamation, and the group delete is refused while a reclamation exists for it; run `ibmcloud resource reclamations` and delete each one that belongs to the group with `reclamation-delete`.
- **Delete the reserved IPs of the guest VMs too.** Subnets held 17 user-owned reservations, not only the two cluster addresses. Step 2 lists them with `owner=="user"`; delete every one that shows no target.
- **The routing table `poc-s2d-bm-tgw-ingress` is deleted before the subnets.**
- **Veeam objects were removed first,** so that Veeam Backup & Replication held no job, replica or proxy that referred to a deleted server. No restore point, repository or backup was deleted.

## Keep the audit events when you delete the instance

The audit events of the account were written to a bucket in `hyperv-audit-cos`, the instance that the resource group holds, so the group could not be deleted without losing them. The run moved them first. The new instance is in the Default resource group and is not part of the lab.

1. Create an Object Storage instance `audit-events-cos` in the Default group, with a bucket in `eu-de` with the same settings as the old one (smart tier, no retention, no versioning, no lifecycle rule).
2. Authorize the Activity Tracker service to write to the new instance: `ibmcloud iam authorization-policy-create atracker cloud-object-storage "Object Writer" --target-service-instance-id <guid>`.
3. Create the target `audit-events-cos-target` for the new bucket, then change the route to use it and rename the route to `audit-route`.
4. Wait until an object appears in the new bucket. New events arrived within two minutes.
5. Copy every object from the old bucket to the new one with the S3 copy call, and check that the new bucket lists every key of the old one. The run copied 24,099 objects with no failure.
6. Only then delete the old target, the old authorization policy, the old buckets (including the flow log bucket) and the old instance, and delete its reclamation.

## Step 1: List what the lab holds

Read the lab's servers, subnets and VPC from the resource group, so that you can check each later step against this list.

```sh
for c in bare-metal-servers instances subnets public-gateways security-groups vpcs keys; do
  ibmcloud is $c --resource-group-name poc-s2d-bm-rg --output json | jq -r --arg c $c '.[] | [$c, .name] | @tsv'
done
```

```text
bare-metal-servers	poc-s2d-bm-spike-02
bare-metal-servers	s2d-bm-n2
instances	s2d-bm-dc
subnets	poc-s2d-bm-subnet
subnets	poc-s2d-bm-subnet-2
subnets	poc-s2d-bm-subnet-3
public-gateways	poc-s2d-bm-pgw
public-gateways	poc-s2d-bm-pgw-2
public-gateways	poc-s2d-bm-pgw-3
security-groups	poc-s2d-bm-sg
security-groups	<generated-name>
vpcs	poc-s2d-bm-vpc
keys	poc-s2d-bm-spike-key
```

The lab had two bare metal servers, one VSI, three subnets, three public gateways, two security groups, one VPC and one key. The security group whose name is made of random words (`<generated-name>` in the output) is the VPC's default group. The VPC deletes it in step 7. The address prefixes, the reserved IPs and the transit gateway connection belong to the VPC, its subnets and the gateway, so they do not appear in this listing. Steps 2, 4 and 6 delete them by name.

## What the later chapters add

The listing in step 1 shows only what existed when the lab held two bare metal servers and one VSI. Chapters 16 to 41 add more resources. List each one with the command named in the table, and delete it before the step in the last column. Find the exact arguments of each delete command with `ibmcloud <command> --help`.

| Resource | Created in | Delete with | Before step |
|---|---|---|---|
| Third bare metal node `poc-s2d-bm-node-03b` | [Chapter 17](17-add-a-third-node-to-the-cluster.md) | `ibmcloud is bare-metal-server-stop`, then `bare-metal-server-delete` | 3 |
| Witness VSI `poc-s2d-bm-witness-01`, second domain controller `poc-s2d-bm-dc-02`, SCVMM VSI `poc-s2d-bm-vmm` | Chapters [31](31-test-a-zone-loss-with-a-witness-in-a-third-zone.md), [34](34-add-a-second-domain-controller.md) and [28](28-manage-the-cluster-with-scvmm.md) | `ibmcloud is instance-stop`, then `instance-delete` | 3 |
| Provider-address subnets `poc-s2d-bm-pa-*`, their address prefixes and the reserved IPs `poc-s2d-bm-nc-rest*` | [Chapter 26](26-deploy-the-network-controller-on-the-cluster.md) | `ibmcloud is subnet-reserved-ip-delete`, `subnet-delete`, `vpc-address-prefix-delete` | 5 |
| Flow log `poc-s2d-bm-flow` | [Chapter 18](18-set-up-iam-audit-logging-and-flow-logs.md) | `ibmcloud is flow-log-delete` | 7 |
| Object Storage instance `hyperv-audit-cos` and its two buckets, the Activity Tracker target and route, the authorization policies and the two access groups | Chapter 18 | `ibmcloud cos bucket-delete`, `resource service-instance-delete`, `atracker route delete`, `atracker target delete`, `iam authorization-policy-delete`, `iam access-group-delete` | 8 |
| IBM Cloud Logs instance `poc-s2d-bm-logs`, the monitoring instance `hyperv-monitoring`, and the service IDs and API keys that send to them | Chapters [29](29-monitor-the-hyper-v-cluster-and-alert-on-faults.md), [40](40-send-host-metrics-to-ibm-cloud-monitoring.md) and [41](41-monitor-and-log-the-vms-in-the-cluster.md) | `ibmcloud resource service-instance-delete`, `iam service-api-key-delete`, `iam service-id-delete` | 8 |
| Disaster recovery VPC `poc-s2d-bm-dr-vpc`, its host and its key in `eu-es` | [Chapter 37](37-replicate-vms-to-a-second-region-with-veeam.md) | The same commands as steps 3 to 8, with `ibmcloud target -r eu-es` | 8 |

Caption: Resources added after chapter 15 and how to remove them.

The VLAN interfaces of the bare metal servers are removed with their server. The VM security group and the routes and routing table of chapters 16 and 26 are covered in step 7.

After each delete, list the same type of resource and check that its name is no longer listed. The check in step 9 repeats this for the whole lab.

## Step 2: Delete the cluster IP reservations

A subnet cannot be deleted while it holds a reserved IP. The servers' own addresses are deleted with the servers, but the two cluster addresses reserved in chapter 11 are not. Delete them by subnet and name, then list the remaining reservations that you created.

```sh
ibmcloud is subnet-reserved-ip-delete poc-s2d-bm-subnet-2 s2d-cluster-ip-1 -f
ibmcloud is subnet-reserved-ip-delete poc-s2d-bm-subnet-3 s2d-cluster-ip-2 -f
for s in poc-s2d-bm-subnet-2 poc-s2d-bm-subnet-3; do
  ibmcloud is subnet-reserved-ips $s --output json | jq -r '.[] | select(.owner=="user") | [.name, .address] | @tsv'
done
```

Check the listing. The rows for `10.10.1.50` and `10.10.2.50` must be gone. The rows left are server addresses, such as `10.10.1.4`, `10.10.1.6` and `10.10.2.4`, which the next step removes with the servers.

## Step 3: Stop and delete the domain controller and both nodes

IBM's bare metal page says that a server must be powered off before it is deleted, and IBM's VPC deletion page says the same for instances.

Stop the domain controller VSI and the two bare metal servers. The bare metal servers get a hard stop, which cuts the power at once, because their data is deleted next. The first loop waits until all three report `stopped`. Then delete them. This is the step that stops the server billing. The second loop asks for each server every 30 seconds and ends when none of them is found.

```sh
ibmcloud is instance-stop s2d-bm-dc -f
ibmcloud is bare-metal-server-stop poc-s2d-bm-spike-02 --type hard -f
ibmcloud is bare-metal-server-stop s2d-bm-n2 --type hard -f
until [ "$(ibmcloud is instance s2d-bm-dc --output json | jq -r .status)" = stopped ] \
   && [ "$(ibmcloud is bare-metal-server poc-s2d-bm-spike-02 --output json | jq -r .status)" = stopped ] \
   && [ "$(ibmcloud is bare-metal-server s2d-bm-n2 --output json | jq -r .status)" = stopped ]; do
  echo "waiting for stopped $(date +%T)"; sleep 30
done
ibmcloud is instance-delete s2d-bm-dc -f
ibmcloud is bare-metal-server-delete poc-s2d-bm-spike-02 s2d-bm-n2 -f
while ibmcloud is instance s2d-bm-dc >/dev/null 2>&1 \
   || ibmcloud is bare-metal-server poc-s2d-bm-spike-02 >/dev/null 2>&1 \
   || ibmcloud is bare-metal-server s2d-bm-n2 >/dev/null 2>&1; do
  echo "waiting $(date +%T)"; sleep 30
done
echo "all three servers are gone"
```

Check that the loop ends with the line `all three servers are gone`. If you deleted more servers from the table, add their names to both loops. IBM's page says that the delete "permanently removes a server and its connected vNIC, boot volume, and data from your account."

The domain controller's boot volume was in the resource group and was set to be deleted with the instance; step 8's resource group delete is refused if it is still there. The subnets cannot be deleted before this line appears.

## Step 4: Delete the transit gateway connection

The VPC cannot be deleted while it is connected to the transit gateway. The `tg` commands take IDs, not names, so read the connection's ID by its name first. The loop waits until the connection is no longer listed. The gateway itself stays.

```sh
TGW_ID=<gateway-id>   # the ID of tgw-de, from chapter 10 step 6
CONN=$(ibmcloud tg connections $TGW_ID --output json | jq -r '.[] | select(.name=="poc-s2d-bm-vpc") | .id')
ibmcloud tg connection-delete $TGW_ID $CONN -f
while [ -n "$(ibmcloud tg connections $TGW_ID --output json | jq -r '.[] | select(.name=="poc-s2d-bm-vpc") | .id')" ]; do
  echo "waiting $(date +%T)"; sleep 15
done
echo "connection removed"
```

Check that the loop ends with `connection removed`. After that, no VPC with the range `10.10.0.0/16` is attached to the gateway, so a VPN client has no route to it.

## Step 5: Detach the public gateways and delete the subnets

Each subnet is attached to a public gateway, and the gateway cannot be deleted while it is attached. Detach the gateway from each subnet, delete the subnet, and wait until all three subnets are gone.

```sh
for s in poc-s2d-bm-subnet poc-s2d-bm-subnet-2 poc-s2d-bm-subnet-3; do
  ibmcloud is subnet-public-gateway-detach $s -f
  ibmcloud is subnet-delete $s -f
done
n=0
while [ "$(ibmcloud is subnets --resource-group-name poc-s2d-bm-rg --output json | jq length)" != 0 ] && [ $n -lt 40 ]; do
  echo "waiting $(date +%T)"; sleep 15; n=$((n+1))
done
ibmcloud is subnets --resource-group-name poc-s2d-bm-rg --output json | jq -r '.[].name'
```

Check that the last command prints nothing, which means no subnet is left. The loop gives up after 10 minutes. If a subnet name is printed, its delete was refused because the subnet still holds an address: list its reserved IPs as in step 2, delete what is left, and run this step again.

## Step 6: Delete the public gateways and the address prefixes

The public gateways and the address prefixes were used only by the subnets, so they can now be deleted. The address prefixes are deleted through the VPC that owns them.

```sh
ibmcloud is public-gateway-delete poc-s2d-bm-pgw poc-s2d-bm-pgw-2 poc-s2d-bm-pgw-3 -f
ibmcloud is vpc-address-prefix-delete poc-s2d-bm-vpc poc-s2d-bm-prefix poc-s2d-bm-prefix-2 poc-s2d-bm-prefix-3 -f
until [ "$(ibmcloud is public-gateways --resource-group-name poc-s2d-bm-rg --output json | jq length)" = 0 ] \
   && [ "$(ibmcloud is vpc-address-prefixes poc-s2d-bm-vpc --output json | jq length)" = 0 ]; do
  echo "waiting $(date +%T)"; sleep 15
done
echo "gateways and prefixes deleted"
```

IBM's VPC deletion page says that most deletes finish after the command returns, so the loop waits until both lists are empty. Check that it ends with `gateways and prefixes deleted`.

## Step 7: Delete the security group and the VPC

The security group `poc-s2d-bm-sg` had the servers as its targets. With the servers gone it has none, and it can be deleted. Then delete the VPC. IBM's VPC deletion page says that a VPC cannot be deleted until it is empty. The default security group belongs to the VPC and is not deleted separately. If you did chapter 16, the security group `poc-s2d-bm-vm-sg` is a second group to delete, and the routes of the default routing table and the routing table `poc-s2d-bm-tgw-ingress` with its routes are deleted before the VPC; `teardown.sh` does both.

```sh
ibmcloud is security-group-delete poc-s2d-bm-sg -f
ibmcloud is vpc-delete poc-s2d-bm-vpc -f
while [ "$(ibmcloud is vpcs --resource-group-name poc-s2d-bm-rg --output json | jq length)" != 0 ]; do
  echo "waiting $(date +%T)"; sleep 15
done
echo "VPC deleted"
```

Check that the loop ends with `VPC deleted`. The resource group cannot be deleted in step 8 while the VPC is still listed. If the VPC delete is refused, one of the resources from steps 2 to 6 is still in it. Run step 9 to find which one.

## Step 8: Delete the SSH key and the resource group

The key from chapter 10 is not used by anything else in the lab. Delete it, then delete the resource group. IBM's resource group page says that a resource group can be deleted only if it does not contain any resources and is not the account's default group.

```sh
ibmcloud is key-delete poc-s2d-bm-spike-key -f
ibmcloud resource group-delete poc-s2d-bm-rg -f
ibmcloud resource groups --output json | jq -r '.[] | select(.name=="poc-s2d-bm-rg") | .name'
```

Check that the last command prints nothing. It prints nothing when no group named `poc-s2d-bm-rg` exists. The private key file `~/.ssh/hyperv-lab` is still on your workstation. Delete it if you have no other use for it.

## Step 9: Check that nothing is left

Look for any lab resource by name, in case one was created outside the resource group or a delete failed. The lab's resource names start with `poc-s2d-bm` or `s2d-`.

```sh
for c in bare-metal-servers instances subnets public-gateways security-groups vpcs keys floating-ips; do
  ibmcloud is $c --output json | jq -r --arg c $c '.[] | select(.name | test("^(poc-s2d-bm|s2d-)")) | [$c, .name] | @tsv'
done
ibmcloud tg connections $TGW_ID --output json | jq -r '.[] | select(.name | test("^poc-s2d-bm")) | .name'
ibmcloud resource groups --output json | jq -r '.[] | select(.name=="poc-s2d-bm-rg") | .name'
```

Check that the commands print nothing. When they print nothing, no server, network resource, connection or resource group with a lab name is left. A line of output names a resource to delete.

## If it fails

- **A delete prints that the resource is in use:** a resource that depends on it still exists. Run the steps in order. The order follows what each resource depends on.
- **A server delete is refused in step 3:** the server is not yet `stopped`. Read its status with `ibmcloud is bare-metal-server <name>` and wait for `stopped`.
- **The last loop in step 3 runs for a long time:** IBM's VPC deletion page says that a resource shows the status `deleting` until it is removed, and that deleting an instance can take up to 30 minutes.
- **The resource group delete is refused:** the group still holds a resource. Run the loop from step 1, which lists what is still in the group, and delete what it prints.
- **`teardown.sh` ends with `Teardown finished with failures`:** fix the cause it names, then run the same command again. It deletes only what is left.

## Next steps

The VPN server keeps its route for `10.10.0.0/16`. Chapter 10 checked that route but did not create it. Remove it from the VPN server if nothing else uses the range.

To build the lab again, start at chapter 10. Bare metal capacity changes, so chapter 12's capacity check can name a different zone. The build chapters were not run again on a fresh build after this teardown.

## Where these come from

- IBM Cloud Docs: [Managing Bare Metal Servers for VPC](https://cloud.ibm.com/docs/vpc?topic=vpc-managing-bare-metal-servers).
- IBM Cloud Docs: [Deleting a VPC and its associated resources](https://cloud.ibm.com/docs/vpc?topic=vpc-deleting-vpc-resources).
- IBM Cloud Docs: [Managing IBM Cloud resource groups for your account](https://cloud.ibm.com/docs/account?topic=account-rgs).
- IBM Cloud CLI help: `ibmcloud is <command> --help` and `ibmcloud tg connection-delete --help`, for the arguments of each delete command.
