# Order bare metal nodes with the Windows Datacenter image

<!-- evidence: executed -->

Order two bare metal servers in two zones with IBM's Windows Server 2025 Datacenter image, handle a zone with no capacity, and log in over SSH.

Chapter 12 of the series.

By the end of this chapter you will have:

- chosen the `bx3d-metal-48x256` profile and read the capacity field of the profile;
- written a user-data file that sets the Administrator password and installs your SSH key;
- two bare metal servers with the status `running`, one in `eu-de-2` and one in `eu-de-3`;
- handled the status `cannot_start_capacity` by trying the next zone;
- logged in to a node over SSH.

This chapter does not create the domain controller. Chapter 13 does.

The [Terraform configuration](https://github.com/commsology/hyper-v/tree/main/hyper-v-s2d-bm-poc/terraform) orders the two nodes in the zones set by its `node_zones` variable, with the same image, user data, security group, VLAN list and IP spoofing setting.
<!-- ev: terraform -->

![One bare metal node of the profile bx3d-metal-48x256: two sockets, 256 GiB of memory, a 480 GB NVMe boot drive, four 7,680 GB NVMe data drives and a PCI interface in the subnet, with the security group set at order and the user-data read from the metadata service.](images/12/bare-metal-node.drawio.svg)

The diagram shows node 1; node 2 is ordered the same way in `eu-de-3`. On the left are the three inputs of the order: callout 1 is the Datacenter image (step 2), callout 2 is the user-data file (step 3) and callout 3 is the order command (steps 4, 6 and 8). Callout 4 is the metadata service, which gives the user-data to the server at first boot. Callout 5 is the PCI interface, which takes its address from the subnet `poc-s2d-bm-subnet-2` and carries the security group `poc-s2d-bm-sg`. Callout 6 is the 480 GB NVMe boot drive. Callout 7 is the four 7,680 GB NVMe data drives that chapter 15 pools. [Download the editable diagram](images/12/bare-metal-node.drawio.svg).
<!-- ev: diagram -->

## Before you begin

- Chapters 10 and 11 are done. The shell still has `IBMCLOUD_HOME`, `RG`, `VPC`, `SN1`, `SN2`, `SN3` and `SG` set, and your workstation reaches `10.10.0.0/16` through the VPN.
- You chose a password for the local `Administrator` account. It is written as `<password>` in this chapter. Use a password that meets the Windows complexity rules.
- The file `$HOME/.ssh/hyperv-lab.pub` exists.

## Terms used in this tutorial

- **Bare metal server profile:** the hardware shape of a server, such as `bx3d-metal-48x256`: 2 sockets with 24 cores each, 256 GiB of memory, one 480 GB boot drive and four 7,680 GB NVMe data drives.
- **NVMe:** a drive interface for solid-state drives that connects over PCI Express.
- **PCI interface:** the physical network interface of a bare metal server in the VPC. The option `--pnic-subnet` of the order command sets its subnet.
- **User-data:** a script that IBM Cloud passes to the server at first boot. Cloudbase-Init, the agent in the Windows image, runs it.
- **Metadata service:** an HTTP service at `169.254.169.254` from which the server reads its user-data. A bare metal server has no configuration drive.
- **OpenSSH Server:** the Windows feature that accepts SSH logins.
- **`cannot_start_capacity`:** the status reason that a server shows when IBM has no free hardware of that profile in the zone.

## Why the lab uses this profile and image

Storage Spaces Direct needs Windows Server Datacenter edition. Microsoft's deployment guide says: "Storage Spaces Direct requires Windows Server Datacenter Edition." IBM offers a public Datacenter image for bare metal servers, so no custom image is built. Microsoft also lists a minimum of two servers and the same number and type of drives in every server.

The lab uses two `bx3d-metal-48x256` servers. Each has four 7,680 GB NVMe drives, so the pool has 8 data drives.

## Step 1: Read the profile and its capacity

Show the profile. Look at the `Disks`, `Offered in zones` and `Available capacity in zones` fields.

```sh
ibmcloud is bare-metal-server-profile bx3d-metal-48x256
```

```text
Getting bare metal server profile bx3d-metal-48x256 under account <redacted> as user <redacted>...

Name                                       bx3d-metal-48x256
Family                                     balanced
CPUs                                       Architecture   Socket count   Core count
                                           amd64          2              24

Console Types                              serial,vnc
Min NIC Count                              1
Max NIC Count                              256
Min NAC Count                              1
Max NAC Count                              256
Virtual Network Interfaces Supported       true
Available capacity in zones                -
Offered in zones                           eu-de-1,eu-de-2,eu-de-3
Memory(GiB)                                256
Network(Mbps)                              10000, 25000, 50000, 100000, 200000
Disks                                      Quantity   Size   Supported interface types
                                           1          480    nvme
                                           4          7680   nvme

Supported operating system architectures   amd64
Supported trusted platform module modes    tpm_2
Status                                     -
Reservation Terms                          one_year,three_year
```
<!-- ev: profile -->

The output shows one 480 GB NVMe drive and four 7,680 GB NVMe drives. The field `Available capacity in zones` shows `-` here. Read it before you order: `ibmcloud is bare-metal-server-profiles` lists it for every profile. Step 5 shows what happens when a zone has no capacity.

## Step 2: Find the Datacenter image

List the public images whose names contain `windows-server-2025`. Note the Datacenter image ID.

```sh
ibmcloud is images --visibility public --output json \
  | jq -r '.[] | select(.name|test("windows-server-2025")) | [.name,.id,.status,.operating_system.name] | @tsv'
```

```text
ibm-windows-server-2025-full-datacenter-amd64-7	<datacenter-image-id>	available	windows-2025-dc-amd64
ibm-windows-server-2025-full-standard-amd64-19	<standard-image-id>	available	windows-2025-amd64
```
<!-- ev: images -->

The output lists the Datacenter image `windows-2025-dc-amd64` and the Standard image `windows-2025-amd64`, both `available`. The numbers at the end of the names change when IBM publishes a new version. Chapter 13 uses the Standard image for the domain controller. Store the Datacenter ID:

```sh
IMG=<datacenter-image-id>
```

## Step 3: Write the user-data file

The user-data sets the `Administrator` password, turns on Remote Desktop, WinRM and OpenSSH, and writes your public key to the file that OpenSSH reads for administrators. Save it as `userdata.ps1`. Replace `<password>` and `<ssh-public-key>`.

```powershell
#ps1_sysnative
net user Administrator '<password>'
Set-ItemProperty 'HKLM:\SYSTEM\Setup' -Name 'SetupType' -Value 0 -ErrorAction SilentlyContinue
Set-ItemProperty 'HKLM:\SYSTEM\Setup' -Name 'OOBEInProgress' -Value 0 -ErrorAction SilentlyContinue
Set-Service -Name SessionEnv -StartupType Automatic
Start-Service SessionEnv -ErrorAction SilentlyContinue
Set-Service -Name TermService -StartupType Automatic
Restart-Service TermService -Force -ErrorAction SilentlyContinue
Enable-NetFirewallRule -DisplayGroup 'Remote Desktop' -ErrorAction SilentlyContinue
Set-Service -Name WinRM -StartupType Automatic
Start-Service WinRM
winrm quickconfig -quiet
winrm set winrm/config/service '@{AllowUnencrypted="true"}'
winrm set winrm/config/service/auth '@{Basic="true"}'
winrm set winrm/config/client '@{AllowUnencrypted="true"}'
winrm set winrm/config/client/auth '@{Basic="true"}'
Set-Item WSMan:\localhost\Client\TrustedHosts -Value '10.10.*' -Force
New-NetFirewallRule -DisplayName 'WinRM HTTP' -Direction Inbound -Protocol TCP -LocalPort 5985 -Action Allow -ErrorAction SilentlyContinue
Add-WindowsCapability -Online -Name OpenSSH.Server~~~~0.0.1.0
Set-Service -Name sshd -StartupType Automatic
Start-Service sshd
$ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
New-ItemProperty -Path 'HKLM:\SOFTWARE\OpenSSH' -Name DefaultShell -Value $ps -PropertyType String -Force
Set-Content -Path 'C:\ProgramData\ssh\administrators_authorized_keys' -Value '<ssh-public-key>' -Encoding ascii
icacls 'C:\ProgramData\ssh\administrators_authorized_keys' /inheritance:r /grant 'Administrators:F' /grant 'SYSTEM:F'
New-NetFirewallRule -DisplayName 'SSH' -Direction Inbound -Protocol TCP -LocalPort 22 -Action Allow -ErrorAction SilentlyContinue
Restart-Service sshd
```
<!-- ev: userdata -->

Three details of this file matter:

- The first line is `#ps1_sysnative`. The file is plain text and needs no MIME wrapper.
- The path to PowerShell is built with `Join-Path`. A literal `WindowsPowerShell\v1.0` inside a shell heredoc turns `\v` into a vertical tab, and `sshd` then rejects every login with "shell does not exist".
- The key goes to `C:\ProgramData\ssh\administrators_authorized_keys`, not to a per-user `.ssh` folder. Cloudbase-Init does not place the key on a bare metal server.

The WinRM lines are needed only by the scripted path (`configure-and-test.ps1`). SSH needs only the lines from `Add-WindowsCapability` on. The run used this file as is.

## Step 4: Order the first node

Order the node in `eu-de-1`. The command passes the user-data, the metadata service (without it the user-data never runs), and the security group on the network interface (it cannot be added after creation).

```sh
K=<key-id>
out=$(ibmcloud is bare-metal-server-create --name poc-s2d-bm-spike-01 --zone eu-de-1 \
  --profile bx3d-metal-48x256 --image $IMG --keys $K \
  --pnic-subnet $SN1 --pnic-sgs $SG \
  --user-data @userdata.ps1 --metadata-service true \
  --resource-group-name poc-s2d-bm-rg --output json)
BM=$(echo "$out" | jq -r .id)
echo "$out" | jq -r '[.status, .primary_network_interface.primary_ip.address] | @tsv'
```

```text
pending	10.10.0.4
```
<!-- ev: order-fail -->

The output shows the status `pending` and the address `10.10.0.4`. The order was accepted, which does not mean the hardware exists. Read the status again in step 5.

## Step 5: Read the status and the capacity failure

Poll the server. A server that stays `pending` for several minutes is normal. A server whose status is `failed` carries a reason.

```sh
ibmcloud is bare-metal-server $BM --output json \
  | jq '{status, status_reasons, created_at, lifecycle_state, health_state, health_reasons}'
```

```json
{
  "status": "failed",
  "status_reasons": [
    {
      "code": "cannot_start_capacity",
      "message": "Insufficient capacity within the selected zone"
    }
  ],
  "created_at": "2026-11-26T07:26:59.000Z",
  "lifecycle_state": "stable",
  "health_state": "degraded",
  "health_reasons": []
}
```
<!-- ev: capacity-failed -->

The output shows `status failed` and the reason code `cannot_start_capacity`. The profile was offered in `eu-de-1`, and the zone had no free hardware of it. The server that failed is still listed in your account until you delete it.

## Step 6: Delete the failed server and order in the next zone

Delete the failed server. Then order the same server in `eu-de-2` with the subnet `$SN2`.

```sh
ibmcloud is bare-metal-server-delete $BM -f
out=$(ibmcloud is bare-metal-server-create --name poc-s2d-bm-spike-02 --zone eu-de-2 \
  --profile bx3d-metal-48x256 --image $IMG --keys $K \
  --pnic-subnet $SN2 --pnic-sgs $SG \
  --user-data @userdata.ps1 --metadata-service true \
  --resource-group-name poc-s2d-bm-rg --output json)
BM1=$(echo "$out" | jq -r .id)
echo "$out" | jq -r '[.status, .primary_network_interface.primary_ip.address] | @tsv'
sleep 60; ibmcloud is bare-metal-server $BM1 --output json | jq -c '{status, status_reasons}'
```

```text
pending	10.10.1.4
{"status":"pending","status_reasons":[]}
```
<!-- ev: order-node1 -->

The output shows `pending`, the address `10.10.1.4` and no status reason after 60 seconds. Node 1 is the server `poc-s2d-bm-spike-02`. Its Windows computer name is `POC-S2D-BM-SPIK`, the first 15 characters of the server name.

## Step 7: Wait for the status running

Poll every 30 seconds until the status is `running`. Stop on `failed`.

```sh
start=$(date +%s)
while :; do
  j=$(ibmcloud is bare-metal-server $BM1 --output json)
  st=$(echo "$j" | jq -r .status)
  el=$(( ($(date +%s)-start)/60 ))
  [ "$st" = running ] && break
  [ "$st" = failed ] && { echo "FAILED at ${el}m: $(echo "$j" | jq -c .status_reasons)"; exit 1; }
  [ $el -ge 50 ] && { echo "TIMEOUT status=$st"; exit 1; }
  sleep 30
done
echo "running after ${el}m"
```

```text
running after 11m
```
<!-- ev: running -->

The output shows that node 1 reached `running` 11 minutes after the poll started. Windows needs more time after that to run the user-data. The **Overview** page of the server in the console shows the image and the profile that the order used. Look at the `Image` and `Profile details` panels.

![The overview of the bare metal server poc-s2d-bm-spike-02 in the IBM Cloud console. Image details: Windows Server 2025 Datacenter Edition, image ibm-windows-server-2025-full-datacenter-amd64-7, type Stock, status Available. Profile details: balanced, bx3d-metal-48x256, 24 cores and 256 GiB, 1 x 480 GB and 4 x 7680 GB local disks, bandwidth 100 Gbps.](images/12/console-bm-image-profile.png)

## Step 8: Order the second node and follow a capacity failure

Order node 2 the same way, with the name `s2d-bm-n2`. In the run, node 2 failed with `cannot_start_capacity` in `eu-de-2` on the `bx3d-metal-48x256` profile and again on `bx3d-metal-64x256`. It succeeded in `eu-de-3`. Delete each failed server, then order in `eu-de-3` with the subnet `$SN3`.

```sh
out=$(ibmcloud is bare-metal-server-create --name s2d-bm-n2 --zone eu-de-3 \
  --profile bx3d-metal-48x256 --image $IMG --keys $K \
  --pnic-subnet $SN3 --pnic-sgs $SG \
  --user-data @userdata.ps1 --metadata-service true \
  --resource-group-name poc-s2d-bm-rg --output json)
BM2=$(echo "$out" | jq -r .id)
sleep 120; ibmcloud is bare-metal-server $BM2 --output json \
  | jq -c '{status,status_reasons,ip:(.primary_network_interface.primary_ip.address)}'
```

```text
{"status":"pending","status_reasons":[],"ip":"10.10.2.4"}
```
<!-- ev: order-node2 -->

The output shows `pending` and the address `10.10.2.4` after two minutes. A failed order looked like this in `eu-de-2` for the second profile:

```text
{"status":"failed","status_reasons":[{"code":"cannot_start_capacity","message":"Insufficient capacity within the selected zone"}],"ip":"10.10.1.5"}
```
<!-- ev: capacity-failed-2 -->

Both nodes need the same profile, because Storage Spaces Direct needs the same number and type of drives in every server. Microsoft's drive symmetry page lists "Same number of each type in every server" as required. Poll node 2 with the loop from step 7 until it prints `running`. In the run node 2 reached `running` 10 minutes after the poll started.

## Step 9: Log in to a node over SSH

Windows needs several minutes after `running` to install OpenSSH and run the user-data. Log in as `Administrator` with your key. `-o IdentitiesOnly=yes` makes SSH offer only that key.

```sh
ssh -i "$HOME/.ssh/hyperv-lab" -o IdentitiesOnly=yes Administrator@10.10.2.4 'hostname'
```

```text
s2d-bm-n2
```
<!-- ev: ssh -->

The output shows the computer name `s2d-bm-n2`. In the run, the WinRM port 5985 of node 2 opened 19 minutes after the poll started, which is about 9 minutes after the status `running`.

## If it fails

- **The status is `failed` with `cannot_start_capacity`:** the zone has no hardware of that profile. Delete the server, check the `Available capacity in zones` field, and order in another zone with its subnet.
- **SSH prints `Too many authentication failures`:** SSH offered other keys first and the server closed the connection. Add `-o IdentitiesOnly=yes` to the command, as in step 9.
- **SSH asks for a password:** the key was not written to `administrators_authorized_keys`. Check that the first line of the user-data is `#ps1_sysnative` and that the key path is the one in step 3.
- **A new `pending` server never gets a Windows login:** the order lacked `--metadata-service true`. The flag cannot be added later.

## Next steps

Both servers bill from the moment they are created, and powering them off does not stop the billing. IBM's page says: "Your billing charges accrue from provision to cancellation" and "Suspend billing is not supported for dedicated bare metal servers." To stop the billing, delete the servers. The teardown chapter of the series is not yet published.

Next: [Create an Active Directory domain controller on a VPC VSI](13-create-an-active-directory-domain-controller.md).

## Where these come from

- IBM Cloud Docs: [About Bare Metal Servers for VPC](https://cloud.ibm.com/docs/vpc?topic=vpc-about-bare-metal-servers).
- Microsoft Learn: [Deploy Storage Spaces Direct on Windows Server](https://learn.microsoft.com/en-us/windows-server/storage/storage-spaces/deploy-storage-spaces-direct).
- Microsoft Learn: [Storage Spaces Direct hardware requirements](https://learn.microsoft.com/en-us/windows-server/storage/storage-spaces/storage-spaces-direct-hardware-requirements).
- Microsoft Learn: [Drive symmetry considerations for Storage Spaces Direct](https://learn.microsoft.com/en-us/windows-server/storage/storage-spaces/drive-symmetry-considerations).
