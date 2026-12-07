# Monitor a Hyper-V S2D cluster and alert on faults

<!-- evidence: executed where=S2D-BM-CLUSTER lab, eu-de date=2026-11-28 -->

Read S2D cluster health, raise a Windows event on a Health Service fault, and send the nodes' event logs to IBM Cloud Logs.

Time: 90 minutes. This is the first chapter of the part "Operate the lab". By the end you will have:

- read the state of the nodes, cluster resources, storage pool, virtual disks and physical disks, and what each shows when the cluster is healthy;
- read the Health Service's list of faults and the storage jobs;
- a check script and a scheduled task on both nodes that write an Application event when a fault, a down node, an offline cluster shared volume or an unhealthy storage subsystem appears, and another when it clears;
- one alert raised and cleared on purpose with a harmless fault, a volume capacity warning;
- the Logging agent on both nodes, sending the Application, System and Failover Clustering logs to an IBM Cloud Logs instance, and the alert events found there.

The script, the task and the agent stay in place after the chapter. The chapter ends with the VPC action events, which this chapter does not route.

![The Health Service raises faults; a scheduled task on each node runs a check script; the node that owns the Health resource writes Application events with the source HvMonitor; IBM Cloud Logs can receive those events.](images/29/monitoring.drawio.svg)

The diagram shows the monitoring path. Callout 1 is the Health Service (steps 1 and 2). Callout 2 is the four checks of the script (step 4). Callout 3 is the scheduled task `HvMonitor`, which runs every 5 minutes on both nodes (step 5). Callout 4 is the rule that only the node that owns `Health` writes an event, and only when the list of open problems changes. Callout 5 is the Application log with the events 1001, 1002 and 1900. Callout 6 is the fault that steps 6 and 7 raise and clear. Callout 7 is the IBM Cloud Logs path that the last section describes. [Download the editable diagram](images/29/monitoring.drawio.svg).
<!-- ev: diagram -->

## Before you begin

- Chapters 14 and 15 are done: the cluster `S2D-BM-CLUSTER` has nodes `poc-s2d-bm-spik` (node 1) and `s2d-bm-n2` (node 2), and Storage Spaces Direct is enabled.
- You are signed in to node 1 as the domain administrator of `poc-s2d-bm.local`, in PowerShell run as administrator. Steps 3 and 4 also run on node 2.
- Step 5 changes one Health Service setting for about six minutes and step 6 changes it back. Step 9 does this a second time. No drive, node or VM is touched.
- Steps 7 to 9 need the IBM Cloud CLI on your workstation, signed in to the account and region of the lab, and the right to create an IBM Cloud Logs instance and a service ID. Each node needs outbound access on port 443 to the IBM Cloud Logs ingress endpoint and to `iam.cloud.ibm.com`.

## Terms used in this tutorial

- **Health Service:** the Storage Spaces Direct component that watches the cluster, drives, volumes and nodes, and raises faults. It runs as the clustered resource `Health`.
- **Fault:** a problem that the Health Service reports, with a type, a reason and a next step. The Health Service removes a fault by itself when it no longer sees the problem.
- **Performance history:** the metrics that the cluster stores for drives, volumes, VMs and nodes. `Get-ClusterPerformanceHistory` reads them.
- **Event source:** the name that a program gives to the Windows event log entries it writes. The check script uses the source `HvMonitor`.
- **IBM Cloud Logs:** the IBM Cloud service that stores and searches logs. An instance has an ingress endpoint that agents send to and an API that queries the logs.
- **Logging agent:** IBM's program that reads logs on a server and sends them to IBM Cloud Logs. On Windows it runs as the service `fluent-bit`.
- **Scheduled task:** a Windows job that the Task Scheduler starts on a trigger. A task that runs as `SYSTEM` needs no signed-in user.

## Step 1: Check the nodes, resources and storage

Read each layer from the cluster down to the physical disks. The commands change nothing.

```powershell
Get-ClusterNode | Format-Table Name, State, StatusInformation
Get-ClusterResource | Where-Object State -ne 'Online' | Format-Table Name, ResourceType, State, @{n='Owner';e={$_.OwnerNode.Name}}
Get-ClusterSharedVolume | Format-Table Name, State, @{n='Owner';e={$_.OwnerNode.Name}}
Get-StorageSubSystem Cluster* | Format-Table FriendlyName, HealthStatus, OperationalStatus
Get-StoragePool -IsPrimordial $false | Format-Table FriendlyName, HealthStatus, OperationalStatus
Get-VirtualDisk | Format-Table FriendlyName, ResiliencySettingName, HealthStatus, OperationalStatus
Get-PhysicalDisk | Group-Object HealthStatus, OperationalStatus | Format-Table Count, Name
```

