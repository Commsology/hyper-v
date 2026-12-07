# Monitor Hyper-V VMs with IBM Cloud Monitoring and Logs

<!-- evidence: executed where=S2D-BM-CLUSTER lab, eu-de date=2026-12-01 -->

Send per-VM metrics from Hyper-V hosts, metrics and events from Windows and Linux VMs, a per-VM dashboard and a guest service alert to IBM Cloud.

Chapter 41 of the series, in the part "Operate the lab". By the end you will have:

- CPU, network, storage and health metrics of every VM in IBM Cloud Monitoring, read from the hosts with no agent in the VMs;
- the Windows exporter and a Prometheus agent inside one Windows VM, sending guest metrics such as memory and services;
- the Logging agent inside the same VM, sending its Application and System events to IBM Cloud Logs through a service ID that can only send;
- the same two kinds of agent inside one Linux VM: Prometheus in agent mode with the node exporter, and the Logging agent;
- a dashboard `Hyper-V VMs` with five panels and an alert on stopped guest services.

[Chapter 40](40-send-host-metrics-to-ibm-cloud-monitoring.md) sent the metrics of the three nodes to the Monitoring instance. [Chapter 29](29-monitor-the-hyper-v-cluster-and-alert-on-faults.md) sent the nodes' events to the Logs instance. This chapter extends both to the VMs that run on the nodes.

![Node 1 runs the Windows exporter with the hyperv collector, which reports all 11 VMs, and a Prometheus agent. Inside the VM poc-s2d-bm-vm-02 a second exporter with its own Prometheus agent sends guest metrics, and the Logging agent sends the guest's Application and System events. All three paths leave through the public gateway over HTTPS. The Monitoring instance holds the dashboard and the alert. The Logs instance holds the guest's events.](images/41/vm-monitoring-paths.drawio.svg)

The diagram shows three data paths. Path 1 is the exporter on the host: with the `hyperv` collector it reports every VM on the node, so the VMs need no agent. Path 2 is an exporter and a Prometheus agent inside a Windows VM; they report what only the guest knows. Path 3 is the Logging agent inside the VM, which reads the guest's Windows event log. A Linux VM uses the same paths with Linux agents (section [Linux guest](#linux-guest)). All three send over HTTPS on port 443 through the public gateway of the node's subnet. [Download the editable diagram](images/41/vm-monitoring-paths.drawio.svg). <!-- ev: diagram -->

## Before you begin

- You finished [chapter 40](40-send-host-metrics-to-ibm-cloud-monitoring.md): the Windows exporter and the Prometheus agent run on each node, the instance `hyperv-monitoring` exists, and you have its Monitor API token in a file `monitor-token.txt`.
- You finished [chapter 29](29-monitor-the-hyper-v-cluster-and-alert-on-faults.md) up to step 8: the instance `poc-s2d-bm-logs` exists in `eu-de` and you know how the Logging agent is installed.
- You have a Windows VM that runs on a node and a local Administrator password for it. The lab used `poc-s2d-bm-vm-02` (Windows Server 2025 Standard Evaluation, computer name `POC-S2D-BM-VM02`, address 10.10.1.20) on node 1, reached with PowerShell Direct as in [chapter 24](24-install-a-windows-guest-without-the-console.md).
- The VM can open TCP 443 to the Monitoring ingest host, the Logs ingress host and `cloud.ibm.com`. Check it in the VM with `Test-NetConnection <host> -Port 443`; `TcpTestSucceeded` must be `True` for each.
- The IBM Cloud CLI is logged in to the account, region `eu-de`, resource group `poc-s2d-bm-rg`.

## Terms used in this tutorial

- **`hyperv` collector:** the part of the Windows exporter that reads the Hyper-V performance counters of the host. It reports every VM on the host with the label `vm`.
- **Guest:** the operating system that runs inside a VM. A guest metric is read by an agent inside that operating system.
- **PowerShell Direct:** a way to run commands inside a VM from its Hyper-V host over the VM bus, with the VM's own credentials and no network path ([chapter 24](24-install-a-windows-guest-without-the-console.md)).
- **Service ID:** an IBM Cloud identity for a program instead of a person. The Logging agent signs in with the API key of a service ID.
- **`Sender` role:** the IBM Cloud Logs role that allows sending logs and nothing else. A key with this role cannot read the logs.
- **DataPrime:** the query language of IBM Cloud Logs. The API takes DataPrime queries.
- **Prometheus agent mode:** a way to run Prometheus that scrapes targets and forwards the samples with `remote_write` and keeps no local query store. The Linux guest runs it with `--enable-feature=agent`.
- **Node exporter:** the Prometheus exporter for Linux. It serves host metrics on port 9100.
- **Event ID:** the number that a Windows event log entry carries. `eventcreate` accepts event IDs from 1 to 1000.

