# Set up IAM, audit logging and flow logs for Hyper-V

<!-- evidence: executed -->

Set up the IBM Cloud account layer for the Hyper-V lab: two access groups, tags, an Activity Tracker route, a VPC flow log and a bare metal quota check.

Chapter 18 of the series.

By the end of this chapter you will have:

- created two access groups, one for the people who build the cluster and one for the people who run VMs on it, each limited to the resource group `poc-s2d-bm-rg`;
- tagged the lab's VPC, bare metal servers and virtual server instances so that cost and ownership can be listed by tag;
- sent IBM Cloud audit events to an Object Storage bucket with an Activity Tracker Event Routing route;
- written the traffic of the lab VPC to a second bucket with a flow log collector;
- checked the number of bare metal servers in the account against the quota.

![Two access groups hold roles on the resource group poc-s2d-bm-rg, which holds the VPC and its tags. A flow log collector writes the VPC's traffic records to one bucket. An Activity Tracker route writes audit events to another bucket. A quota check counts the account's bare metal servers.](images/18/account-layer.drawio.svg)

The diagram shows the account layer. Callout 1 is the two access groups and their roles (step 1). Callout 2 is the resource group and its tags (step 2). Callout 3 is the Activity Tracker route (step 4). Callout 4 is the flow log collector (step 5). Callout 5 is the two Object Storage buckets (step 3). Callout 6 is the quota check (step 6). [Download the editable diagram](images/18/account-layer.drawio.svg). <!-- ev: diagram -->

## Before you begin

- You finished [chapter 10](10-prepare-access-for-the-hyper-v-lab.md): the resource group `poc-s2d-bm-rg` exists and you are logged in to `eu-de` with it as the target.
- The VPC `poc-s2d-bm-vpc` from [chapter 11](11-create-the-vpc-network-across-zones.md) exists.
- Your user can create access groups, authorization policies, Object Storage instances and Activity Tracker Event Routing targets and routes. The commands in this chapter change the account's access settings.
- The `cloud-object-storage` and `atracker` CLI plug-ins are installed.

## Terms used in this tutorial

