# Catalyst + Modernization demo environment

One repo, one command, **infrastructure and code in the same demo**:

* **Infra / migration track** (Azure Catalyst, the agent-led successor to Azure Migrate): discovery, business case,
  assessment, Catalyst agent, wave plan, landing zone. Optional live "on-premises" Hyper-V estate with the appliance.
* **Code / modernization track** (GitHub Copilot modernization agent, `modernize` CLI): portfolio assessment of 13
  legacy .NET Framework / Java apps, database assessment, Oracle -> PostgreSQL conversion, rulebook-guided plan.
* **Bridge**: the same fictional insurer, *Caldova*. Every server in the Catalyst import maps to the application
  folder Modernize assesses ([`estate/crosswalk.md`](estate/crosswalk.md)).
* **Cost**: a priced analysis of keeping it up, with scenarios and levers ([`docs/02-cost-analysis.md`](docs/02-cost-analysis.md)).
  Short version: **~$3 for a demo day, ~$14 for a prep week (`lite`), ~$174/month if left on 24x7**; `full` left on is ~$960/month.

```
                       Your subscription (single RG, no inbound ports, Azure Bastion for access)
 ┌─────────────────────────────────────────────────────────────────────────────────────────────────────┐
 │  cmdemo-ws01  Modernization workstation (Ubuntu, D4s v5)         ◄── always (profile lite)          │
 │    Docker: SQL Server 2019 (Auto DB) · Oracle XE (Home DB) · Home Java app                          │
 │    modernize CLI · gh · JDK 17 · Maven · Node 22 · psql · 13 legacy apps (cloned at a pinned commit)│
 │                                                                                                     │
 │  cmdemo-hv01  Hyper-V host (Windows, E8s v6, nested virt)         ◄── only profile full             │
 │    16 nested VMs: Caldova core platform estate + Catalyst appliance + live deps                    │
 │                                                                                                     │
 │  ACR · Container Apps env · PostgreSQL Flexible · Log Analytics   ◄── only with -DeployTarget        │
 └─────────────────────────────────────────────────────────────────────────────────────────────────────┘
   Catalyst project (portal): imports estate/caldova-estate-import.csv (16 servers, 13 apps)
```

## Quick start

Region notes (learned from a real deployment on a managed MCAP tenant):
- The default is `swedencentral` for the VMs. `westeurope`, `francecentral` and `northeurope` lacked new-customer access
  or D4s v5 capacity on the authoring subscription; the script's preflight checks the size and quota.
- Container Apps environments and PostgreSQL (`-DeployTarget`) hit capacity errors in `swedencentral`, so they go to
  `-TargetLocation` (default `northeurope`).
- **No public IPs by default.** Some managed tenants block them (`AllowBringYourOwnPublicIpAddress`). VMs use default
  outbound access on their subnets and the NSG allows no inbound traffic. Pass `-UsePublicIp` to use Standard public
  IPs instead. Without them, the PostgreSQL firewall uses the Azure-services rule (0.0.0.0) because the workstation's
  egress address is not stable.

Prereqs: Azure CLI, PowerShell 7, Owner/Contributor on a subscription, vCPU quota (4 for `lite`, +8 for `full`), a
tenant with Azure Copilot / Catalyst agent enabled, a GitHub Copilot subscription.

```powershell
az login
./Deploy-Demo.ps1 -Location swedencentral                   # lite: ~10 min deploy + ~25 min self-build
./Deploy-Demo.ps1 -Location swedencentral -DeployTarget     # + ACR, Container Apps env, PostgreSQL, Log Analytics
./Deploy-Demo.ps1 -Profile full -RepoUrl https://github.com/<you>/catalyst-modernization-demo   # + Hyper-V estate (~100 min)
./Deploy-Demo.ps1 -WhatIf                                   # preview only
```

Then open [`docs/01-runbook.md`](docs/01-runbook.md) (prep checklist + 60-minute script).

Control cost:

```powershell
./scripts/Set-DemoPower.ps1 -Action Stop     # deallocate VMs between sessions
./scripts/Set-DemoPower.ps1 -Action Start
./scripts/Set-DemoPower.ps1 -Action Remove   # delete the resource group
```

VMs auto-shut down at 19:00 (`-AutoShutdownTime ''` to disable).

## Step by step: the appliance demo (profile `full`)

Details for every portal step are in [`docs/lab/portal-steps.md`](docs/lab/portal-steps.md).