## Step 1: Turn on the `hyperv` collector on each node

The exporter of chapter 40 was installed with the collectors `cpu,logical_disk,os,system,net,memory,service`. Add `hyperv` to the list in the exporter's configuration file, then restart the service. Do it on each node.

Edit `C:\Program Files\windows_exporter\config.yml`: on the line `collectors:` > `enabled:`, add `hyperv` to the list. Then run:

```powershell
Restart-Service windows_exporter
(Invoke-WebRequest http://localhost:9182/metrics -UseBasicParsing).Content.Split("`n") | Where-Object { $_ -like 'windows_hyperv*' } | Measure-Object | Select-Object -ExpandProperty Count
```

The exporter printed Hyper-V lines: 2,196 on node 1, 2,370 on node 2 and 1,476 on node 3. After one minute IBM Cloud Monitoring held the series. <!-- ev: hyperv-collector -->

## Step 2: Query the per-VM metrics from the hosts

Run each query in the Monitoring Explore page, or with the query call of chapter 40, step 5. The metrics are the ones the lab used:

| Metric | Label that names the VM | What it holds |
|---|---|---|
| `windows_hyperv_hypervisor_virtual_processor_total_run_time_total` | `vm`, and `core` | CPU run time of each vCPU in seconds |
| `windows_hyperv_virtual_network_adapter_received_bytes_total` | `adapter` | Bytes received by each adapter |
| `windows_hyperv_virtual_storage_device_bytes_read` and `_bytes_written` | `device` | Bytes read and written, by the path of the VHDX or VM configuration file |
| `windows_hyperv_virtual_machine_health_total_count` | none; the label `state` | VMs per health state on the node |

Caption: Hyper-V metrics used in this chapter.

The CPU metric counts seconds, so its rate is seconds per second summed over the vCPUs. Multiply by 100 for percent of one vCPU:

```text
sum by (vm) (rate(windows_hyperv_hypervisor_virtual_processor_total_run_time_total[2m])) * 100
```

The query listed all 11 VMs, among them `poc-s2d-bm-vm-01`, `poc-s2d-bm-vm-02`, `sdn-gw`, `sdn-vm-a`, `sdn-vm-b`, `TestVM-01`, `TestVM-02`, `hv-vmm-01`, `vbr-hv-clu-lin01`, `vbr-hv-smb-lin01` and `vbr-hv-win01-fb`. A first version of the panel divided by `1e7` and showed 0 for every VM, because the counter is in seconds and not in units of 100 nanoseconds.

The adapter label of a VM adapter reads `<VM name>_Network Adapter_<GUID>--<GUID>`. The metric also holds host adapters such as `vSwitch-External` and `PAhostVNic1`. The first network panel took the VM name with the pattern `(.*)_Network Adapter.*` and showed `n/a` legends, because the host adapters do not match. The fixed panel selects `adapter=~".+Network Adapter.+"` and takes the VM name with `^([^_]+)_.*`.

The `windows_hyperv_virtual_machine_health_total_count` metric with the state `ok` read 7, 5 and 3 on the three nodes and `critical` read 0. <!-- ev: vm-metrics -->

## Step 3: Install the exporter inside the VM

Metrics from inside the VM add what the host cannot see: memory in use, services and logical disks. The lab copied the signed `windows_exporter-1.9.0-x64.msi` of chapter 40 from node 1 into the VM with PowerShell Direct. Run these commands on node 1.

```powershell
$cred = Get-Credential -UserName Administrator -Message 'Local Administrator of the VM'
$s = New-PSSession -VMName poc-s2d-bm-vm-02 -Credential $cred
Copy-Item C:\Windows\Temp\windows_exporter-1.9.0-x64.msi -Destination C:\Windows\Temp\ -ToSession $s
Copy-Item C:\Windows\Temp\monitor-token.txt -Destination C:\Windows\Temp\ -ToSession $s
Invoke-Command -Session $s -ScriptBlock { Get-FileHash C:\Windows\Temp\windows_exporter-1.9.0-x64.msi -Algorithm SHA256 }
```

Inside the VM, the hash was `52814B812F09A30B9D250E252822231834DDC24B1D393D517C4D3E9A9A75FE8E`, the value of chapter 40. Then install with the same `msiexec` properties as chapter 40, step 4. The script reads the token from the file, deletes the file and deletes the installer.

```powershell
Invoke-Command -Session $s -ScriptBlock {
  $token = (Get-Content C:\Windows\Temp\monitor-token.txt -Raw).Trim()
  Remove-Item C:\Windows\Temp\monitor-token.txt
  msiexec /i C:\Windows\Temp\windows_exporter-1.9.0-x64.msi ENABLED_COLLECTORS=cpu,logical_disk,os,system,net,memory,service SYSDIG_URL=https://ingest.prws.eu-de.monitoring.cloud.ibm.com/prometheus/remote/write SYSDIG_TOKEN=$token /qn
  $LASTEXITCODE
  Remove-Item C:\Windows\Temp\windows_exporter-1.9.0-x64.msi
  Get-Service prometheus_agent,windows_exporter | Format-Table Name,Status,StartType
}
```

The install exited with 0. The services `prometheus_agent` and `windows_exporter` were `Running` with the start type `Automatic`. <!-- ev: guest-exporter -->

## Step 4: Check the guest metrics in Monitoring

The Prometheus agent counts its sends. After 90 seconds it had sent 1,924 samples and 0 had failed. Then query the instance for the series per instance, as in chapter 40, step 5.

```text
count by (instance) ({__name__=~"windows_.+"})
```

The instance list held `POC-S2D-BM-VM02` with 1,871 `windows_` series, next to the three nodes. <!-- ev: guest-data -->

## Step 5: Create a service ID that can only send logs

The Logging agent in the VM signs in with an API key. The service ID gets the `Sender` role on the one Logs instance, so the key can send logs and cannot read them. Run the commands on your workstation.

```bash
ibmcloud iam service-id-create hyperv-vm-logs-sender -d "Sends Windows guest events from Hyper-V VMs"
ibmcloud iam service-policy-create hyperv-vm-logs-sender --roles Sender --service-name logs --service-instance <logs-instance-guid>
ibmcloud iam service-api-key-create hyperv-vm-logs-ingest hyperv-vm-logs-sender --file vm-logs-ingest-key.json
```

The first policy command failed, because the variable that held the instance GUID also held the header text of the CLI output. Read the GUID with `ibmcloud resource service-instance poc-s2d-bm-logs --guid` only when no header text comes with it, or copy the GUID by hand. The key is in the field `apikey` of `vm-logs-ingest-key.json`. Keep the file out of the repository and delete it after the install. <!-- ev: sender-id -->

## Step 6: Install the Logging agent inside the VM

The agent is the Logging agent of chapter 29, version 1.9.1. Its zip file has the SHA-256 `d2d96b264019cba0244c71b5a2a5f1b9d50ec615bd823a400ed609e462fddfbc`. Copy the zip file, IBM's `configure-logs-agent.ps1` and a file `k.txt` that holds only the key into `C:\Windows\Temp\lg` in the VM, with `Copy-Item -ToSession` as in step 3. Then run the script of [chapter 29, step 8](29-monitor-the-hyper-v-cluster-and-alert-on-faults.md#step-8-install-the-agent-as-a-service-on-both-nodes) inside the VM with these differences:

- the channels are `Application,System`;
- the metadata filter adds `meta.environment lab` and `meta.platform windows-guest`;
- the `-TargetHost` is `<logs-instance-guid>.ingress.eu-de.logs.cloud.ibm.com`.

Save the script as a file in the VM and run it with `-File`. A script of about 4 KB sent as `-EncodedCommand` over SSH to the node produced no output and exit code 0, because the command line was too long.

```powershell
Get-Service fluent-bit | Format-Table Name, Status, StartType
"Key file left on the VM: $(Test-Path C:\Windows\Temp\lg\k.txt)"
```

The service `fluent-bit` was `Running` with the start type `Automatic`, and the key file was gone. One copy into the VM failed: the `.sha256` file, after repeated SSH logins to the node were refused for a few minutes with "Permission denied". The install then used the checksum that IBM prints at its download location, which matched the zip file. <!-- ev: guest-agent -->

## Step 7: Send a test event and find it in IBM Cloud Logs

Write one event to the Application log of the VM. `eventcreate` accepts event IDs from 1 to 1000: `/ID 4101` failed and `/ID 901` worked. Run it inside the VM.

```powershell
eventcreate /T WARNING /ID 901 /L APPLICATION /SO HvGuestTest /D "Guest log test from poc-s2d-bm-vm-02 on the Hyper-V cluster"
```

Read the event from your workstation with an IAM token of your own, as in chapter 29, step 9. The body sets `metadata.tier` to `frequent_search` and `metadata.syntax` to `dataprime`. The values `TIER_FREQUENT_SEARCH` and `QUERY_SYNTAX_DATAPRIME` were rejected.

```bash
curl -sS -X POST "https://<logs-instance-guid>.api.eu-de.logs.cloud.ibm.com/v1/query" \
  -H "Authorization: Bearer $TOKEN" -H "Content-Type: application/json" \
  -d '{"query":"source logs | filter $d.subsystemName == '"'"'HvGuestTest'"'"' | limit 3","metadata":{"syntax":"dataprime","tier":"frequent_search"}}'
