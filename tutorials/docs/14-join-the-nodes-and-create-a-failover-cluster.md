# Join the nodes and create a Windows failover cluster

<!-- evidence: blocked reason="step 8 now gives the witness share least-privilege access, which has not run; the rebuild runs it" -->

Join both nodes to the domain, install Hyper-V and failover clustering, and create a two-subnet cluster with a least-privilege file share witness.

Chapter 14 of the series.

By the end of this chapter you will have:

- both nodes joined to `poc-s2d-bm.local`, with DNS pointing at the domain controller;
- Hyper-V and Failover Clustering installed on both nodes;
- the cluster `S2D-BM-CLUSTER` with one IP address in each node subnet;
- a file share witness whose share only the cluster's computer account and Administrators can use;
- a cluster with no automatic sites, so that chapter 15 can enable Storage Spaces Direct.

This chapter does not enable Storage Spaces Direct. Chapter 15 does.

![The cluster platform: node 1 and node 2 in two zones, each in a host subnet with a cluster IP and a /32 route to the node; a management subnet in a third zone with the witness VSI and the domain controller; both nodes vote with the witness over dashed lines.](images/14/platform-cluster-layout.drawio.svg)

The diagram shows the platform that the series builds. Callout 1 is each node, with the host security group, VLANs 100, 201 and 202 allowed on its PCI interface, and IP spoofing on. Callout 2 is each cluster IP, which has a `/32` route to the node in its subnet. Callout 3 is the management subnet, in a zone that holds no node and no cluster IP. Callout 4 is the witness share, which only the cluster computer account and Administrators can use. This chapter builds the cluster and the witness; chapter 16 builds the VLAN list, IP spoofing and routes. [Download the editable diagram](images/14/platform-cluster-layout.drawio.svg).

## Before you begin

- Chapters 11 to 13 are done. Node 1 is `10.10.1.4` and is named `POC-S2D-BM-SPIK`, node 2 is `10.10.2.4` and is named `S2D-BM-N2`, and the domain controller is `10.10.1.6`.
- You have an SSH session on the domain controller from chapter 13. All PowerShell in this chapter runs there, unless a step says it runs on a node.
- The `Administrator` password is written as `<password>`.

## Terms used in this tutorial

- **Failover cluster:** a group of Windows servers (nodes) that run clustered roles together. If one node fails, its roles restart on another.
- **Quorum and witness:** quorum is the majority vote that a cluster needs to stay online. A witness is an extra vote that a third party holds. A file share witness is an SMB share that holds it.
- **Cluster IP address resources:** the addresses that the cluster name answers on. A cluster across two subnets has one in each.
- **Site and fault domain:** a cluster groups nodes into fault domains, such as node, site and rack, to place copies of data. A site is one fault domain type.
- **CredSSP:** a way for a remote PowerShell session to pass your credentials on to a second computer.
- **Double hop:** a command that runs on one computer and needs your credentials again on a second computer.
- **Scheduled task:** a Windows job that starts a program under an account without an interactive sign-in.

Set up the credentials and addresses once in the SSH session on the domain controller:

```powershell
$pw         = ConvertTo-SecureString '<password>' -AsPlainText -Force
$LocalCred  = New-Object System.Management.Automation.PSCredential('Administrator', $pw)
$DomainCred = New-Object System.Management.Automation.PSCredential('POC-S2D-BM\Administrator', $pw)
$DCIP = '10.10.1.6'; $Node1IP = '10.10.1.4'; $Node2IP = '10.10.2.4'
```

## Step 1: Point the nodes at the domain controller for DNS

A node finds the domain controller through DNS, so the node's DNS server is the domain controller. Run this for each node. The nodes still use their local `Administrator` account, so the command uses Basic authentication, which the user-data in chapter 12 enabled.

```powershell
foreach ($ip in $Node1IP, $Node2IP) {
    Invoke-Command -ComputerName $ip -Credential $LocalCred -Authentication Basic -ScriptBlock {
        $adapter = Get-NetAdapter | Where-Object { $_.Status -eq 'Up' } | Select-Object -First 1
        Set-DnsClientServerAddress -InterfaceIndex $adapter.ifIndex -ServerAddresses $using:DCIP
    }
}
```

Check the setting on a node. This command runs in an SSH session on the node:

```powershell
Get-DnsClientServerAddress -AddressFamily IPv4 | Where-Object {$_.ServerAddresses} | Format-Table InterfaceAlias,ServerAddresses -AutoSize
```

