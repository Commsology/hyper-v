# Create a highly available VM on a Hyper-V cluster

<!-- evidence: executed where=S2D-BM-CLUSTER lab, eu-de date=2026-11-26 -->

Create a Generation 2 VM on the Hyper-V cluster's shared volume, boot it from the Windows Server 2025 ISO and register it as a cluster role that can fail over.

Time: 30 minutes. This is the first chapter of the series "Run VMs on the lab". By the end you will have:

- a VM named `poc-s2d-bm-vm-01` with its virtual hard disk on the cluster shared volume `S2D-CSV`;
- the Windows Server 2025 evaluation ISO on that volume, attached to the VM;
- the VM registered as a cluster role, running on node 1;
- the Windows Server Setup screen on the VM's display.

The VM is not connected to the VPC network: chapter 16 prepares the network, chapter 25 gives a VM a VPC address, and chapters 26 and 27 put VMs on an SDN virtual network. The guest operating system is not installed: the chapter ends at the first Setup screen, because the install needs console input. Chapter 24 installs a guest without the console.

![The VM poc-s2d-bm-vm-01 runs on node 1 as a cluster role; its 60 GB virtual hard disk and the ISO in its DVD drive are files on the cluster shared volume S2D-CSV, which both nodes mount.](images/20/ha-vm.drawio.svg)

The diagram shows the VM after this chapter. Callout 1 is the cluster with both nodes Up (step 1). Callout 2 is the download of the ISO to the shared volume (step 2). Callout 3 is the virtual hard disk file on the shared volume (step 3). Callout 4 is the Generation 2 VM with an adapter that is not connected to a switch (step 4). Callout 5 is the DVD drive with the ISO, first in the boot order (step 5). Callout 6 is the cluster role, owned by node 1 (step 6). Callout 7 is the start of the role and the Setup screen (steps 7 to 9). [Download the editable diagram](images/20/ha-vm.drawio.svg).
<!-- ev: diagram -->

## Before you begin

- Chapters 14 and 15 are done. Both nodes are `Up` in `S2D-BM-CLUSTER`, and the pool and the volume `S2D-CSV` are healthy.
- You are signed in to node 1, `poc-s2d-bm-spik`, as the domain administrator of `poc-s2d-bm.local`, in a PowerShell window run as administrator. Sign in with a password. A key-only SSH session carries no network credentials, and cluster commands then fail with "Access is denied".
- The nodes reach the internet through the public gateway from chapter 11. Step 2 downloads about 8 GB.
- Every command in this chapter runs on node 1.

## Terms used in this tutorial

- **Generation 2 VM:** a Hyper-V VM that uses UEFI firmware, Secure Boot and SCSI devices for boot. Generation 2 supports Windows Server 2025 as a guest.
- **VHDX:** the virtual hard disk file format that Hyper-V uses. A dynamic VHDX starts small and grows as the guest writes data.
- **ISO:** a disk image file. Hyper-V presents it to the VM as a DVD.
- **Cluster shared volume (CSV):** a volume that every cluster node reads and writes at the same time. Each node sees it under `C:\ClusterStorage`.
- **Cluster role:** a workload that the cluster monitors and can restart on another node. A clustered VM is a role.
- **Secure Boot:** a UEFI feature that starts only boot loaders signed by a trusted authority. Hyper-V turns it on by default for Generation 2 VMs.
- **Msvm_Keyboard:** the Hyper-V management class that sends key presses to a VM, without a console window.

## Step 1: Check that the cluster is healthy

A VM role can only start on a node that is `Up`, and its disk lives on the shared volume. Check both first.

```powershell
Get-ClusterNode | Format-Table Name, State
Get-ClusterSharedVolume | Format-Table Name, State, OwnerNode
```

```text
Name            State
----            -----
poc-s2d-bm-spik    Up
s2d-bm-n2          Up

Name                            State OwnerNode
----                            ----- ---------
Cluster Virtual Disk (S2D-CSV) Online poc-s2d-bm-spik
```
<!-- ev: cluster-healthy -->

Both nodes were `Up`, and `S2D-CSV` was `Online`.

## Step 2: Download the Windows Server 2025 ISO to the shared volume