1. **Deploy** into a new resource group. Don't deploy `full` over an existing `lite` group (the deployment fails).
   The GitHub repo must be **public**, because the Hyper-V host downloads its scripts from it. `-AcceptSqlExpressLicense`
   accepts Microsoft's SQL Server Express terms and installs SQL on `CALD-SQL01`.
   ```powershell
   az login
   ./Deploy-Demo.ps1 -Profile full -DeployTarget -ResourceGroup rg-cmdemo-full -AcceptSqlExpressLicense `
     -RepoUrl https://github.com/<you>/catalyst-modernization-demo
   ```
2. **Wait for the lab to build** (about 100 minutes), then check it. Project, discovery, assessment and replication
   checks fail until you have done the portal steps.
   ```powershell
   ./scripts/Get-LabStatus.ps1 -Wait
   ./tests/Test-CatalystLab.ps1
   ./scripts/Get-LabCredentials.ps1     # all passwords
   ```
3. **Create the Catalyst project** in the lab resource group, with public endpoint connectivity.
4. **Generate the appliance key:** project -> Discover -> virtualized with Hyper-V -> name (14 characters max) ->
   Generate key.
5. **Open the appliance:** Azure portal -> `cmdemo-hv01` -> Connect -> Bastion (`labadmin`), then the `CALD-APPLIANCE`
   shortcut on the desktop (`Administrator`). Tick **Clipboard** in the Remote Desktop connection prompt, otherwise you
   can't paste the key.
6. **Register:** `https://localhost:44368` -> wait for prerequisites and auto-update -> paste the key -> Verify ->
   Login. If services fail to update or keep crashing, see
   [troubleshooting](docs/lab/troubleshooting.md#catalyst-appliance).
7. **Start discovery:** `./scripts/03-Configure-ApplianceDiscovery.ps1` (needs `az login`).
8. **Pre-build the Catalyst content** (group, Azure VM assessment, business case). To also show the spreadsheet
   path, upload `estate/caldova-estate-import-full.csv` in the portal (optional):
   ```powershell
   ./scripts/Initialize-CatalystDemo.ps1
   ```
9. **Link the code:** add GitHub Copilot modernization code insights to the `CaldovaAuto` web app
   ([`docs/03-code-insights.md`](docs/03-code-insights.md)). This runs GitHub Copilot and needs your sign-in.
10. **Review and plan**, then follow [`docs/01-runbook.md`](docs/01-runbook.md).

### Stop and start between sessions

`Set-DemoPower.ps1` handles the VMs only. Stop and start PostgreSQL (`-DeployTarget`) separately. Azure restarts a
stopped flexible server by itself after 7 days.

```powershell
$rg = 'rg-cmdemo-full'
$pg = az postgres flexible-server list -g $rg --query "[0].name" -o tsv
./scripts/Set-DemoPower.ps1 -Action Start
az postgres flexible-server start -g $rg -n $pg     # 'stop' when you finish, with -Action Stop
```

The script uses the resource group of your last deployment (`lab.settings.local.json`). After a start, give the 16
nested VMs about 10 minutes, then check that the appliance services are running.

## Demo talk track: the application architecture and dependency map (`full` profile)

### The architecture in one picture

Connections the lab is built to create (monitoring and domain-controller links left out to keep it readable):

```mermaid
flowchart LR
  LNX01["LNX01<br/>public website"] --> WEB01["WEB01<br/>customer portal + Caldova Auto :8090"]
  LNX01 --> HRWEB01["HRWEB01<br/>HR portal"]
  LNX01 --> TIME01["TIME01<br/>adjuster timesheets"]
  WEB01 --> API01["API01<br/>policy API"]
  WEB01 --> CACHE01[("CACHE01<br/>Redis")]
  WEB01 --> MQ01["MQ01<br/>RabbitMQ"]
  WEB01 --> SQL01[("SQL01<br/>SQL Server")]
  TIME01 --> SQL01
  BI01["BI01<br/>loss reporting"] --> SQL01
  API01 --> PGSQL01[("PGSQL01<br/>PostgreSQL")]
  API01 --> CACHE01
  MQ01 --> ORDERS01["ORDERS01<br/>claims worker"]
  ORDERS01 --> PGSQL01
  ORDERS01 --> FS01["FS01<br/>file server"]
  HRWEB01 --> PGSQL01
  HRWEB01 --> FS01
  BI01 --> PGSQL01
  BI01 --> FS01
  LEGACY01["LEGACY01<br/>legacy EDI"] --> FS01
```

(The worker pulls from the queue; the arrow from MQ01 to ORDERS01 shows the message flow.) All server names start with
`CALD-`. `CALD-DC01` provides sign-in for the Windows servers.

### What to say, in order

1. **The business:** Caldova is an insurer. Customers use the portal and file auto claims; staff use HR, timesheets and
   loss reporting; claims are processed in the background.
2. **The layers:** public website in front, then web apps and an API, then shared data services (SQL, PostgreSQL, Redis,
   queue, files), all signing in against one domain controller.
3. **The problem:** the data services are shared, so you can't move one application without knowing who else uses them.
4. **The proof:** open the dependency map.

### The dependency view around `CALD-SQL01`

![Dependency map: BI01, TIME01 and WEB01 connect to SQL01, which connects to DC01](docs/images/dependency-map-sql01.png)

| On screen | Say |
|---|---|
| `BI01`, `TIME01`, `WEB01` -> `SQL01` | "Three applications share this database server: loss reporting, adjuster timesheets and the customer portal." |
| `SQL01` -> `DC01` | "The database depends on the domain, so identity has to be in Azure, or reachable from it, before this moves." |
| `sqlservr.exe` | "This is the database engine taking the connections." |
| `lsass.exe` | "This is Windows authentication talking to the domain." |
| So what | "We plan these together: move `SQL01` and its three consumers in the same wave, or keep connectivity to it while they move in turn." |

Suggested targets (from the lab's CMDB data): `SQL01` to Azure SQL Managed Instance, `WEB01` to App Service or a VM,
`TIME01` to a VM, `BI01` retired in favour of Power BI, and AD DS extended to Azure.

**Be straight if asked:** this is a lab. Most servers are stand-ins, and a small PowerShell/Python agent on each one holds
the connections open so the map has something to show. That is why `powershell.exe` appears among the processes.

## Profiles

| | `lite` (default) | `full` | `-DeployTarget` (either) |
|---|---|---|---|
| Modernization workstation + legacy Caldova stack | yes | yes | |
| Catalyst via CSV import (13 app servers) | yes | yes | |
| Hyper-V core-platform estate (15 servers), appliance, live dependencies, replication, test migration | | yes | |
| ACR, Container Apps env, PostgreSQL Flexible, Log Analytics | | | yes |
| Approx. always-on cost / month | ~$174 | ~$960 | +~$22-27 |

## Repository layout

| Path | What |
|---|---|
| `Deploy-Demo.ps1` | One-command deploy: preflight (providers, SKU, quota), secrets, Bicep deployment |
| `infra/main.bicep` (+ compiled `azuredeploy.json`) | Network, Bastion, workstation, optional Hyper-V host, optional target landing zone, auto-shutdown |
| `modernization/linux/setup-workstation.sh` | cloud-init script: tooling, pinned clone of the Caldova portfolio, DB init, `caldova-*` helper commands |
| `estate/caldova-estate-import.csv`, `estate/crosswalk.md` | Catalyst CSV (27-column template) and the server <-> app <-> lane mapping |
| `host/`, `roles/`, `scripts/`, `tests/`, `lab.settings.json` | Hyper-V lab build (adapted from azure-catalyst-lab, MIT) and helper scripts |
| `docs/01-runbook.md` | Merged demo runbook and prep checklist |
| `docs/02-cost-analysis.md` | Cost model, scenarios, optimization levers |
| `docs/lab/` | Portal walkthrough and troubleshooting for the Hyper-V lab |

## Sources and licensing

| Source | How it is used | License |
|---|---|---|
| [heisenberg-alt/azure-catalyst `docs/02-customer-demo-plan.md`](https://github.com/heisenberg-alt/azure-catalyst/blob/main/docs/02-customer-demo-plan.md) | Structure and talking points of the runbook are re-written, not copied; the CSV is newly authored in the same template format | n/a (no code used) |
| [Balunywa/azure-catalyst-lab](https://github.com/Balunywa/azure-catalyst-lab) | Hyper-V lab scripts vendored and adapted (`host/`, `roles/`, `scripts/`, `tests/`) | MIT, see `LICENSE` / `NOTICE.md` |
| [nishanil/caldova-ignite-demo](https://github.com/nishanil/caldova-ignite-demo) | **Not vendored.** Cloned at deploy time at the pinned commit `1e1ed5f` (`caldovaRef` in Bicep) | **No upstream license**: do not redistribute; this repo contains none of its code |

By deploying you accept the vendors' terms for Windows Server evaluation, Debian/Ubuntu images, SQL Server
Developer/Express, Oracle XE and the Azure Migrate appliance. This is a community demo, not an official Microsoft
product.

## Known limitations (honest list)

* Auto (ASP.NET, IIS Express) is Windows-only; on the workstation only its database runs. Its source is still assessed.
* The `full` Hyper-V estate is the *core platform* of the same company (15 `CALD-*` servers: AD, file, SQL, PostgreSQL,
  Redis, RabbitMQ, portals, claims worker, legacy EDI) with live dependencies; the 13 application servers are the CSV
  import. Both land in one Catalyst project (one domain `caldova.local`). Apart from Caldova Auto on `CALD-WEB01:8090`
  (the real app), the nested servers are stand-in workloads (IIS marker sites, a small Python API); the other real app
  code runs or is read on the workstation.
  Nested-virtualizing the 13 real legacy stacks would triple the host size.
* **Tested:** `./Deploy-Demo.ps1 -Location swedencentral -DeployTarget` (profile `lite`) was deployed end to end on a
  real tenant. The workstation built itself in ~7 min (Docker, SQL Server, Oracle XE and the Home app healthy, `modernize`
  1.0.95, `gh`, JDK 17, Node 22, `caldova-workcopy` generated 13 repo entries) and could reach the PostgreSQL target.
  The `full` profile was also built on that tenant and the appliance registered. It needed manual fixes (see
  [troubleshooting](docs/lab/troubleshooting.md)): zero-filled files in Windows guests, and appliance services crashing.
  **Not yet verified:** discovery results, assessment, replication and test migration.