```text
InterfaceAlias ServerAddresses
-------------- ---------------
Ethernet       {10.10.1.6}
```
<!-- ev: dns-nodes -->

The output shows the address `10.10.1.6` on the `Ethernet` adapter. Both nodes showed the same address.

## Step 2: Join both nodes to the domain

Join each node. The command builds the domain credential on the node, restarts the node, and the node comes back as a domain member.

```powershell
foreach ($ip in $Node1IP, $Node2IP) {
    Invoke-Command -ComputerName $ip -Credential $LocalCred -Authentication Basic -ScriptBlock {
        $pw = ConvertTo-SecureString $using:domPass -AsPlainText -Force
        $cred = New-Object System.Management.Automation.PSCredential('POC-S2D-BM\Administrator', $pw)
        Add-Computer -DomainName 'poc-s2d-bm.local' -Credential $cred -Restart -Force
    }
}
```

Define `$domPass = '<password>'` before the loop. After a few minutes, check the domain on a node, in an SSH session on the node:

```powershell
(Get-CimInstance Win32_ComputerSystem).Domain
```

```text
poc-s2d-bm.local
```
<!-- ev: joined -->

The output shows `poc-s2d-bm.local`. In the run, WinRM on node 1 answered again 42 seconds after the first check. From now on use `$DomainCred` for the nodes.

## Step 3: Install Hyper-V and Failover Clustering

Install the roles that the cluster and S2D need. Microsoft's S2D guide lists Failover Clustering, Hyper-V, File Server, Data-Center-Bridging and the PowerShell tools for clustering.

```powershell
$featureList = 'Hyper-V','Failover-Clustering','RSAT-Clustering','RSAT-Clustering-Mgmt',
               'RSAT-Clustering-PowerShell','Data-Center-Bridging','FS-FileServer'
foreach ($ip in $Node1IP, $Node2IP) {
    Invoke-Command -ComputerName $ip -Credential $DomainCred -ScriptBlock {
        Install-WindowsFeature -Name $using:featureList -IncludeManagementTools -Restart
    }
}
```

```text
WARNING: You must restart this server to finish the installation process.
```
<!-- ev: features -->

The output shows the restart warning for each node, and the `RestartNeeded` value is `Yes`. Restart both nodes, wait until WinRM answers, then check a node in an SSH session on the node:

```powershell
Get-WindowsFeature Hyper-V,Failover-Clustering,RSAT-Clustering-PowerShell,Data-Center-Bridging,FS-FileServer | Format-Table Name,InstallState -AutoSize
```

```text
Name                       InstallState
----                       ------------
FS-FileServer                 Installed
Hyper-V                       Installed
Data-Center-Bridging          Installed
Failover-Clustering           Installed
RSAT-Clustering-PowerShell    Installed
```
<!-- ev: features-check -->

The output shows all five roles as `Installed`.

## Step 4: Allow the domain controller to pass credentials to the nodes

Cluster commands run on the domain controller reach the cluster through a node. The node can then need your credentials again, for example to talk to the other node. This is a double hop. Windows PowerShell prints this warning when you run a failover clustering command remotely:

```text
WARNING: If you are running Windows PowerShell remotely, note that some failover clustering
cmdlets do not work remotely. When possible, run the cmdlet locally and specify a remote computer
as the target. To run the cmdlet remotely, try using the Credential Security Service Provider
(CredSSP). All additional errors or warnings from this cmdlet might be caused by running it
remotely.
```
<!-- ev: credssp-warning -->

In the run, a cluster command sent to node 1 failed with `Access is denied` after node 1 restarted, because node 2 then owned the cluster's core group. CredSSP fixed it. Enable it on the domain controller as a client and on each node as a server. Group Policy on a domain controller overrides `Enable-WSManCredSSP`, so the policy keys are set directly.

```powershell
Enable-WSManCredSSP -Role Client -DelegateComputer '*' -Force | Out-Null
$reg = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\CredentialsDelegation'
foreach ($k in 'AllowFreshCredentials', 'AllowFreshCredentialsWhenNTLMOnly') {
    New-Item -Path "$reg\$k" -Force | Out-Null
    Set-ItemProperty -Path $reg -Name $k -Value 1 -Type DWord
    Set-ItemProperty -Path "$reg\$k" -Name '1' -Value 'WSMAN/*' -Type String
}
Set-ItemProperty -Path $reg -Name 'ConcatenateDefaults_AllowFresh' -Value 1 -Type DWord
Set-ItemProperty -Path $reg -Name 'ConcatenateDefaults_AllowFreshNTLMOnly' -Value 1 -Type DWord
foreach ($ip in $Node1IP, $Node2IP) {
    Invoke-Command -ComputerName $ip -Credential $DomainCred -ScriptBlock { Enable-WSManCredSSP -Role Server -Force | Out-Null }
}
```

