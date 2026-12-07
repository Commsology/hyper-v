# Secure a Hyper-V VM with a virtual TPM and BitLocker

<!-- evidence: executed where=S2D-BM-CLUSTER lab, eu-de date=2026-12-01 -->

Give a clustered Windows VM a virtual TPM, encrypt its C: drive with BitLocker, keep both through live migration and failover, and harden the guest.

Chapter 42 of the series, in the part "Operate the lab". By the end you will have:

- a local guardian and a virtual TPM (vTPM) on one clustered Windows VM;
- BitLocker on the VM's C: drive with the TPM and a recovery password as key protectors;
- the guardian's certificates on all three nodes, so that the VM live-migrates between them;
- the VM's saved state and live migration traffic encrypted;
- a read-back of the guest settings before and after the moves.

[Chapter 35](35-check-the-security-settings-of-the-hyper-v-hosts.md) read the security settings of the nodes. This chapter secures one VM from the inside and from the host.

![The cluster has three nodes. Each node holds the guardian hv-lab-guardian in its Shielded VM Local Certificates store, with the encryption and signing certificates and their private keys. The VM poc-s2d-bm-vm-02 starts on node 1 with a virtual TPM, Secure Boot, BitLocker on C: and encrypted state and migration traffic. Arrows show live migrations to node 2, to node 3 and back to node 1, and a node failover from node 3 to node 1 that took 147 seconds. Four notes state what the node failover showed, that the VM is locked to the guardian, that the private keys sit on all three nodes and that the VM is not shielded.](images/42/vm-security-layout.drawio.svg)

The diagram shows where the pieces are. The guardian is a pair of certificates. Each node holds a copy of both, with their private keys. The VM carries a key protector that names the guardian for its virtual TPM, and a node without the guardian's certificates failed to receive a live migration of the VM. BitLocker inside the VM stores its key in the virtual TPM. Live migration and node failover move the VM between the nodes. [Download the editable diagram](images/42/vm-security-layout.drawio.svg). <!-- ev: diagram -->

## Before you begin

- You have a generation 2 Windows VM with Secure Boot on, as a cluster role on a three-node cluster. The lab used `poc-s2d-bm-vm-02` (Windows Server 2025 Standard Evaluation) on node 1, `poc-s2d-bm-spik`, in the cluster `S2D-BM-CLUSTER`. The other nodes are `s2d-bm-n2` and `POC-S2D-BM-N3`.
- You can reach the VM from its host with PowerShell Direct and know its local Administrator password, as in [chapter 24](24-install-a-windows-guest-without-the-console.md).
- You know how a node failover is tested, as in [chapter 22](22-test-node-failover-in-the-cluster.md).
- The nodes have the `HostGuardian` Windows feature available and the cmdlets `New-HgsGuardian`, `Set-VMKeyProtector` and `Enable-VMTPM`. Check with `Get-WindowsFeature HostGuardian` and `Get-Command Enable-VMTPM`.
- Run the commands in PowerShell on node 1, unless the step names another place.

## Terms used in this tutorial

- **vTPM (virtual Trusted Platform Module):** a TPM that Hyper-V gives to a generation 2 VM. The guest uses it as it would use a physical TPM, for example to hold a BitLocker key.
- **Guardian:** a pair of certificates, one to encrypt and one to sign, that protect a VM's vTPM key. A local guardian lives in the certificate store of a Hyper-V host.
- **Key protector:** a data block stored with the VM that names its guardians. It protects the vTPM's key.
- **Shielded VM:** a VM that a Host Guardian Service (HGS) approves hosts for. It needs an HGS. A VM with a vTPM and a local guardian only is not shielded.
- **BitLocker:** a Windows feature that encrypts a volume. It can keep its key in the TPM.
- **Recovery password:** a 48-digit number that unlocks a BitLocker volume when the TPM cannot.
- **Secure Boot:** a firmware setting that starts only signed boot software.
- **PowerShell Direct:** a way to run commands inside a VM from its Hyper-V host over the VM bus, with no network path ([chapter 24](24-install-a-windows-guest-without-the-console.md)).
- **SMB signing:** a setting that makes SMB messages carry a signature, so that a changed message is detected.

