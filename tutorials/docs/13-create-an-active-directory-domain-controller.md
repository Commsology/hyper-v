# Create an Active Directory domain controller on a VPC VSI

<!-- evidence: executed -->

Create a Windows Server VSI in eu-de-2, promote it to the domain controller of the poc-s2d-bm.local domain, and check that Active Directory and DNS answer.

Chapter 13 of the series.

By the end of this chapter you will have:

- a virtual server instance (VSI) named `s2d-bm-dc` at `10.10.1.6` running Windows Server 2025 Standard;
- the Active Directory Domain Services and DNS roles installed on it;
- the forest and domain `poc-s2d-bm.local` with the NetBIOS name `POC-S2D-BM`;
- a check that the domain controller and the DNS zones exist.

This chapter does not join the nodes to the domain. Chapter 14 does.

![The VSI s2d-bm-dc at 10.10.1.6 in eu-de-2 runs the Active Directory Domain Services and DNS roles for the domain poc-s2d-bm.local; the two nodes join the domain in chapter 14.](images/13/domain-controller.drawio.svg)

The diagram shows the domain controller in the subnet of node 1. Callout 1 is the order of the VSI with the Standard image and the metadata service on (step 1). Callout 2 is the Windows Server 2025 Standard edition that you read after logging in (step 2). Callout 3 is the installation of the Active Directory Domain Services and DNS roles (step 3). Callout 4 is the forest and domain `poc-s2d-bm.local` created by the promotion (step 4). Callout 5 is the check of the domain and the domain controller after the restart (step 5). Callout 6 is the DNS zones that the promotion creates (step 6). The dashed boxes are the two nodes and the witness share that chapter 14 adds. [Download the editable diagram](images/13/domain-controller.drawio.svg).
<!-- ev: diagram -->

## Before you begin

- Chapter 12 is done. The shell has `IBMCLOUD_HOME`, `VPC`, `SN2`, `SG` and `K` set. The file `userdata.ps1` from chapter 12 step 3 exists. Your workstation reaches `10.10.0.0/16` through the VPN.
- You know the `Administrator` password you put in the user-data. It is written as `<password>` here.

## Terms used in this tutorial

- **VSI (virtual server instance):** a virtual machine in a VPC.
- **Active Directory Domain Services (AD DS):** the Windows Server role that stores user, computer and group accounts in a directory.
- **Domain controller:** a server that runs AD DS and answers sign-in requests for a domain.
- **Forest and domain:** a forest is the top-level AD DS container. A domain is a unit inside it. This lab has one forest with one domain.
- **NetBIOS name:** the short domain name, here `POC-S2D-BM`, used in sign-in names such as `POC-S2D-BM\Administrator`.
- **DNS (Domain Name System):** the service that turns host names into IP addresses. Windows domain members find their domain controller through DNS.

## Why the domain controller is a VSI and not a node

A Windows failover cluster needs Active Directory. Microsoft's cluster guide says: "Ensure that the domain controller isn't hosted on any of the machines in the cluster." It also says that all cluster servers must be "joined to the same Active Directory domain". The lab keeps the domain controller on a small `bx2-4x16` VSI in `eu-de-2`, in the same subnet as node 1. The domain controller also hosts the cluster's witness share in chapter 14.

## Step 1: Order the domain controller VSI

Order the VSI from the Standard image. Standard edition is enough, because the domain controller does not run Storage Spaces Direct. The command uses `--ms true` to turn on the metadata service, which is the instance equivalent of the bare metal flag in chapter 12.

```sh
STD_IMG=<standard-image-id>
out=$(ibmcloud is instance-create s2d-bm-dc $VPC eu-de-2 bx2-4x16 $SN2 \
  --image $STD_IMG --keys $K --sgs $SG \
  --user-data @userdata.ps1 --ms true \
  --resource-group-name poc-s2d-bm-rg --output json)
DC=$(echo "$out" | jq -r .id)
ibmcloud is instances --resource-group-name poc-s2d-bm-rg
```