Check a node, in an SSH session on the node:

```powershell
Get-WSManCredSSP
```

```text
The machine is not configured to allow delegating fresh credentials.
This computer is configured to receive credentials from a remote client computer.
```
<!-- ev: credssp-check -->

The output shows that the node receives credentials from a remote client. The first line is about the node as a client, which it does not need to be. From now on, run cluster commands against a node with `Invoke-Command -ComputerName $Node1IP -Credential $DomainCred -Authentication Credssp`.

## Step 5: Run the cluster validation and creation from a scheduled task

A key-based SSH session carries no network credentials. In the run, `Test-Cluster` started from such a session failed:

```text
Test-Cluster : Access is denied.
    + CategoryInfo          : PermissionDenied: (:) [Test-Cluster], ClusterCmdletException
    + FullyQualifiedErrorId : UnauthorizedAccess,Microsoft.FailoverClusters.PowerShell.TestClusterCommand
```
<!-- ev: test-cluster-denied -->

A scheduled task that was registered with the administrator's password ran the same command without the error. The lab's task was named `S2DConfigure`. The domain controller reported this definition:

```text
Execute   : powershell
Arguments : -NoProfile -ExecutionPolicy Bypass -File C:\poc\run-task.ps1

UserId    : Administrator
LogonType : Password
RunLevel  : Highest
```
<!-- ev: task -->

The output shows the program, the account `Administrator`, `LogonType Password` and `RunLevel Highest`. Put steps 6 to 9 into a script file such as `C:\poc\run-task.ps1`, register a task with these properties, and start it. Read the script's log file for the output. The exact command that registered the lab's task was not saved.

## Step 6: Validate the nodes

Install the clustering PowerShell tools on the domain controller, resolve the nodes' full names, and run the validation without the storage tests. Storage Spaces Direct handles storage.

```powershell
Install-WindowsFeature -Name RSAT-Clustering-PowerShell, RSAT-Clustering-Mgmt -IncludeAllSubFeature | Out-Null
$Node1FQDN = Invoke-Command -ComputerName $Node1IP -Credential $DomainCred -ScriptBlock { "$env:COMPUTERNAME.$((Get-WmiObject Win32_ComputerSystem).Domain)" }
$Node2FQDN = Invoke-Command -ComputerName $Node2IP -Credential $DomainCred -ScriptBlock { "$env:COMPUTERNAME.$((Get-WmiObject Win32_ComputerSystem).Domain)" }
$Node1FQDN; $Node2FQDN
$validation = Test-Cluster -Node $Node1FQDN, $Node2FQDN -Include 'Inventory','Network','System Configuration' -WarningAction SilentlyContinue
$validation.FullName
```

```text
POC-S2D-BM-SPIK.poc-s2d-bm.local
S2D-BM-N2.poc-s2d-bm.local
C:\Users\administrator\AppData\Local\Temp\Validation Report 2026.11.26 At 03.42.04.htm
```
<!-- ev: validate -->

The output shows the two full node names and the path of the HTML validation report. Open the report and read each result. Microsoft says to run validation before you create a cluster, and that it only supports cluster solutions whose configuration passes all validation tests.

## Step 7: Create the cluster with one IP address per subnet

Create the cluster with the two addresses that chapter 11 reserved, one in each node subnet. `-NoStorage` leaves the disks out, because S2D claims them in chapter 15.

```powershell
New-Cluster -Name 'S2D-BM-CLUSTER' -Node $Node1FQDN, $Node2FQDN `
    -StaticAddress '10.10.1.50','10.10.2.50' -NoStorage -Force