```

The event arrived with `applicationName` `POC-S2D-BM-VM02`, `subsystemName` `HvGuestTest`, `EventID` 901, severity 3 and `meta.platform` `windows-guest`. <!-- ev: guest-event -->

In the Cloud Logs UI, open **Explore logs** and choose the guest in the **Application** filter of the left panel. With the range of the last 15 minutes the filter listed 18 events. Among them were `Microsoft-Windows-Time-Service` events of the guest, for example "The time service is now synchronizing the system time ... VM IC Time Synchronization Provider", written when Windows Time was restarted in the guest. A Lucene query with `applicationname:` returned "No results found" for the same events; the filter in the left panel worked. <!-- ev: guest-logs-ui -->

![The Explore logs page of the IBM Cloud Logs UI with the Application filter set to the guest poc-s2d-bm-vm02: 18 logs in the last 15 minutes. The first two are events of the subsystem Microsoft-Windows-Time-Service from POC-S2D-BM-VM02, one about the time service synchronizing with the VM IC Time Synchronization Provider and one about the NtpClient receiving valid time data.](images/41/console-guest-logs.png)

## Step 8: Create the dashboard

The file `dashboard-vms-create.json` in `hyper-v-s2d-bm-poc/monitoring` (in the download [hyper-v-s2d-bm-poc.tar.gz](../hyper-v-s2d-bm-poc.tar.gz)) holds the dashboard `Hyper-V VMs` with five panels: VM CPU from the hosts, VM network received from the hosts in MB per second, guest CPU used, guest memory used and guest services running.

```sh
curl -s -X POST https://eu-de.monitoring.cloud.ibm.com/api/v3/dashboards \
  -H "Authorization: $IAM_TOKEN" -H "IBMInstanceID: <monitoring-instance-guid>" -H "Content-Type: application/json" \
  --data @hyper-v-s2d-bm-poc/monitoring/dashboard-vms-create.json | jq '.dashboard.name'
