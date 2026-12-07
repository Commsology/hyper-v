# Send Hyper-V host metrics to IBM Cloud Monitoring

<!-- evidence: executed where=S2D-BM-CLUSTER lab, eu-de date=2026-12-01 -->

Send CPU, memory, disk, network and service metrics from the three Hyper-V nodes to an IBM Cloud Monitoring instance, then add a dashboard and two alerts.

Time: 90 minutes. Chapter 40 of the series, in the part "Operate the lab". By the end you will have:

- an IBM Cloud Monitoring instance in `eu-de` and a Monitor API token for it;
- the Windows exporter and a Prometheus agent on each node, sending metrics to that instance with Prometheus remote write;
- a PromQL query that lists the three nodes and the number of series each sends;
- a dashboard with five panels and two alert definitions, one of them fired on purpose by stopping the Windows Time service on node 3.

Chapter 29 reads cluster health and sends event logs to IBM Cloud Logs. This chapter adds metrics and history. [Chapter 29](29-monitor-the-hyper-v-cluster-and-alert-on-faults.md) is the model for the alerts on cluster faults.

![Each of the three nodes runs the Windows exporter, which the Prometheus agent reads every 60 seconds. The agent sends the metrics through the public gateway of the node's subnet to the Prometheus remote write endpoint of the Monitoring instance. The instance holds a dashboard and two alerts.](images/40/host-metrics-to-monitoring.drawio.svg)

The diagram shows the data path. Callouts 1, 2 and 3 are the nodes. On each node the Windows exporter publishes metrics on port 9182 and the Prometheus agent reads them every 60 seconds and sends them over HTTPS on port 443. The node subnets have public gateways, so the traffic leaves through the gateway to the public ingest endpoint of the instance. The instance keeps the metrics, draws the dashboard from them and evaluates the alerts. [Download the editable diagram](images/40/host-metrics-to-monitoring.drawio.svg). <!-- ev: diagram -->

## Before you begin

- You finished [chapter 17](17-add-a-third-node-to-the-cluster.md): the cluster `S2D-BM-CLUSTER` has three nodes (`poc-s2d-bm-spik`, `s2d-bm-n2` and `POC-S2D-BM-N3`), and each node subnet has a public gateway.
- You have an SSH session to each node as in chapter 14, and the IBM Cloud CLI is logged in to the account, region `eu-de`, resource group `poc-s2d-bm-rg`.
- You have `curl` and `jq` on the computer that runs the IBM Cloud CLI.
- The Monitoring instance is a paid resource. The plan `graduated-tier` is pay as you go.

## Terms used in this tutorial

- **IBM Cloud Monitoring:** the IBM Cloud service, built on Sysdig, that stores metrics, draws dashboards and evaluates alerts. Its catalog name is `sysdig-monitor`.
- **Windows exporter:** the open source `windows_exporter` service. It publishes the state of a Windows host as Prometheus metrics at `http://localhost:9182/metrics`.
- **Prometheus agent:** the `prometheus_agent` service installed next to the exporter. It reads the exporter and sends the samples out.
- **Prometheus remote write:** the protocol the agent uses to push samples to a remote store. IBM Cloud Monitoring accepts it at an ingest endpoint ([Prometheus remote write](https://cloud.ibm.com/docs/monitoring?topic=monitoring-prometheus_remote_write)).
- **Monitor API token:** a token of one user for one Monitoring instance. IBM requires it for remote write and for the Monitoring API. It differs from the access key of the instance.
- **PromQL:** the Prometheus query language. Dashboards and alerts of this chapter are PromQL expressions.
- **Collector:** a part of the Windows exporter that reads one area, for example `cpu` or `memory`. The installer takes a list of collectors.

## Step 1: Create the Monitoring instance

The instance stores the metrics. The lab used the plan `graduated-tier` in Frankfurt.

```sh
ibmcloud resource service-instance-create hyperv-monitoring sysdig-monitor graduated-tier eu-de -g poc-s2d-bm-rg
ibmcloud resource service-instance hyperv-monitoring --output json | jq -r '.[0].state, .[0].guid'
```

The catalog lists the plans `graduated-tier`, `graduated-tier-sysdig-secure-plus-monitor` and `lite`. The instance state was `active`. Note the GUID: later requests send it in the `IBMInstanceID` header. <!-- ev: instance -->

## Step 2: Get the Monitor API token

A service key of the instance returns a "Sysdig Access Key", the ingestion key of IBM's agent. Prometheus remote write does not accept that key. It needs the Monitor API token, which belongs to the user who requests it.

```sh
IAM_TOKEN=$(ibmcloud iam oauth-tokens --output json | jq -r '.iam_token')
curl -s https://eu-de.monitoring.cloud.ibm.com/api/token \
  -H "Authorization: $IAM_TOKEN" -H "IBMInstanceID: <instance-guid>" | jq -r '.token.key' > monitor-token.txt
wc -c monitor-token.txt
```

The response field `token.key` held a 36-character token. Keep it in the file `monitor-token.txt` and never print it. IBM states the requirement on the [remote write](https://cloud.ibm.com/docs/monitoring?topic=monitoring-prometheus_remote_write) page and the [Windows](https://cloud.ibm.com/docs/monitoring?topic=monitoring-agent_windows) page. <!-- ev: token -->

## Step 3: Download and check the installer

IBM's Windows page points to the Windows Prometheus Bundle on GitHub. Release v1.9.0 has one asset, `windows_exporter-1.9.0-x64.msi`. Download it from the [releases page](https://github.com/sysdiglabs/Sysdig-Windows-Prometheus-Bundle/releases) on your computer, check it, and copy it to `C:\Windows\Temp` on each node.

```sh
shasum -a 256 windows_exporter-1.9.0-x64.msi
```

```powershell
Get-FileHash C:\Windows\Temp\windows_exporter-1.9.0-x64.msi -Algorithm SHA256
Get-AuthenticodeSignature C:\Windows\Temp\windows_exporter-1.9.0-x64.msi | Format-List Status,SignerCertificate
Test-NetConnection ingest.prws.eu-de.monitoring.cloud.ibm.com -Port 443
```

The file is 76,210,176 bytes. The SHA-256 hash is `52814b812f09a30b9d250e252822231834DDC24B1D393D517C4D3E9A9A75FE8E`; the Mac prints it in lower case and the node in capitals, and they match. The signature status was `Valid` and the signer `CN=Sysdig, O=Sysdig, San Francisco`. On each node `TcpTestSucceeded` was `True`. <!-- ev: installer -->

## Step 4: Install the exporter and the agent on each node

The installer sets up both services. It takes the list of collectors, the ingest endpoint and the token. The public endpoint for Frankfurt is `https://ingest.prws.eu-de.monitoring.cloud.ibm.com/prometheus/remote/write`. The private endpoint, `https://ingest.prws.private.eu-de.monitoring.cloud.ibm.com/prometheus/remote/write`, was not used: the nodes send through their public gateways. Copy `monitor-token.txt` to `C:\Windows\Temp` on the node first. The script reads the token from that file and deletes the file, so the token does not stay in the command history.

```powershell
$token = (Get-Content C:\Windows\Temp\monitor-token.txt -Raw).Trim()
Remove-Item C:\Windows\Temp\monitor-token.txt
msiexec /i C:\Windows\Temp\windows_exporter-1.9.0-x64.msi ENABLED_COLLECTORS=cpu,logical_disk,os,system,net,memory,service SYSDIG_URL=https://ingest.prws.eu-de.monitoring.cloud.ibm.com/prometheus/remote/write SYSDIG_TOKEN=$token /qn
$LASTEXITCODE
Get-Service prometheus_agent,windows_exporter | Format-Table Name,Status,StartType
(Invoke-WebRequest http://localhost:9182/metrics -UseBasicParsing).Content.Split("`n").Count
```

The install exited with 0 on each node. The services `prometheus_agent` and `windows_exporter` were `Running` with the start type `Automatic`, and the metrics page returned about 4,400 to 4,700 lines per node. The agent configuration is in `C:\Program Files\windows_exporter\prometheus.yml`: the remote write URL, the bearer token, a relabel rule that sets `instance` to the computer name, a scrape interval of 60 seconds and the label `domain` with the value `poc-s2d-bm.local`. To replace a token, edit `bearer_token:` in that file and run `Restart-Service prometheus_agent`. <!-- ev: install -->

## Step 5: Check that the data arrives

The Prometheus agent counts its own sends. A node with a wrong token reports `prometheus_remote_storage_samples_failed_total` equal to `prometheus_remote_storage_samples_total`. Then query the instance for the series of each node.

```sh
curl -s -G https://eu-de.monitoring.cloud.ibm.com/prometheus/api/v1/query \
  -H "Authorization: $IAM_TOKEN" -H "IBMInstanceID: <instance-guid>" \
  --data-urlencode 'query=count by (instance) ({__name__=~"windows_.+"})' | jq -c '.data.result[] | [.metric.instance, .value[1]]'
```

The query returned three instances: `POC-S2D-BM-SPIK` with 4,374 series, `S2D-BM-N2` with 4,390 and `POC-S2D-BM-N3` with 4,117. After the token was replaced, node 1 sent 8,855 samples in 100 seconds with none failed, node 2 sent 4,443 and node 3 sent 8,342. The metric names used in this chapter are `windows_cpu_time_total`, `windows_memory_physical_free_bytes`, `windows_memory_physical_total_bytes`, `windows_logical_disk_free_bytes`, `windows_logical_disk_size_bytes`, `windows_net_bytes_received_total` and `windows_service_state`. <!-- ev: data -->

## Step 6: Create the dashboard

A dashboard is a JSON document posted to the Monitoring API. The file `dashboard-create.json` in `hyper-v-s2d-bm-poc/monitoring` (in the download [hyper-v-s2d-bm-poc.tar.gz](../hyper-v-s2d-bm-poc.tar.gz)) holds five panels: CPU used by node, memory used by node, free space on the C: volume, network received by node (MB per second), and cluster, Hyper-V and time services running.

```sh
curl -s -X POST https://eu-de.monitoring.cloud.ibm.com/api/v3/dashboards \
  -H "Authorization: $IAM_TOKEN" -H "IBMInstanceID: <instance-guid>" -H "Content-Type: application/json" \
  --data @hyper-v-s2d-bm-poc/monitoring/dashboard-create.json | jq '.dashboard.name'
```

The dashboard appears under My Dashboards. The API rejected the first bodies one after the other with these messages: "legendConfiguration cannot be null", "axesConfiguration cannot be null", "Unit cannot be set to 'auto'" and "New dashboard can't have version id". A unit such as `number` or `%` is accepted; the unit `byte rate` was rejected. The file in the repository holds the accepted body. <!-- ev: dashboard -->

![The dashboard Hyper-V cluster hosts in IBM Cloud Monitoring, Frankfurt, with four panels. CPU used by node shows 0.96, 0.82 and 0.54 percent for nodes 1, 2 and 3. Memory used shows 8.18, 11.19 and 4.99 percent. Free space on C: shows 87.12, 86.94 and 86.83 percent. Network received shows 0.10, 0.10 and 0.03 MB per second.](images/40/console-monitoring-dashboard.png)

![The lower panels of the dashboard. The panel Cluster, Hyper-V and time services running shows one line per node and service at the value 1. One line drops to 0 from about 10:12 to 10:17 and again from about 10:53.](images/40/console-monitoring-services-panel.png)

## Step 7: Create the two alerts

The first alert fires when any of the three services a node needs is not running: `ClusSvc` (the cluster service), `vmms` (Hyper-V Virtual Machine Management) and `W32Time` (Windows Time). The second fires when a volume has less than 10 percent free space. The files `alert-services.json` and `alert-volume.json` are in the same folder.

```sh
for f in alert-services alert-volume; do
  curl -s -X POST https://eu-de.monitoring.cloud.ibm.com/api/alerts \
    -H "Authorization: $IAM_TOKEN" -H "IBMInstanceID: <instance-guid>" -H "Content-Type: application/json" \
    --data @hyper-v-s2d-bm-poc/monitoring/$f.json | jq '.alert.id, .alert.name'
done
```

The alert "Hyper-V host: cluster, Hyper-V or time service stopped" uses the PromQL condition `windows_service_state{state="running",name=~"(?i)ClusSvc|vmms|W32Time"} == 0`, severity 2 (medium) and a condition time of 60 seconds. It got the id 1245375. The alert "Hyper-V host: volume low on free space" is true when free space is under 10 percent for 5 minutes, has severity 4 and got the id 1245376. No notification channel was attached to either, so an alert shows as an event in the console only. <!-- ev: alerts -->

## Step 8: Fire the service alert

Stop the Windows Time service on node 3, wait for the event, and start the service again.

```powershell
Stop-Service w32time
```

Run this query in the Monitoring Explore page, or with the query call of step 5:

```text
windows_service_state{state="running",name=~"(?i)ClusSvc|vmms|W32Time"} == 0
```

```powershell
Start-Service w32time
w32tm /query /status
w32tm /resync /force
w32tm /query /status
```

The service was stopped at 04:11 on the clock of node 3, which is 10:11 on the console. The query returned one series: `POC-S2D-BM-N3`, `W32Time`, value 0. The event "Hyper-V host: cluster, Hyper-V or time service stopped is Triggered" appeared at 10:13 and was `Resolved` after 5 minutes, when the service was started. Look at the `Source` line in the `w32tm` output. In the lab, a few seconds after the restart the node showed `Local CMOS Clock` at stratum 0. After `w32tm /resync /force` it showed stratum 3 from an IBM NTP address. The second alert was created and did not fire. <!-- ev: alert-test -->

![The Events page of IBM Cloud Monitoring shows one event, Hyper-V host: cluster, Hyper-V or time service stopped is Triggered, at 10:13:00 AM. The status is Resolved and it fired for 5 minutes. The labels include running true, prometheus_remote_write, poc-s2d-bm.local, POC-S2D-BM-N3, windows_exporter and W32Time.](images/40/console-monitoring-alert-event.png)

## What did not work

- **Cluster performance history did not start.** `Start-ClusterPerformanceHistory` printed "Starting cluster performance history using auto-provisioning" and created no volume. `Get-ClusterPerformanceHistory` and its alias `Get-ClusterPerf` failed with "Cluster performance history is not running. Run 'Start-ClusterPerformanceHistory' and try again." A volume named `ClusterPerformanceHistory` (ReFS, about 30 GB, three-way mirror) was created by hand with `New-Volume`. Then `Start-ClusterPerformanceHistory -ClusterDiskResource` with that volume, a restart of the `Health` resource and a move of its group to node 1 did not start it. The diagnostic log of the Health service showed, for each Health provider, "failed to process added configuration setting System.PerformanceHistory.AutoProvision.Enabled due to 0x80070032". The code 0x80070032 is `ERROR_NOT_SUPPORTED`. The storage health setting `System.PerformanceHistory.AutoProvision.Enabled` was `True`. Microsoft states that collection starts automatically after Storage Spaces Direct is enabled and lists no fix for this error ([Performance history for Storage Spaces Direct](https://learn.microsoft.com/en-us/windows-server/storage/storage-spaces/performance-history)). The cause was not found. This chapter therefore takes history from the exporter metrics, and cluster performance history was not available. <!-- ev: perf-history -->
- **The access key of the service key was rejected for remote write.** The agent on node 1 reported 31,002 failed samples out of 31,002 and no retries. The Monitor API token worked. <!-- ev: token -->
- **The first install used the collector `cs`.** The services were installed, but `windows_exporter` stayed stopped, and the application event log held "couldn't enable collectors ... unknown collector cs". Exporter 1.9.0 has no `cs` collector. A first memory panel with `windows_os_physical_memory_free_bytes` and `windows_cs_physical_memory_bytes` showed "No Data" for the same reason. The panel uses `windows_memory_physical_free_bytes` and `windows_memory_physical_total_bytes`. <!-- ev: install -->

## What to expect

- **The access key is not accepted for remote write.** The Monitor API token is. Use the key for IBM's own agent and the token for the Prometheus agent.
- **Exporter 1.9.0 has no `cs` collector.** A collector list that names it installs the services and leaves `windows_exporter` stopped.
- **A stopped service shows as a drop to 0.** The line of `windows_service_state` for that service falls to 0, and the alert fires after its 60-second condition.

## Next steps

To clean up, delete the instance and its service key. Both are billed or kept until deleted.

```sh
ibmcloud resource service-key-delete hyperv-monitoring-key
ibmcloud resource service-instance-delete hyperv-monitoring
```

The design requirements for this chapter, `HV-MGT-REQD-021` to `HV-MGT-REQD-024`, are in the [Management and operations](reference-architecture.md#management-and-operations) section of the reference architecture.

Next: [Remove the Hyper-V lab and stop the bills](90-remove-the-hyper-v-lab-and-stop-the-bills.md).

## Where these come from

- IBM Cloud Docs: [Monitoring agent for Windows](https://cloud.ibm.com/docs/monitoring?topic=monitoring-agent_windows).
- IBM Cloud Docs: [Prometheus remote write](https://cloud.ibm.com/docs/monitoring?topic=monitoring-prometheus_remote_write).
- Sysdig: [Sysdig Windows Prometheus bundle releases](https://github.com/sysdiglabs/Sysdig-Windows-Prometheus-Bundle/releases).
- Microsoft Learn: [Storage Spaces Direct performance history](https://learn.microsoft.com/en-us/windows-server/storage/storage-spaces/performance-history).
