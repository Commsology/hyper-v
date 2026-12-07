# Host hardening scripts

`harden-host.ps1` sets and checks Windows Server security settings on a Hyper-V cluster node (Windows Server 2025 Datacenter, domain-joined). The settings come from the failing controls of the "Windows Controls" policy in IBM Cloud Security and Compliance Center Workload Protection. That policy is the CIS Microsoft Windows Server benchmark. The policy showed 328 of 478 controls failing on three nodes on 2 December 2026.

## Files

| File | Purpose |
|---|---|
| `harden-host.ps1` | The command. Run it elevated on a node. |
| `HostHardening.ps1` | Functions the command uses: table loading, comparison, readers and writers. |
| `Invoke-RemoteHardening.ps1` | Copies the files to a node and runs the script. The files go to a new folder under ProgramData with a random name and an access list for Administrators and SYSTEM only; file hashes are compared before the run; the folder is deleted afterwards. |
| `host-controls.psd1` | The control table. One row per control: id, title, tier, type, target value. |
| `harden-windows-vm.ps1`, `windows-vm-controls.psd1` | The same engine and table format for a Windows Server guest. See "Windows VM script" below. |
| `harden-linux-vm.sh`, `linux-controls.conf` | The same loop for an Ubuntu 24.04 guest, in bash. See "Linux VM script" below. |
| `../tests/HostHardening.Tests.ps1` | Pester tests for the table loader and the check logic. They need no Windows host. |

## Use

```powershell
.\harden-host.ps1 -Check     # no change; prints current and target value and PASS or FAIL; exit code = failing controls
.\harden-host.ps1            # applies the Safe tier; prints before and after; writes a JSON log; exit code = controls still failing
```