```

The dashboard appears under My Dashboards. The same body was posted a second time as a test and the API accepted it. At the time of the screenshot, memory in the guest read 30.41 percent, guest CPU 1.11 percent and VM CPU from the hosts for `poc-s2d-bm-vm-02` 4.23 percent. <!-- ev: dashboard -->

![The dashboard Hyper-V VMs in IBM Cloud Monitoring. The panel VM CPU used, seen from the hosts, lists the VMs; the first legend value is hv-vmm-01 at 7.57 and poc-s2d-bm-vm-02 shows 4.23 percent. The panel VM network received shows poc-s2d-bm-vm-02 at 0.0003 MB per second. Guest CPU used for poc-s2d-bm-vm-02 shows 1.11 percent and guest memory used shows 30.41 percent.](images/41/console-vm-dashboard.png)

![The lower part of the dashboard. Guest CPU used and guest memory used repeat. The panel Guest services running shows one line each for EventLog, W32Time, Winmgmt and fluent-bit at the value 1 over the last hour.](images/41/console-vm-services-panel.png)

## Step 9: Create the guest service alert and stop a service

The alert fires when one of four services in a guest is not running: Windows Event Log (`EventLog`), Windows Time (`W32Time`), Windows Management Instrumentation (`Winmgmt`) or the Logging agent (`fluent-bit`). The file `alert-guest-services.json` is in the same folder.

```sh
curl -s -X POST https://eu-de.monitoring.cloud.ibm.com/api/alerts \
  -H "Authorization: $IAM_TOKEN" -H "IBMInstanceID: <monitoring-instance-guid>" -H "Content-Type: application/json" \
  --data @hyper-v-s2d-bm-poc/monitoring/alert-guest-services.json | jq '.alert.id, .alert.name'