```text
Name            State StatusInformation
----            ----- -----------------
poc-s2d-bm-spik    Up            Normal
s2d-bm-n2          Up            Normal

Name                          ResourceType   State Owner
----                          ------------   ----- -----
Cluster IP Address 10.10.2.50 IP Address   Offline poc-s2d-bm-spik

Name                                      State Owner
----                                      ----- -----
Cluster Virtual Disk (poc-s2d-bm-vol-02) Online s2d-bm-n2
Cluster Virtual Disk (S2D-CSV)           Online poc-s2d-bm-spik

FriendlyName                                HealthStatus OperationalStatus
------------                                ------------ -----------------
Clustered Windows Storage on S2D-BM-CLUSTER Healthy      OK

FriendlyName          HealthStatus OperationalStatus
------------          ------------ -----------------
S2D on S2D-BM-CLUSTER Healthy      OK

FriendlyName      ResiliencySettingName HealthStatus OperationalStatus
------------      --------------------- ------------ -----------------
S2D-CSV           Mirror                Healthy      OK
poc-s2d-bm-vol-02 Mirror                Healthy      OK

Count Name
----- ----
    9 Healthy, OK
```
<!-- ev: healthy-state -->

A healthy cluster showed both nodes `Up` with `Normal`, both shared volumes `Online`, and the storage subsystem, the pool and both virtual disks `Healthy` with `OK`. All 9 physical disks were `Healthy, OK`.

The second command listed one resource that is not online: `Cluster IP Address 10.10.2.50`. The cluster has one cluster IP address for each subnet, and the cluster brings online only the address in the subnet of the node that owns the cluster name. The other address is offline in a healthy cluster.

## Step 2: Read the Health Service faults and the storage jobs

`Get-HealthFault` returns every fault that the Health Service has raised for the cluster. `Get-StorageJob` returns the jobs that repair or rebalance storage, such as a rebuild after a drive is replaced.

```powershell
Get-HealthFault
Get-StorageJob | Format-Table Name, JobState, PercentComplete
```

```text
Name          JobState  PercentComplete
----          --------  ---------------
Format Volume Completed             100
Format Volume Completed             100
```
<!-- ev: no-faults -->

`Get-HealthFault` returned nothing, which is the output of a cluster with no fault. The storage jobs were two completed `Format Volume` jobs. A running job with a `PercentComplete` of less than 100 means storage is being repaired.

The older command `Get-StorageSubSystem Cluster* | Debug-StorageSubSystem` printed only the warning "This cmdlet is deprecated and may not be available in the future. Use Get-HealthFault instead." Microsoft's Health Service page describes it as the command that returns the faults of the cluster.

### Check the cluster performance history

`Get-ClusterPerformanceHistory` reads the metrics that the cluster stores. On Windows Server 2025, `Get-ClusterPerf` is an alias of the older command and `Get-ClusterPerformanceHistory` is the current one.

```powershell
Get-Command Get-HealthFault, Get-ClusterPerformanceHistory, Get-ClusterPerf | Format-Table CommandType, Name, Version, Source
Get-ClusterPerformanceHistory
```

```text
CommandType Name                          Version Source
----------- ----                          ------- ------
   Function Get-HealthFault               2.0.0.0 FailoverClusters
   Function Get-ClusterPerformanceHistory 2.0.0.0 FailoverClusters
      Alias Get-ClusterPerf               2.0.0.0 FailoverClusters

Cluster performance history is not running. Run 'Start-ClusterPerformanceHistory' and try again.
```
<!-- ev: perf-history -->

In the lab the performance history was not running, and `Get-ClusterPerformanceHistory` returned that error. The faults in steps 2 and 6 do not depend on it.

## Step 3: Create the check script on both nodes

The Health Service raises faults, but nothing tells an administrator that one exists until someone runs `Get-HealthFault`. This script runs on a schedule and writes an Application event when a problem appears and another when it clears. It checks four things: Health Service faults, nodes that are not `Up`, cluster shared volumes that are not `Online`, and a storage subsystem that is not `Healthy`.