```

```text
Name
----
S2D-BM-CLUSTER
```
<!-- ev: new-cluster -->

The output shows the cluster name `S2D-BM-CLUSTER`. Check the nodes and the cluster networks on a node, in an SSH session on the node:

```powershell
Get-ClusterNode | Format-Table -AutoSize
Get-ClusterNetwork | Format-Table Name,State,Address,AddressMask,Role -AutoSize
Get-ClusterResource | Format-Table Name,State,ResourceType,OwnerGroup -AutoSize
```

```text
Name            State Type
----            ----- ----
poc-s2d-bm-spik Up    Node
s2d-bm-n2       Up    Node

Name              State Address   AddressMask               Role
----              ----- -------   -----------               ----
Cluster Network 1    Up 10.10.1.0 255.255.255.0 ClusterAndClient
Cluster Network 2    Up 10.10.2.0 255.255.255.0 ClusterAndClient

Name                                      State ResourceType                  OwnerGroup
----                                      ----- ------------                  ----------
Cluster IP Address                       Online IP Address                    Cluster Group
Cluster IP Address 10.10.2.50           Offline IP Address                    Cluster Group
Cluster Name                             Online Network Name                  Cluster Group
File Share Witness                       Online File Share Witness            Cluster Group
(more rows omitted)
```
<!-- ev: cluster-check -->

The output shows both nodes `Up` and one cluster network for each subnet. The resource list includes the File Share Witness from step 8, so it was taken after that step; the other rows of the list are omitted here. The cluster has two IP address resources. The one for the subnet of the node that owns the cluster name is `Online` and the other is `Offline`. The cluster name answers on the online address.

The same state in Failover Cluster Manager, on the domain controller or any server with the `RSAT-Clustering-Mgmt` feature: connect to `S2D-BM-CLUSTER` and select **Nodes**. Look at the **Status** column and the votes. The picture shows the lab's cluster today, after the later chapters; the cluster is the one this step creates.

![Failover Cluster Manager, Nodes (2): poc-s2d-bm-spik and s2d-bm-n2, both with Status Up, Assigned Vote 1 and Current Vote 1.](images/14/console-fcm-nodes.png)

## Step 8: Create the file share witness

A two-node cluster needs a witness. Microsoft's guide says: "A two-server deployment requires a cluster witness; otherwise, if either server goes offline, the other server becomes unavailable." An SMB share on a witness host holds the vote. The design puts the witness host on a VSI in a management subnet in a third zone, so that losing the zone of one node leaves two of three votes; `provision.sh --mgmt-zone auto --witness-vsi` builds it, and `configure-and-test.ps1 -WitnessIP` uses it. The lab's witness host was the domain controller, which is where the commands in this step run. On a separate witness host, join it to the domain and run the first block there.

The share and the folder grant access to two accounts: the cluster's computer account, which casts the vote and needs Full Control, and the local Administrators group. Nobody else has access, so there is no `Everyone` entry. The computer account `POC-S2D-BM\S2D-BM-CLUSTER$` exists only after step 7, which is why this step follows the cluster creation. On the witness host, create the folder and the share, then replace the folder's permissions:

```powershell
$witnessPath = 'C:\ClusterWitness\S2D-BM-CLUSTER'
$accounts    = 'POC-S2D-BM\S2D-BM-CLUSTER$', 'BUILTIN\Administrators'
New-Item -Path $witnessPath -ItemType Directory -Force | Out-Null
New-SmbShare -Name 'S2D-BM-CLUSTER$' -Path $witnessPath -FullAccess $accounts `
    -Description 'Cluster quorum file share witness'
$acl = Get-Acl $witnessPath
$acl.SetAccessRuleProtection($true, $false)
foreach ($r in @($acl.Access)) { $acl.RemoveAccessRule($r) | Out-Null }
foreach ($id in $accounts) {
    $acl.AddAccessRule((New-Object System.Security.AccessControl.FileSystemAccessRule(
        $id, 'FullControl', 'ContainerInherit,ObjectInherit', 'None', 'Allow')))
}
Set-Acl -Path $witnessPath -AclObject $acl
```
<!-- ev: witness-acl -->

Check the result on the witness host. `Get-SmbShareAccess -Name 'S2D-BM-CLUSTER$'` lists the two accounts and no other, and `(Get-Acl 'C:\ClusterWitness\S2D-BM-CLUSTER').Access` lists the same two with `FullControl` and no `Everyone` row.

Then set the quorum to the share. Use the witness host's address in the path; in the lab it was the domain controller, `10.10.1.6`:

```powershell
Invoke-Command -ComputerName $Node1IP -Credential $DomainCred -Authentication Credssp -ScriptBlock {
    Set-ClusterQuorum -FileShareWitness '\\10.10.1.6\S2D-BM-CLUSTER$'
}
```