```

The alert "Hyper-V guest: a key Windows service is stopped" got the id 1245407. Its condition is `windows_service_state{instance=~"POC-S2D-BM-VM.*",state="running",name=~"(?i)EventLog|W32Time|Winmgmt|fluent-bit"} == 0`, with severity 2 and a condition time of 60 seconds. No notification channel was attached.

Stop the Windows Time service inside the VM, check the metric, and start the service again.

```powershell
Stop-Service w32time
Start-Service w32time
```

The first test stopped the service at 03:53:01 on the clock of the guest, which is 11:53 UTC, and started it again at 03:57:59. The Events page showed no event for the guest in the first 5 minutes, and the test was recorded as a failure. The page did list the event later: "Hyper-V guest: a key Windows service is stopped is Triggered" at 11:55:00, `Resolved` after 4 minutes, with the labels `POC-S2D-BM-VM02` and `W32Time`. The alert had fired. The Events page lists an alert event several minutes after the alert fires.

The second test measured that delay. The service was stopped at 13:21:30 UTC and started at 13:28:28 UTC. The metric read 0 for the whole time. The Events page was loaded at 13:24, 13:28 and 13:31 with the range set to the last hour, and it listed 0 events each time. At 13:31 with the range set to the last 2 days, and at 13:33 with the range set to 6 hours, it listed the event "Hyper-V guest: a key Windows service is stopped is Triggered" with the time 13:24:00, 2 minutes 30 seconds after the stop. The event first appeared between 13:28 and 13:31, 7 to 10 minutes after the stop. <!-- ev: guest-alert -->

![The Events page of IBM Cloud Monitoring, last 6 hours, listing two events at 1:24:00 PM. The first is Hyper-V guest: a key Windows service is stopped is Triggered, with the labels running true, prometheus_remote_write, WORKGROUP, POC-S2D-BM-VM02, windows_exporter and W32Time. The second is Hyper-V host: cluster, Hyper-V or time service stopped is Triggered, with the same labels.](images/41/console-guest-alert-event.png)

The host alert of [chapter 40](40-send-host-metrics-to-ibm-cloud-monitoring.md) has no `instance` condition, so it matches the guest as well. Both alerts fired for the guest service, as the screenshot shows. The alerts had no notification channel, so the Events page was the only place that showed them. To be told within a minute, attach a notification channel to the alert.

## Linux guest

A Linux VM needs the same two agents as the Windows VM: one for metrics and one for logs. The lab used `hv-harden-lin01` (Ubuntu 24.04.5, address 10.10.1.17) on node 1. Its firewall, UFW, denied inbound traffic by default and allowed outbound traffic, and SSH accepted keys only. The VM was reached by SSH from node 2. The agents send outbound over HTTPS on port 443, so no inbound rule was needed.

From the VM, `curl` to the Monitoring ingest host, the Logs ingress host and `cloud.ibm.com` over HTTPS returned the HTTP codes 404, 404 and 302. The path to the public endpoints worked. The private endpoints were not tested.

### Create a second key for the service ID

IBM shows an API key only when the key is created. The key `hyperv-vm-logs-ingest` is held only in the Windows VM, so the Linux VM got a second key for the same service ID. The service ID keeps the `Sender` role of step 5.

```bash
ibmcloud iam service-api-key-create hyperv-linux-logs-ingest hyperv-vm-logs-sender --file linux-logs-ingest-key.json
```

The key went from the workstation through node 2 into a file readable by root only in the VM. The file was shredded after the install, and no copy of the key remained in the VM. Put the Monitor API token of chapter 40, step 2 into a second root-only file the same way. Pass both to the install commands in the sections that follow as files and never write a key on a command line. <!-- ev: linux-key -->

### Install the Logging agent

The lab used IBM's Logging agent 1.9.1 as a DEB package for Ubuntu 24, `logs-router-agent-ubuntu24-1.9.1.deb` (41,089,078 bytes), from `https://logs-router-agent-install-packages.s3.us.cloud-object-storage.appdomain.cloud/` together with its `.sha256` file. Run these commands in the VM as root. The first command compares the file with the checksum file. It printed `OK`.

