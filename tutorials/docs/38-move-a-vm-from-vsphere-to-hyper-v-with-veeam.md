# Move a VMware vSphere VM to Hyper-V with Veeam VBR


Back up a VM on VMware vSphere with Veeam VBR, start it on a Hyper-V host with Instant Recovery, and migrate its disks to the host's storage.

Chapter 38 of the series.

By the end of this chapter you will have:

- a backup of a vSphere VM in a VBR repository;
- the VM running on a Hyper-V host as a generation 2 VM, started by Instant Recovery;
- the VM's disks migrated to files on the Hyper-V host's volume, with the VM still running;
- the result of a full VM restore across platforms, which VBR refused.

![A Linux VM on the ESXi host esx000 in vSphere is backed up by the VBR server in the vbr131-lab-vpc VPC through the VMware backup proxy in NBD mode to a repository. Instant Recovery starts the VM on the standalone Hyper-V host POC-S2D-BM-REPL, and a migration moves its disks to V:\vbr-xplat. A full VM restore with Start-VBRHvRestoreVM was refused. A cluster node as the target is not covered.](images/38/vsphere-to-hyper-v.drawio.svg)

The diagram shows the route. Callout 1 is the backup of the vSphere VM (step 1). Callout 2 is Instant Recovery to the Hyper-V host (step 2). Callout 3 is the migration of the disks (step 3). The icon labelled Refused is the full restore that VBR refused (step 2). The legend lists what the route did not cover. [Download the editable diagram](images/38/vsphere-to-hyper-v.drawio.svg). 

## Before you begin

- You finished [chapter 36](36-back-up-and-restore-a-clustered-vm-with-veeam.md): the VBR server `vbr131-ga-srv-01` and the repository `vbr131-hv-repo` exist.
- A vCenter added to VBR, with its ESXi host. The lab uses the vCenter `10.134.54.3` and the host `esx000.vmwnfs.ibmcloud.priv`.
- A Hyper-V host added to VBR as a Windows server and as a Hyper-V server, with a volume for the VM. The lab uses the standalone host `POC-S2D-BM-REPL` and the folder `V:\vbr-xplat`. The target is a standalone host, not a cluster node.
- A VM on vSphere to move. The lab uses `vbr-xplat-lin01`, an Ubuntu 24.04 VM with 45 GB of disks and no network adapter connected. The VM was first made by restoring a Hyper-V VM backup to vSphere with Instant Recovery, so it did not start as a native vSphere VM.
- PowerShell 7 on the VBR server, with the module `Veeam.Backup.PowerShell` loaded and a connection to the VBR server open.

## Terms used in this tutorial

- **Instant Recovery:** VBR starts a VM straight from its backup file, which a VBR component presents to the hypervisor as storage, and the VM runs while its data is still in the repository.
- **Migration to production:** the step after Instant Recovery that copies the running VM's disks to permanent storage and switches the VM to them.
- **Cross-platform restore:** restoring a backup of a VM from one hypervisor to another. VBR converts the disks and adjusts the guest so that it boots on the new hypervisor.
- **NBD mode:** a transport mode in which the VMware backup proxy reads the VM's disks over the network from the ESXi host.
- **Generation 2 VM:** a Hyper-V VM that starts from UEFI firmware.
- **Heartbeat:** the signal that a running Hyper-V VM sends to its host. The state `OK` means the guest answered.

## What changes in the VM for a reader from VMware

VBR converts the VM while it starts it on Hyper-V. The recorded changes are:

- The VM on vSphere used an LSI Logic SAS controller. On Hyper-V the VM ran as a generation 2 VM with its two disks on SCSI.
- VBR logged `Guest OS settings were modified successfully` and, in the same session, `Failed to modify disks`. The VM ran with the heartbeat `OK`.
- The VM has no network adapter connected, so the guest's network was not checked.


## Step 1: Back up the VM on vSphere

```powershell
$vm = Find-VBRViEntity -Server (Get-VBRServer -Type VC) -Name 'vbr-xplat-lin01' | ? Type -eq 'Vm'
$j = Add-VBRViBackupJob -Name vbr-xplat-vi -BackupRepository (Get-VBRBackupRepository -Name vbr131-hv-repo) -Entity $vm
Start-VBRJob -Job $j
```

The run ended with `Success` in 4.5 minutes, with the VMware backup proxy on the VBR server in `nbd` mode. 

## Step 2: Start Instant Recovery on the Hyper-V host

`Start-VBRHvRestoreVM`, the command that restores a Hyper-V backup to a host, refused the vSphere restore point with `Platform EVmware is not supported.` A full VM restore across platforms was refused in both directions. Instant Recovery works. The VM keeps its disks in the repository for now, gets a new VM ID, has its network adapters off and starts at once.

```powershell
$rp2 = Get-VBRRestorePoint -Backup (Get-VBRBackup -Name vbr-xplat-vi) | Sort CreationTime | Select -Last 1
$h = Get-VBRServer -Type HvServer | ? Id -eq '<ID of the directly added POC-S2D-BM-REPL entry>'
Start-VBRHvInstantRecovery -RestorePoint $rp2 -Server $h -Path 'V:\vbr-xplat' -VMName 'vbr-xplat-lin01-hv' -PreserveVmID $false -NICsEnabled $false -PowerUp $true -Reason '<reason>'
```

