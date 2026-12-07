#!/usr/bin/env bash
# Creates the IAM objects the route failover needs: a custom role, a trusted profile, one
# compute-resource link per bare metal node, and one policy limited to the lab VPC.
# No API key and no service ID is created. Run once, as an account administrator.
set -euo pipefail

: "${IBMCLOUD_HOME:?Set IBMCLOUD_HOME to a CLI home that is logged in to the lab account}"
REGION="eu-de"
RESOURCE_GROUP="poc-s2d-bm-rg"
VPC_NAME="poc-s2d-bm-vpc"
PROFILE="hv-route-failover"
ROLE="HvRouteMover"
read -r -a NODES <<<"${NODES:?Set NODES to the bare metal server names, separated by spaces}"

ibmcloud target -r "$REGION" -g "$RESOURCE_GROUP" >/dev/null
VPC_ID=$(ibmcloud is vpcs --output json | jq -r --arg n "$VPC_NAME" '.[] | select(.name==$n) | .id')
[[ -n "$VPC_ID" ]] || { echo "ERROR: VPC $VPC_NAME not found"; exit 1; }

# Only the actions the script calls: read the VPC, list and read routing tables and routes, update a route.
ibmcloud iam role-create "$ROLE" --display-name "Hyper-V route mover" --service-name is \
  -d "Read the VPC and read and update routes in its routing tables." \
  -a "is.vpc.vpc.read,is.vpc.routing-table.list,is.vpc.routing-table.read,is.vpc.routing-table.update"

PROFILE_ID=$(ibmcloud iam trusted-profile-create "$PROFILE" --output json | jq -r .id)

for node in "${NODES[@]}"; do
  crn=$(ibmcloud is bare-metal-server "$node" --output json | jq -r .crn)
  ibmcloud iam trusted-profile-link-create "$PROFILE_ID" --name "link-$node" --cr-type BMS --link-crn "$crn"
done

ibmcloud iam trusted-profile-policy-create "$PROFILE_ID" --roles "Hyper-V route mover" \
  --service-name is --attributes "vpcId=$VPC_ID"
echo "Profile ID for route-failover.json: $PROFILE_ID"
