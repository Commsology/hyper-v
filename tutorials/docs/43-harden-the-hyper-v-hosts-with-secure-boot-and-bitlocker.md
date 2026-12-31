# Harden the Hyper-V hosts with Secure Boot and BitLocker


Turn on Secure Boot, Credential Guard and BitLocker on each Hyper-V node of a cluster, close two WinRM settings and keep the VMs and volumes healthy.

Chapter 43 of the series, in the part "Operate the lab". By the end you will have, on each of three nodes:

- Secure Boot turned on in IBM Cloud, and Credential Guard running;
- BitLocker on the boot drive, with the recovery key stored in Active Directory;
- WinRM `AllowUnencrypted` and `Basic` authentication turned off;
- the clustered VMs and the four cluster shared volumes back and healthy, with a live migration checked.

[Chapter 35](35-check-the-security-settings-of-the-hyper-v-hosts.md) read the security settings of the nodes and found these settings open. This chapter changes them, one node at a time. [Chapter 39](39-replace-a-drive-and-rebuild-a-node-in-the-cluster.md) uses the same drain and resume, and [chapter 42](42-secure-a-vm-with-a-virtual-tpm-and-bitlocker.md) secures a VM in the same way.

![The cluster has three nodes. The pilot is node 3, then node 1, then node 2. On each node the same eight steps run: drain, prepare and stop, Secure Boot in IBM Cloud and start, check, BitLocker, WinRM, resume and wait for the volumes, live migrate. Three notes state why one node is done at a time, that Secure Boot is an IBM Cloud server setting changed only while the server is stopped, and that the administrator password is still in each server's user data.](images/43/host-hardening-loop.drawio.svg)

The diagram shows the order and the steps. Node 3 went first as a pilot, then node 1, then node 2. Each node was drained, so that its clustered VMs ran on the other two nodes. Secure Boot is set on the server in IBM Cloud, outside Windows, and IBM Cloud accepts the change only while the server is stopped. The other settings are set inside Windows. [Download the editable diagram](images/43/host-hardening-loop.drawio.svg). 

## Terms used in this tutorial

- **Secure Boot:** a firmware setting that starts only signed boot software. In IBM Cloud it is the server setting `enable_secure_boot`.
- **VBS (virtualization-based security):** a Windows feature that uses the hypervisor to isolate parts of the system. Credential Guard needs it.
- **Credential Guard:** a Windows feature that keeps credential secrets in an isolated part of memory.
- **UEFI lock:** an option that stores a Credential Guard setting in firmware so that Windows cannot turn it off. This chapter does not use it.
- **TPM (Trusted Platform Module):** a chip that holds keys. BitLocker keeps its key in it.
- **BitLocker:** a Windows feature that encrypts a volume.
- **Recovery password:** a 48-digit number that unlocks a BitLocker volume when the TPM cannot.
- **Drain:** a cluster action that moves the roles off a node and pauses it.
- **WinRM:** Windows Remote Management, the remote PowerShell service on port 5985.
- **`AllowUnencrypted` and `Basic`:** WinRM settings that allow messages with no encryption and logins with a password sent in a form that is not protected.
- **CredSSP:** an authentication method that passes the user's credentials to a second server. The cluster commands of this series use it.

## Before you begin

- You have a three-node cluster as built in this series. The lab used `S2D-BM-CLUSTER` with `poc-s2d-bm-spik` (node 1, server `poc-s2d-bm-spike-02`), `s2d-bm-n2` (node 2, server `s2d-bm-n2`) and `POC-S2D-BM-N3` (node 3, server `poc-s2d-bm-node-03b`).
- You ran [chapter 35](35-check-the-security-settings-of-the-hyper-v-hosts.md) and know the starting state: Secure Boot `False`, Credential Guard not configured, the BitLocker feature not installed, and WinRM `AllowUnencrypted` and `Basic` `true`.
- The IBM Cloud CLI is signed in, and you can reach the nodes over SSH or PowerShell remoting.
- The servers use a stock image that supports Secure Boot. IBM's CLI help states that the image must support it, or the server fails to boot. The lab used the stock Windows Server 2025 image.
- The cluster has room to run all VMs on two nodes, and the four volumes are `Healthy`.
- Run the cluster commands in PowerShell on node 1 or the domain controller. Run the other commands on the node that the step names. Replace `<node>` with the cluster node name and `<server>` with the IBM Cloud server name.

## Step 1: Drain the node

Draining moves the clustered VMs to the other nodes with live migration and pauses the node. Start with the pilot, node 3.

```powershell
Suspend-ClusterNode -Name POC-S2D-BM-N3 -Drain -Wait
Get-ClusterNode | Format-Table Name, State
Get-ClusterGroup | Format-Table Name, OwnerNode, State
```

The clustered VMs live-migrated to the other nodes. The drain of node 3 and of node 1 took under a minute of command time. The drain of node 2, with a backup job running, finished 4 minutes 44 seconds after it started. A drain moves every role on the node, including roles of other projects. For example, it moved an offline cluster role of the backup tests from node 1 to node 3. 

## Step 2: Prepare the node and shut it down

On the node, install the BitLocker feature, then set the registry values that turn on virtualization-based security and Credential Guard. `LsaCfgFlags` 2 turns Credential Guard on without the UEFI lock. Then shut the node down from Windows.

```powershell
Install-WindowsFeature BitLocker -IncludeManagementTools
$dg = 'HKLM:\SYSTEM\CurrentControlSet\Control\DeviceGuard'
New-Item -Path $dg -Force | Out-Null
New-ItemProperty -Path $dg -Name EnableVirtualizationBasedSecurity -Value 1 -PropertyType DWord -Force | Out-Null
New-ItemProperty -Path $dg -Name RequirePlatformSecurityFeatures -Value 1 -PropertyType DWord -Force | Out-Null
New-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\Lsa' -Name LsaCfgFlags -Value 2 -PropertyType DWord -Force | Out-Null
Stop-Computer -Force
```

The feature install returned `Success` `True` with a restart needed. Then wait until IBM Cloud reports the server as stopped, from your workstation:

```bash
ibmcloud is bare-metal-server <server> --output json | jq -r .status
```

The status read `stopped` after about 1 minute on node 3, about 5 minutes on node 1 and about 4 minutes on node 2. A soft stop from IBM Cloud (`bare-metal-server-stop --type soft`) was still `running` after more than 10 minutes, with the node `Paused` in the cluster, so the lab shut each node down from Windows first. 

## Step 3: Turn on Secure Boot in IBM Cloud and start the server

Secure Boot is a server setting. IBM's CLI help states that the server must be `stopped` for this change.

```bash
ibmcloud is bare-metal-server-update <server> --enable-secure-boot true
ibmcloud is bare-metal-server-start <server>
```

The update returned `enable_secure_boot` `true` with the status `pending`. After the start, the status read `running` after about 1 minute. The operating system answered over SSH about 11 minutes after the start on node 3, whose first boot ran virtualization-based security, about 3 minutes after the start on node 1 and about 4 minutes on node 2. 

## Step 4: Check Secure Boot, Credential Guard and the TPM

On the node, read the state of each feature and the two cluster services:

```powershell
Confirm-SecureBootUEFI
Get-CimInstance -Namespace root\Microsoft\Windows\DeviceGuard -ClassName Win32_DeviceGuard | Format-List VirtualizationBasedSecurityStatus, SecurityServicesConfigured, SecurityServicesRunning, AvailableSecurityProperties
Get-Tpm | Format-List TpmPresent, TpmReady
Get-Service vmms, ClusSvc | Format-Table Name, Status
Get-WindowsFeature BitLocker | Format-Table Name, InstallState
```

On each node, `Confirm-SecureBootUEFI` returned `True`. `VirtualizationBasedSecurityStatus` was 2 (running), `SecurityServicesConfigured` was 1 and `SecurityServicesRunning` was 1, which is Credential Guard. `AvailableSecurityProperties` listed 1 to 8. The TPM was present and ready, `vmms` and `ClusSvc` were `Running`, and the BitLocker feature was `Installed`. 

## Step 5: Encrypt the boot drive and store the recovery key in Active Directory

The TPM was already owned, so BitLocker needs no `Initialize-Tpm` here. Turn on BitLocker on `C:` with the TPM, add a recovery password, and read the volume. Silence the warnings, so that the recovery password is not printed.

```powershell
Enable-BitLocker -MountPoint C: -EncryptionMethod XtsAes256 -UsedSpaceOnly -TpmProtector -SkipHardwareTest
Add-BitLockerKeyProtector -MountPoint C: -RecoveryPasswordProtector -WarningAction SilentlyContinue | Out-Null
Get-BitLockerVolume -MountPoint C: | Format-List VolumeStatus, ProtectionStatus, EncryptionMethod, EncryptionPercentage, KeyProtector
```

`Get-BitLockerVolume` showed `FullyEncrypted`, protection `On`, `XtsAes256` and 100 percent at the first poll, with the protectors `Tpm` and `RecoveryPassword`, on all three nodes.

Back up the recovery password to Active Directory. The first attempt failed with "Group policy does not permit the storage of recovery information to Active Directory. The operation was not attempted." Local policy values under `HKLM:\SOFTWARE\Policies\Microsoft\FVE` allowed the backup:

```powershell
$fve = 'HKLM:\SOFTWARE\Policies\Microsoft\FVE'
New-Item -Path $fve -Force | Out-Null
$values = @{ OSRecovery = 1; OSManageDRA = 0; OSRecoveryPassword = 2; OSRecoveryKey = 2; OSHideRecoveryPage = 0; OSActiveDirectoryBackup = 1; OSActiveDirectoryInfoToStore = 1; OSRequireActiveDirectoryBackup = 0 }
foreach ($k in $values.Keys) { New-ItemProperty -Path $fve -Name $k -Value $values[$k] -PropertyType DWord -Force | Out-Null }
$id = (Get-BitLockerVolume -MountPoint C:).KeyProtector | Where-Object KeyProtectorType -eq 'RecoveryPassword' | Select-Object -ExpandProperty KeyProtectorId
Backup-BitLockerKeyProtector -MountPoint C: -KeyProtectorId $id
```

`Backup-BitLockerKeyProtector` succeeded on all three nodes. Read the objects from the domain controller, without the password:

```powershell
Get-ADObject -SearchBase '<computer DN>' -Filter "objectClass -eq 'msFVE-RecoveryInformation'"
```

The query returned one recovery object for each of the three node computer accounts. One node showed 0 until the next check about a minute later, because the domain controllers replicate. The recovery passwords are in Active Directory only.  

## Step 6: Turn off Basic and unencrypted WinRM

Set the service and client values to `false`, then restart WinRM. CredSSP stays `true`, because the cluster commands of this series use it.

```powershell
Set-Item WSMan:\localhost\Service\AllowUnencrypted -Value $false
Set-Item WSMan:\localhost\Service\Auth\Basic -Value $false
Set-Item WSMan:\localhost\Client\AllowUnencrypted -Value $false
Set-Item WSMan:\localhost\Client\Auth\Basic -Value $false
Restart-Service WinRM -Force
```

Before the change the service and client values of `AllowUnencrypted` and `Auth\Basic` were `true`. Afterwards, remote sessions from node 1 to nodes 2 and 3 and `Test-WSMan` worked. 

## Step 7: Resume the node and wait for the volumes

Resume the node without moving the roles back, then poll until the four volumes are `Healthy` and no storage job runs. A resumed node triggers a resync of the volumes, and the next node must not be drained before it ends.

```powershell
Resume-ClusterNode -Name POC-S2D-BM-N3 -Failback NoFailback
Get-VirtualDisk | Format-Table FriendlyName, HealthStatus, OperationalStatus
Get-StorageJob
```

Right after the resume, the four volumes showed `Warning` and `Degraded` with repair jobs at 0 percent (on node 2, 45 seconds after the resume), or `Healthy` with the Health service text "we need to sync it with data from other servers" (on node 1). At later polls all four volumes were `Healthy` and `OK` with no storage jobs: about 15 minutes after the resume on node 3, and within about 15 minutes on node 2. 

## Step 8: Live-migrate a VM, repeat on the other nodes and audit

Move a clustered VM to the hardened node and away from it, and open a CredSSP session between the hardened nodes:

```powershell
Move-ClusterVirtualMachineRole -Name TestVM-01 -Node POC-S2D-BM-N3 -MigrationType Live
Move-ClusterVirtualMachineRole -Name TestVM-01 -Node poc-s2d-bm-spik -MigrationType Live
```

After node 3 was hardened, `TestVM-01` live-migrated to node 3 in 6 seconds and back to node 1 in 3 seconds. After node 1 was hardened, it live-migrated to node 1 in 5 seconds and to node 3 in 4 seconds. A CredSSP session from node 1 to node 3 worked with Credential Guard running on both. Repeat steps 1 to 8 on node 1 and then on node 2, with `<node>` and `<server>` replaced each time.

When all three nodes are done, run the audit script of chapter 35 on each node. The audit read as follows: Defender antivirus and real-time protection `True`, signature age 0 days on nodes 1 and 2 and 7 days on node 3, tamper protection `False`; Device Guard configured 1 and running 1; the TPM present and ready; the firewall `True` for Domain, Private and Public; SMB signing required `False`, encrypt data `False` and SMB1 `False`; WinRM `allowUnencrypted` `false`, `basic` `false` and `credssp` `true`; the BitLocker feature `Installed`.  

## Windows LAPS, App Control and BitLocker on a data volume

A later run on 9 December 2026 added three changes that need no node reboot and tested a fourth.

**Windows LAPS.** The run extended the Active Directory schema with `Update-LapsADSchema` (the lab domain is deleted at teardown, so the change was accepted), gave computers in the `Computers` container permission to write their own password with `Set-LapsADComputerSelfPermission`, and set the policy on each node in the registry key `HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\LAPS\Config`: back up to Active Directory, a managed local account `hvlaps-admin`, 20 characters, 30 days, encryption off. `Invoke-LapsPolicyProcessing` logged events 10004, 10020 and 10018 on all three nodes, and `Get-LapsADPassword` returned the account, an expiry date 30 days out and a 20-character password for all three (node 3 after about a minute, because the lab has two domain controllers). `Reset-LapsPassword` on node 3 changed the stored password. An SMB logon with the stored password was answered with error 1385 (logon type not granted, from the hardening) and not 1326 (wrong password), which shows the node accepted the password. 

LAPS manages the new account only. The built-in `Administrator` keeps the shared password, because the other test projects use it, so the password in the user data still opens every node. Point `AdministratorAccountName` at the built-in account when the lab is rebuilt. 

**App Control for Business.** A policy built from `DefaultWindows_Audit.xml` and applied on node 2 with `CiTool --update-policy` ran in audit mode. Code Integrity logged event 3076 for the Veeam transport files `VeeamAgent.exe` and `legacy.dll` (they did not meet the signing level; the policy allowed them) and event 3115 for dynamically compiled code. An enforced policy would therefore block the Veeam transport service on the hosts. `CiTool --remove-policy` removed the policy with no reboot. The `CiTool --update-policy` command did not return in an SSH session and was stopped after the policy was installed; run it from a session that can wait or check `CiTool --list-policies`. 

**Enforced App Control.** The policy `DefaultWindows_Enforced.xml` (rule option `Enabled:UMCI`) was converted with `ConvertFrom-CIPolicy` and its `.cip` file copied to the `Active` folder on node 2, which was drained first and then restarted. After the restart `Win32_DeviceGuard` reported `UsermodeCodeIntegrityPolicyEnforcementStatus` 2 (it was 0 before), PowerShell ran in `ConstrainedLanguage` mode, and an unsigned test program that ran before the policy was blocked with "An Application Control policy has blocked this file". Code Integrity logged event 3077 for two service programs that the policy also blocked: the SCVMM agent `vmmAgent.exe` and the Cloudbase-Init service `OpenStackService.exe`. Node 2 rejoined the cluster, all four volumes were `Healthy`, its network adapters were `Up` and the VM role that belongs on it failed back. Removing the `.cip` file and restarting the node returned `UMCI` 0 and `FullLanguage`, and the test program ran again. 

**BitLocker on a data volume.** A new 10 GB mirrored volume `hv-bl-test` was created to test the cluster shared volume procedure, so the four lab volumes stayed untouched. `Enable-BitLocker` refused the volume because it is part of a cluster (0x803100AE). The documented first step, `Suspend-ClusterResource` to put the volume in maintenance mode, did not return in four attempts of 45 seconds to 15 minutes, and the maintenance mode stayed `False`. The volume was not encrypted and was removed again; the pool and the four volumes were `Healthy` after. The cause was not found. 

**CredSSP.** `Get-WSManCredSSP` on the domain controller listed delegation to nine targets, the three nodes by short name, full name and address, and read that the machine does not receive credentials. The nodes still accept CredSSP, because the cluster commands of this series use it, and a firewall scope on WinRM would also cut the other projects' sessions, so the server side was not narrowed. 

**Security group rule.** `poc-s2d-bm-sg` and `poc-s2d-bm-vm-sg` each hold one inbound rule that allows every TCP and UDP port and ICMP from `10.0.0.0/8`. The rules were read and not changed: the source networks and ports of the other test projects on the cluster are not known, and a narrower rule would cut their traffic. 

## What to expect

- **Secure Boot is an IBM Cloud server setting that needs the server stopped.** The setting does not change from inside Windows.
- **The first boot with virtualization-based security was slow.** The OS answered about 11 minutes after the start on node 3.
- **A resumed node triggers a volume resync.** The next node waits until all four volumes are `Healthy`.
- **A soft stop from IBM Cloud may not finish.** Shut the node down from Windows first.
- **A drain moves the roles of other projects too.** Check the roles on the node before a drain.
- **Active Directory backup of the recovery key needs policy values.** Without them `Backup-BitLockerKeyProtector` fails with the group policy message.
- **The administrator password is still in the user data of each server.** The metadata service that serves the user data also serves the trusted-profile token that the route failover script uses ([chapter 30](30-fail-over-the-network-controller-rest-address.md)). Turning the metadata service off would stop the route failover. The user data was not changed.

## Next steps

To clean up, the lab left Secure Boot on, Credential Guard running and BitLocker on `C:` on all three nodes. The three servers now have `enable_secure_boot` `true` in IBM Cloud. Reprovisioning a server from the same image keeps working only if the image supports Secure Boot.

The Workload Protection scan of the three nodes ran on 2 December 2026, after the Secure Boot, Credential Guard, BitLocker and WinRM changes of this chapter and before the host hardening script, so its 328 failing Windows controls of 478 are not an unhardened baseline. The failing Windows controls fell from 328 to 196 of 481 after the Safe tier of `harden-host.ps1`, to 145 after the opt-in groups, and to 122 on the scan of 8 December 2026 (20:08 UTC), after the firewall controls were written to the policy store. The scan is read through the Workload Protection API, which returns a time for each control; the console shows none. 

On 8 December 2026 a read-only run of `harden-host.ps1 -Check` with every group passed 304 of 306 controls on each node. The two that failed on each node are the minimum password length (7, target 14) and force logoff when logon hours expire (0, target 1); the domain policy sets both. The 122 failing scan controls fall into five groups:

| Group | Controls | Reason |
|---|---|---|
| In the control table, and the live check passes | 30 | The scan and the live state differ; the cause is not found (see the paragraph after this table). |
| Set by the domain policy | 6 | Minimum password length, force logoff, and the four lockout settings. |
| Domain controller settings | 9 | The benchmark tests domain controller settings on member servers. |
| Windows LAPS and managed-account password settings | 11 | Windows LAPS is not deployed (see the next paragraph). |
| Not in the control table | 66 | Left out on purpose because a change can break the build, backups, logins or the cluster, or no registry value was confirmed. [The hardening README](https://github.com/commsology/hyper-v/blob/main/hyper-v-s2d-bm-poc/hardening/README.md) lists most of them with the reason. |


The scan ran about two and a half hours before the live check, so a change between them cannot be excluded. The scan lists 16 control titles more than once under different control IDs, and for four of them one copy passes while another copy fails on the same three hosts. Workload Protection evaluates the compliance policies once a day, so a change made on a host appears in the results on a later daily run. The console has no manual scan for hosts: its **Scan Now** item scans one container image from a registry.

SMB signing is required on the server and the client of all three nodes (the `SmbMinimum` group, applied on 3 December 2026); the cost of signing on the storage traffic was not measured. CredSSP delegation from the management host is limited to the cluster nodes ([`HV-SEC-REQD-024`](reference-architecture.md#security)); the nodes still accept CredSSP. Windows LAPS manages one extra local account on each node (see the section above). The password in the user data and tamper protection are not changed. BitLocker on the data drives was tested on a new volume and not applied. The design requirements for this chapter, `HV-SEC-REQD-012` to `HV-SEC-REQD-017`, are in the [Security](reference-architecture.md#security) section of the reference architecture.

Next: [Harden Windows and Linux VMs on Hyper-V with scripts](44-harden-windows-and-linux-vms.md).

## Where these come from

- IBM Cloud CLI help: `ibmcloud is bare-metal-server-update --help`, for the Secure Boot option.
- The Windows commands are from the lab's own script `hyper-v-s2d-bm-poc/hardening/harden-host.ps1` and the lab run. No Microsoft documentation page is cited.