## Step 1: Create a guardian and turn on the virtual TPM

Read the VM's security settings first. Then stop the VM with `Stop-VM`, create a local guardian, build a key protector from it, give the key protector to the VM and turn on the vTPM. A VM must be off for these changes.

Stop the VM with `Stop-VM`, not with `Stop-ClusterGroup`. The cluster role goes Offline in both cases, but `Stop-ClusterGroup` also removes the VM from the node's Hyper-V. Then `Set-VMKeyProtector` and `Enable-VMTPM` find no VM.

```powershell
Get-VMSecurity -VMName poc-s2d-bm-vm-02 | Format-List TpmEnabled, Shielded, EncryptStateAndVmMigrationTraffic
Stop-VM -Name poc-s2d-bm-vm-02 -Force
New-HgsGuardian -Name hv-lab-guardian -GenerateCertificates
$kp = New-HgsKeyProtector -Owner (Get-HgsGuardian -Name hv-lab-guardian) -AllowUntrustedRoot
Set-VMKeyProtector -VMName poc-s2d-bm-vm-02 -KeyProtector $kp.RawData
Enable-VMTPM -VMName poc-s2d-bm-vm-02
Get-VMSecurity -VMName poc-s2d-bm-vm-02 | Format-List TpmEnabled, Shielded, EncryptStateAndVmMigrationTraffic
Start-VM -Name poc-s2d-bm-vm-02
```

Before the change, `Get-VMSecurity` showed `TpmEnabled` `False`, `Shielded` `False` and `EncryptStateAndVmMigrationTraffic` `False`. `New-HgsGuardian -GenerateCertificates` created an encryption certificate and a signing certificate, both with private keys, in the machine store `Cert:\LocalMachine\Shielded VM Local Certificates`. Their subjects read `Shielded VM Encryption Certificate (hv-lab-guardian) (<node>)` and `Shielded VM Signing Certificate ...`. The key protector held 5,199 bytes of raw data. After the change `Get-VMSecurity` showed `TpmEnabled` `True` and `Shielded` `False`.

The first attempt used `Stop-ClusterGroup`. Hyper-V then reported "Hyper-V was unable to find a virtual machine with name ...", and the VM kept `TpmEnabled` `False` and a key protector of 4 bytes. With `Stop-VM -Force` the cluster role showed Offline and the VM stayed registered on the node. `Start-VM` started it and the role came back Online.

Check the TPM inside the guest with PowerShell Direct:

```powershell
$cred = Get-Credential -UserName Administrator -Message 'Local Administrator of the VM'
Invoke-Command -VMName poc-s2d-bm-vm-02 -Credential $cred -ScriptBlock { Get-Tpm | Format-List TpmPresent, TpmReady, TpmEnabled }
```

The guest showed `TpmPresent` `True`, `TpmReady` `True` and `TpmEnabled` `True`. <!-- ev: vtpm -->

## Step 2: Encrypt the C: drive with BitLocker

BitLocker is a Windows feature that the guest does not have installed. Install it in the guest and restart the VM from the host. Then turn on BitLocker with the TPM as key protector.

```powershell
Invoke-Command -VMName poc-s2d-bm-vm-02 -Credential $cred -ScriptBlock { Install-WindowsFeature BitLocker -IncludeManagementTools }
Restart-VM -Name poc-s2d-bm-vm-02 -Force
```

The install returned `Success` `True` and a restart was needed. Then turn on BitLocker:

```powershell
Invoke-Command -VMName poc-s2d-bm-vm-02 -Credential $cred -ScriptBlock {
  Enable-BitLocker -MountPoint C: -EncryptionMethod XtsAes256 -UsedSpaceOnly -TpmProtector -SkipHardwareTest
}
```

The command failed with "Error HRESULT E_FAIL has been returned from a call to a COM component." The same request through `manage-bde -on C: ...` named the cause: "The TPM cannot be used to protect this volume. The TPM does not have an owner set." A new vTPM has no owner. `Initialize-Tpm` sets one:

```powershell
Invoke-Command -VMName poc-s2d-bm-vm-02 -Credential $cred -ScriptBlock { Initialize-Tpm }
```

