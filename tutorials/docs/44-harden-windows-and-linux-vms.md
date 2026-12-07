# Harden Windows and Linux VMs on Hyper-V with scripts

<!-- evidence: executed where=S2D-BM-CLUSTER lab, eu-de date=2026-12-02 -->

Check a Windows Server VM and an Ubuntu 24.04 VM against CIS-based settings, apply the Safe tier with one script for each, and confirm the VMs still work.

Chapter 44 of the series, in the part "Operate the lab". By the end you will have:

- the Windows VM script `harden-windows-vm.ps1` and its control table on a VM;
- a before and after count of passing settings, read from the VM;
- the Safe tier applied, with the VM's BitLocker, services and PowerShell Direct access unchanged;
- the VM's address, and a network test of it from three machines;
- a list of the opt-in groups, with what each can break, read with `-Check` only;
- the Linux script `harden-linux-vm.sh` and its control table on an Ubuntu 24.04 VM, with the same before and after count, and each opt-in group applied one at a time with a check that SSH and the network still work.

[Chapter 42](42-secure-a-vm-with-a-virtual-tpm-and-bitlocker.md) secured a VM from the host side and hardened a few guest settings by hand. [Chapter 43](43-harden-the-hyper-v-hosts-with-secure-boot-and-bitlocker.md) hardened the nodes. The script `harden-host.ps1` applies the Windows Server settings to a node with a table-driven design. This chapter uses that design for a guest.

![Three rows. Each row has a control table, a script that reads it and what the script hardens. The host table and script harden the Hyper-V nodes, the Windows VM table and script harden a Windows Server VM, and the Linux table and script harden an Ubuntu 24.04 VM. The two PowerShell scripts load the same engine file. Three notes state that every run checks, applies the Safe tier and checks again, that opt-in tiers run only when named, and that domain controller and LAPS controls are listed and never applied. Each script ran on a lab machine.](images/44/vm-hardening-scripts.drawio.svg)

The diagram shows which file feeds which script. Each control table is data: one row per setting, with the value to set. Each script reads its table, compares each setting on the machine with the target, and writes only the settings that differ. The Windows VM script and the host script load the same engine file, `HostHardening.ps1`. The Linux script is a separate bash file with the same loop. [Download the editable diagram](images/44/vm-hardening-scripts.drawio.svg). <!-- ev: diagram -->

## Terms used in this tutorial

- **CIS benchmark:** a published list of security settings for an operating system, written by the Center for Internet Security. The Windows table follows the CIS Microsoft Windows Server benchmark. The Linux table follows the CIS Ubuntu Linux benchmark.
- **UFW (Uncomplicated Firewall):** the firewall front end that Ubuntu ships. It is installed and off on the Ubuntu 24.04 cloud image.
- **auditd:** the Linux audit daemon. The audit group of the Linux script writes rules for it and needs it installed.
- **Workload Protection:** the IBM Cloud Security and Compliance Center service whose "Windows Controls" policy produced the list of failing settings that the tables start from.
- **Control:** one setting in a table, with an id, a title, a tier, a type and a target value.
- **Tier:** a group of controls. The Safe tier runs by default. An opt-in tier runs only when you name it with a switch, because it can lock out a login or break a workload.
- **Check mode:** a run that changes nothing. It prints the current value and the target value of each control and ends with the number of failing controls, which is also the exit code.
- **PowerShell Direct:** a way to run commands inside a VM from its Hyper-V host over the VM bus, with no network path ([chapter 24](24-install-a-windows-guest-without-the-console.md)).
- **Public profile:** the Windows Firewall profile and network category that a network adapter gets when Windows cannot identify the network as a domain or private network.
- **LAPS (Local Administrator Password Solution):** a Windows feature that stores a managed local administrator password in Active Directory.

## Before you begin

- You have a Windows Server VM that you can reach from its Hyper-V host with PowerShell Direct, and its local Administrator password. The lab used `poc-s2d-bm-vm-02` (Windows Server 2025 Standard Evaluation, workgroup, vTPM and BitLocker from chapter 42) on node 1.
- The VM runs on the node where you run the commands. Check with `Get-ClusterGroup <vm name>`. The steps never move, restart or stop the VM.
- You have the three files `harden-windows-vm.ps1`, `HostHardening.ps1` and `windows-vm-controls.psd1` from `hyper-v-s2d-bm-poc/hardening/`, in the download [hyper-v-s2d-bm-poc.tar.gz](../hyper-v-s2d-bm-poc.tar.gz). Download it from this page and unpack it.
- You know that the Safe tier changes 198 settings on a fresh guest, as it did in the lab, and that there is no undo script. Each run writes a JSON log with the value of each setting before the change.
- Run the commands in PowerShell on the Hyper-V host, except where a step says to run them in the VM.