Check the quorum on a node, in an SSH session on the node:

```powershell
Get-ClusterQuorum | Format-List Cluster,QuorumResource,QuorumType
```

```text
Cluster        : S2D-BM-CLUSTER
QuorumResource : File Share Witness
QuorumType     : Majority
```
<!-- ev: quorum -->

The output shows `QuorumResource File Share Witness`. The lab ran this quorum command against a share that also granted `Everyone` Full Control; the share in this step does not, and the cluster's access to it is what the check on the witness host confirms.

Failover Cluster Manager shows the witness on the summary page of the cluster. Look at the **Witness** line. The picture shows the lab's cluster today; the witness share in the lab is on the domain controller, `10.10.1.6`.

![The summary page of cluster S2D-BM-CLUSTER in Failover Cluster Manager: 2 nodes, Networks Cluster Network 1 and Cluster Network 2, Subnets 2 IPv4 and 0 IPv6, Witness File Share Witness on \\10.10.1.6\S2D-BM-CLUSTER$.](images/14/console-fcm-witness.png)

## Step 9: Remove the automatic cluster sites

When nodes are in different subnets, the cluster puts each subnet's node in its own site automatically. With two sites, Storage Spaces Direct expects a stretched cluster. In the run it refused to enable, and the log said:

```text
INFO  Since cluster has multiple (2) sites, checking if all nodes have Storage Replica features installed
ERROR Feature 'Storage-Replica' is not installed on node 'poc-s2d-bm-spik'. Run cluster validation, including the Storage Spaces Direct tests, to verify the configuration. Error 0x80070490 (HRESULT)
```
<!-- ev: sites-error -->

Run `Get-ClusterFaultDomain` on a node first and look for rows with the type `Site`. Then stop the cluster from assigning sites, move each node out of its site and delete the sites.

```powershell
Invoke-Command -ComputerName $Node1IP -Credential $DomainCred -Authentication Credssp -ScriptBlock {
    (Get-Cluster).AutoAssignNodeSite = 0
    Get-ClusterFaultDomain -Type Node | ForEach-Object { Set-ClusterFaultDomain -Name $_.Name -Parent "" }
    Get-ClusterFaultDomain -Type Site | ForEach-Object { Remove-ClusterFaultDomain -Name $_.Name -Confirm:$false }
    Get-Cluster | Format-List Name,AutoAssignNodeSite
    Get-ClusterFaultDomain | Format-Table -AutoSize
}
```

```text
Name               : S2D-BM-CLUSTER
AutoAssignNodeSite : 0

Name            Type ParentName ChildrenNames Location
----            ---- ---------- ------------- --------
poc-s2d-bm-spik Node
s2d-bm-n2       Node
```
<!-- ev: sites-removed -->

The output shows `AutoAssignNodeSite : 0` and two fault domains of type `Node` with no parent. No row has the type `Site`, so S2D builds a normal two-node pool.

## If it fails

- **`Test-Cluster` or a cluster command returns `Access is denied`:** the session has no network credentials. Run the command inside a scheduled task, or use `Invoke-Command -Authentication Credssp` as in step 4.
- **The node does not answer after the join or the feature install:** both restart the node. Wait and try the WinRM check again. In the run the nodes answered within about two minutes.
- **`New-Cluster` cannot reach a node by name:** the node's DNS server is not the domain controller. Repeat step 1 and check the output.
- **Chapter 15 reports `Storage-Replica` is not installed:** the cluster still has sites. Repeat step 9.

## Next steps

The cluster and the witness share create no new IBM Cloud resources. Removing the lab is covered by the teardown chapter of the series, which is not yet published.

Next: [Enable Storage Spaces Direct on IBM Cloud bare metal](15-enable-storage-spaces-direct-on-bare-metal.md).

## Where these come from

- Microsoft Learn: [Deploy Storage Spaces Direct on Windows Server](https://learn.microsoft.com/en-us/windows-server/storage/storage-spaces/deploy-storage-spaces-direct).
- Microsoft Learn: [Create a failover cluster](https://learn.microsoft.com/en-us/windows-server/failover-clustering/create-failover-cluster).
- Microsoft Learn: [Deploy a quorum witness for a failover cluster in Windows Server](https://learn.microsoft.com/en-us/windows-server/failover-clustering/deploy-quorum-witness).