The output showed `TpmReady` `True` and `RestartRequired` `False`. Run the `Enable-BitLocker` command again, then add a recovery password protector:

```powershell
Invoke-Command -VMName poc-s2d-bm-vm-02 -Credential $cred -ScriptBlock {
  Add-BitLockerKeyProtector -MountPoint C: -RecoveryPasswordProtector
  Get-BitLockerVolume -MountPoint C: | Format-List VolumeStatus, ProtectionStatus, EncryptionMethod, EncryptionPercentage, KeyProtector
}
```

`Add-BitLockerKeyProtector` prints the numerical recovery password once, as a warning in the console output. Copy it into a store that only the owners of the VM can read, at the moment it is shown. A password that scrolled by is gone from the output. Inside the booted guest, `manage-bde -protectors -get C:` prints it again.

`Get-BitLockerVolume` showed `FullyEncrypted`, `ProtectionStatus` `On`, `XtsAes256`, 100 percent, and the protectors `Tpm` and `RecoveryPassword`. The first poll already showed `FullyEncrypted`. <!-- ev: bitlocker -->

## Step 3: Copy the guardian certificates to the other nodes and live-migrate

Try a live migration of the VM to node 2:

```powershell
Move-ClusterVirtualMachineRole -Name poc-s2d-bm-vm-02 -Node s2d-bm-n2 -MigrationType Live
Get-WinEvent -LogName Microsoft-Windows-Hyper-V-VMMS-Admin -MaxEvents 5 | Where-Object Id -eq 21026 | Format-List TimeCreated, Message
```

The move failed with "Migration failed. Please check the event log for related events." Hyper-V event 21026 in `Microsoft-Windows-Hyper-V-VMMS-Admin` read "Virtual machine migration operation for 'poc-s2d-bm-vm-02' failed at migration destination 'S2D-BM-N2'". The VM stayed Online on node 1. Nodes 2 and 3 did not hold the guardian certificates. <!-- ev: migration-fails -->

Export the two certificates from node 1 with a random password that stays in memory, copy the files to each other node over the admin share, import them there and delete the files. The commands in this step hold the password in a variable and write it to no file.

```powershell
$pw = ConvertTo-SecureString -String ([guid]::NewGuid().ToString()) -AsPlainText -Force
$certs = Get-ChildItem 'Cert:\LocalMachine\Shielded VM Local Certificates' | Where-Object Subject -like '*hv-lab-guardian*'
New-Item -ItemType Directory -Path C:\Windows\Temp\hgs | Out-Null
$certs | ForEach-Object { Export-PfxCertificate -Cert $_ -FilePath "C:\Windows\Temp\hgs\$($_.Thumbprint).pfx" -Password $pw | Out-Null }
foreach ($n in 's2d-bm-n2','POC-S2D-BM-N3') {
  New-Item -ItemType Directory -Path "\\$n\C$\Windows\Temp\hgs" -Force | Out-Null
  Copy-Item C:\Windows\Temp\hgs\*.pfx "\\$n\C$\Windows\Temp\hgs\"
}
```

`Import-PfxCertificate -CertStoreLocation 'Cert:\LocalMachine\Shielded VM Local Certificates'` failed on nodes 2 and 3 with "Cannot find path 'Cert:\LocalMachine\Shielded VM Local Certificates' because it does not exist". The store exists only on a node where `New-HgsGuardian -GenerateCertificates` created it. Create the store and add the certificates with .NET, with the key storage flags `MachineKeySet` and `PersistKeySet`:

```powershell
foreach ($n in 's2d-bm-n2','POC-S2D-BM-N3') {
  Invoke-Command -ComputerName $n -ArgumentList $pw -ScriptBlock {
    param($pw)
    $flags = [System.Security.Cryptography.X509Certificates.X509KeyStorageFlags]'MachineKeySet,PersistKeySet'
    $store = New-Object System.Security.Cryptography.X509Certificates.X509Store('Shielded VM Local Certificates','LocalMachine')
    $store.Open('ReadWrite')
    foreach ($f in Get-ChildItem C:\Windows\Temp\hgs\*.pfx) {
      $store.Add((New-Object System.Security.Cryptography.X509Certificates.X509Certificate2($f.FullName, $pw, $flags)))
    }
    $store.Close()
    Remove-Item C:\Windows\Temp\hgs -Recurse -Force
    Get-ChildItem 'Cert:\LocalMachine\Shielded VM Local Certificates' | Format-Table Subject, HasPrivateKey
  }
}
Remove-Item C:\Windows\Temp\hgs -Recurse -Force
```