Put the ISO on the shared volume so that either node can attach it to the VM. Create an `ISO` folder and download the evaluation image from Microsoft with `curl.exe`, which Windows Server includes. Keep the command in the foreground: a download started in the background of an SSH session stopped when the session closed.

```powershell
New-Item -ItemType Directory -Path C:\ClusterStorage\S2D-CSV\ISO -Force | Out-Null
curl.exe -L -s --retry 3 -o C:\ClusterStorage\S2D-CSV\ISO\WS2025-eval.iso "https://go.microsoft.com/fwlink/?linkid=2345730&clcid=0x409&culture=en-us&country=us"
Get-ChildItem C:\ClusterStorage\S2D-CSV\ISO | Format-Table Name, Length
```

```text
Name                Length
----                ------
WS2025-eval.iso 8152356864
```
<!-- ev: iso-download -->

The file `WS2025-eval.iso` was 8,152,356,864 bytes.

## Step 3: Create the virtual hard disk on the shared volume

Create a 60 GB dynamic VHDX in a folder named for the VM. The disk file must be on the cluster's shared disk for the VM to be clustered, and Microsoft's Add-ClusterVirtualMachineRole page says so.

```powershell
New-VHD -Path C:\ClusterStorage\S2D-CSV\poc-s2d-bm-vm-01\poc-s2d-bm-vm-01.vhdx -SizeBytes 60GB -Dynamic | Format-List Path, VhdFormat, VhdType, Size, FileSize
```

```text
Path      : C:\ClusterStorage\S2D-CSV\poc-s2d-bm-vm-01\poc-s2d-bm-vm-01.vhdx
VhdFormat : VHDX
VhdType   : Dynamic
Size      : 64424509440
FileSize  : 4194304
```
<!-- ev: vhd-create -->
<!-- ev: cluster-role-needs-shared-disk -->

The disk was 60 GB (`Size` 64,424,509,440 bytes) and used 4 MB on the volume (`FileSize`).

## Step 4: Create the Generation 2 VM with no network connection

Create the VM with 4 GB of memory and the disk from step 3, then fix its memory at 4 GB and give it 2 virtual processors. `New-VM` without `-SwitchName` adds a network adapter that is not connected to any switch.

```powershell
New-VM -Name poc-s2d-bm-vm-01 -Generation 2 -MemoryStartupBytes 4GB -VHDPath C:\ClusterStorage\S2D-CSV\poc-s2d-bm-vm-01\poc-s2d-bm-vm-01.vhdx -Path C:\ClusterStorage\S2D-CSV | Format-Table Name, State, MemoryAssigned, Generation
Set-VM -Name poc-s2d-bm-vm-01 -ProcessorCount 2 -StaticMemory
Get-VMNetworkAdapter -VMName poc-s2d-bm-vm-01 | Format-Table Name, SwitchName, Connected
```

```text
Name             State MemoryAssigned Generation
----             ----- -------------- ----------
poc-s2d-bm-vm-01   Off              0          2

Name            SwitchName Connected
----            ---------- ---------
Network Adapter                False
```
<!-- ev: vm-create -->

The VM was `Off`, Generation 2. Its network adapter had no switch and `Connected` was `False`.

## Step 5: Attach the ISO and put the DVD first in the boot order

A Generation 2 VM created with `New-VM` has no DVD drive. Add one with the ISO, then set it as the first boot device.

```powershell
Add-VMDvdDrive -VMName poc-s2d-bm-vm-01 -Path C:\ClusterStorage\S2D-CSV\ISO\WS2025-eval.iso
Set-VMFirmware -VMName poc-s2d-bm-vm-01 -FirstBootDevice (Get-VMDvdDrive -VMName poc-s2d-bm-vm-01)
(Get-VMFirmware -VMName poc-s2d-bm-vm-01).BootOrder | ForEach-Object { $_.Device.Name }
```

```text
DVD Drive on SCSI controller number 0 at location 1
Hard Drive on SCSI controller number 0 at location 0
Network Adapter
```
<!-- ev: vm-dvd -->
<!-- ev: gen2-no-dvd -->

The boot order listed the DVD drive, then the hard drive, then the network adapter.