```bash
sha256sum -c logs-router-agent-ubuntu24-1.9.1.deb.sha256
dpkg -i logs-router-agent-ubuntu24-1.9.1.deb
/opt/fluent-bit/bin/post-config.sh -h <logs-instance-guid>.ingress.eu-de.logs.cloud.ibm.com -p 443 -a IAMAPIKey -k "$(cat /root/logs-key.txt)" --subsystem-name linux-guest --application-name hv-harden-lin01
systemctl is-active fluent-bit
```

The `-k` option takes the key as an argument, so the key is visible in the process list of the VM while the command runs. The service `fluent-bit` was `active`. <!-- ev: linux-logging-agent -->

### Install the exporter and the Prometheus agent

Ubuntu has both programs in its archive, and `apt` checks their signatures. The lab installed `prometheus-node-exporter` 1.7.0-1ubuntu0.3 and `prometheus` 2.45.3+ds-2ubuntu0.3.

```bash
apt-get install -y prometheus-node-exporter prometheus
```

Put the agent mode flags in `/etc/default/prometheus`:

```text
ARGS="--enable-feature=agent --storage.agent.path=/var/lib/prometheus/agent --config.file=/etc/prometheus/prometheus.yml"
```

Replace `/etc/prometheus/prometheus.yml` with this file. The scrape interval is 60 seconds. The job `node` scrapes the exporter on `localhost:9100`, labels the series, sets the label `instance` to the VM name and sends the samples to the Monitoring instance with the token read from a file.

```yaml
global:
  scrape_interval: 60s
scrape_configs:
  - job_name: node
    static_configs:
      - targets: ['localhost:9100']
        labels:
          domain: poc-s2d-bm.local
          os: linux-guest
    relabel_configs:
      - target_label: instance
        replacement: hv-harden-lin01
remote_write:
  - url: https://ingest.prws.eu-de.monitoring.cloud.ibm.com/prometheus/remote/write
    authorization:
      type: Bearer
      credentials_file: /etc/prometheus/monitor-token
```

The file `/etc/prometheus/monitor-token` holds only the token, belongs to `root:prometheus` and has the mode 640. Then restart the service and check the three services.

```bash
systemctl restart prometheus
systemctl is-active prometheus prometheus-node-exporter fluent-bit
```

All three printed `active`. <!-- ev: linux-metrics-agent -->

### Check the metrics in Monitoring

Prometheus's own counters showed 0 samples sent after 20 seconds, because the first send had not happened yet. About 3 minutes after the install, this query in Explore returned 1,605 series:

```text
count by (instance) ({__name__=~"node_.+",instance="hv-harden-lin01"})
```

<!-- ev: linux-metrics-data -->

### Find the events in Logs

The agent's default input path is `/var/log/**/*.log`. Run the first query of step 7 with the filter changed to the application name:

```text
source logs | filter $l.applicationname == 'hv-harden-lin01'
```

The query returned events from `/var/log/apt/term.log` (160) and `/var/log/apt/history.log` (6), with the `subsystemName` `linux-guest`. <!-- ev: linux-first-logs -->

A test line written to the top-level file `/var/log/hvguesttest.log` did not arrive within about 2 minutes, after 2 queries. The same line written to `/var/log/hvtest/hvguesttest.log` arrived. The cause was not isolated. The file `/var/log/syslog` has no `.log` suffix, so the path pattern does not match it.