Only the node that owns the `Health` cluster resource does the work, so each problem produces one event, not two. A fault that is still open does not produce a new event on the next run: the script keeps its open problems in `state.json` and writes an event only when the list changes. If the script itself fails, it writes event `1900`.

Create the folder, then save the script as `C:\ProgramData\hv-monitor\Check-HvHealth.ps1` on node 1 and on node 2.

```powershell
New-Item -ItemType Directory -Force C:\ProgramData\hv-monitor
```

```powershell
# Checks the Hyper-V S2D cluster and writes Application event log entries for new and cleared problems.
# Runs on every node every 5 minutes. Only the node that owns the cluster's Health resource does the work.
param([string]$Root = 'C:\ProgramData\hv-monitor')
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$source = 'HvMonitor'
if (-not [System.Diagnostics.EventLog]::SourceExists($source)) { New-EventLog -LogName Application -Source $source }
$stateFile = Join-Path $Root 'state.json'
$logFile = Join-Path $Root 'monitor.log'

function Write-Alert([int]$Id, [string]$Type, [string]$Message) {
    Write-EventLog -LogName Application -Source $source -EventId $Id -EntryType $Type -Message $Message
    Add-Content -Path $logFile -Value ("{0:o} {1} {2} {3}" -f (Get-Date), $Id, $Type, $Message)
}

try {
    $owner = (Get-ClusterResource -Name 'Health').OwnerNode.Name
    if ($owner -ne $env:COMPUTERNAME) { exit 0 }

    $found = @{}
    foreach ($f in @(Get-HealthFault)) {
        $found["fault:$($f.FaultId)"] = [pscustomobject]@{ Severity = 'Warning'; Text = "Health Service fault $($f.FaultType): $($f.Reason) Object: $($f.FaultingObjectDescription) $($f.FaultingObjectLocation) Action: $($f.RecommendedActions -join ' ')" }
    }
    foreach ($n in @(Get-ClusterNode | Where-Object State -ne 'Up')) {
        $found["node:$($n.Name)"] = [pscustomobject]@{ Severity = 'Error'; Text = "Cluster node $($n.Name) is $($n.State)." }
    }
    foreach ($v in @(Get-ClusterSharedVolume | Where-Object State -ne 'Online')) {
        $found["csv:$($v.Name)"] = [pscustomobject]@{ Severity = 'Error'; Text = "Cluster shared volume $($v.Name) is $($v.State)." }
    }
    foreach ($s in @(Get-StorageSubSystem -FriendlyName 'Clustered*' | Where-Object HealthStatus -ne 'Healthy')) {
        $found["subsystem:$($s.FriendlyName)"] = [pscustomobject]@{ Severity = 'Error'; Text = "Storage subsystem $($s.FriendlyName) is $($s.HealthStatus)." }
    }

    $known = @{}
    if (Test-Path $stateFile) {
        (Get-Content $stateFile -Raw | ConvertFrom-Json).Open.PSObject.Properties | ForEach-Object { $known[$_.Name] = $_.Value }
    }
    foreach ($k in $found.Keys) {
        if (-not $known.ContainsKey($k)) {
            $type = if ($found[$k].Severity -eq 'Error') { 'Error' } else { 'Warning' }
            Write-Alert 1001 $type ("NEW {0} :: {1}" -f $k, $found[$k].Text)
        }
    }
    foreach ($k in @($known.Keys)) {
        if (-not $found.ContainsKey($k)) { Write-Alert 1002 'Information' ("CLEARED {0} :: {1}" -f $k, $known[$k]) }
    }
    $open = [ordered]@{}
    foreach ($k in $found.Keys) { $open[$k] = $found[$k].Text }
    [pscustomobject]@{ LastRun = (Get-Date).ToString('o'); Host = $env:COMPUTERNAME; Open = $open } | ConvertTo-Json -Depth 4 | Set-Content -Path $stateFile
}
catch {
    Write-Alert 1900 'Error' ("The monitor failed: {0}" -f $_.Exception.Message)
    exit 1
}
```
<!-- ev: script -->

The script writes to the Application log under the event source `HvMonitor`: event `1001` for a new problem (`Warning` for a Health Service fault, `Error` for the other three checks), event `1002` for a cleared problem, and event `1900` for a failure of the script. The same lines go to `monitor.log` in the same folder.

## Step 4: Schedule the check on both nodes

Register a scheduled task that runs the script every 5 minutes as `SYSTEM`. Run the same commands on node 1 and on node 2. `-MultipleInstances IgnoreNew` skips a run if the previous one is still going.

