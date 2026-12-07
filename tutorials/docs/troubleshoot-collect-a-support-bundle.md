# How do I collect a support bundle for the Hyper-V cluster?

<!-- evidence: executed -->

A support case needs the cluster's logs and storage state. Get-SDDCDiagnosticInfo collects them from all nodes into one ZIP file. This page gives the commands.

![Collection flow: the module comes from the PowerShell Gallery to node 1, node 1 gathers logs and state from nodes 2 and 3 and writes one ZIP file, and the ZIP goes to the support case.](images/ts/troubleshoot-collect-a-support-bundle.drawio.svg)

The diagram shows where the bundle comes from. Callout 1 is the PowerShell Gallery, the source of the `PrivateCloud.DiagnosticInfo` module, version 1.1.38 on the lab cluster. Callout 2 is node 1, where the module is saved and imported and where `Get-SDDCDiagnosticInfo` runs and gathers the logs and state of the other nodes. Callout 3 is the ZIP file that the run writes, which is about 248 MB with 1,649 files. Callout 4 is the support case that the ZIP is attached to. [Download the editable diagram](images/ts/troubleshoot-collect-a-support-bundle.drawio.svg).

## Terms used in this page

- **SDDC (Software-Defined DataCenter):** the group of Windows Server features, such as Storage Spaces Direct, that `Get-SDDCDiagnosticInfo` reports on.
- **PowerShell Gallery:** Microsoft's public store of PowerShell modules.
- **Module:** a package of PowerShell commands. `PrivateCloud.DiagnosticInfo` is the module that provides `Get-SDDCDiagnosticInfo`.
- **Support bundle:** the ZIP file of cluster logs, event logs and storage state that a support case needs.

## What's happening

The `PrivateCloud.DiagnosticInfo` module on the PowerShell Gallery provides `Get-SDDCDiagnosticInfo`. Its own help text states that it gets "state and diagnostic information for all Software-Defined DataCenter (SDDC) features", can be run from one of the nodes of the cluster, and saves the results to a ZIP archive. On the lab cluster, the nodes run IBM's stock Windows Server 2025 image, the module was not installed on any of them, and `Get-Command Get-SDDCDiagnosticInfo` returned nothing. <!-- ev: absent -->

## Why it's happening

A node has no `Get-SDDCDiagnosticInfo` until the module is added from the PowerShell Gallery. `Find-Module -Name PrivateCloud.DiagnosticInfo` on node 1 returned version 1.1.38, published on 29 September 2022, from the `PSGallery` repository. The node reached the gallery over its outbound connection. <!-- ev: gallery -->

## How to fix it

1. Download the module to a temporary folder on one node, without installing it, and import it from there:

   ```powershell
   [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
   Save-Module -Name PrivateCloud.DiagnosticInfo -Path C:\Windows\Temp\sddc-module -Force
   Import-Module C:\Windows\Temp\sddc-module\PrivateCloud.DiagnosticInfo
   ```

   On the lab cluster the command saved version 1.1.38 and the import succeeded. <!-- ev: save -->

2. Run the collection on that node. Put the ZIP prefix outside the temporary path:

   ```powershell
   Get-SDDCDiagnosticInfo -TemporaryPath C:\Windows\Temp\sddc-out -ZipPrefix C:\Windows\Temp\SDDC -HoursOfEvents 1
   ```

   `-TemporaryPath` is the folder where the cmdlet gathers the files. `-ZipPrefix` is the start of the ZIP file name, and `-HoursOfEvents 1` limits the event logs to the last hour.

3. Read the result. On the lab cluster the run took about 5.5 minutes on a three-node cluster. It wrote `SDDC-S2D-BM-CLUSTER-20261203-0920.ZIP` of 260,469,468 bytes (about 248 MB) with 1,649 files, 2.17 GB uncompressed, and then removed the temporary folder. <!-- ev: run -->

   The ZIP holds one folder for each node (`Node_<name>`) and files for the cluster. It contains the cluster log and the cluster health log of each node, the Windows event logs of each node (559 `.evtx` files), and the state of the cluster, the pool, the virtual disks, the volumes and the physical disks as `.XML` files. The file `0_CloudHealthSummary.log` is the first file to read. On the lab cluster it reported 3 of 3 nodes up, 4 of 4 volumes and 4 of 4 virtual disks healthy, 12 of 12 physical disks healthy, and "No storage jobs were present at the time of the gather". <!-- ev: contents -->

4. Copy the ZIP file off the node and attach it to the support case. The ZIP holds the cluster logs and Windows event logs of every node, so review its contents before you send it outside your organisation.

A first run on the lab cluster used `-ZipPrefix C:\Windows\Temp\sddc-out\SDDC`, inside the `-TemporaryPath` folder. It ended with "Content remains available at C:\Windows\Temp\sddc-out\", and the ZIP held 35 files and no node folders. The second run, with the prefix outside the temporary path, produced the complete ZIP. <!-- ev: prefix -->

## Next steps

- Attach the ZIP to the support case, after you review its contents.
- Read `0_CloudHealthSummary.log` in the ZIP first; it summarises the nodes, volumes and disks.
- Read [Check limits and support for Hyper-V on IBM Cloud VPC](reference-limits-and-support.md) to see which faults go to IBM and which go to Microsoft.

## Where these come from

- The help text of `Get-SDDCDiagnosticInfo` and the `PrivateCloud.DiagnosticInfo` module on the PowerShell Gallery, read on the lab cluster.
- The lab's own runs on the three-node cluster, recorded in the evidence file of this page. No vendor page was cited for this procedure.