```bash
mkdir -p /var/log/hvtest
echo "$(date -u +%FT%TZ) WARNING HvGuestTest Linux guest log test from hv-harden-lin01 on the Hyper-V cluster" >> /var/log/hvtest/hvguesttest.log
```

The event arrived with `applicationName` `hv-harden-lin01`, `file` `/var/log/hvtest/hvguesttest.log`, `meta.hostname` `hv-harden-lin01`, `subsystemName` `linux-guest` and the tag `host.var.log.hvtest.hvguesttest.log`. The `log` field read "2026-12-02T15:00:29Z WARNING HvGuestTest Linux guest log test from hv-harden-lin01 on the Hyper-V cluster". <!-- ev: linux-test-event -->

In the Cloud Logs UI, **Explore logs** with the Application filter set to `hv-harden-lin01` and the range of the last 15 minutes listed 167 events. The first was the test line. <!-- ev: linux-logs-ui -->

![The Explore logs page of the IBM Cloud Logs UI with the Application filter set to hv-harden-lin01: 167 logs in the last 15 minutes. The first log is the test line HvGuestTest Linux guest log test from hv-harden-lin01 on the Hyper-V cluster, from the file /var/log/hvtest/hvguesttest.log with the subsystem linux-guest. The next logs come from /var/log/apt/history.log and /var/log/apt/term.log.](images/41/console-linux-guest-logs.png)

## What to expect

- **The `hyperv` collector gives CPU, network, storage and health for every VM from the hosts,** without touching the guests.
- **A guest exporter adds what only the guest knows:** memory, services and logical disks.
- **Events need an agent in the guest.** The host collector does not read the guest's event log.
- **`-EncodedCommand` over SSH fails silently for long scripts.** A script of about 4 KB gave no output and exit code 0. Run it from a file with `-File`.
- **Repeated SSH logins to a node can be refused for a few minutes.** A file copy failed with "Permission denied" until they were accepted again. Take the checksum from IBM's download location when the `.sha256` file did not arrive.
- **`eventcreate /ID` accepts 1 to 1000 only.**
- **The Events page lists an alert event 7 to 10 minutes after the service stops.** A check after 5 minutes found nothing. Wait at least 10 minutes, or attach a notification channel.
- **The host exporter reports a Linux guest too.** The `hyperv` collector listed `hv-harden-lin01`, an Ubuntu 24.04 guest, in the CPU query before any agent was installed.
- **A Linux guest sends metrics and events with two agents.** Prometheus with the node exporter sent 1,605 `node_` series, and the Logging agent sent files of `/var/log` to Logs.
- **The Logging agent's default path `/var/log/**/*.log` did not collect a top-level file.** A line written to `/var/log/hvguesttest.log` did not arrive within about 2 minutes; the same line in `/var/log/hvtest/` arrived. The cause was not isolated. `/var/log/syslog` has no `.log` suffix and is not in the path pattern.
- **IBM shows an API key only when it is created.** A second guest needs a second key for the same service ID, or the first key kept in a safe place.

## Next steps

To clean up, delete the service ID `hyperv-vm-logs-sender` with its keys `hyperv-vm-logs-ingest` and `hyperv-linux-logs-ingest`, the dashboard `Hyper-V VMs` and the alert 1245407. The Logging agent and the exporter stay in the Windows VM until you remove them. In the Linux VM, remove the packages `fluent-bit`, `prometheus` and `prometheus-node-exporter` with `apt remove`.

The design requirements for this chapter, `HV-MGT-REQD-025` to `HV-MGT-REQD-028`, are in the [Management and operations](reference-architecture.md#management-and-operations) section of the reference architecture.

Next: [Remove the Hyper-V lab and stop the bills](90-remove-the-hyper-v-lab-and-stop-the-bills.md).

## Where these come from

- IBM Cloud Docs: [Prometheus remote write](https://cloud.ibm.com/docs/monitoring?topic=monitoring-prometheus_remote_write).
- IBM Cloud Docs: [Logging agent for Windows](https://cloud.ibm.com/docs/cloud-logs?topic=cloud-logs-agent-windows).