## Step 6: Register the VM as a cluster role

`Add-ClusterVirtualMachineRole` creates a clustered VM, a VM that the cluster can fail over to another node. The role starts `Offline`.

```powershell
Add-ClusterVirtualMachineRole -VMName poc-s2d-bm-vm-01 | Format-Table Name, OwnerNode, State
```

```text
Name             OwnerNode         State
----             ---------         -----
poc-s2d-bm-vm-01 poc-s2d-bm-spik Offline
```
<!-- ev: cluster-role -->
<!-- ev: cluster-role-def -->

The role `poc-s2d-bm-vm-01` was owned by node 1 and `Offline`.

## Step 7: Start the VM from the cluster

Start the role, not the VM directly, so that the cluster tracks its state.

```powershell
Start-ClusterGroup -Name poc-s2d-bm-vm-01 | Format-Table Name, OwnerNode, State
Start-Sleep -Seconds 20
Get-VM -Name poc-s2d-bm-vm-01 | Format-Table Name, State, Uptime, Status
```

```text
Name             OwnerNode        State
----             ---------        -----
poc-s2d-bm-vm-01 poc-s2d-bm-spik Online

Name               State Uptime           Status
----               ----- ------           ------
poc-s2d-bm-vm-01 Running 00:00:20.1630000 Operating normally
```
<!-- ev: vm-start -->

The role was `Online` and the VM was `Running`. At this point the VM's screen showed the UEFI boot summary with "The boot loader failed" for the DVD, because the Windows boot loader waits for a key press that nobody sent. Step 8 sends it.

Failover Cluster Manager lists the role under **Roles**. Look at the **Type** column, `Virtual Machine`, the **Status** and the **Owner Node**. The picture shows the lab today, with the VMs of later chapters in the list; select `poc-s2d-bm-vm-01` to see the details pane.

![Failover Cluster Manager, Roles (18): poc-s2d-bm-vm-01 selected, type Virtual Machine, Running, owner node poc-s2d-bm-spik. Other roles in the list include poc-s2d-bm-vm-02, sdn-vm-a and sdn-vm-b. The details pane shows the VM with 4096 MB assigned memory.](images/20/console-fcm-roles.png)

## Step 8: Restart the VM and press a key to boot from the ISO

The Windows boot loader on the ISO prints "Press any key to boot from CD or DVD" and waits a few seconds. Restart the VM, then send the Enter key to it through `Msvm_Keyboard` for 20 seconds. `PressKey` holds the key down, so each press is followed by `ReleaseKey`. The virtual-key code for Enter is 13.

```powershell
$vmName = 'poc-s2d-bm-vm-01'
Stop-VM -Name $vmName -TurnOff -Force
Start-VM -Name $vmName
$id = (Get-VM $vmName).Id.ToString().ToUpper()
$kb = Get-CimInstance -Namespace root\virtualization\v2 -ClassName Msvm_Keyboard -Filter "SystemName='$id'"
$stop = (Get-Date).AddSeconds(20)
while ((Get-Date) -lt $stop) {
    Invoke-CimMethod -InputObject $kb -MethodName PressKey -Arguments @{keyCode=[uint32]13} | Out-Null
    Start-Sleep -Milliseconds 80
    Invoke-CimMethod -InputObject $kb -MethodName ReleaseKey -Arguments @{keyCode=[uint32]13} | Out-Null
    Start-Sleep -Milliseconds 150
}
```
<!-- ev: boot-key -->
<!-- ev: presskey -->

The commands printed nothing. The VM stayed `Running` and its cluster role stayed on node 1. `Stop-VM -TurnOff` keeps the VM registered on the node, which is why this step stops the VM and not the role. Stopping the role makes Hyper-V forget the VM on that node until the role starts again.

## Step 9: Save the VM's screen and check that Windows Setup is showing

Hyper-V can return a picture of a VM's display without a console window. Save it to a PNG file. The picture is returned as raw 16-bit pixels, 800 by 600.