After SCVMM was added to VBR, `Get-VBRServer -Name` returned two entries for this host, so the command picks the direct entry by its ID. The command warned `Network "vSwitch-External" selected for appliance`. The session mounted the VHDX files at 15:13:36 UTC, logged the warning `Failed to modify disks` and `Guest OS settings were modified successfully`, and started the VM at 15:24:18, 11 minutes after the mount. The VM ran as a generation 2 VM with its two disks on SCSI and the heartbeat `OK`. 

## Step 3: Migrate the disks to the host's storage

```powershell
Start-VBRHvInstantRecoveryMigration -InstantRecovery (Get-VBRInstantRecovery | ? VMName -eq 'vbr-xplat-lin01-hv')
```

The session logged both disks restored and `Restore completed successfully` at 15:26:10 UTC, under 2 minutes, and ended with `Warning`, from the disk warning of step 2. The VM then ran from `V:\vbr-xplat\disk0.vhdx` and `V:\vbr-xplat\disk1.vhdx` with the heartbeat `OK`, and no Instant Recovery remained. 

## Move a Windows VM onto the cluster

The route of steps 1 to 3 ended on a standalone host. A second run moved a VM that began on vSphere, a Windows Server 2022 VM, onto the cluster node `poc-s2d-bm-spik`. The folder was on the cluster shared volume, and VBR registered the VM as a cluster role.

```powershell
Start-VBRHvInstantRecovery -RestorePoint $rp -Server $node -Path 'C:\ClusterStorage\S2D-CSV\hv-mig' -VMName 'hv-mig-win01' -NICsEnabled $true -PowerUp $true -RegisterAsClusterResource -Reason '<reason>'
Connect-VMNetworkAdapter -VMName hv-mig-win01 -SwitchName vSwitch-External
Start-VBRHvInstantRecoveryMigration -InstantRecovery (Get-VBRInstantRecovery | ? VMName -eq 'hv-mig-win01')
Move-ClusterVirtualMachineRole -Name hv-mig-win01 -Node s2d-bm-n2 -MigrationType Live
```

The results were:

- The backup of the vSphere VM ended with `Success` in 3 min 29 s.
- Instant Recovery mounted the disk and started the VM in about 3 minutes. The VM ran as a generation 2 VM and the log did not show `Failed to modify disks`. 
- The VM came up with its adapter not connected to a switch. VBR's network mapping option applies to agent computers only, so `Connect-VMNetworkAdapter` connected the adapter.
- The migration to the cluster volume took 1 min 36 s and ended with `Success`. The log lines `VM has been registered in cluster successfully` and `Restore completed successfully` followed, and `IsClustered` changed to `True`.
- The live migration to `s2d-bm-n2` took 9 s. The Hyper-V event 20415 reported a blackout time of 1.3 seconds. 

**Registering the VM by hand failed.** `Add-ClusterVirtualMachineRole` ended with `Access is denied`, from a PowerShell remoting session and from a task that ran as SYSTEM on the node. The VM was removed and restored again with `-RegisterAsClusterResource`, which worked.

## Convert with SCVMM 2025 instead of Veeam

SCVMM 2025 has its own conversion, `New-SCV2V`. It needs the vCenter and the ESXi hosts in SCVMM, a source VM that is powered off, has no snapshots, no IDE disks, no VMware Tools and is not on vSAN storage, and a target path that is a cluster shared volume folder. The conversion ran in the lab on the third attempt, and this section records the two failures before it and what fixed them.

