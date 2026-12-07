# Prepare access for the Hyper-V lab on IBM Cloud VPC

<!-- evidence: executed -->

Prepare your IBM Cloud CLI, a resource group, an SSH key and a VPN route so you can reach the private Windows servers that the Hyper-V lab creates in eu-de.

Chapter 10 of the series.

By the end of this chapter you will have:

- installed the VPC and Transit Gateway CLI plug-ins and logged in with a CLI home folder of your own;
- created the `poc-s2d-bm-rg` resource group that holds every lab resource;
- registered an SSH key that the Windows servers install at first boot;
- confirmed that a transit gateway and a client-to-site VPN server can carry traffic to `10.10.0.0/16`.

This chapter does not create the transit gateway or the VPN server. It checks the ones you already have.

![Your workstation reaches the VPC through the client-to-site VPN server and the transit gateway tgw-de. Below it are the CLI home folder, the resource group, the SSH key pair and the VPC key that this chapter prepares.](images/10/access-path.drawio.svg)

The diagram shows the access path and what this chapter prepares. Callout 1 is the CLI home folder with the two plug-ins and the login to `eu-de` (steps 1 and 2). Callout 2 is the resource group `poc-s2d-bm-rg` (step 3). Callout 3 is the SSH key pair and the VPC key `poc-s2d-bm-spike-key` (steps 4 and 5). Callout 4 is the transit gateway `tgw-de` (step 6). Callout 5 is the route `10.0.0.0/8` of the VPN server (step 7). Callout 6 is the VPC that chapter 11 creates, in the range `10.10.0.0/16` (step 8). The connection between the gateway and the VPC is made in chapter 11. [Download the editable diagram](images/10/access-path.drawio.svg).
<!-- ev: diagram -->

## Before you begin

- You have an IBM Cloud account with permission to create VPC resources, resource groups and transit gateway connections.
- The IBM Cloud CLI is installed and you have an API key in the environment variable `IC_API_KEY`.
- The `jq` command is installed. Commands in this series use it to read fields from JSON output.
- You have a transit gateway in `eu-de` and a client-to-site VPN server whose clients reach it. The lab has no floating IP addresses, so the VPN is the only way in.
- `ssh-keygen` is installed on your workstation.

## Terms used in this tutorial

- **CLI home folder:** the folder that holds the CLI's login token and plug-ins. The variable `IBMCLOUD_HOME` sets it. A folder of your own keeps this lab's login apart from other work.
- **Resource group:** an IBM Cloud container for resources. Access and billing are managed per group.
- **Transit gateway:** an IBM Cloud service that connects VPCs to each other and to other networks.
- **Client-to-site VPN server:** a VPC service that lets a client computer join the private network over an encrypted tunnel.
- **Address prefix:** an IP range, in CIDR form, that a VPC owns in one zone. Chapter 11 creates three.

## Step 1: Install the CLI plug-ins

The `ibmcloud is` commands come from the `vpc-infrastructure` plug-in. The `ibmcloud tg` commands come from the `tg` plug-in. Install both.

```sh
ibmcloud plugin install vpc-infrastructure -f
ibmcloud plugin install tg -f
ibmcloud plugin list
```

```text
Listing installed plug-ins...

Plugin Name                                     Version   Status   Private endpoints supported
tg-cli[tg]                                      0.8.29             true
vpc-infrastructure[infrastructure-service/is]   17.4.0             true
```
<!-- ev: plugins -->

The output lists `vpc-infrastructure` and `tg-cli`. Your version numbers can differ.

## Step 2: Log in with a CLI home folder of your own

Point `IBMCLOUD_HOME` at a new folder, then log in to the `eu-de` region with the API key. Every later command in the series runs in this shell.

```sh
export IBMCLOUD_HOME=$HOME/hyperv-lab-ibmcloud
mkdir -p "$IBMCLOUD_HOME"
ibmcloud login --apikey "$IC_API_KEY" -r eu-de -q
ibmcloud target
```

```text
API endpoint:     https://cloud.ibm.com
Region:           eu-de
User:             <redacted>
Account:          <redacted> (<redacted>) <-> <redacted>
Resource group:   No resource group targeted, use 'ibmcloud target -g RESOURCE_GROUP'
```
<!-- ev: login -->

The output shows the region `eu-de` and no resource group. A new CLI home folder has no plug-ins, so install them in this folder (step 1) before you run `ibmcloud is` commands.

## Step 3: Create the lab resource group

Create one resource group for the whole lab. The teardown chapter later deletes everything in it.

```sh
RG=$(ibmcloud resource group-create poc-s2d-bm-rg --output json | jq -r '.id')
ibmcloud target -r eu-de -g poc-s2d-bm-rg -q
echo "$RG"
```

```text
<resource-group-id>
```
<!-- ev: resource-group -->

The command prints the ID of the new group. The run created the group and then targeted it with `ibmcloud target -g poc-s2d-bm-rg`. Later chapters pass `--resource-group-name poc-s2d-bm-rg` to every create command.

## Step 4: Create an SSH key pair

Windows Server's OpenSSH service reads public keys from a file on the server. The user-data in chapter 12 writes your public key to that file. Create an Ed25519 key pair with no passphrase.