## Step 1: Copy the files into the VM

Create a session into the VM with PowerShell Direct, copy the three files into a folder that only Administrators and SYSTEM can open, and read their hashes.

```powershell
$cred = Get-Credential Administrator
$s = New-PSSession -VMName poc-s2d-bm-vm-02 -Credential $cred
Copy-Item -ToSession $s -Path .\harden-windows-vm.ps1, .\HostHardening.ps1, .\windows-vm-controls.psd1 -Destination C:\Windows\Temp\
Invoke-Command -Session $s -ScriptBlock {
    $dir = 'C:\ProgramData\VmHardeningLab'
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    icacls $dir /inheritance:r /grant 'Administrators:(OI)(CI)F' /grant 'SYSTEM:(OI)(CI)F' | Out-Null
    Move-Item C:\Windows\Temp\harden-windows-vm.ps1, C:\Windows\Temp\HostHardening.ps1, C:\Windows\Temp\windows-vm-controls.psd1 -Destination $dir -Force
    Get-ChildItem $dir | ForEach-Object { '{0} {1}' -f $_.Name, (Get-FileHash $_.FullName).Hash }
}
```

The folder `C:\ProgramData\VmHardeningLab` holds the three files. On the lab VM the three file names printed with their hashes. The script reads the table next to itself, so the three files stay in one folder. <!-- ev: copy -->

## Step 2: Check the VM before you change it

Check mode reads each control and changes nothing. Run it in the session.

```powershell
Invoke-Command -Session $s -ScriptBlock { & C:\ProgramData\VmHardeningLab\harden-windows-vm.ps1 -Check }
```

The output starts with `Mode: check` and `Controls in scope: 252`, lists each control as `[PASS]` or `[FAIL]` with the current and target value, and ends with `Failing controls: N of 252`. The exit code is N.

The starting state of the lab VM was 52 of 252 settings passing and 200 not passing. <!-- ev: check-before -->

## Step 3: Apply the Safe tier

Run the script without switches. For each control that fails, the script writes the target value and reads it back. It prints the value before and after.

```powershell
Invoke-Command -Session $s -ScriptBlock { & C:\ProgramData\VmHardeningLab\harden-windows-vm.ps1 }
```

![PowerShell output of harden-windows-vm.ps1. The header reads Mode: apply, Tiers: Safe and Controls in scope: 252. Six lines marked FIXED show settings that were not set and now are, then the line "198 FIXED and 52 PASS lines in all". Two lines marked SKIPPED show the Public profile firewall settings. A summary table reads Safe 252 total, 250 passing, 2 failing, and the last line reads Failing controls: 2 of 252.](images/44/windows-apply-safe.png)