- **Access group:** an IAM object that holds users and the access policies that apply to all of them.
- **Platform role and service role:** an IAM platform role (Viewer, Operator, Editor, Administrator) controls what a user can do to a service instance. A service role (Reader, Writer, Manager and others) controls what a user can do inside the service ([Managing IAM access for VPC](https://cloud.ibm.com/docs/vpc?topic=vpc-iam-getting-started)).
- **Activity Tracker Event Routing:** the IBM Cloud service that receives audit events from the account's services and forwards them by route to a target.
- **Target and route:** a target is a destination for events, here an Object Storage bucket. A route lists the locations whose events go to one or more targets.
- **Flow log collector:** a VPC resource that records the traffic of a VPC, subnet, instance or interface and writes it to an Object Storage bucket.
- **Authorization policy:** an IAM policy that lets one service use another, such as the flow log service writing to a bucket.

## Step 1: Create the access groups and their policies

Two groups separate building the platform from running VMs. The platform group gets the platform role Editor, and the service roles Manager, Bare Metal Console Admin and Bare Metal Advanced Network Operator on VPC infrastructure in the resource group. The VM group gets Operator and Writer. Both groups get Viewer on the resource group itself, so that the console can list it.

```bash
ibmcloud iam access-group-create hyperv-platform-operators -d "Build and operate the Hyper-V cluster infrastructure in resource group poc-s2d-bm-rg"
ibmcloud iam access-group-create hyperv-vm-operators -d "Operate VMs and read the Hyper-V cluster infrastructure in resource group poc-s2d-bm-rg"
ibmcloud iam access-group-policy-create hyperv-platform-operators --roles "Editor,Manager,Bare Metal Console Admin,Bare Metal Advanced Network Operator" --service-name is --resource-group-name poc-s2d-bm-rg
ibmcloud iam access-group-policy-create hyperv-vm-operators --roles "Operator,Writer" --service-name is --resource-group-name poc-s2d-bm-rg
ibmcloud iam access-group-policy-create hyperv-platform-operators --roles Viewer --resource-type resource-group --resource-group-name poc-s2d-bm-rg
ibmcloud iam access-group-policy-create hyperv-vm-operators --roles Viewer --resource-type resource-group --resource-group-name poc-s2d-bm-rg
```

Each policy command prints the roles and the resource group `poc-s2d-bm-rg`. Check the result:

```bash
ibmcloud iam access-group-policies hyperv-platform-operators
```

The output lists two policies for the group: one on service `is` and one on the resource group. IBM states that access to a container resource does not grant access to the resources inside it, so a policy on a VPC does not cover its subnets ([Managing IAM access for VPC](https://cloud.ibm.com/docs/vpc?topic=vpc-iam-getting-started)). The policies here apply to everything in the resource group. <!-- ev: access-groups -->

![The Access groups page of the IBM Cloud console, filtered by hyperv: two groups, hyperv-platform-operators and hyperv-vm-operators, created in this account.](images/18/console-access-groups.png)


## Step 2: Tag the lab resources

Tags list resources by project and owner, for cost and for audits. Attach the same three tags to the VPC, the bare metal servers and the virtual server instances of the lab. Tag only your own resources: other servers in the account are not part of this lab.

```bash
for crn in $(ibmcloud is vpcs --output json | jq -r '.[]|select(.name=="poc-s2d-bm-vpc")|.crn') \
           $(ibmcloud is bare-metal-servers --output json | jq -r '.[]|select(.name|test("^(poc-s2d-bm|s2d-bm)"))|.crn') \
           $(ibmcloud is instances --output json | jq -r '.[]|select(.name|test("^(poc-s2d-bm|s2d-bm)"))|.crn'); do
  ibmcloud resource tag-attach --tag-names "project:hyper-v,env:poc,owner:platform" --resource-id "$crn"
done
ibmcloud resource search 'tags:"project:hyper-v"' --output json | jq -r '.items[].name'
```

The search lists the tagged resources by name. A resource can take a few minutes to show up in the search after it is tagged. <!-- ev: tags -->

## Step 3: Create the Object Storage instance and two buckets

Audit events and flow logs each need a bucket. IBM requires a flow log bucket to be a single-region bucket in the region of the VPC ([Creating a flow log collector](https://cloud.ibm.com/docs/vpc?topic=vpc-ordering-flow-log-collector)).

```bash
ibmcloud resource service-instance-create hyperv-audit-cos cloud-object-storage standard global -g poc-s2d-bm-rg -d premium-global-deployment-iam
ibmcloud cos config crn --crn "$(ibmcloud resource service-instance hyperv-audit-cos --output json | jq -r '.[0].crn')" --force
ibmcloud cos config region --region eu-de
SUF=$(date +%s | tail -c 6)
ibmcloud cos bucket-create --bucket hv-audit-$SUF --region eu-de --class smart
ibmcloud cos bucket-create --bucket hv-flow-$SUF --region eu-de --class smart
```

Without `-d`, the instance command asks which of two deployments to use and stops when it has no terminal input. Each bucket command prints the bucket name, region `eu-de` and class `Smart`. Bucket names are unique across IBM Cloud, so the commands add a number. <!-- ev: cos -->

## Step 4: Route audit events to a bucket

Activity Tracker Event Routing sends the audit events of the account's services to a target. This step creates a target on the audit bucket and a route to it.

1. Authorize Activity Tracker Event Routing to write to the Object Storage instance. The role is named Object Writer:

   ```bash
   ibmcloud iam authorization-policy-create atracker cloud-object-storage "Object Writer" --target-service-instance-name hyperv-audit-cos
   ```

2. Create the target from a definition file. Run the command with the endpoint, bucket and CRN as flags and with `--service-to-service-enabled` fails with `CosEndpoint.APIKey is not valid`; the same values in a file succeed:

   ```bash
   jq -n --arg c "$(ibmcloud resource service-instance hyperv-audit-cos --output json | jq -r '.[0].crn')" --arg b hv-audit-$SUF \
     '{endpoint:"s3.private.eu-de.cloud-object-storage.appdomain.cloud",target_crn:$c,bucket:$b,service_to_service_enabled:true}' > endpoint.json
   ibmcloud atracker target create --name hyperv-audit-cos-target --type cloud_object_storage --file endpoint.json --region eu-de
   ```

   The output shows `Write Status   success`.

3. Create the route:

   ```bash
   ibmcloud atracker route create --name hyperv-audit-route --target-ids <target ID> --locations eu-de,global
   ```

   The output shows the rule with the target ID and the locations `eu-de` and `global`.

A route selects events by location, not by resource group, so this route sends the events of every resource in the account in `eu-de` and `global` to the bucket, not only the lab's. The account already had a route to a Cloud Logs target; a second route does not replace it. About a minute after the route exists, the bucket holds an object whose name contains the account ID and `eu-de`. <!-- ev: atracker -->

## Step 5: Create a flow log on the VPC

A flow log collector on the VPC records the traffic of every network interface in it. The flow log service needs two authorizations on the Object Storage instance, the Writer role for flow log collectors and the Reader role for images:

```bash
COS_ID=$(ibmcloud resource service-instance hyperv-audit-cos --output json | jq -r '.[0].guid')
ibmcloud iam authorization-policy-create is cloud-object-storage Writer --source-resource-type flow-log-collector --target-service-instance-id $COS_ID
ibmcloud iam authorization-policy-create is cloud-object-storage Reader --source-resource-type image --target-service-instance-id $COS_ID
ibmcloud is flow-log-create --name poc-s2d-bm-flow --bucket hv-flow-$SUF --target poc-s2d-bm-vpc --target-type vpc --active true --resource-group-name poc-s2d-bm-rg
```

The create command fails with "Your Cloud Object Storage (COS) bucket is missing the Identity Authorization Management (IAM) authorization" when the Writer policy is scoped to a source resource group; the policy in this step has no source scope and the command succeeds. Leaving out `--target-type` prints the command's help text. The output shows `Active   true` and the VPC `poc-s2d-bm-vpc`. Within a minute the flow log bucket holds objects under `ibm_vpc_flowlogs_v1/`, with one object per interface, per direction. <!-- ev: flowlog -->

![The Flow logs for VPC page of the IBM Cloud console, region Frankfurt (eu-de): the flow log poc-s2d-bm-flow, status Stable and active, target poc-s2d-bm-vpc of type VPC, object storage bucket hv-flow-78608, resource group poc-s2d-bm-rg.](images/18/console-flow-logs.png)


## Step 6: Check the bare metal quota

IBM sets a quota of 25 bare metal servers per account ([Quotas and service limits](https://cloud.ibm.com/docs/vpc?topic=vpc-quotas)). The same page sets 25 address prefixes per VPC, 200 routes per routing table and 10 VPCs per region. Count the servers in each region before you order:

```bash
for r in eu-de eu-es; do ibmcloud target -r $r >/dev/null; echo "$r $(ibmcloud is bare-metal-servers --output json | jq length)"; done
ibmcloud target -r eu-de
ibmcloud is vpc-address-prefixes poc-s2d-bm-vpc --output json | jq length
```

The loop prints the count for each region. The account's total across all regions is the figure that counts against 25, so run the loop for every region you use. Contact IBM support to raise a quota. <!-- ev: quota -->

## Troubleshooting

- **The flow log command prints help text instead of creating the flow log:** add `--target-type vpc`.
- **The flow log command reports the missing authorization:** create the Writer policy with no source resource group, as in step 5, and run the command again.
- **The Activity Tracker target command reports `CosEndpoint.APIKey`:** create the target from a definition file with `service_to_service_enabled` set to `true`.

## Next steps

The flow log collector deletes itself when its target VPC is deleted. The route, target, buckets, Object Storage instance, authorization policies and access groups stay until you delete them; [chapter 90](90-remove-the-hyper-v-lab-and-stop-the-bills.md) removes the lab itself.

Next: [Prepare the VPC and hosts for VM networking](16-prepare-the-vpc-and-hosts-for-vm-networking.md).

## Where these come from

- IBM Cloud Docs: [Managing IAM access for VPC Infrastructure Services](https://cloud.ibm.com/docs/vpc?topic=vpc-iam-getting-started).
- IBM Cloud Docs: [Creating a flow log collector](https://cloud.ibm.com/docs/vpc?topic=vpc-ordering-flow-log-collector).
- IBM Cloud Docs: [Quotas and service limits](https://cloud.ibm.com/docs/vpc?topic=vpc-quotas).
