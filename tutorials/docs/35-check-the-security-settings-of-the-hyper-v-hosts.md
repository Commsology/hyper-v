# Check the security settings of the Hyper-V hosts

<!-- evidence: executed -->

Read the security settings of the cluster nodes with one script and see which are on or open: Defender, firewall, SMB, WinRM, Credential Guard and BitLocker.

Chapter 35 of the series.

By the end of this chapter you will have:

- read the Microsoft Defender, firewall, SMB, WinRM, Credential Guard, TPM and BitLocker settings of every node;
- a table of what the lab cluster has set and what is open.

This chapter changes nothing on the nodes. It reads settings.

![Six host settings are checked on each node. Defender and the firewall are on. SMB1 is off but SMB signing is not required. WinRM allows basic authentication, unencrypted traffic and CredSSP. Credential Guard is not running. The BitLocker feature is not installed.](images/35/host-security.drawio.svg)

The diagram shows the settings and their state. Callout 1 is Microsoft Defender. Callout 2 is Windows Firewall. Callout 3 is SMB. Callout 4 is WinRM. Callout 5 is Credential Guard. Callout 6 is BitLocker. Each is a line of the script in step 1. [Download the editable diagram](images/35/host-security.drawio.svg). <!-- ev: diagram -->

## Before you begin

- You finished [chapter 14](14-join-the-nodes-and-create-a-failover-cluster.md): the nodes are in the domain and you can run commands on them.
- The script only reads settings. Run it on each node in an SSH session.

## Terms used in this tutorial

- **Credential Guard:** a Windows feature that uses virtualization-based security to protect credentials from theft by other processes.
- **BitLocker:** a Windows feature that encrypts a volume.
- **SMB signing:** a setting that makes SMB messages carry a signature, so that a changed message is detected.
- **CredSSP:** an authentication method that passes the user's credentials to a remote computer. The cluster commands in this series use it from the domain controller to the nodes.

## Step 1: Run the script

```powershell
$mp = Get-MpComputerStatus
"Defender: antivirus=$($mp.AntivirusEnabled) realtime=$($mp.RealTimeProtectionEnabled) signatureAgeDays=$($mp.AntivirusSignatureAge) tamper=$($mp.IsTamperProtected)"
$dg = Get-CimInstance -ClassName Win32_DeviceGuard -Namespace root\Microsoft\Windows\DeviceGuard
"DeviceGuard: configured=$($dg.SecurityServicesConfigured -join ',') running=$($dg.SecurityServicesRunning -join ',')"
Get-Tpm | Format-List TpmPresent,TpmReady
Get-NetFirewallProfile | Format-Table Name,Enabled
$smb = Get-SmbServerConfiguration
"SMB: signingRequired=$($smb.RequireSecuritySignature) encryptData=$($smb.EncryptData) smb1=$($smb.EnableSMB1Protocol)"
"WinRM: allowUnencrypted=$((Get-Item WSMan:\localhost\Service\AllowUnencrypted).Value) basic=$((Get-Item WSMan:\localhost\Service\Auth\Basic).Value) credssp=$((Get-Item WSMan:\localhost\Service\Auth\CredSSP).Value)"
Confirm-SecureBootUEFI
(Get-WindowsFeature BitLocker).InstallState
```

The script prints one line or table for each setting. <!-- ev: audit -->

## Step 2: Read the result

All three nodes of the lab cluster returned the same values, except the age of the Defender signatures.

| Setting | Value on the nodes | Meaning |
|---|---|---|
| Defender real-time protection | `True`; tamper protection `False` | Antivirus is on. Signature age was 0 days on two nodes and 6 days on the third. |
| Windows Firewall | `True` for the Domain, Private and Public profiles | The firewall is on. The security groups of the VPC filter traffic as well (`HV-SEC-REQD-001`). |
| SMB | signing required `False`, encryption `False`, SMB1 `False` | SMB1 is off. SMB messages are not signed and not encrypted. |
| WinRM service | `AllowUnencrypted` `true`, `Basic` `true`, `CredSSP` `true` | The user data of each node sets `AllowUnencrypted` and `Basic`. Basic authentication over unencrypted WinRM sends a password in the clear to port 5985. |
| Credential Guard | `SecurityServicesConfigured` `0`, `SecurityServicesRunning` `0` | Credential Guard is not configured and not running. |
| TPM and Secure Boot | TPM present and ready; Secure Boot `False` | The server has a TPM. Secure Boot is off. |
| BitLocker | the feature state is `Available`, and `Get-BitLockerVolume` does not exist | The BitLocker feature is not installed. |

Caption: Security settings of the three nodes.

The signature gap matches a warning in the cluster validation of [chapter 19](19-validate-the-failover-cluster.md): one Defender intelligence update was missing on two nodes. <!-- ev: result -->

## If it fails

- **`Get-MpComputerStatus` reports an error:** Microsoft Defender is not installed or its service is stopped; check the service `WinDefend`.
- **`Get-CimInstance` returns nothing for Win32_DeviceGuard:** the class is not present on that Windows build; the script prints blank values.

## Next steps

Credential Guard, BitLocker on a cluster shared volume, a virtual TPM for a VM, the removal of the administrator password from user data after the build, and narrowing CredSSP were not set up or tested. Each stays open under the security work of the reference architecture.

The security design requirements are in the [Security](reference-architecture.md#security) section of the reference architecture.

Next: [Test a zone loss with a witness in a third zone](31-test-a-zone-loss-with-a-witness-in-a-third-zone.md).

## Where these come from

No vendor page is cited. The settings and output come from the lab's own run of the script in step 1.