```sh
ssh-keygen -q -t ed25519 -N '' -C hyperv-lab -f "$HOME/.ssh/hyperv-lab"
ls "$HOME/.ssh/hyperv-lab" "$HOME/.ssh/hyperv-lab.pub"
```

The `ls` output lists the two files `hyperv-lab` and `hyperv-lab.pub`. The command prints nothing else.

## Step 5: Register the public key in VPC

Register the public key as a VPC key. The bare metal order in chapter 12 refers to it by name.

```sh
ibmcloud is key-create poc-s2d-bm-spike-key @"$HOME/.ssh/hyperv-lab.pub" \
  --resource-group-name poc-s2d-bm-rg
ibmcloud is keys
```

<!-- ev: key -->

Look at the `Name` and `Type` columns of the `ibmcloud is keys` listing. The row for `poc-s2d-bm-spike-key` shows the type of your key. IBM's CLI help for `bare-metal-server-create` says that SSH keys can be either RSA or Ed25519. The key name is the one the lab used. Any name works if you use it in chapter 12.

## Step 6: Find the transit gateway

The VPC you create in chapter 11 joins this transit gateway. List your gateways and note the ID of the one in `eu-de`.

```sh
ibmcloud tg gateways
```

```text
Listing gateways under account <redacted> as user <redacted>...
OK

GatewayID                        <gateway-id>
CRN                              crn:v1:bluemix:public:transit:eu-de:a/<redacted>::gateway:<gateway-id>
Name                             tgw-de
Routing                          global
Location                         eu-de
Created                          2025-08-27T15:15:40.531+01:00
Resource group ID                <redacted>
```
<!-- ev: tg-gateways -->

The output shows the gateway `tgw-de` with `Location eu-de`. The console shows the gateway under **Interconnectivity** > **Transit Gateway**. Open `tgw-de`, filter the connections for `poc-s2d`, and look at the `Name` and `Status` columns. The lab's list shows one row, the VPC connection that chapter 11 step 6 creates, with the status `Attached`.

![The connections tab of the transit gateway tgw-de in the IBM Cloud console, filtered by poc-s2d: one VPC connection named poc-s2d-bm-vpc in Frankfurt (eu-de) with the status Attached.](images/10/console-tgw-connection.png) Save its ID in the shell:

```sh
TGW_ID=<gateway-id>
```

## Step 7: Check that the VPN server routes the lab range

The lab uses addresses in `10.10.0.0/16`. Your VPN clients reach them only if the VPN server has a route that covers that range. List the routes of your VPN server.

```sh
ibmcloud is vpn-server-routes <vpn-server-name>
```

Look at the `DESTINATION` column. The lab's VPN server had the route that follows. The excerpt shows the first row of the route list, as the run printed it with `jq`:

```text
all-10-networks	10.0.0.0/8	translate
```
<!-- ev: vpn-routes -->

The lab's route `10.0.0.0/8` covers `10.10.0.0/16` and has the action `translate`. In the console, the same route is on the **VPN server routes** tab of the server. Look at the `Destination CIDR` and `Action` columns of the row `all-10-networks`.

![The VPN server routes tab of the client VPN server in the IBM Cloud console, filtered by all-10: the route all-10-networks, Stable and Healthy, destination CIDR 10.0.0.0/8, action Translate.](images/10/console-vpn-route.png) If no row of your server covers `10.10.0.0/16`, add a VPN route for it before chapter 12. This chapter does not cover adding routes.

## Step 8: Check that no other VPC uses 10.10.x.x

IBM's addressing guide says to create VPCs that join a transit gateway with nonoverlapping prefixes. List the address prefixes of every VPC in the region and look for `10.10.`.

```sh
ibmcloud is vpcs --output json | jq -r '.[].id' | while read v; do
  ibmcloud is vpc-address-prefixes $v --output json | jq -r '.[] | "eu-de \(.cidr)"'
done | grep -E " 10\.10\." || echo "no 10.10.x prefixes in eu-de VPCs"
```

```text
no 10.10.x prefixes in eu-de VPCs
```
<!-- ev: overlap -->

The output shows that no `10.10.` prefix exists. If the command prints a prefix, another VPC already uses part of the range, and the lab's address plan in chapter 11 needs a different range.

## If it fails

- **`ibmcloud is` commands are not found:** the `vpc-infrastructure` plug-in is not installed in the CLI home folder of this shell. Check that `IBMCLOUD_HOME` is set in this shell, then repeat step 1.
- **`ibmcloud tg gateways` lists no gateway:** the account has none. Create a transit gateway in `eu-de` first. This chapter does not cover that.
- **The VPN route list has no row that covers `10.10.0.0/16`:** your VPN clients cannot reach the lab. Add a route before you continue.

## Next steps

This chapter creates a resource group and an SSH key. It starts no server. Removing them is part of the lab teardown.

Next: [Create the VPC network for Hyper-V across zones](11-create-the-vpc-network-across-zones.md).

## Where these come from

- IBM Cloud Docs: [VPC addressing plan design](https://cloud.ibm.com/docs/vpc?topic=vpc-vpc-addressing-plan-design).
