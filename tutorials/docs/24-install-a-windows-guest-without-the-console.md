# Install a Windows guest in a Hyper-V VM without the console

<!-- evidence: executed where=S2D-BM-CLUSTER lab, eu-de date=2026-11-26 -->

Build a bootable Windows Server 2025 VM disk straight from the ISO with DISM and an unattend file, start the VM, and run commands in it with PowerShell Direct.

Time: 20 minutes. This is a chapter of the series "Run VMs on the lab". By the end you will have:

- a 60 GB VHDX on the cluster shared volume with Windows Server 2025 Standard (Server Core) applied to it;
- the VM `poc-s2d-bm-vm-02`, running, with the computer name `POC-S2D-BM-VM02`;
- a check, from the node, that runs a command inside the guest;
- the VM registered as a cluster role.

Chapter 20 boots a VM from the ISO and stops at the Windows Setup screen, because Setup needs a person at the console. This chapter skips Setup: it applies the Windows image to the virtual disk from the node, so the VM boots straight into an installed Windows.

![Seven steps on node 1: mount the ISO, create the VHDX, apply the Windows image and the boot files, write the unattend file, start the VM, run a command in the guest with PowerShell Direct, and register the VM as a cluster role.](images/24/unattended-install.drawio.svg)

The diagram shows the install flow, which runs on node 1 and never starts Windows Setup. The numbers are the steps of this chapter. Step 1 mounts the ISO and reads its four images. Step 2 creates the 60 GB VHDX with its partitions. Step 3 applies image 1 and runs `bcdboot`. Step 4 writes the unattend file. Step 5 creates and starts the VM. Step 6 runs a command in the guest with PowerShell Direct. Step 7 registers the VM as a cluster role. [Download the editable diagram](images/24/unattended-install.drawio.svg).
<!-- ev: diagram -->

## Before you begin

- Chapters 14 and 15 are done: the cluster `S2D-BM-CLUSTER` and its volume `S2D-CSV` exist.
- The file `C:\ClusterStorage\S2D-CSV\ISO\WS2025-eval.iso` exists. Chapter 20 step 2 downloads it.
- You are signed in to node 1, `poc-s2d-bm-spik`, as the domain administrator of `poc-s2d-bm.local`, in PowerShell run as administrator.
- Every step runs on node 1.

## Terms used in this tutorial

- **DISM (Deployment Image Servicing and Management):** the Windows tool that applies, captures and services Windows images. `Expand-WindowsImage` is its PowerShell command for applying an image.
- **install.wim:** the file on the Windows ISO that holds the Windows images, one per edition.
- **EFI system partition:** the small FAT32 partition that a UEFI computer reads at start-up to find the Windows boot loader. A Generation 2 VM starts with UEFI.
- **bcdboot:** the Windows tool that copies the boot files to the EFI system partition and creates the boot configuration.
- **Unattend file:** an XML file of answers that Windows reads during its first start, so the first start needs no input. Here it sets the computer name and the administrator password.
- **PowerShell Direct:** a Hyper-V feature that runs PowerShell inside a VM from its host. Microsoft's page says to use it "regardless of network configuration or remote management settings", so the guest needs no network.

## Step 1: Mount the ISO and list its Windows images

Mount the ISO from the shared volume and list the images in `install.wim`. The image number picks the edition in step 3.

```powershell
$iso = Mount-DiskImage -ImagePath C:\ClusterStorage\S2D-CSV\ISO\WS2025-eval.iso -PassThru
$d = ($iso | Get-Volume).DriveLetter; "ISO drive: $d"
Get-WindowsImage -ImagePath "${d}:\sources\install.wim" | Format-Table ImageIndex, ImageName, @{n="SizeGB";e={[math]::Round($_.ImageSize/1GB,1)}}
```