```powershell
$a = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument '-NoProfile -ExecutionPolicy Bypass -File C:\ProgramData\hv-monitor\Check-HvHealth.ps1'
$t = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) -RepetitionInterval (New-TimeSpan -Minutes 5)
$p = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
$s = New-ScheduledTaskSettingsSet -ExecutionTimeLimit (New-TimeSpan -Minutes 4) -MultipleInstances IgnoreNew
Register-ScheduledTask -TaskName 'HvMonitor' -Action $a -Trigger $t -Principal $p -Settings $s -Description 'Hyper-V S2D health check, writes Application events from source HvMonitor' -Force | Format-Table TaskName, State
Start-ScheduledTask -TaskName HvMonitor
Get-ScheduledTaskInfo -TaskName HvMonitor | Format-Table LastRunTime, LastTaskResult
```

```text
TaskName  State
--------  -----
HvMonitor Ready
```
<!-- ev: task-registered -->

The task was `Ready` on both nodes. After a first run on a healthy cluster, `LastTaskResult` was `0` on both nodes. Node 1 owned the `Health` resource, so its run wrote `state.json` with an empty `Open` list. The run on node 2 ended at once and wrote nothing, because node 2 did not own `Health`. No event was written, which is correct for a healthy cluster.

## Step 5: Raise a harmless fault and read the alert

A capacity warning is a fault that needs no failed hardware. The Health Service raises `Microsoft.Health.FaultType.Volume.Capacity` when a volume is fuller than the setting `System.Storage.Volume.CapacityThreshold.Warning`. Microsoft's page [Modify Health Service settings](https://learn.microsoft.com/en-us/azure-stack/hci/manage/health-service-settings) shows the setting and the `Set-StorageHealthSetting` command that changes it. The lab's value was 90, and `S2D-CSV` was 27.7% full, so setting the threshold to 20 puts `S2D-CSV` above it. The setting changes only when the Health Service reports a fault. It does not change any I/O.

```powershell
$ss = Get-StorageSubSystem Cluster*
$ss | Get-StorageHealthSetting -Name 'System.Storage.Volume.CapacityThreshold.Warning' | Format-Table Name, Value -AutoSize
$ss | Set-StorageHealthSetting -Name 'System.Storage.Volume.CapacityThreshold.Warning' -Value 20
```

Wait about 6 minutes, then read the fault and the event that the check script wrote on the next run.

```powershell
Get-HealthFault | Format-List FaultType, Reason, FaultingObjectDescription, RecommendedActions
Get-WinEvent -FilterHashtable @{LogName='Application'; ProviderName='HvMonitor'} | Format-List TimeCreated, Id, LevelDisplayName, Message
```

```text
FaultType                 : Microsoft.Health.FaultType.Volume.Capacity
Reason                    : The volume 'S2D-CSV' is running low on available storage capacity.
FaultingObjectDescription : Volume 'S2D-CSV'
RecommendedActions        : {Resize the volume, delete unwanted files, or move files to other volumes}

Id               : 1001
LevelDisplayName : Warning
Message          : NEW fault:{fc1fd096-c175-49e4-b2de-125d30913527} :: Health Service fault
                   Microsoft.Health.FaultType.Volume.Capacity: The volume 'S2D-CSV' is running low
                   on available storage capacity. Object: Volume 'S2D-CSV' Not available Action:
                   Resize the volume, delete unwanted files, or move files to other volumes
```
<!-- ev: fault-raised -->

`Get-HealthFault` returned nothing 3 minutes after the setting changed and returned this fault 6 minutes after it. The check script wrote event `1001` at `Warning` level, and `state.json` listed the fault under `Open`.

## Step 6: Restore the setting and read the clear event

Set the threshold back to its original value, 90, and read it. The Health Service removes the fault by itself, and the next run of the check writes event `1002`.

```powershell
$ss = Get-StorageSubSystem Cluster*
$ss | Set-StorageHealthSetting -Name 'System.Storage.Volume.CapacityThreshold.Warning' -Value 90
'Warning','Critical' | ForEach-Object { $ss | Get-StorageHealthSetting -Name "System.Storage.Volume.CapacityThreshold.$_" | Format-Table Name, Value -AutoSize }
```

```text
Name                                            Value
----                                            -----
System.Storage.Volume.CapacityThreshold.Warning 90

Name                                             Value
----                                             -----
System.Storage.Volume.CapacityThreshold.Critical 95
```
<!-- ev: restored -->