The image shows lines of the run output: the start, six of the changed controls, the two skipped controls and the end. The script changed 198 controls and left 52 as they were. It skipped two controls: `Windows Firewall: Public: Settings: Apply local firewall rules` and `Apply local connection security rules`. The VM's one network adapter was on the Public profile, and these two settings would block that adapter's local firewall rules, so the script leaves them until no adapter is on the Public profile. The exit code was 2, the number of controls still failing. The script wrote a JSON log to `C:\ProgramData\VmHardening\` in the VM and did not restart the VM. <!-- ev: apply --><!-- ev: guard -->

## Step 4: Check again and run the apply a second time

Run Check mode again, then the apply again.

```powershell
Invoke-Command -Session $s -ScriptBlock { & C:\ProgramData\VmHardeningLab\harden-windows-vm.ps1 -Check }
Invoke-Command -Session $s -ScriptBlock { & C:\ProgramData\VmHardeningLab\harden-windows-vm.ps1 }
```

![PowerShell output of harden-windows-vm.ps1 -Check. The header reads Mode: check and Controls in scope: 252. Six PASS lines show the current value equal to the target. The line "250 PASS lines in all" follows. Two FAIL lines show the two Public profile firewall settings with the current value NotConfigured. The summary reads Safe 252 total, 250 passing, 2 failing.](images/44/windows-check-after.png)

The check read 250 of 252 passing, and the same two controls failing. The second apply changed nothing: it printed no `[FIXED]` line, and the same two controls stayed skipped. A script that changes only what differs gives the same result each time it runs. <!-- ev: check-after -->

## Step 5: Confirm that the VM still works

Read the services, the BitLocker volume and the PowerShell Direct session, in a new session.

```powershell
Invoke-Command -Session $s -ScriptBlock {
    Get-Service WinRM, TermService, sshd | Format-Table Name, Status
    Get-BitLockerVolume | Format-Table MountPoint, VolumeStatus, ProtectionStatus
}
Remove-PSSession $s
$s2 = New-PSSession -VMName poc-s2d-bm-vm-02 -Credential $cred
$s2.State
```

On the lab VM the state was the same before and after the three runs. `WinRM` and `TermService` were `Running` and `sshd` was `Stopped`, as before. `C:` was `FullyEncrypted` with protection `On` and the protectors `Tpm` and `RecoveryPassword`. `fluent-bit`, the log agent of [chapter 41](41-monitor-and-log-the-vms-in-the-cluster.md), was `Running`. A new PowerShell Direct session opened and the VM answered. In this first run the VM had no IPv4 address (only the link-local address `169.254.14.93`) and only port 5985 listened, before and after. Step 6 gives the VM its VPC address and repeats the test. The Safe tier does not change WinRM authentication, SSH or BitLocker. <!-- ev: still-works -->

## Step 6: Give the VM its VPC address and test the network

A VM on a per-VM VLAN interface gets its address from VPC DHCP ([chapter 25](25-connect-a-hyper-v-vm-to-the-vpc-with-a-vlan-interface.md)). Before you test the network, read the adapter on the host and in the VM.

```powershell
Get-VMNetworkAdapter -VMName poc-s2d-bm-vm-02 | Format-List MacAddress, SwitchName, IPAddresses
Get-VMSwitchExtensionPortFeature -VMName poc-s2d-bm-vm-02 | Format-List FeatureName, SettingData
Invoke-Command -Session $s2 -ScriptBlock { Get-WinEvent -LogName 'Microsoft-Windows-Dhcp-Client/Admin' -MaxEvents 5 | Format-List TimeCreated, Id, Message }
```

The adapter had the MAC address of the VPC interface, `02000BDF02D7`, and `IPAddresses` showed `169.254.14.93`. The port feature list held one entry with the profile `{00000000-0000-0000-0000-000000000000}` and data `2`, the same as on another VM of the same node. The DHCP client log held warnings and errors with the code `0x79` (the wait for the DHCP server timed out) on 26, 29 and 30 November and on 1 December, all before the hardening run of 2 December. The firewall rules for DHCP (`Core Networking - Dynamic Host Configuration Protocol`) were enabled in both directions. The Safe tier changed none of them, and the outbound default of every profile was `Allow`. Ask the VM to renew its address in the VM:

```powershell
Invoke-Command -Session $s2 -ScriptBlock { ipconfig /renew Ethernet; Start-Sleep 15; (Get-NetIPAddress -AddressFamily IPv4 -InterfaceAlias Ethernet).IPAddress }
```

`ipconfig` printed "unable to contact your DHCP server. Request has timed out." and, 15 seconds later, the adapter had `10.10.1.20`. The host showed `10.10.1.20` in `IPAddresses`. No change was made to the VPC, the VM was not restarted or moved, and the adapter was not restarted. Then run the check, the apply and the check again of steps 2 to 4 on the VM with its address. The apply changed nothing, because the Safe tier was already applied, and each check read 250 of 252.

From node 1, the domain controller and node 2, test the VM's address:

```powershell
$t = '10.10.1.20'
Test-Connection -ComputerName $t -Count 3
foreach ($p in 5985, 3389, 22, 445) { Test-NetConnection -ComputerName $t -Port $p }
Test-WSMan -ComputerName $t
net view \\$t
```

| Test | Node 1 and the domain controller (subnet 10.10.1.0/24) | Node 2 (subnet 10.10.2.0/24) |
|---|---|---|
| ICMP echo | 3 of 3 replies | 3 of 3 replies |
| TCP 5985 (WinRM) | True | False |
| `Test-WSMan` | Answered | Failed |
| TCP 3389, 22, 445 | False | False |
| `net view` | System error 53 | System error 53 |

Caption: Network tests of the VM at 10.10.1.20 after the Safe tier.

The Windows Firewall log of the Public profile, which the Safe tier turned on for dropped and allowed packets, explains the table. It listed `ALLOW` for TCP 5985 from node 1 and the domain controller and `DROP` for TCP 5985 from node 2. The enabled inbound rule `Windows Remote Management (HTTP-In)` for the Public profile allows only the local subnet, and node 2 is on another subnet. Port 3389 had no listener in the VM and `sshd` was stopped. The log listed `DROP` for TCP 445 from all three machines, because no File and Printer Sharing rule for SMB was enabled on this VM. The script writes firewall profile properties only and no firewall rules. The VM's `ICMPv4` echo rule was enabled for every profile. <!-- ev: dhcp-cause --><!-- ev: renew --><!-- ev: vfp --><!-- ev: reachability --><!-- ev: rerun -->

## Step 7: Read the opt-in groups with Check mode

Each opt-in group has a switch. A run with all the switches and `-Check` changes nothing and counts the failing controls of each group.

```powershell
$all = @{ Check = $true; IncludeAccountPolicy = $true; IncludeUserRights = $true; IncludeSmbMinimum = $true; IncludeLsaUefiLock = $true; IncludeVbs = $true; IncludeRemoteAccess = $true; IncludeServices = $true }
Invoke-Command -Session $s2 -ArgumentList $all -ScriptBlock { param($p) & C:\ProgramData\VmHardeningLab\harden-windows-vm.ps1 @p }
```

The run read 342 controls and 42 of them failed. The table lists each group, how many controls it holds, how many passed on the lab VM after the Safe tier, and what the group can break.

| Group | Switch | Passing | What it can break |
|---|---|---|---|
| Safe | none | 250 of 252 | On the lab VM the Safe tier did not stop a service, lock BitLocker or close PowerShell Direct |
| AccountPolicy | `-IncludeAccountPolicy` | 3 of 11 | A lockout threshold can lock the local Administrator account. A 14-character minimum applies to every local account created later |
| UserRights | `-IncludeUserRights` | 25 of 36 | Each control replaces the list of accounts that hold the right. Removing an account can stop a service account or a backup agent |
| SmbMinimum | `-IncludeSmbMinimum` | 1 of 4 | SMB clients and servers older than 3.1.1 are refused. Required signing adds CPU cost |
| LsaUefiLock | `-IncludeLsaUefiLock` | 0 of 2 | The setting is stored in UEFI and cannot be removed from the operating system. Needs a reboot |
| Vbs | `-IncludeVbs` | 0 of 6 | Needs Secure Boot, nested virtualization on the guest and a reboot. Blocks drivers that code integrity does not accept. The lock cannot be removed from the operating system |
| RemoteAccess | `-IncludeRemoteAccess` | 0 of 5 | Stops any tool that signs in to WinRM with Basic authentication or over HTTP. Stops remote use of local administrator accounts other than the built-in Administrator |
| Services | `-IncludeServices` | 21 of 26 | Stops a workload that uses one of the 26 services, and stops the service at once |

Caption: Opt-in groups of the Windows VM script.

The remaining 35 controls are domain controller settings and LAPS settings. The script lists them and never applies them, because they apply to a domain controller or need a domain schema extension. None of the opt-in groups was applied on the lab VM. The writers for user rights, SMB, services and the other groups were not run. The host script `harden-host.ps1` applied its opt-in tiers on the three lab nodes: the LSA lock and virtualization-based security tiers were applied one node at a time with a drain, a reboot and a resume, and after the reboot of node 1 the SDN ApiService cluster role and a non-clustered VM were started by hand. <!-- ev: opt-in --><!-- ev: locked-groups --><!-- ev: not-applicable -->

## Harden an Ubuntu 24.04 VM

`harden-linux-vm.sh` reads `linux-controls.conf`, which holds 127 controls for Ubuntu 24.04 server from the CIS Ubuntu Linux benchmark. The script has the same loop as the Windows script: check mode changes nothing, the apply reads each setting before it writes, and a second apply changes nothing. It does not install a package, reboot the machine or use the network. The lab guest was `hv-harden-lin01`: Ubuntu 24.04.5, kernel 6.8.0-147-generic, 2 vCPU and 4 GB of memory, a clustered role on node 1, one network adapter (a VLAN interface of [chapter 25](25-connect-a-hyper-v-vm-to-the-vpc-with-a-vlan-interface.md)) with a static address. Only the user `ubuntu` could log in, with a key, and it had passwordless `sudo`.

### Prepare the guest

Run these commands in a shell on the guest. The files `harden-linux-vm.sh` and `linux-controls.conf` are already in `~/stage`, copied with `scp`, together with `repo.sha`, a file of their SHA-256 hashes computed on the workstation from the repository files. The commands put the files in a directory that only root can open, compare the hashes, and copy the files that the script changes into a backup directory.

```bash
sudo install -d -m 700 -o root -g root /root/hardening /root/hardening-backup
sudo install -m 700 -o root -g root ~/stage/harden-linux-vm.sh /root/hardening/
sudo install -m 600 -o root -g root ~/stage/linux-controls.conf ~/stage/repo.sha /root/hardening/
sudo sh -c 'cd /root/hardening && sha256sum -c repo.sha'
sudo cp -a /etc/ssh/sshd_config /etc/ssh/sshd_config.d /etc/sysctl.d /etc/ufw /etc/pam.d /etc/login.defs /etc/modprobe.d /etc/issue /etc/issue.net /root/hardening-backup/
```

`sha256sum -c` printed `OK` for both files. The script never runs from `/tmp`. The backup is the way back, because a clustered VM has no snapshot taken for this chapter. Two more safeguards were in place for every apply in the lab. A second SSH session stayed open from node 2 and wrote a time stamp to a file every five seconds. A systemd timer, `systemd-run --on-active=10min`, ran a revert script that removed the script's files and restored the permissions and the live network settings, and the timer was stopped after a new login worked. The revert script never ran. <!-- ev: linux-prepare -->

### Check, apply the Safe tier and check again

```bash
sudo /root/hardening/harden-linux-vm.sh --check
sudo /root/hardening/harden-linux-vm.sh
sudo /root/hardening/harden-linux-vm.sh --check
sudo /root/hardening/harden-linux-vm.sh
```

The first check read 74 Safe controls and 37 of them failed, exit code 37. The apply printed 37 `[FIXED]` lines with the value before and after, left 37 as they were, and ended with `Failing controls: 0 of 74`. The second check read 0 failing. The second apply printed no `[FIXED]` line. The script wrote a log file with a unique name into `/var/log/vm-hardening/`, a directory owned by root with mode 700; each log file has mode 600 and a second run writes a second file. The Safe tier changed network `sysctl` values, the SSH daemon (logging level, `MaxAuthTries`, `X11Forwarding`, `LoginGraceTime`, `ClientAliveInterval`, `MaxStartups` and the login banner), the permissions of `/etc/ssh/sshd_config` and the cron directories, five kernel modules, password aging and hashing for new accounts and the login banners. <!-- ev: linux-safe -->

### Confirm that the VM still works

After each apply, a new SSH login from node 2 with the key succeeded, `sudo` worked, the VM answered a ping to the gateway `10.10.1.1` and resolved a name, and the file that the open second session wrote kept updating. From the second domain controller, TCP port 22 of the VM was open and the SSH banner read `SSH-2.0-OpenSSH_9.6p1 Ubuntu-3ubuntu13.20`. `Get-ClusterGroup hv-harden-lin01` on node 1 showed `Online`, and the VM was `Running` on node 1 with an uptime of 49 minutes after the last run, so it was not restarted. <!-- ev: linux-works -->

## Apply the Linux opt-in groups one at a time

Each group has a name for `--include`. A read-only check of every group read 127 controls, with 33 failing before any opt-in apply. Each group in the table was applied alone, followed by a check of the group and a new SSH login. The table lists the result for each group.

| Group | Controls | Result on the lab VM | What it can break |
|---|---|---|---|
| accounts | 3 | Nothing to change: no account had a password hash | A user whose password is older than the limit is asked for a new password at the next login |
| services | 14 | Nothing to change: the 14 server daemons were not installed | The workload that uses the service stops |
| filesystems | 3 | 3 fixed: `squashfs`, `udf` and `usb-storage` blocked in `/etc/modprobe.d` | Snap packages mount with `squashfs`. No snap was installed or mounted on the VM |
| ssh-access | 3 | 2 fixed: `PermitRootLogin no` and `AllowTcpForwarding no`. `PasswordAuthentication no` already passed | Key-only login locks out a user without a key. No forwarding breaks SSH tunnels |
| routing | 6 | 4 fixed: reverse path filtering 1 and router advertisements 0 for all and new interfaces. Forwarding was already off | Routers, container hosts and hosts with asymmetric routes stop working |
| firewall | 4 | 4 fixed: UFW allows `22/tcp`, default incoming `deny`, default outgoing `allow`, UFW active | Every inbound port without a rule is closed |
| audit | 20 | 20 skipped: `auditd` was not installed and the script installs nothing | `auditd` must be installed first. The rules add disk writes |

Caption: Opt-in groups of the Linux VM script on the lab VM.

A group that fails a guard prints `[SKIPPED]` with the reason and counts as failing. After the firewall group, the VM answered a ping from node 2 and TCP port 22 was open, and TCP port 8080, which has no rule, was closed. After a restart of the `ufw` service the check of Safe and every group but audit read 0 failing of 107, and the 20 audit controls were the only ones left failing. <!-- ev: linux-optin -->

Four details of the real system differ from what a reader may expect:

- **`PermitRootLogin no` is applied when the first user has sudo from `sudoers.d`.** The `sudo` group of a cloud image has no member. The script accepts a user who is named with `ALL` in a file in `/etc/sudoers.d`, or a member of the `sudo` group, as an administrator, and skips the control when there is neither.
- **UFW rules and defaults are read from files while UFW is off.** An inactive UFW prints only `Status: inactive`. The script then reads the rules from `/etc/ufw/user.rules` and the defaults from `/etc/default/ufw`.
- **UFW sets its own `sysctl` values when it starts.** UFW applies `/etc/ufw/sysctl.conf` after `sysctl.d`, and the file on the lab VM set `log_martians` to 0. The script writes the Safe value into that file as well, so the setting stays after `systemctl restart ufw`.
- **A per-interface reverse path filter keeps its value.** The kernel uses the larger of the `all` and the interface value ([kernel documentation](https://www.kernel.org/doc/html/latest/networking/ip-sysctl.html)). `eth0` stayed at `2` (loose) after the routing group wrote `1` for `all` and `default`. <!-- ev: linux-differences -->

<!-- ev: linux-not-run -->

## What to expect

- **The Safe tier changed 198 settings on a fresh workgroup guest.** On the lab hosts, one setting (`Force logoff when logon hours expire`) read back changed a few minutes after the apply, and a domain Group Policy refresh is the likely source. It is in the AccountPolicy group.
- **A guest on the Public profile keeps two firewall settings.** Put the adapter on the Private or Domain profile, or accept the two failing controls.
- **There is no undo script.** The JSON log in `C:\ProgramData\VmHardening\` has the value of each setting before the change.
- **Chapter 25 does not add the port feature profile.** The VM here had it. A VM whose adapter lacks it may receive no packets: that was reported for a Linux test VM on the same node and was not reproduced here.
- **A Safe tier that leaves WinRM reachable from the same subnet only is the Windows default for the Public profile.** Put the adapter on the Private or Domain profile, or add a rule with the remote addresses you need, to reach WinRM from another subnet.
- **The Windows VM script was run on one guest.** It was not run on a domain-joined guest, a Windows Server 2022 guest or a guest that runs a workload.
- **The Windows VM table was not scanned.** No Workload Protection scan was run after the change, so the table has not been shown to clear the findings it came from.
- **The Linux script was run on one guest.** It was not run on a guest that runs a workload, on another Ubuntu release, with `auditd` installed or after a restart of the VM.

## Next steps

To clean up, the three files in `C:\ProgramData\VmHardeningLab` were deleted in the VM at the end of the lab run. The settings stay on the VM. The JSON logs stay in `C:\ProgramData\VmHardening\`. On the Linux VM the script, the table and the backup stay in `/root/hardening` and `/root/hardening-backup`, and the logs in `/var/log/vm-hardening/`; the revert script in the backup directory removes the files that the script wrote.

To scan the VM, run a Workload Protection scan with the "Windows Controls" policy against it, and compare the failing controls with the 2 controls this script skipped and the controls of the opt-in groups. The scan of both guests is open work. The design requirements for this chapter, `HV-SEC-REQD-018` to `HV-SEC-REQD-022`, are in the [Security](reference-architecture.md#security) section of the reference architecture.

Next: [Remove the Hyper-V lab and stop the bills](90-remove-the-hyper-v-lab-and-stop-the-bills.md).

## Where these come from

- Linux kernel documentation: [IP sysctl](https://www.kernel.org/doc/html/latest/networking/ip-sysctl.html).
- The control tables and scripts are the lab's own files in `hyper-v-s2d-bm-poc/hardening`. No vendor benchmark page is cited.