The JSON log goes to `C:\ProgramData\HostHardening\` on the node, under a new unique name for each run. `-Check` writes a log only when `-LogPath` is given. The log folder is created with an access list for Administrators and SYSTEM only. If the folder already exists, the script writes to it only when its owner is Administrators or SYSTEM, it is not a link, and no other account can write to it; otherwise it stops with the reason. A folder made by an earlier version has the default access list and is refused: rename it, and the next run creates a safe one. The log file is created with `CreateNew`, so a file or link already at the path stops the run. Each run is idempotent: a control that already passes is not written again. The script does not reboot the node.

`configure-and-test.ps1` runs the Safe tier as phase 12, on one node at a time, after phases 1 to 11 pass. It checks after each node that all cluster nodes are Up, all volumes are Healthy and no storage job runs, and it stops if not. `-SkipHardening` skips the phase. Other nodes, such as a third node added later, are hardened with `Invoke-RemoteHardening` (dot-source `Invoke-RemoteHardening.ps1`, then call it with the node address and a credential), or by copying the files to a folder that only Administrators can write to and running `harden-host.ps1` there.

## Tiers

| Tier | Switch | Controls | What it covers |
|---|---|---|---|
| Safe | none (always on) | 252 | Remote Desktop security, NTLM and LSA settings, SMB signing when the peer agrees, secure channel, UAC, audit policy, Windows Firewall profiles and logging, event log sizes, Defender policies, printing and Print Spooler, telemetry and consumer features, Hardened UNC Paths |
| AccountPolicy | `-IncludeAccountPolicy` | 7 | Local password length, age, history and complexity |
| UserRights | `-IncludeUserRights` | 36 | The accounts that hold user rights |
| SmbMinimum | `-IncludeSmbMinimum` | 4 | SMB 3.1.1 minimum; SMB signing required on the server and the client |
| LsaUefiLock | `-IncludeLsaUefiLock` | 2 | LSASS as a protected process, with UEFI lock |
| Vbs | `-IncludeVbs` | 6 | Virtualization Based Security, code integrity, Credential Guard with UEFI lock |
| NotApplicable | none | 36 | Listed in the output and never applied: domain controller settings and LAPS |

Control types in the table: `registry`, `auditpol`, `secedit`, `firewall`, `service`, `userright`, `smbconfig`, `na`.

### What each opt-in tier can break

- **AccountPolicy.** Applies to local accounts only; domain accounts follow the domain policy. The four lockout controls (HC-259 to HC-262) are NotApplicable on domain-joined nodes, because the domain Group Policy sets lockout and overrides a local setting; set lockout in the domain policy. A 14-character minimum applies to every local account created later. `Force logoff when logon hours expire` is in this tier because the domain Group Policy reset it after the script set it.
- **UserRights.** Each control replaces the list of accounts that hold the right. Removing an account can stop a service account, a backup product or Hyper-V from working. `Create symbolic links` keeps `NT VIRTUAL MACHINE\Virtual Machines` because Hyper-V needs it. `Access this computer from the network` is set to Administrators and Authenticated Users, which removes Everyone, Users and Backup Operators.
- **SmbMinimum.** SMB clients and servers older than 3.1.1 are refused. Required signing adds CPU cost to SMB traffic between nodes and to backups over SMB.
- **LsaUefiLock.** The setting is stored in UEFI and cannot be removed from the operating system. It needs a reboot. LSA plug-ins that are not signed stop loading.
- **Vbs.** Needs Secure Boot and a reboot. Code integrity blocks drivers that are not compatible with it. Credential Guard stops NTLM and CredSSP from using saved credentials on the host. The lock cannot be removed from the operating system.

### Opt-in tiers on the lab cluster

All five opt-in tiers were applied to the three lab nodes on 3 December 2026. AccountPolicy, UserRights and SmbMinimum needed no reboot. LsaUefiLock and Vbs were applied to one node at a time: drain the node (`Suspend-ClusterNode -Drain`), run `harden-host.ps1 -IncludeLsaUefiLock -IncludeVbs`, reboot, resume the node, and wait until all four volumes are `Healthy`. Four AccountPolicy controls (lockout), one UserRights control and the SmbMinimum client and server check failed after the apply; each was traced and fixed in issue #160 (the lockout controls are now NotApplicable, the user-rights writer keeps account names such as `CLIUSR` without a `*`, and the SMB reader maps the dialect number 785 to `SMB311`). After the reboot of node 1, the SDN ApiService cluster role and one non-clustered VM did not start on their own: run `Start-ClusterGroup` for the role and `Start-VM` for the VM.

### What the Safe tier does not touch

The Safe tier does not change WinRM authentication or encryption, SSH, cluster networks, IPv6, SMB signing that is required, SMB dialects, user rights, Windows Update, Kerberos encryption types, certificate stores, or anything that needs a reboot. The Windows Firewall inbound and outbound defaults are set to the values the profiles already use. The two Public-profile settings that turn off local firewall rules are skipped while any network adapter is on the Public profile.

## Not automated

These controls from the Workload Protection list are not in the table. Each is listed with the reason.

**Left out because a change can break the build, backups, logins or the cluster:**

- WinRM `Allow Basic authentication` and `Allow unencrypted traffic` (client and service). `configure-and-test.ps1` uses Basic authentication to nodes that are not yet domain-joined.
- `Allow Remote Shell Access`.
- `Encryption Oracle Remediation` (CredSSP).
- UAC: `Admin Approval Mode for the Built-in Administrator account`, `Behavior of the elevation prompt for administrators in Admin Approval Mode`, `Apply UAC restrictions to local accounts on network logons`. Each can change what a remote administrator session is allowed to do.
- `Accounts: Administrator account status`.
- `Network access: Do not allow storage of passwords and credentials for network authentication`. The build runs scheduled tasks with stored credentials.
- `Network security: Configure encryption types allowed for Kerberos`. Accounts that have only RC4 keys stop authenticating.
- Windows Update controls: `Configure Automatic Updates`, `Select when Quality Updates are received`, `Select when Preview Builds and Feature Updates are received`, `Scheduled install day`, `No auto-restart with logged on users`, `Manage preview builds`. They can restart cluster nodes. Cluster-Aware Updating is the intended way to patch.
- `Disable IPv6`, `NetBT NodeType configuration`, `Configure NetBIOS settings`, `Prohibit connection to non-domain networks when connected to domain authenticated network`, `MSS: TcpMaxDataRetransmissions` (IPv4 and IPv6). Each can change cluster or live migration traffic.
- RPC controls: `Restrict Unauthenticated RPC clients`, `Enable RPC Endpoint Mapper Client Authentication`, `Configure RPC listener settings`, `Configure RPC over TCP port`, `Configure RPC connection settings`, `Configure RPC packet level privacy setting for incoming connections`.
- `Network access: Restrict clients allowed to make remote calls to SAM`, `Remotely accessible registry paths` and `paths and sub-paths`, `Named Pipes that can be accessed anonymously`, `Shares that can be accessed anonymously`. Each needs a list that depends on the products on the node.
- Defender `Configure Attack Surface Reduction rules`, Network Protection (`Prevent users and apps from accessing dangerous websites`), `Configure Windows Defender SmartScreen`. They can block outbound connections.

**Left out because no registry value, audit subcategory or security policy was confirmed for the title:**

- `Disable HTTP proxy features` (WPAD and proxy authentication), `Turn off default IPv6 DNS Servers`, `Turn on PowerShell Transcription` (the list shows it as both Enabled and Disabled), `Allow Online Tips`, `Microsoft Support Diagnostic Tool`, `Enable/Disable PerfTrack`, `Turn off handwriting recognition error reporting`, `Turn off handwriting personalization data sharing`, `Disallow copying of user input methods`, `Allow UI Automation redirection`, `Do not allow location redirection`, `Configure Watson events`, `Enable file hash computation feature`, `Turn off KMS Client Online AVS Validation`, `Support device authentication using certificate`, `Turn off notifications network usage`, `Allow network connectivity during connected-standby` (on battery and plugged in), `Require pin for pairing`, `Enable MPR notifications for the system`, `Allow users to enable online speech recognition services`, `Allow search highlights`, `Require a password when a computer wakes` (on battery and plugged in), `Prevent users from modifying settings`, `Turn off background refresh of Group Policy`.

**Left out because they are per-user settings that a machine script cannot set:** `Password protect the screen saver`, `Enable screen saver`, `Screen saver timeout`, `Turn off Spotlight collection on Desktop`, `Configure Windows spotlight on lock screen`, `Turn off toast notifications on the lock screen`, `Notify antivirus programs when opening attachments`, `Do not preserve zone information in file attachments`.

**Left out because the value depends on the site:** `Accounts: Rename administrator account`, `Accounts: Rename guest account`, `Interactive logon: Message title for users attempting to log on`, `Interactive logon: Message text for users attempting to log on`.

**Left out because the Workload Protection list was cut off:** the page text of the results list was read to 50,000 characters, then the last rows were read separately. The last row read was `Turn off background refresh of Group Policy`, whose title was cut. Rows after it, if any, were not read.

## Source of the values

Registry paths and value names are the ones the CIS benchmark and the Group Policy administrative templates use for each title. The target values follow the title text. Test results for these settings are in `tutorials/evidence/hardening-scripts.md`.

## Windows VM script

`harden-windows-vm.ps1` checks and sets the settings that apply to a Windows Server virtual machine (a member server guest). It loads `HostHardening.ps1`, so copy that file with it. The table is `windows-vm-controls.psd1`. It is the host table with the Hyper-V and cluster items dropped: the host table held none, so every Safe row applies to a guest unchanged. The `Create symbolic links` right no longer keeps the Hyper-V virtual machine group, and two tiers are new.

```powershell
.\harden-windows-vm.ps1 -Check
.\harden-windows-vm.ps1
.\harden-windows-vm.ps1 -IncludeRemoteAccess -IncludeServices
```

The JSON log goes to `C:\ProgramData\VmHardening\` under the same rules as the host log. The script does not reboot the VM.

| Tier | Switch | Controls | What it covers |
|---|---|---|---|
| Safe | none | 252 | The host Safe tier: Remote Desktop security, NTLM and LSA settings, secure channel, UAC, audit policy, Windows Firewall, event logs, Defender, printing, telemetry |
| AccountPolicy | `-IncludeAccountPolicy` | 7 | Local password policy |
| UserRights | `-IncludeUserRights` | 36 | The accounts that hold user rights |
| SmbMinimum | `-IncludeSmbMinimum` | 4 | SMB 3.1.1 minimum; SMB signing required |
| LsaUefiLock | `-IncludeLsaUefiLock` | 2 | LSASS as a protected process, with UEFI lock |
| Vbs | `-IncludeVbs` | 6 | Virtualization Based Security, code integrity, Credential Guard with UEFI lock |
| RemoteAccess | `-IncludeRemoteAccess` | 5 | WinRM Basic authentication and unencrypted traffic off (client and service); UAC restrictions for local accounts on network logons |
| Services | `-IncludeServices` | 26 | IIS, FTP, SNMP, Remote Registry, Xbox, Bluetooth and other services set to Disabled when installed |
| NotApplicable | none | 35 | Domain controller settings and LAPS, listed and never applied |

What the opt-in tiers can break, beyond the host notes above: **Vbs** also needs nested virtualization turned on for the guest. **RemoteAccess** stops any tool that signs in to WinRM with Basic authentication or over HTTP, and stops remote use of local administrator accounts other than the built-in Administrator. **Services** stops a workload that uses one of the services, and stops the service at once.

The Safe tier of the VM script turns on the Windows Firewall defaults and the Remote Desktop and NTLM settings of the host Safe tier. The two Public-profile firewall settings are skipped while the network adapter is on the Public profile, which is the default for a workgroup guest.

Rows of the RemoteAccess and Services tiers come from the CIS benchmark, not from a Workload Protection scan. The Windows VM table has not been scanned by Workload Protection.

## Linux VM script

`harden-linux-vm.sh` checks and sets settings from the CIS Ubuntu Linux benchmark on an Ubuntu 24.04 server. **It was run on one lab guest on 2 December 2026** (Ubuntu 24.04.5, a clustered VM with no workload): the Safe tier, then the groups accounts, services, filesystems, ssh-access, routing and firewall, one at a time; audit was skipped because auditd was not installed. It is also tested with ShellCheck and with `tests/test-harden-linux-vm.sh`, which runs it against a directory that stands in for `/` and against shell functions that stand in for `sysctl`, `sshd`, `systemctl`, `ufw` and the other commands it calls. The table is `linux-controls.conf` (one row per control: `id|tier|type|key|value|title`).

```bash
sudo ./harden-linux-vm.sh --check
sudo ./harden-linux-vm.sh
sudo ./harden-linux-vm.sh --include ssh-access,firewall
```

The script does not reboot, install a package or use the network. SSH changes go in `/etc/ssh/sshd_config.d/00-vm-hardening.conf`, are checked with `sshd -t` before the SSH daemon reloads, and are undone if `sshd -t` refuses them. Passwords are not changed. The log goes to `/var/log/vm-hardening/`, a directory that the script creates with mode 700 and refuses to use if it is a symlink or not owned by the user who runs the script; each log file has a unique name and mode 600. A `--log` path that already exists is refused. Temporary files go to a private directory under `$TMPDIR` (default `/tmp`) that is removed at the end.

| Tier | Switch | Controls | What it covers |
|---|---|---|---|
| Safe | none | 74 | Network sysctl settings, SSH daemon settings that keep key login working, permissions of account and cron files, unused filesystem modules (cramfs, freevxfs, hfs, hfsplus, jffs2), unused services (avahi, cups, DHCP server, LDAP server, xinetd), password aging for new accounts, login banners |
| accounts | `--include accounts` | 3 | Password age for existing accounts |
| ssh-access | `--include ssh-access` | 3 | `PermitRootLogin no`, `PasswordAuthentication no`, `AllowTcpForwarding no` |
| services | `--include services` | 14 | NFS, Samba, Apache, nginx, Postfix, Dovecot and other server daemons off |
| filesystems | `--include filesystems` | 3 | squashfs, udf and usb-storage blocked |
| routing | `--include routing` | 6 | IP forwarding off, router advertisements off, reverse path filtering on |
| firewall | `--include firewall` | 4 | UFW: SSH ports allowed, default deny for incoming, UFW on |
| audit | `--include audit` | 20 | Audit rules for auditd |

What each opt-in tier can break: **accounts**, an account whose password is older than the limit is asked for a new password at its next login, which can block a service account. **ssh-access**, key-only login locks out anyone without a key, and no forwarding breaks SSH tunnels; the script refuses `PasswordAuthentication no` when no account has an `authorized_keys` file with a key, and `PermitRootLogin no` when no account is in the `sudo` group. **services**, the workload that uses the service stops. **filesystems**, squashfs is how snap packages mount. **routing**, routers, container hosts that need forwarding and multi-homed hosts with asymmetric routes stop working. **firewall**, every inbound port without a rule is closed; UFW must already be installed. **audit**, auditd must already be installed; the rules add disk writes.

Blocked kernel modules that are already loaded stay loaded until the module is removed or the machine restarts.

Run the script from a directory that only root can write to (for example `/root/hardening`, mode 700), and compare the file hashes with the repository before the first run. Before an apply, keep a second SSH session open and copy `/etc/ssh`, `/etc/sysctl.d`, `/etc/ufw` and `/etc/pam.d` somewhere safe.

Behaviour measured on Ubuntu 24.04: an inactive UFW lists no rules and no defaults, so the script reads them from `/etc/ufw/user.rules` and `/etc/default/ufw`; UFW applies `/etc/ufw/sysctl.conf` after `sysctl.d` when it starts, so the script writes a Safe sysctl value into that file too when the key is set there (`log_martians` is); `PermitRootLogin no` counts a user named with `ALL` in `/etc/sudoers.d` as an administrator, because a cloud image leaves the `sudo` group empty; a per-interface reverse path filter that is higher than the `all` value keeps its value until the interface is recreated.

## Not automated on a VM

The host list above applies to a guest too. In addition, the Linux script leaves out: package removal, mount options for `/tmp`, `/var` and `/home`, AppArmor, `sudo` settings, time synchronization, and the SSH cipher lists.