The threshold read back as 90 for `Warning` and 95 for `Critical`, the values from step 5. `Get-HealthFault` returned nothing 4 minutes later, and the check script wrote event `1002` on its next run, 9 minutes after the restore, at `Information` level, naming the same fault ID as event `1001`. `state.json` listed no open problem.

```text
Id               : 1002
LevelDisplayName : Information
Message          : CLEARED fault:{fc1fd096-c175-49e4-b2de-125d30913527} :: Health Service fault
                   Microsoft.Health.FaultType.Volume.Capacity: The volume 'S2D-CSV' is running low
                   on available storage capacity. Object: Volume 'S2D-CSV' Not available Action:
                   Resize the volume, delete unwanted files, or move files to other volumes
```
<!-- ev: fault-cleared -->

## Step 7: Create the sender identity and copy the agent to the nodes

### Create the sender identity

The Logging agent signs in to IBM Cloud Logs with an API key. IBM's page says trusted profiles work only on virtual servers for VPC, so the bare metal nodes use a service ID with the `Sender` role. This chapter uses an IBM Cloud Logs instance in the lab's region and resource group. Create it first if you have none, then create the identity from your workstation.

```bash
ibmcloud resource service-instance-create poc-s2d-bm-logs logs standard eu-de -g poc-s2d-bm-rg
LOGS_GUID=$(ibmcloud resource service-instance poc-s2d-bm-logs --guid)
ibmcloud iam service-id-create poc-s2d-bm-logs-sender -d "Sends Windows event logs from the Hyper-V nodes"
ibmcloud iam service-policy-create poc-s2d-bm-logs-sender --roles Sender --service-name logs --service-instance "$LOGS_GUID"
ibmcloud iam service-api-key-create poc-s2d-bm-logs-ingest poc-s2d-bm-logs-sender --file logs-ingest-key.json
```

```text
Roles:       Sender
Resources:
             Service Name       logs
             Service Instance   ce8deeaf-0a92-48a9-b7cb-ac8199d36b90
```
<!-- ev: logs-sender -->

The policy gives the service ID the `Sender` role on this one instance only, so the key can send logs and cannot read them. `logs-ingest-key.json` holds the key in the field `apikey`. Keep the file out of the repository and delete it when the agent is installed. Never paste the key into a command line, a script or a page.

### Copy the agent to the nodes