```text
ISO drive: D

ImageIndex ImageName                                                      SizeGB
---------- ---------                                                      ------
         1 Windows Server 2025 Standard Evaluation                          10.5
         2 Windows Server 2025 Standard Evaluation (Desktop Experience)       23
         3 Windows Server 2025 Datacenter Evaluation                        10.5
         4 Windows Server 2025 Datacenter Evaluation (Desktop Experience)     23
```
<!-- ev: images -->

The ISO held four images. Image 1, Standard Evaluation without the desktop (Server Core), is the smallest, at 10.5 GB.

## Step 2: Create the VHDX and its partitions

Create a 60 GB dynamic VHDX in a folder named for the VM, mount it on the node, and give it a GPT layout: an EFI system partition of 260 MB formatted FAT32, and a Windows partition formatted NTFS on the rest. `Initialize-Disk` with GPT adds a 16 MB Microsoft reserved partition by itself.

```powershell
$vm  = 'poc-s2d-bm-vm-02'
$dir = "C:\ClusterStorage\S2D-CSV\$vm"
New-Item -ItemType Directory -Path $dir -Force | Out-Null
$vhd = New-VHD -Path "$dir\$vm.vhdx" -SizeBytes 60GB -Dynamic
$disk = Mount-VHD -Path $vhd.Path -Passthru | Get-Disk
Initialize-Disk -Number $disk.Number -PartitionStyle GPT
$efi = New-Partition -DiskNumber $disk.Number -Size 260MB -GptType '{c12a7328-f81f-11d2-ba4b-00a0c93ec93b}'
Format-Volume -Partition $efi -FileSystem FAT32 -NewFileSystemLabel System | Out-Null
$efi | Add-PartitionAccessPath -AssignDriveLetter
$win = New-Partition -DiskNumber $disk.Number -UseMaximumSize -AssignDriveLetter
Format-Volume -Partition $win -FileSystem NTFS -NewFileSystemLabel Windows | Out-Null
Get-Partition -DiskNumber $disk.Number | Format-Table PartitionNumber, DriveLetter, Type, @{n='SizeGB';e={[math]::Round($_.Size/1GB,2)}}
```

```text
PartitionNumber DriveLetter Type     SizeGB
--------------- ----------- ----     ------
              1             Reserved   0.02
              2           E System     0.25
              3           F Basic     59.73
```
<!-- ev: partitions -->

The disk had three partitions: the reserved partition, the EFI system partition as `E:` and the Windows partition as `F:`, 59.73 GB.

## Step 3: Apply the Windows image and make the disk bootable

Apply image 1 to the Windows partition, then run `bcdboot` to put the UEFI boot files on the EFI system partition. The script finds the two drive letters from the partition types, so it does not depend on the letters in step 2.

```powershell
$disk = Get-VHD -Path C:\ClusterStorage\S2D-CSV\poc-s2d-bm-vm-02\poc-s2d-bm-vm-02.vhdx | Get-Disk
$win = (Get-Partition -DiskNumber $disk.Number | Where-Object Type -eq Basic).DriveLetter
$sys = (Get-Partition -DiskNumber $disk.Number | Where-Object Type -eq System).DriveLetter
$iso = (Get-DiskImage -ImagePath C:\ClusterStorage\S2D-CSV\ISO\WS2025-eval.iso | Get-Volume).DriveLetter
$t = Measure-Command { Expand-WindowsImage -ImagePath "${iso}:\sources\install.wim" -Index 1 -ApplyPath "${win}:\" | Out-Null }
"applied in $([math]::Round($t.TotalMinutes,1)) minutes"
bcdboot "${win}:\Windows" /s "${sys}:" /f UEFI
```

```text
applied in 2.2 minutes
Boot files successfully created.
```
<!-- ev: apply -->

The image was applied in 2.2 minutes, and `bcdboot` reported `Boot files successfully created`.

## Step 4: Write the unattend file

Windows reads `Windows\Panther\unattend.xml` on its first start. The file sets the computer name in the `specialize` pass, and in the `oobeSystem` pass it skips the first-start screens and sets the administrator password. Put the guest's administrator password in a file first, so it does not appear in your command history; the script reads the file and deletes it.

