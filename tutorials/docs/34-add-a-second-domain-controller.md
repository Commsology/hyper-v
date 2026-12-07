# Add a second domain controller and test with one down

<!-- evidence: executed -->

Add a second domain controller in another zone, set IBM's NTP server as the time source, and test the cluster with one and with both domain controllers stopped.

Chapter 34 of the series.

By the end of this chapter you will have:

- a second domain controller, `poc-s2d-bm-dc-02` at `10.10.0.13` in `eu-de-1`, replicating with the first;
- the first domain controller, which holds the PDC emulator role, taking its time from `time.adn.networklayer.com`;
- both DNS servers set on the nodes and on the domain controllers;
- the results of stopping one domain controller and then both.

![The first domain controller in eu-de-2 and the second in eu-de-1 replicate with each other. The three nodes use both as DNS servers. The first domain controller takes its time from IBM's NTP server.](images/34/two-domain-controllers.drawio.svg)

The diagram shows the design. Callout 1 is the first domain controller, which holds the PDC emulator role (step 4). Callout 2 is the second domain controller (steps 1 and 2). Callout 3 is the three nodes and their DNS servers (step 3). Callout 4 is the time source (step 4). [Download the editable diagram](images/34/two-domain-controllers.drawio.svg). <!-- ev: diagram -->

## Before you begin

- You finished [chapter 13](13-create-an-active-directory-domain-controller.md) and [chapter 14](14-join-the-nodes-and-create-a-failover-cluster.md): the domain `poc-s2d-bm.local` has one domain controller and the three nodes are in it.
- A VPC subnet exists in a zone other than the first domain controller's. The lab uses the subnet in `eu-de-1` that holds the witness (`HV-AVL-REQD-005`).
- The domain administrator password is in a file on the new server only for the length of the step, as in chapter 13.
- You can stop and start the domain controllers. Stopping them blocks domain sign-in for everything in the lab while they are down.

## Terms used in this tutorial

- **PDC emulator:** the domain controller that is the time authority of the domain and handles password changes. Domain members take their time from the domain's hierarchy, which ends at the PDC emulator.
- **Replication:** the copying of directory changes between domain controllers.
- **NS record:** a DNS record that names a DNS server of a zone.
- **NTP:** the Network Time Protocol, which sets a computer's clock from a time server.

## Step 1: Order the second domain controller

Use the same stock Standard image, security group, SSH key and user data as in chapter 13, with a name of at most 15 characters before `-02`. Windows shortens a longer computer name to 15 characters: the instance `poc-s2d-bm-dc-02` became the computer `poc-s2d-bm-dc-0`.

```sh
ibmcloud is instance-create poc-s2d-bm-dc-02 poc-s2d-bm-vpc eu-de-1 bx2-4x16 poc-s2d-bm-subnet \
  --image <standard-image-id> --keys poc-s2d-bm-spike-key --sgs poc-s2d-bm-sg \
  --user-data @userdata.ps1 --metadata-service true \
  --resource-group-name poc-s2d-bm-rg --output json
```

The instance got the address `10.10.0.13` and the status `running` about 3 minutes later. Port 3389 answered about 12 minutes after the order and ports 22 and 5985 about 14 minutes after it, so wait for SSH before the next step. <!-- ev: order -->

## Step 2: Promote the server

In an SSH session on the new server, point DNS at the first domain controller, install the roles, and promote the server with the first domain controller's domain credentials.

```powershell
Get-NetAdapter | Where-Object Status -eq Up | ForEach-Object { Set-DnsClientServerAddress -InterfaceIndex $_.ifIndex -ServerAddresses '10.10.1.6' }
Install-WindowsFeature AD-Domain-Services,DNS -IncludeManagementTools
Install-ADDSDomainController -DomainName poc-s2d-bm.local -Credential $cred -SafeModeAdministratorPassword $safeMode -InstallDns:$true -Force:$true
```

`$cred` holds `POC-S2D-BM\Administrator` and its password, and `$safeMode` is a secure string. The last command ends with `Operation completed successfully` and `Status Success`, and the server restarts. From the first domain controller, `Get-ADDomainController -Filter *` then lists both servers, and `repadmin /replsummary` lists both with `0 / 5` failures. <!-- ev: promote -->

## Step 3: Set both DNS servers

The zone had one NS record. Add one for the second server, and give each server both DNS servers, itself or the nearer one first.

```powershell
Add-DnsServerResourceRecord -ZoneName poc-s2d-bm.local -NS -Name '@' -NameServer 'poc-s2d-bm-dc-0.poc-s2d-bm.local'
Set-DnsClientServerAddress -InterfaceIndex <index> -ServerAddresses '10.10.1.6','10.10.0.13'
```

Run the second command on each node with the index of `vEthernet (vSwitch-External)`. On the first domain controller use `127.0.0.1`,`10.10.0.13`, and on the second `127.0.0.1`,`10.10.1.6`. Before this step each node had only `10.10.1.6`, so the second domain controller would not have served any client. <!-- ev: dns -->

## Step 4: Set the time source

On the domain controller that holds the PDC emulator role, set IBM's NTP server for VPC. IBM states: "If the application is running in IBM Cloud VPC, set your NTP server to `time.adn.networklayer.com`" ([Synchronizing app time to the IBM Cloud NTP service](https://cloud.ibm.com/docs/infrastructure-hub?topic=infrastructure-hub-ntp-service-overview)).

```powershell
netdom query fsmo
w32tm /config /manualpeerlist:"time.adn.networklayer.com,0x8" /syncfromflags:manual /reliable:yes /update
Restart-Service w32time
w32tm /resync /force
w32tm /query /source
```

Before the change the source was `time.windows.com`. After it, the source reads `time.adn.networklayer.com,0x8`, the status shows stratum 3 with the reference `161.26.0.6`, and a `w32tm /stripchart` against the server showed an offset of 0.016 seconds. The nodes' source reads `161.26.0.6`, and the second domain controller's source reads the first. After a restart of the first domain controller, `w32tm /query /source` read `Local CMOS Clock` for the first minute and `time.adn.networklayer.com,0x8` after the first synchronization. <!-- ev: time -->

## Step 5: Stop the first domain controller

Check the cluster from a node, stop the first domain controller, and check again:

```sh
ibmcloud is instance-stop s2d-bm-dc -f
```

```powershell
nltest /dsgetdc:poc-s2d-bm.local /force
Resolve-DnsName S2D-BM-CLUSTER.poc-s2d-bm.local -Type A
Get-ClusterNode; Get-ClusterSharedVolume; klist purge; Invoke-Command -ComputerName poc-s2d-bm-spik -ScriptBlock { $env:COMPUTERNAME }
```

With both domain controllers up, the node found `s2d-bm-dc`. With the first stopped, it found `poc-s2d-bm-dc-0` at `10.10.0.13`, the cluster name still resolved to `10.10.2.50`, all three nodes were `Up`, the volumes were `Online`, the VMs were `Online`, and the remote call with a new Kerberos ticket succeeded. The first SSH sign-in to a node with a domain account timed out in the banner exchange after 15 seconds; with a 90 second timeout it succeeded. <!-- ev: onedown -->

## Step 6: Stop both domain controllers

Stop the second domain controller as well and run the same checks. Sign in to the node as its local `Administrator`: the domain account is refused.

```sh
ibmcloud is instance-stop poc-s2d-bm-dc-02 -f
```

With both stopped, `nltest` reported `ERROR_NO_SUCH_DOMAIN` and the DNS name did not resolve. The nodes stayed `Up`, the volumes `Online` and the VMs `Online`. After `klist purge`, the remote call to node 1 returned "This operation returned because the timeout period expired", and a live migration of a test VM failed with "Migration failed. Please check the event log for related events". Signing in to a node with the domain account failed at once. <!-- ev: bothdown -->

## Step 7: Start the domain controllers and recover

```sh
ibmcloud is instance-start s2d-bm-dc
ibmcloud is instance-start poc-s2d-bm-dc-02
```

Both instances were `running` 27 seconds after the start commands. The first successful `nltest /dsgetdc` came at 23:58:27, 94 seconds after the start commands. After that the DC lookup, the cluster name, the Kerberos call and `repadmin /replsummary` (0 failures) worked as before. <!-- ev: recovery -->

## If it fails

- **`Install-ADDSDomainController` reports that the domain cannot be contacted:** the server's DNS must point at the first domain controller until the promotion finishes.
- **SSH to a node with a domain account times out while a domain controller is down:** raise the SSH connect timeout, or sign in with the local `Administrator`.
- **The second domain controller's name is cut to 15 characters:** use an instance name of 15 characters or fewer.

## Next steps

A full shutdown and cold start of all nodes was not run. Step 6 shows that live migration and domain sign-in need a reachable domain controller, so start the domain controllers before the nodes and wait for `nltest /dsgetdc` to find one.

The second domain controller is not part of the teardown ledger of chapter 90 until it is added there; the lab ledger lists it.

Next: [Join the nodes and create a failover cluster](14-join-the-nodes-and-create-a-failover-cluster.md).

## Where these come from

- IBM Cloud Docs: [Synchronizing app time to the IBM Cloud NTP service](https://cloud.ibm.com/docs/infrastructure-hub?topic=infrastructure-hub-ntp-service-overview).
