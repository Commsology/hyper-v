# Hyper-V failover clusters on IBM Cloud VPC bare metal

This repository holds a reference architecture for Windows Server Hyper-V on IBM Cloud VPC bare metal servers, the tutorials that build it, and the scripts behind the tutorials. The cluster uses Storage Spaces Direct (S2D) on the servers' local NVMe drives.

This is not an IBM product. IBM does not support it or publish it. It is the work of one author, who publishes it as documentation and source code under the Apache-2.0 licence. It uses IBM Cloud and Microsoft products, and you need your own accounts and licences for both.

## Terms used in this page

- **VPC:** virtual private cloud. The IBM Cloud network that holds the servers, subnets and routes.
- **Bare metal server:** a physical server that IBM Cloud dedicates to one customer. The cluster nodes are bare metal servers.
- **S2D:** Storage Spaces Direct. The Windows Server feature that pools the local drives of the nodes into shared storage.
- **Failover cluster:** the Windows Server feature that restarts a virtual machine on another node when its node fails.
- **Ledger:** the file in which `provision.sh` records every resource it creates, so that `teardown.sh` deletes only those.

## Status

- The design was built and tested on IBM Cloud in November and December 2026, in the `eu-de` region, on two and three `bx3d-metal-48x256` nodes with IBM's stock Windows Server 2025 Datacenter image.
- Each tutorial chapter was run on that lab. The lab was a single build, so the commands carry no guarantee for other regions, profiles or Windows builds.
- Read the limits and support page before you rely on a result.
- There is no stable release, no support and no service level. Bare metal servers cost money while they exist: run `teardown.sh`, or chapter 90, when you finish.
- The records of the lab runs (command output, journals and plans) stay in the private source repository and are not published here. Some pages and READMEs mention them.

## What is in this repository

| Folder | What it holds |
|---|---|
| `tutorials/docs/` | The reference architecture, the limits and licensing pages, the troubleshooting pages and the numbered tutorial chapters, as Markdown with their diagrams and screenshots. |
| `hyper-v-s2d-bm-poc/` | `provision.sh`, `configure-and-test.ps1` and `teardown.sh`, which build and remove the same lab by script, and the Terraform configuration of the VPC layer. |
| `hyper-v-s2d-bm-poc/hardening/` | Scripts and control lists that check and harden the hosts and the Windows and Linux VMs. |
| `hyper-v-s2d-bm-poc/monitoring/` | The alert and dashboard definitions for IBM Cloud Monitoring. |
| `hyper-v-s2d-bm-poc/route-failover/` | The script that moves a route when a cluster role moves between nodes. |
| `hyper-v-s2d-bm-poc/tests/` | Tests of the scripts, which run against a fake `ibmcloud` command and create nothing. |

## Requirements

To read the tutorials you need only a web browser: they are also at [www.commsology.com/platforms/hyper-v](https://www.commsology.com/platforms/hyper-v/), with the guides at [www.commsology.com/guides/hyper-v](https://www.commsology.com/guides/hyper-v/).

To run the scripts you need:

- An IBM Cloud account with bare metal server quota for `bx3d-metal-48x256` in your region, and an existing resource group.
- The `ibmcloud` CLI with the `vpc-infrastructure` and `tg` plug-ins, logged in, and `jq`.
- An SSH public key file, and a VPN or transit gateway connection into the VPC: no server in the design has a floating IP.
- `bash` 5 for the shell scripts (tested with 5.2). With the 3.2 that macOS ships, `provision.sh` writes a password that contains a single quote wrongly.
- PowerShell 7 on your workstation, to run the checks of the PowerShell scripts.

## Build and test

Build the documentation site with MkDocs:

```bash
pip install mkdocs==1.6.1 mkdocs-material==9.7.5
mkdocs build -f tutorials/mkdocs.yml
```

Some pages link to `hyper-v-s2d-bm-poc.tar.gz`. That archive is made by the commsology.com build from the `hyper-v-s2d-bm-poc` folder, so it is not a file in this repository, and those links do not work in a local build. Use the folder itself.

Run the shell script tests. They need `bash` 5 (tested with 5.2) and `jq`. Some of the tests fail on the `bash` 3.2 that macOS ships.

```bash
bash hyper-v-s2d-bm-poc/tests/test-provision.sh
bash hyper-v-s2d-bm-poc/tests/test-harden-linux-vm.sh
```

Run the PowerShell tests with Pester:

```powershell
Invoke-Pester -Path (Get-ChildItem -Recurse -Filter *.Tests.ps1).FullName
```

## Use the scripts

Read the chapters first. Chapter 00 explains the lab, and chapters 10 to 15 build it by hand. The scripted path builds the same lab in two steps.

1. Create the VPC, the nodes and the domain controller. Preview first: `--dry-run` reads and creates nothing.

   ```bash
   cd hyper-v-s2d-bm-poc
   ./provision.sh --dry-run --rg <resource-group> --ssh-pubkey <public-key-file> \
     --win-password '<password>'
   ```

   Run the same command without `--dry-run` to create the resources. A bare metal server takes 15 to 35 minutes to start.

2. Run `configure-and-test.ps1` on the domain controller with the command that `provision.sh` prints. It joins the nodes to the domain, creates the cluster and S2D, and runs the VM tests.

3. Remove the lab: `./teardown.sh --ledger <ledger-file> --yes`.

The Terraform configuration in `hyper-v-s2d-bm-poc/terraform/` builds the VPC layer from variables, as an alternative to `provision.sh`. Copy `example.tfvars` to `terraform.tfvars` and set the password in the environment, never in the file.

## Tutorials and reference

The tutorials, the reference architecture and the troubleshooting pages are in `tutorials/docs/`. Start with `tutorials/docs/index.md`. The same pages are at [www.commsology.com/platforms/hyper-v](https://www.commsology.com/platforms/hyper-v/) and [www.commsology.com/guides/hyper-v](https://www.commsology.com/guides/hyper-v/).

## Contributions

This repository does not accept pull requests or issues. It is published from a private source repository, and each publish replaces the files here. Use the contact details on [commsology.com](https://www.commsology.com) to get in touch.

## Licence

Apache-2.0. See `LICENSE`.