The agent files come from IBM's download location, named in IBM's [release notes for the Logging agent](https://cloud.ibm.com/docs/cloud-logs?topic=cloud-logs-release-notes-agent). Download them on your workstation into a new, empty folder, check the checksum, and copy them to both nodes. This chapter used version 1.9.1.

```bash
mkdir logs-agent-dl && cd logs-agent-dl
B=https://logs-router-agent-install-packages.s3.us.cloud-object-storage.appdomain.cloud
curl -sSfO $B/logs-agent-windows-1.9.1.zip
curl -sSfO $B/logs-agent-windows-1.9.1.zip.sha256
curl -sSfO https://logs-router-agent-config.s3.us.cloud-object-storage.appdomain.cloud/configure-logs-agent.ps1
shasum -a 256 logs-agent-windows-1.9.1.zip; cat logs-agent-windows-1.9.1.zip.sha256
python3 -c 'import json;open("k.txt","w").write(json.load(open("../logs-ingest-key.json"))["apikey"])'
```

```text
d2d96b264019cba0244c71b5a2a5f1b9d50ec615bd823a400ed609e462fddfbc  logs-agent-windows-1.9.1.zip
d2d96b264019cba0244c71b5a2a5f1b9d50ec615bd823a400ed609e462fddfbc
```
<!-- ev: logs-agent-download -->

The two checksums are the same. On each node, create `C:\Windows\Temp\lg`, then copy the four files `logs-agent-windows-1.9.1.zip`, `logs-agent-windows-1.9.1.zip.sha256`, `configure-logs-agent.ps1` and `k.txt` into it with `scp`. `k.txt` holds only the key, and step 8 deletes it on the node. Delete it on your workstation too when both nodes are done.

## Step 8: Install the agent as a service on both nodes

Run this script on node 1 and on node 2, in PowerShell run as administrator. It checks the checksum, unpacks the agent into `C:\Program Files\logs-agent`, runs IBM's configuration script with the three channels, adds the metadata filter, registers the service, stores the key for the service and deletes `k.txt`.

The channels are `Application`, where `HvMonitor` writes, `System`, and `Microsoft-Windows-FailoverClustering/Operational`. The configuration script makes the agent listen for its health check on all interfaces. The script changes that to `127.0.0.1`, because nothing outside the node needs it, and it adds a log file for the agent, `C:\Program Files\logs-agent\fluent-bit.log`. IBM's example filter also reads three variables (`SOURCE`, `Channel` and `ProviderName`) that the agent does not set, and the agent refuses to start with them. The script leaves them out.

```powershell
$ErrorActionPreference = 'Stop'
$d = 'C:\Windows\Temp\lg'
$expected = (Get-Content "$d\logs-agent-windows-1.9.1.zip.sha256" -Raw).Split(' ')[0].Trim().ToLower()
$actual = (Get-FileHash "$d\logs-agent-windows-1.9.1.zip" -Algorithm SHA256).Hash.ToLower()
if ($expected -ne $actual) { throw 'The agent checksum does not match.' }
Expand-Archive -Path "$d\logs-agent-windows-1.9.1.zip" -DestinationPath 'C:\Program Files\'
Set-Location 'C:\Program Files\logs-agent'
Copy-Item "$d\configure-logs-agent.ps1" .
$key = (Get-Content "$d\k.txt" -Raw).Trim()
$target = 'ce8deeaf-0a92-48a9-b7cb-ac8199d36b90.ingress.eu-de.logs.cloud.ibm.com'
.\configure-logs-agent.ps1 -TargetHost $target -TargetPort 443 -AuthMode IAMAPIKey -IAMApiKey $key -Channels 'Application,System,Microsoft-Windows-FailoverClustering/Operational'

$conf = 'C:\Program Files\logs-agent\etc\fluent-bit.conf'
(Get-Content $conf -Raw).Replace('HTTP_Listen             0.0.0.0', 'HTTP_Listen             127.0.0.1').Replace('    Daemon                  off', "    Daemon                  off`r`n    Log_File                C:\Program Files\logs-agent\fluent-bit.log") | Set-Content $conf
@'

[FILTER]
    Name modify
    Match winevtlog.*
    Copy ProviderName subsystemName
    Add applicationName ${COMPUTERNAME}
    Add meta.environment lab
    Add meta.platform windows

[FILTER]
    Name nest
    Match winevtlog.*
    Operation nest
    Wildcard meta.*
    Nest_under meta
    Remove_prefix meta.
'@ | Add-Content $conf

New-Service -Name fluent-bit -DisplayName 'fluent-bit' -StartupType Automatic -BinaryPathName 'C:\Program Files\logs-agent\bin\fluent-bit.exe -c "C:\Program Files\logs-agent\etc\fluent-bit.conf"' | Out-Null
New-ItemProperty -Path 'HKLM:\System\CurrentControlSet\Services\fluent-bit' -Name Environment -Value "IAM_API_KEY=$key" -PropertyType MultiString | Out-Null
Remove-Item "$d\k.txt" -Force
Start-Service fluent-bit
Start-Sleep -Seconds 30
Get-Service fluent-bit | Format-Table Name, Status, StartType
"Key file left on the node: $(Test-Path "$d\k.txt")"
```

```text
Name        Status StartType
----        ------ ---------
fluent-bit Running Automatic

Key file left on the node: False
```
<!-- ev: logs-agent-install -->

The service was `Running` and set to start automatically on both nodes, the key file was gone from both, and the agent's own log ended with the line `[sp] stream processor started`. The `winevtlog` input reads only events written after it starts, so the agent does not send the history of the three logs.

The service entry holds the key in the registry value `Environment`. This chapter did not change the permissions on that registry key, so treat each node as a holder of the key, and rotate the key if a node is exposed.

Delete the folder `C:\Windows\Temp\lg` on each node after the install, because it holds the agent package.

## Step 9: Raise the fault again and find the events in IBM Cloud Logs

Repeat step 5 and step 6 now that the agent runs: set the threshold to 20, wait for event `1001` on node 1, then set it back to 90 and read it. Then read the events in IBM Cloud Logs. In the console, open the instance, choose **Logs**, and enter this query in the DataPrime editor.

```text
source logs | filter $l.subsystemname == 'hvmonitor'
```

The instance list of the console has a **Dashboard** link for each instance. It opens the Cloud Logs UI, where **Explore logs** > **Logs** holds the query editor. Look at the instance list first.

![The Logging instances list of the IBM Cloud console, filtered by poc-s2d: the instance poc-s2d-bm-logs, Active, in the resource group poc-s2d-bm-rg, Frankfurt (eu-de), Standard plan, with a Dashboard link.](images/29/console-logs-instance.png)

In the editor, choose **DataPrime**, set the time range to the last 24 hours and run the query. Look at the `Application` and `Subsystem` columns and the start of each message: the result shows three events of the subsystem `HvMonitor` from node 1, one `NEW fault` and two `CLEARED fault` messages.

![The Explore logs page of the IBM Cloud Logs UI with the DataPrime query source logs | filter $l.subsystemname == 'hvmonitor' and the range Last 24 hours: 3 logs from the application POC-S2D-BM-SPIK, subsystem HvMonitor. The first is the message CLEARED fault for the volume S2D-CSV running low on available storage capacity, event ID 1002; the second is the matching NEW fault, event ID 1001.](images/29/console-logs-hvmonitor-events.png)

To read the same events from your workstation, send the query to the instance's API with an IAM token of your own, not the ingestion key. The ingestion key has the `Sender` role and cannot read.

```bash
TOKEN=$(ibmcloud iam oauth-tokens --output json | python3 -c 'import sys,json;print(json.load(sys.stdin)["iam_token"].replace("Bearer ",""))')
curl -sS -X POST "https://$LOGS_GUID.api.eu-de.logs.cloud.ibm.com/v1/query" \
  -H "Authorization: Bearer $TOKEN" -H "Content-Type: application/json" \
  -d '{"query":"source logs | filter $l.subsystemname == '"'"'hvmonitor'"'"'","metadata":{"syntax":"dataprime","tier":"frequent_search","start_date":"2026-11-28T13:00:00.000Z","end_date":"2026-11-28T15:00:00.000Z","limit":50}}'
```

```text
2026-11-28 07:55:04 -0600 | poc-s2d-bm-spik | Application | HvMonitor | 1002 | CLEARED fault:{bcdbc543-dd50-4d44-8e36-f1c205c87000} :: Health Service fault Microsoft.Health.FaultType.Volume.Capacity: The volume 'S2D-CSV' is running low on available storage capacity. Object: Volume 'S2D-CSV' Not available Act
2026-11-28 07:45:06 -0600 | poc-s2d-bm-spik | Application | HvMonitor | 1001 | NEW fault:{bcdbc543-dd50-4d44-8e36-f1c205c87000} :: Health Service fault Microsoft.Health.FaultType.Volume.Capacity: The volume 'S2D-CSV' is running low on available storage capacity. Object: Volume 'S2D-CSV' Not available Action:
2026-11-28 07:35:04 -0600 | poc-s2d-bm-spik | Application | HvMonitor | 1002 | CLEARED fault:{ba64c303-388e-42cf-977e-6202aee972a1} :: Health Service fault Microsoft.Health.FaultType.Volume.Capacity: The volume 'S2D-CSV' is running low on available storage capacity. Object: Volume 'S2D-CSV' Not available Act
```
<!-- ev: logs-events-seen -->

The API returns a stream of JSON records. The listing shows them reduced to one line each by a small script: the time and computer name from the record, the channel, the event source, the event ID and the first part of the message. The labels of each record were `applicationname` set to the node name and `subsystemname` set to `HvMonitor`.

The second fault raised event `1001` at 07:45:06 and event `1002` at 07:55:04, and both reached IBM Cloud Logs. The Cloud Logs timestamp of event `1001` was one second after the time that Windows wrote it. Event `1002` at 07:35:04 belongs to the first fault. The first fault's event `1001`, written at 07:25:05, never arrived, because the agent was not running then (see "If it fails"). Only node 1 wrote events, because only node 1 owned the `Health` resource. The threshold was read back as 90 after both faults.

Two details of the query matter. The field `subsystemname` is stored in lower case, so a comparison with `'HvMonitor'` returns nothing, and `'hvmonitor'` finds the events. A filter on `$d.EventID` also works and needs no case.

### Result for a reference architecture

Use this wording for the monitoring section of a reference architecture. The lab proved the whole path from a Storage Spaces Direct fault to a record in IBM Cloud Logs.

- The Health Service raises the fault, a scheduled check on each node turns it into Application event `1001` (new) or `1002` (cleared), and the Logging agent sends the event to IBM Cloud Logs over the public ingress endpoint with an API key that holds the `Sender` role.
- The events were found in IBM Cloud Logs. Each record carries the node name, the channel, the provider and the event ID.
- A reader can alert on `1001` in IBM Cloud Logs. An alert definition was not created in this chapter.
- Both nodes opened a TCP connection to the public ingress endpoint and to the IAM endpoint on port 443, and the lab's node subnets have public gateways. A design with no public gateway needs the private ingress endpoint with a virtual private endpoint and `-IAMEnv PrivateProduction`. IBM's page describes both; neither was tested here.
- The agent keeps the key in the registry of each node. The reference design must say who rotates the key.

## Activity Tracker events from VPC

IBM's page [Activity tracking events for IBM Cloud VPC](https://cloud.ibm.com/docs/vpc?topic=vpc-at_events) says VPC sends activity tracking events through Activity Tracker Event Routing in `eu-de`, and that IBM Cloud Logs can show events that Event Routing routes to an IBM Cloud Logs instance. A target and a route in the account decide which instance receives them. This chapter created no target or route, so the events of the lab's VPC actions are not in `poc-s2d-bm-logs`.

<!-- ev: logs-agent-windows -->
<!-- ev: at-vpc-events -->

## If it fails

- **The agent service is stopped.** Run `Get-Service fluent-bit` and read the end of `C:\Program Files\logs-agent\fluent-bit.log`. In the lab the first start of the service on node 1 stopped about 30 seconds later (Service Control Manager event `7034`), and the cause was not found. The next start, with the log file enabled, ran for more than 20 minutes on both nodes. Events written while the agent is stopped are not sent: event `1001` of the first fault was lost this way.
- **The service stops at once and the log shows `Invalid operation add`.** The filter has a variable that the agent does not set. Use the filter from step 8.
- **The query returns nothing.** Compare the field in lower case (`'hvmonitor'`), widen the time range, and check that the agent runs on the node that owns `Health`.
- **The task runs and no event appears.** Read `C:\ProgramData\hv-monitor\state.json` on the node that owns `Health`, which `(Get-ClusterResource -Name Health).OwnerNode.Name` names. Only that node writes events.
- **Event `1900` appears.** The script failed. The event text holds the error message.
- **A fault does not clear after step 6.** Run `Get-HealthFault` and read the `Reason`. The threshold change in step 5 is the only fault this chapter raises, and the Health Service removes a fault only when it no longer sees the problem.

## Next steps

The check script, the task `HvMonitor` and the agent stay on both nodes. Delete the task and script with `Unregister-ScheduledTask -TaskName HvMonitor -Confirm:$false` and `Remove-Item C:\ProgramData\hv-monitor -Recurse`, and the agent with `Stop-Service fluent-bit`, `sc.exe delete fluent-bit` and `Remove-Item 'C:\Program Files\logs-agent' -Recurse`, on each node. Delete the instance and the service ID with `ibmcloud resource service-instance-delete poc-s2d-bm-logs` and `ibmcloud iam service-id-delete poc-s2d-bm-logs-sender`. The lab's resources are removed in the last chapter of the series.

Next: [Fail over the Hyper-V Network Controller REST address](30-fail-over-the-network-controller-rest-address.md).

## Where these come from

- Health Service faults, Microsoft Learn: [https://learn.microsoft.com/en-us/windows-server/failover-clustering/health-service-faults](https://learn.microsoft.com/en-us/windows-server/failover-clustering/health-service-faults)
- Modify Health Service settings, Microsoft Learn: [https://learn.microsoft.com/en-us/azure-stack/hci/manage/health-service-settings](https://learn.microsoft.com/en-us/azure-stack/hci/manage/health-service-settings)
- Deploying the Logging agent for Windows, IBM Cloud Docs: [https://cloud.ibm.com/docs/cloud-logs?topic=cloud-logs-agent-windows](https://cloud.ibm.com/docs/cloud-logs?topic=cloud-logs-agent-windows)
- Release notes for the Logging agent, IBM Cloud Docs: [https://cloud.ibm.com/docs/cloud-logs?topic=cloud-logs-release-notes-agent](https://cloud.ibm.com/docs/cloud-logs?topic=cloud-logs-release-notes-agent)
- Activity tracking events for IBM Cloud VPC, IBM Cloud Docs: [https://cloud.ibm.com/docs/vpc?topic=vpc-at_events](https://cloud.ibm.com/docs/vpc?topic=vpc-at_events)