```powershell
$pw = Get-Content C:\Users\Administrator\guestpw.txt -Raw
$disk = Get-VHD -Path C:\ClusterStorage\S2D-CSV\poc-s2d-bm-vm-02\poc-s2d-bm-vm-02.vhdx | Get-Disk
$win = (Get-Partition -DiskNumber $disk.Number | Where-Object Type -eq Basic).DriveLetter
$xml = @"
<?xml version="1.0" encoding="utf-8"?>
<unattend xmlns="urn:schemas-microsoft-com:unattend">
  <settings pass="specialize">
    <component name="Microsoft-Windows-Shell-Setup" processorArchitecture="amd64" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS">
      <ComputerName>POC-S2D-BM-VM02</ComputerName>
    </component>
  </settings>
  <settings pass="oobeSystem">
    <component name="Microsoft-Windows-Shell-Setup" processorArchitecture="amd64" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS">
      <OOBE>
        <HideEULAPage>true</HideEULAPage>
        <SkipMachineOOBE>true</SkipMachineOOBE>
      </OOBE>
      <UserAccounts>
        <AdministratorPassword>
          <Value>$pw</Value>
          <PlainText>true</PlainText>
        </AdministratorPassword>
      </UserAccounts>
    </component>
    <component name="Microsoft-Windows-International-Core" processorArchitecture="amd64" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS">
      <InputLocale>en-US</InputLocale>
      <SystemLocale>en-US</SystemLocale>
      <UILanguage>en-US</UILanguage>
      <UserLocale>en-US</UserLocale>
    </component>
  </settings>
</unattend>
"@
New-Item -ItemType Directory -Path "${win}:\Windows\Panther" -Force | Out-Null
Set-Content -Path "${win}:\Windows\Panther\unattend.xml" -Value $xml -Encoding UTF8
Remove-Item C:\Users\Administrator\guestpw.txt
Get-Item "${win}:\Windows\Panther\unattend.xml" | Format-Table Name, Length
Dismount-VHD -Path C:\ClusterStorage\S2D-CSV\poc-s2d-bm-vm-02\poc-s2d-bm-vm-02.vhdx
Dismount-DiskImage -ImagePath C:\ClusterStorage\S2D-CSV\ISO\WS2025-eval.iso | Out-Null
"VHDX and ISO dismounted"
```

```text
Name         Length
----         ------
unattend.xml   1244

VHDX and ISO dismounted
```
<!-- ev: unattend -->

The file `unattend.xml` was 1,244 bytes, and the VHDX and the ISO were dismounted. The password is in the VHDX in plain text until the guest's first start. After that start, the guest's copy of `C:\Windows\Panther\unattend.xml` showed `<AdministratorPassword>*SENSITIVE*DATA*DELETED*</AdministratorPassword>` in place of the password.
<!-- ev: unattend-masked -->

## Step 5: Create and start the VM

Create a Generation 2 VM with the disk, fix its memory at 4 GB, give it 2 virtual processors, and start it.

```powershell
New-VM -Name poc-s2d-bm-vm-02 -Generation 2 -MemoryStartupBytes 4GB -VHDPath C:\ClusterStorage\S2D-CSV\poc-s2d-bm-vm-02\poc-s2d-bm-vm-02.vhdx -Path C:\ClusterStorage\S2D-CSV | Out-Null
Set-VM -Name poc-s2d-bm-vm-02 -StaticMemory -ProcessorCount 2
Start-VM -Name poc-s2d-bm-vm-02
Get-VM poc-s2d-bm-vm-02 | Format-Table Name, State, ProcessorCount, MemoryAssigned
```

```text
Name               State ProcessorCount MemoryAssigned
----               ----- -------------- --------------
poc-s2d-bm-vm-02 Running              2     4294967296
```
<!-- ev: vm -->

The VM was `Running` with 2 processors and 4 GB of memory.

## Step 6: Run a command in the guest with PowerShell Direct