- The system requirements page for VMM 2025 lists vCenter 7.0 and 8.0 and ESX/ESXi 7.0 and 8.0 (page updated 11 May 2026). The lab vCenter is 8.0.3, and SCVMM accepted it with the status `Responding`. 
- The source VM `hv-scvmm-src-01` was an Ubuntu 24.04 VM with one 10 GB thin disk on a paravirtual SCSI controller, on an NFS datastore, in its own folder, with the VMware Tools purged (`toolsNotInstalled`). 
- The SCVMM server could not resolve the vCenter name, so the first `Add-SCVirtualizationManager` failed with `ComputerNameCannotBeResolved`. It worked after the vCenter and ESXi host names were added to the hosts file of the SCVMM server. 
- `Add-SCVMHost` refused the ESXi host because it belongs to a vCenter cluster (`AMCannotAddClusterNode`). `Add-SCVMHostCluster` added the cluster and its three hosts, with the vCenter account as the Run As account. 
- `New-SCV2V` to the node `poc-s2d-bm-spik` needed the target folder on the cluster shared volume to exist (`VmClusterTargetPathNotValid`). With the folder in place the job failed at 33% with `AMVMWareHostNotAssociated`: SCVMM had no credentials for the ESXi host. 
- A second run used the ESXi root accounts. `Set-SCVMHostCluster -VMHostManagementCredential` failed in about a second with each of the three root accounts, because SCVMM sent a WinRM request to port 22 and the ESXi SSH service logged `banner exchange: invalid format` from the SCVMM server. `Register-SCVMHost` with the root account and the host key (ECDSA, RSA and key-only forms) ended with the job `Associate Host` `Completed`, but the host stayed `Limited` with `CredentialsNeeded` `True` and no stored SSH key, and `New-SCV2V` failed again with `AMVMWareHostNotAssociated`. 
- The third run found the fix. The ESXi host is associated over HTTPS, not SSH. `Register-SCVMHost -VMHost <host> -Credential <Run As account with the root login of that host> -TCPPort 443 -Certificate <output of Get-SCCertificate -ComputerName <host> -TCPPort 443>` set the host to `OK` with `CredentialsNeeded` `False`, and `New-SCV2V` then ran. Each ESXi host takes its own Run As account, so the different root passwords do not matter, and no cluster-wide credential is needed. The same command with the vCenter administrator account failed with `InvalidLogin`, because the vCenter single sign-on account is not a login on the host. 
- The first `New-SCV2V` of the third run failed in about 6 seconds with `HostAgentDnsResolutionFailed` (2944). The Hyper-V node `poc-s2d-bm-spik`, not the SCVMM server, downloads the disk from the ESXi host: the ESXi log shows a login of `root` from the node's address. The node could not resolve the ESXi host name. After a hosts-file entry for the ESXi host on the node, the job ran to 100% in about 2 minutes and ended `SucceedWithInfo`. 
- The converted VM is generation 1 with 2 virtual processors, 1024 MB of memory and one 10 GB VHD on an IDE controller, in the folder given with `-Path`, and it is powered off. SCVMM made it a clustered role. 
- A failed job leaves a stub VM `hv-scvmm-src-01` on the node, with a cluster role. Remove it with `Remove-SCVirtualMachine`, then `Remove-ClusterGroup -RemoveResources` and `Remove-VM` on the node. `Remove-SCVirtualMachine` on the converted VM also left its cluster role on the node, which was removed the same way. 

To repeat the run, add the vCenter and the ESXi cluster with `Add-SCVirtualizationManager` and `Add-SCVMHostCluster`, then register each ESXi host with `Register-SCVMHost`, its own root Run As account, port 443 and its certificate, put the ESXi host names in the hosts file of the Hyper-V node, and create the target folder on the cluster shared volume. SSH was running on the ESXi host during the run, so whether the conversion works with SSH off is not tested. The generation 1 VM was not started, so the guest after the conversion is not recorded.

## The route back to vSphere

The same VBR server moved the VM the other way, from a Hyper-V backup to vSphere, in the same way. Instant Recovery to vSphere and its migration worked, and a full restore did not: `Start-VBRRestoreVM` refused the Hyper-V restore point with `Unknown restore point type`. 

Instant Recovery to vSphere mounts the backup on the ESXi host over NFS from the VBR server. The first attempt failed after 2 minutes with `Failed to add NFS datastore for NFS host '10.251.0.4'`, until the security group of the VBR server allowed TCP and UDP 111, 1058 and 2049 from the subnets of the ESXi hosts. The VM was converted and booted in 4.5 minutes, and its Quick Migration job ended with `Success` in 5 minutes. 

![Console of vbr-xplat-lin01 on ESXi: Ubuntu systemd boot messages](images/38/63-hyper-v-xplat-vsphere-console.png)

![Quick Migration Job: vbr-xplat-lin01, duration 05:00, processed 45 GB, read 3 GB, Success](images/38/63-hyper-v-xplat-quick-migration.png)

## If it fails

- **`Platform EVmware is not supported.`:** use Instant Recovery (step 2). A full VM restore across platforms is refused.
- **`Get-VBRServer -Name` returns two entries for the host:** pick the directly added entry by its ID, as in step 2.
- **`Failed to add NFS datastore` on a restore to vSphere:** open TCP and UDP 111, 1058 and 2049 from the ESXi subnets to the VBR server.

## Next steps

The design requirements for moving VMs from VMware, `HV-MGT-REQD-018` to `HV-MGT-REQD-020`, are in the [Move VMs from VMware vSphere](reference-architecture.md#move-vms-from-vmware-vsphere) section of the reference architecture.

To clean up, delete the VM `vbr-xplat-lin01-hv` and the folder `V:\vbr-xplat` on the host, and the job `vbr-xplat-vi` with its backup. After the SCVMM attempt, remove the vCenter cluster, the vCenter and the Run As account from SCVMM, and the hosts-file lines from the SCVMM server.

## Where these come from

- Lab record: [cross-platform move](https://github.com/commsology/veeam-vbr-13-1/blob/main/evidence/63-hyper-v-xplat.md), in the repository `commsology/veeam-vbr-13-1`.
- Microsoft Learn, [System requirements for Virtual Machine Manager](https://learn.microsoft.com/en-us/system-center/vmm/system-requirements?view=sc-vmm-2025), section VMware servers in the VMM fabric.
- No Veeam documentation page is cited. The commands and results are from the lab run.