Both certificates showed `HasPrivateKey` `True` on both nodes. Then move the VM to each node in turn and back:

```powershell
foreach ($n in 's2d-bm-n2','POC-S2D-BM-N3','poc-s2d-bm-spik') {
  (Measure-Command { Move-ClusterVirtualMachineRole -Name poc-s2d-bm-vm-02 -Node $n -MigrationType Live }).TotalSeconds
}
```

The live migrations took 9 seconds to node 2, 9 seconds to node 3 and 6 seconds back to node 1. <!-- ev: certs-migration -->

The private keys of the guardian now sit in the certificate store of all three nodes. Any node can unlock the VM's TPM, and the copies are not in a key vault.

## Step 4: Fail the node over and check the VM

Put the VM on node 3 and stop that node's cluster service from node 1, as in [chapter 22](22-test-node-failover-in-the-cluster.md). Poll until the VM role is Online on another node.

```powershell
Move-ClusterVirtualMachineRole -Name poc-s2d-bm-vm-02 -Node POC-S2D-BM-N3 -MigrationType Live
$t = Get-Date
Stop-ClusterNode -Name POC-S2D-BM-N3
do { Start-Sleep -Seconds 3; $g = Get-ClusterGroup -Name poc-s2d-bm-vm-02 } until ($g.State -eq 'Online' -and $g.OwnerNode.Name -ne 'POC-S2D-BM-N3')
"Online on $($g.OwnerNode.Name) after $([int]((Get-Date) - $t).TotalSeconds) s"
```

Node 3 also held `sdn-vm-a`, `TestVM-01` and `TestVM-02`. The VM was Online on node 1 147 seconds after the stop command, and the other three roles moved to node 1 as well. The failover was a stop of the cluster service, not a power-off. The guest's boot time and an uptime of 4 minutes showed that the VM had restarted. Check the guest:

```powershell
Invoke-Command -VMName poc-s2d-bm-vm-02 -Credential $cred -ScriptBlock {
  Get-Tpm | Format-List TpmPresent, TpmReady
  Confirm-SecureBootUEFI
  Get-BitLockerVolume -MountPoint C: | Format-List VolumeStatus, ProtectionStatus, KeyProtector
}
Start-ClusterNode -Name POC-S2D-BM-N3
Get-ClusterNode
Get-VirtualDisk | Format-Table FriendlyName, HealthStatus
```

The guest showed `TpmPresent` `True`, `TpmReady` `True`, Secure Boot `True`, and C: `FullyEncrypted` with protection `On` and the protectors `Tpm` and `RecoveryPassword`. The VM started with no BitLocker recovery prompt. `Start-ClusterNode` returned node 3 to `Up`, and the four volumes were `Healthy`. <!-- ev: failover -->

## Step 5: Encrypt the VM state and the live migration traffic

`EncryptStateAndVmMigrationTraffic` makes Hyper-V encrypt the VM's saved state and the data of a live migration. The setting needs the VM off.

```powershell
Stop-VM -Name poc-s2d-bm-vm-02 -Force
Set-VMSecurity -VMName poc-s2d-bm-vm-02 -EncryptStateAndVmMigrationTraffic $true
Start-VM -Name poc-s2d-bm-vm-02
Get-VMSecurity -VMName poc-s2d-bm-vm-02 | Format-List TpmEnabled, EncryptStateAndVmMigrationTraffic, Shielded
foreach ($n in 's2d-bm-n2','POC-S2D-BM-N3','poc-s2d-bm-spik') {
  (Measure-Command { Move-ClusterVirtualMachineRole -Name poc-s2d-bm-vm-02 -Node $n -MigrationType Live }).TotalSeconds
}
```