Ask the guest for its computer name, edition and build, and retry every 20 seconds until Windows has finished its first start. The credential is the guest's local `Administrator` with the password from step 4.

```powershell
$cred = Get-Credential Administrator
$start = Get-Date
do {
  $r = Invoke-Command -VMName poc-s2d-bm-vm-02 -Credential $cred -ErrorAction SilentlyContinue -ScriptBlock {
    [pscustomobject]@{ Computer = $env:COMPUTERNAME; Caption = (Get-CimInstance Win32_OperatingSystem).Caption; Build = [Environment]::OSVersion.Version.ToString() }
  }
  if (-not $r) { Start-Sleep 20 }
} until ($r -or ((Get-Date) - $start).TotalMinutes -gt 15)
"PowerShell Direct answered after $([math]::Round(((Get-Date) - $start).TotalMinutes,1)) minutes"
$r | Format-List Computer, Caption, Build
```

```text
PowerShell Direct answered after 1.1 minutes

Computer : POC-S2D-BM-VM02
Caption  : Microsoft Windows Server 2025 Standard Evaluation
Build    : 10.0.26100.0
```
<!-- ev: psdirect -->

The guest answered 1.1 minutes after it started. Its computer name was `POC-S2D-BM-VM02`, from the unattend file, and it ran Windows Server 2025 Standard Evaluation, build 26100. The guest's own screen, read from the host through the VM's video device, showed the Server Core sign-in prompt:

![The VM's console: a LogonUI window on Server Core showing Press Ctrl-Alt-Del to unlock.](images/24/guest-console.png)

## Step 7: Make the VM a cluster role

Register the VM with the cluster, so that the cluster restarts it on the other node if node 1 fails.

```powershell
Add-ClusterVirtualMachineRole -VMName poc-s2d-bm-vm-02 | Format-Table Name, OwnerNode, State
```

```text
Name             OwnerNode        State
----             ---------        -----
poc-s2d-bm-vm-02 poc-s2d-bm-spik Online
```
<!-- ev: role -->

The role `poc-s2d-bm-vm-02` was `Online` on node 1. Hyper-V Manager on node 1 lists the VM as running:

![Hyper-V Manager connected to POC-S2D-BM-SPIK with poc-s2d-bm-vm-02 selected and Running.](images/24/hyperv-manager-vm02-summary.png)

## If it fails

- **`Initialize-Disk` leaves two reserved partitions:** a script that also creates the 16 MB Microsoft reserved partition gets a second one, because `Initialize-Disk` with GPT already made one. Dismount the VHDX, delete it, and run step 2 as written.
- **`Invoke-Command -VMName` says the credential is invalid:** the guest has not finished its first start, or the password differs from the unattend file. Wait and retry; the loop in step 6 retries for 15 minutes.
- **The VM starts to a UEFI boot error:** `bcdboot` did not run, or ran against the wrong partition. Mount the VHDX and run the `bcdboot` line from step 3 again.

## Next steps

The VM has a network adapter that is not connected to any switch. The next chapter connects it to the VPC network.

Next: [Connect a Hyper-V VM to the VPC with a VLAN interface](25-connect-a-hyper-v-vm-to-the-vpc-with-a-vlan-interface.md).

## Where these come from

- Manage Windows virtual machines with PowerShell Direct, Microsoft Learn: [https://learn.microsoft.com/en-us/windows-server/virtualization/hyper-v/powershell-direct](https://learn.microsoft.com/en-us/windows-server/virtualization/hyper-v/powershell-direct)
- Expand-WindowsImage, Microsoft Learn: [https://learn.microsoft.com/en-us/powershell/module/dism/expand-windowsimage](https://learn.microsoft.com/en-us/powershell/module/dism/expand-windowsimage)
- BCDBoot command-line options, Microsoft Learn: [https://learn.microsoft.com/en-us/windows-hardware/manufacture/desktop/bcdboot-command-line-options-techref-di](https://learn.microsoft.com/en-us/windows-hardware/manufacture/desktop/bcdboot-command-line-options-techref-di)