```powershell
$vm  = Get-CimInstance -Namespace root\virtualization\v2 -ClassName Msvm_ComputerSystem -Filter "ElementName='poc-s2d-bm-vm-01'"
$svc = Get-CimInstance -Namespace root\virtualization\v2 -ClassName Msvm_VirtualSystemManagementService
$set = Get-CimAssociatedInstance -InputObject $vm -ResultClassName Msvm_VirtualSystemSettingData | Where-Object VirtualSystemType -eq 'Microsoft:Hyper-V:System:Realized'
$r   = Invoke-CimMethod -InputObject $svc -MethodName GetVirtualSystemThumbnailImage -Arguments @{TargetSystem=$set; WidthPixels=[uint16]800; HeightPixels=[uint16]600}
Add-Type -AssemblyName System.Drawing
$bmp = New-Object System.Drawing.Bitmap(800,600,[System.Drawing.Imaging.PixelFormat]::Format16bppRgb565)
$bd  = $bmp.LockBits((New-Object System.Drawing.Rectangle(0,0,800,600)),[System.Drawing.Imaging.ImageLockMode]::WriteOnly,$bmp.PixelFormat)
[System.Runtime.InteropServices.Marshal]::Copy($r.ImageData,0,$bd.Scan0,$r.ImageData.Length)
$bmp.UnlockBits($bd)
$bmp.Save('C:\Windows\Temp\poc-s2d-bm-vm-01.png',[System.Drawing.Imaging.ImageFormat]::Png)
Get-VM -Name poc-s2d-bm-vm-01 | Format-Table Name, State, Status
Get-ClusterGroup -Name poc-s2d-bm-vm-01 | Format-Table Name, OwnerNode, State
```

```text
Name               State Status
----               ----- ------
poc-s2d-bm-vm-01 Running Operating normally

Name             OwnerNode        State
----             ---------        -----
poc-s2d-bm-vm-01 poc-s2d-bm-spik Online
```
<!-- ev: setup-screen -->

The saved picture showed the Windows Server Setup window with "Select language settings".

![The Windows Server Setup window on the VM's display, showing Select language settings with English (United States) selected.](images/20/windows-server-setup-language.png)

The VM was `Running` and its role `Online` on node 1.

## If it fails

- **The screen shows "Virtual Machine Boot Summary" and "The boot loader failed" for the SCSI DVD.** The boot loader did not get a key press in time. Repeat step 8.
- **`Get-VM` or `Set-VMFirmware` says Hyper-V was unable to find the VM.** The cluster role is stopped, and Hyper-V does not list a clustered VM that is offline on that node. Run `Start-ClusterGroup -Name poc-s2d-bm-vm-01`, or use `Stop-VM -TurnOff` when you only need the VM off.
- **`Add-ClusterVirtualMachineRole` fails when run from another computer.** Microsoft's page says the cmdlet cannot run remotely without CredSSP. Run it on a node, as in this chapter.
- **The ISO file is smaller than 8,152,356,864 bytes.** The download stopped early. Delete the file and run the `curl.exe` command from step 2 again, in the foreground.

## Next steps

Leave `poc-s2d-bm-vm-01` running. Chapters 21 to 23 use it. The lab's resources are removed together in the last chapter of the series.

- [Live-migrate a VM between Hyper-V nodes](21-live-migrate-a-vm-between-nodes.md) moves this running VM to node 2 and back.

## Where these come from

- Add-ClusterVirtualMachineRole, Microsoft Learn: [https://learn.microsoft.com/en-us/powershell/module/failoverclusters/add-clustervirtualmachinerole](https://learn.microsoft.com/en-us/powershell/module/failoverclusters/add-clustervirtualmachinerole)
- Should I create a generation 1 or 2 virtual machine in Hyper-V, Microsoft Learn: [https://learn.microsoft.com/en-us/windows-server/virtualization/hyper-v/plan/should-i-create-a-generation-1-or-2-virtual-machine-in-hyper-v](https://learn.microsoft.com/en-us/windows-server/virtualization/hyper-v/plan/should-i-create-a-generation-1-or-2-virtual-machine-in-hyper-v)
- PressKey method of the Msvm_Keyboard class, Microsoft Learn: [https://learn.microsoft.com/en-us/windows/win32/hyperv_v2/presskey-msvm-keyboard](https://learn.microsoft.com/en-us/windows/win32/hyperv_v2/presskey-msvm-keyboard)