`Get-VMSecurity` showed `TpmEnabled` `True`, `EncryptStateAndVmMigrationTraffic` `True` and `Shielded` `False`. A fully shielded VM needs a Host Guardian Service, and the lab used local guardians only. The live migrations after the change took 9 seconds to node 2, 7 seconds to node 3 and 4 seconds back to node 1. <!-- ev: encrypt-state -->

## Step 6: Harden the guest and check it after the moves

Set the guest's baseline through PowerShell Direct and read each setting before and after. The commands in this step read first, then set.

```powershell
Invoke-Command -VMName poc-s2d-bm-vm-02 -Credential $cred -ScriptBlock {
  Get-SmbServerConfiguration | Format-List EnableSMB1Protocol, RequireSecuritySignature
  Get-NetFirewallProfile | Format-Table Name, Enabled
  Get-MpPreference | Format-List DisableRealtimeMonitoring
  Get-Service Spooler -ErrorAction SilentlyContinue
  Set-SmbServerConfiguration -EnableSMB1Protocol $false -RequireSecuritySignature $true -Force
  Set-MpPreference -DisableRealtimeMonitoring $false
  $key = 'HKLM:\SYSTEM\CurrentControlSet\Control\SecurityProviders\SCHANNEL\Protocols\TLS 1.0\Server'
  New-Item -Path $key -Force | Out-Null
  New-ItemProperty -Path $key -Name Enabled -Value 0 -PropertyType DWord -Force | Out-Null
}
```

The guest read as follows before and after:

| Setting | Before | After |
|---|---|---|
| SMB1 server protocol (`EnableSMB1Protocol`) | `False` | `False` |
| SMB signing required (`RequireSecuritySignature`) | `False` | `True` |
| Windows Firewall, Domain, Private and Public | On | On |
| Defender real-time protection | On | On |
| TLS 1.0 server (`Enabled` under the registry key) | key absent | 0 |
| Print Spooler service | does not exist | does not exist |

Caption: Guest settings before and after step 6.

The Print Spooler service does not exist in this guest, so nothing was disabled. Then live-migrate the VM across all three nodes, as in step 5, and read the same settings again. <!-- ev: hardening -->

After the live migrations across all three nodes, every setting was unchanged: SMB signing required `True`, firewall on, Defender real-time protection on, TLS 1.0 server `Enabled` 0, BitLocker protection `On`, TPM ready `True` and Secure Boot `True`. <!-- ev: hardening-after-move -->

## What to expect

- **A clustered VM that you stop with `Stop-ClusterGroup` is unregistered from Hyper-V.** `Set-VMKeyProtector`, `Enable-VMTPM` and `Set-VMSecurity` then find no VM. Stop the VM with `Stop-VM` to change a security setting.
- **A vTPM VM cannot live-migrate to a node that lacks the guardian certificates.** The migration fails with event 21026 at the destination.
- **BitLocker needs an initialised TPM.** On a new vTPM, `Enable-BitLocker` fails with E_FAIL until `Initialize-Tpm` sets an owner.
- **The recovery password is printed once.** Save it when `Add-BitLockerKeyProtector` shows it.
- **The guardian's private keys exist on every node that can run the VM.** A backup and restore of a vTPM VM also needs the guardian certificates.

## Next steps

To clean up, the lab left the guardian `hv-lab-guardian` and its certificates on all three nodes, and the VM `poc-s2d-bm-vm-02` with a vTPM and an encrypted C: drive.

BitLocker and Credential Guard on the hosts are in [chapter 35](35-check-the-security-settings-of-the-hyper-v-hosts.md). The design requirements for this chapter, `HV-SEC-REQD-007` to `HV-SEC-REQD-011`, are in the [Security](reference-architecture.md#security) section of the reference architecture.

Next: [Harden the Hyper-V hosts with Secure Boot and BitLocker](43-harden-the-hyper-v-hosts-with-secure-boot-and-bitlocker.md).

## Where these come from

- No vendor documentation page is cited. The commands and results are from the lab run on the cluster `S2D-BM-CLUSTER`, recorded in the chapter's evidence file in the lab repository.