```text
Listing instances in resource group poc-s2d-bm-rg and region eu-de under account <redacted> as user <redacted>...
ID          Name        Status    Reserved IP   Floating IP   Profile    Image                                            VPC              Zone      Confidential Compute Mode
<dc-id>     s2d-bm-dc   running   10.10.1.6     -             bx2-4x16   ibm-windows-server-2025-full-standard-amd64-19   poc-s2d-bm-vpc   eu-de-2   disabled
```
<!-- ev: dc-order -->

The output shows `s2d-bm-dc` with the status `running` and the address `10.10.1.6`. The address is the next free one in the subnet after node 1 (`10.10.1.4`) and a failed order of node 2 (`10.10.1.5`), which is why your address can differ. Windows runs the user-data after the status changes to `running`. In the run, WinRM on the domain controller answered about 10 minutes after the order. The **Overview** page of the VSI in the console shows the same facts. Look at the status, the `Location` and the `Virtual private cloud` fields, then at the image and the profile.

![The overview of the virtual server instance s2d-bm-dc in the IBM Cloud console: status Running, resource group poc-s2d-bm-rg, location eu-de-2, virtual private cloud poc-s2d-bm-vpc, SSH key poc-s2d-bm-spike-key.](images/13/console-dc-overview.png)

![The image and profile details of s2d-bm-dc: Windows Server 2025 Standard Edition (amd64), image ibm-windows-server-2025-full-standard-amd64-19, type Stock, status Available; profile Balanced bx2-4x16 with 4 vCPUs and 16 GiB memory.](images/13/console-dc-image-profile.png)

## Step 2: Log in and check the edition

Log in with your key, print the computer name, and read the Windows edition.

```sh
ssh -i "$HOME/.ssh/hyperv-lab" -o IdentitiesOnly=yes Administrator@10.10.1.6 \
  'hostname; (Get-WindowsEdition -Online).Edition'
```

```text
s2d-bm-dc
ServerStandard
```
<!-- ev: dc-login -->

The output shows the computer name `s2d-bm-dc` and the edition `ServerStandard`. Run the rest of this chapter in that SSH session, on the domain controller.

## Step 3: Install the AD DS and DNS roles

Install both roles with their management tools.

```powershell
$features = Install-WindowsFeature -Name AD-Domain-Services, DNS -IncludeManagementTools
$features.Success
```

```text
The following recommended condition is not met for DNS: No static IP addresses were found on this
computer. If the IP address changes, clients might not be able to contact this server. Please
configure a static IP address on this computer before installing DNS Server.
True
```
<!-- ev: roles -->

The output ends with `True`, which is the `Success` value. The warning says that the server has no static address setting inside Windows. The lab continued with the warning, and the address stayed `10.10.1.6`.

## Step 4: Promote the server to a domain controller

Create the forest `poc-s2d-bm.local`. The restore-mode password is the `Administrator` password in this lab. `-NoRebootOnCompletion` keeps the server from restarting until you ask.

```powershell
$SecurePassword = ConvertTo-SecureString '<password>' -AsPlainText -Force
Import-Module ADDSDeployment
Install-ADDSForest `
    -DomainName 'poc-s2d-bm.local' `
    -DomainNetbiosName 'POC-S2D-BM' `
    -SafeModeAdministratorPassword $SecurePassword `
    -InstallDns:$true `
    -CreateDnsDelegation:$false `
    -DatabasePath 'C:\Windows\NTDS' `
    -LogPath 'C:\Windows\NTDS' `
    -SysvolPath 'C:\Windows\SYSVOL' `
    -NoRebootOnCompletion:$true `
    -Force:$true
```

