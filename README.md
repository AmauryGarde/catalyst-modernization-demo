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

### Pasting into the appliance (profile `full`)

When you open the `CALD-APPLIANCE` shortcut on the Hyper-V host desktop, tick **Clipboard** in the Remote Desktop
connection prompt to allow access to it, then connect. Without it you can't paste the project key into the appliance.
If the session is already open, close it, reopen the shortcut, and copy the text again on the host.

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
  import. Both land in one Catalyst project (31 servers, one domain `caldova.local`). The nested servers are stand-in
  workloads (IIS marker sites, a small Python API), not the real Caldova app code, which runs on the workstation.
  Nested-virtualizing the 13 real legacy stacks would triple the host size.
* **Tested:** `./Deploy-Demo.ps1 -Location swedencentral -DeployTarget` (profile `lite`) was deployed end to end on a
  real tenant. The workstation built itself in ~7 min (Docker, SQL Server, Oracle XE and the Home app healthy, `modernize`
  1.0.95, `gh`, JDK 17, Node 22, `caldova-workcopy` generated 13 repo entries) and could reach the PostgreSQL target.
  **Not tested:** the `full` profile (Hyper-V build, appliance, the renamed `CALD-*` estate): ARM preflight only. Run it
  once before relying on it.