```text
This computer has at least one physical network adapter that does not have static IP address(es)
assigned to its IP Properties. If both IPv4 and IPv6 are enabled for a network adapter, both IPv4
and IPv6 static IP addresses should be assigned to both IPv4 and IPv6 Properties of the physical
network adapter. Such static IP address(es) assignment should be done to all the physical network
adapters for reliable Domain Name System (DNS) operation.

A delegation for this DNS server cannot be created because the authoritative parent zone cannot
be found or it does not run Windows DNS server. If you are integrating with an existing DNS
infrastructure, you should manually create a delegation to this DNS server in the parent zone to
ensure reliable name resolution from outside the domain "poc-s2d-bm.local". Otherwise, no action
is required.
```
<!-- ev: promote -->

The output shows two warnings. The first is the static address warning from step 3. The second says that no parent DNS zone exists, which is true for a private `.local` domain, and the text says that no action is required.

## Step 5: Restart and log in again

Restart the server to finish the promotion. The SSH session ends when the server goes down.

```powershell
Restart-Computer -Force
```

```text
Read from remote host 10.10.1.6: Connection reset by peer
client_loop: send disconnect: Broken pipe
```
<!-- ev: restart -->

The output shows that the connection closed. The server is back after a few minutes. Log in again with the same key command from step 2, and check the domain controller:

```powershell
Get-ADDomain | Format-List DNSRoot,NetBIOSName,Forest,DomainMode
Get-ADDomainController | Format-List Name,IPv4Address,Site,IsGlobalCatalog
```

```text
DNSRoot     : poc-s2d-bm.local
NetBIOSName : POC-S2D-BM
Forest      : poc-s2d-bm.local
DomainMode  : Windows2025Domain

Name            : S2D-BM-DC
IPv4Address     : 10.10.1.6
Site            : Default-First-Site-Name
IsGlobalCatalog : True
```
<!-- ev: ad-check -->

The output shows the domain `poc-s2d-bm.local`, the NetBIOS name `POC-S2D-BM`, the domain mode `Windows2025Domain` and one domain controller, `S2D-BM-DC`, at `10.10.1.6`. If `Get-ADDomain` reports that the directory is not available, wait and run it again; the service needs time after the restart. From now on the local `Administrator` account is the domain account `POC-S2D-BM\Administrator`. The key login and the password stayed the same in the run.

## Step 6: Check the DNS zones

The nodes will find the domain controller through DNS, so check that the domain's zones exist.

```powershell
Get-DnsServerZone | Format-Table ZoneName,ZoneType,IsDsIntegrated -AutoSize
```

```text
ZoneName                ZoneType IsDsIntegrated
--------                -------- --------------
_msdcs.poc-s2d-bm.local Primary            True
0.in-addr.arpa          Primary           False
127.in-addr.arpa        Primary           False
255.in-addr.arpa        Primary           False
poc-s2d-bm.local        Primary            True
```
<!-- ev: dns-zones -->

The output lists the zones `poc-s2d-bm.local` and `_msdcs.poc-s2d-bm.local`, both integrated with Active Directory. Chapter 14 points the nodes at `10.10.1.6` for DNS.

## If it fails

- **`Get-ADDomain` fails right after the restart:** the Active Directory service is still starting. Run the command again until it returns. The run waited up to 300 seconds in a loop of 10-second tries.
- **SSH asks for a password after the restart:** use `POC-S2D-BM\Administrator@10.10.1.6` with the `Administrator` password, in single quotes so that the shell keeps the backslash.
- **The user-data did not run:** the order lacked `--ms true`. The flag cannot be added later.

## Next steps

IBM's page says that, except for instances on dedicated hosts, billing for a VSI is suspended when it is powered off, and that persistent storage continues to be billed. The teardown chapter of the series is not yet published.

Next: [Join the nodes and create a Windows failover cluster](14-join-the-nodes-and-create-a-failover-cluster.md).

## Where these come from

- Microsoft Learn: [Create a failover cluster](https://learn.microsoft.com/en-us/windows-server/failover-clustering/create-failover-cluster).
- IBM Cloud Docs: [About Bare Metal Servers for VPC](https://cloud.ibm.com/docs/vpc?topic=vpc-about-bare-metal-servers).
