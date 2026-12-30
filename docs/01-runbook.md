# Runbook: Catalyst + Modernization demo (60 minutes)

Story: **"From unknown estate to committed plan to modernized code, one thread."**
Catalyst tells you *what you have, what it costs and in which order to move it*; the GitHub Copilot modernization
agent (`modernize` CLI) changes *the code* so the workload lands on the right Azure service.

Adapted from the Azure Catalyst customer-demo runbook (45 min, Option A import-based) and extended with a 20-minute
code track. Estate and application mapping: [`estate/crosswalk.md`](../estate/crosswalk.md).

## Prep checklist (start 2+ business days before)

1. **Tenant admin enables Azure Copilot + Catalyst agent access.** #1 blocker. Verify yourself in a new Copilot chat.
2. Subscription where you are **Owner/Contributor and can register Entra apps** (needed to create a Catalyst project).
3. Deploy: `./Deploy-Demo.ps1 -Location swedencentral` (add `-DeployTarget` to show a landing zone, `-Profile full`
   only if you need live discovery/replication; see [cost analysis](02-cost-analysis.md)).
4. **Workstation (T-1 day):** Bastion -> `cmdemo-ws01` as `labadmin`, run `caldova-status`; expect stage 6/6 done and
   `{"status":"UP"}` from Home. If not: `sudo tail -f /var/log/cmdemo-setup.log`.
5. **GitHub Copilot auth (T-1 day):** `gh auth login` on the workstation (device flow), then `modernize --version`.
   If the CLI is missing: install from https://aka.ms/ghcp-modernization-agent.
6. **Create the Catalyst project**, supported geography matching the customer story, and **import
   `estate/caldova-estate-import.csv`** (Discover -> Import using CSV). Generate the **business case** and the
   **Azure VM assessment** the day before; generation is dead air live.
7. **Pre-bake the Modernize outputs** on a disposable work copy (see "Code track"). Assessments and plans use Copilot
   requests and take minutes. Keep the `.github/modernize/` folders and re-run one small assessment live.
   `./scripts/Initialize-CatalystDemo.ps1` pre-builds the assessment and business case for step 6 (discovered servers only; the CSV import is done in the portal).
8. Dry-run every Catalyst agent prompt (preview; responses vary) and screenshot each step as a fallback.
9. Pre-generate the landing-zone Terraform download.
10. Optional `full` profile: follow [`docs/lab/portal-steps.md`](lab/portal-steps.md) and prove it with
    `./tests/Test-CatalystLab.ps1`.
11. Set a **budget alert** on the RG and remember the 19:00 auto-shutdown so the VM does not stop mid-demo.

## Script

**0-3 min, frame.** Unknown estate, end-of-support OS risk, no credible business case, legacy code that blocks the
move. Promise: one thread from CMDB export to a code-level plan.

**3-10 min, Catalyst discovery.** Project -> Discover options (appliance, collector, **CMDB/CSV import**).
Show the imported 16 Caldova servers; filter on OS to surface Windows Server 2012 R2 (`CALD-ASSET-WEB01`) and the
RHEL 7 / Ubuntu 18.04 servers. Say: *"your CMDB export is enough to start today."* (Imported servers cannot be
migrated and have no dependency data; set expectations.) With the `full` profile the same project also shows the 15
live `CALD-*` core-platform servers: open the **dependency map** there (customer portal -> policy API -> PostgreSQL /
Redis) to show what the CSV path cannot. Talk track and screenshot:
[README, application architecture and dependency map](../README.md#demo-talk-track-the-application-architecture-and-dependency-map-full-profile). See also the second table in the crosswalk.

**10-17 min, business case.** Open the pre-baked business case: on-prem TCO vs Azure, cash flow, utilization,
multi-strategy comparison, Azure Hybrid Benefit.

**17-24 min, assessment.** Pre-baked Azure VM assessment: readiness, blockers with remediation, right-sized SKUs,
monthly cost. Flash the SQL assessment for `CALD-AUTO-SQL01` / `CALD-ASSET-SQL01`.

**24-34 min, Catalyst agent.** Azure Copilot -> New chat -> Catalyst agent -> project. Rehearsed prompts:
- "Summarize my discovered inventory."
- "Show workloads running end-of-support operating systems."
- "Summarize my business case. Which strategy gives the best ROI?"
- "List the not-ready servers and their blockers."
- "Generate a wave plan for this assessment. How are applications grouped and sequenced?"
- "Generate a landing zone for Sweden Central with hub-spoke networking", then open the Terraform.

**34-38 min, the bridge.** Put [`estate/crosswalk.md`](../estate/crosswalk.md) on screen. *"Catalyst gave us the wave and
the target. Rehosting `CALD-ASSET-WEB01` buys time; modernizing it removes the problem. Same application, now the
code."* Open a Bastion SSH session to the workstation.

With the `full` profile, show the link rather than describe it: open the `CaldovaAuto` web app in Catalyst and its
**Code changes** produced by `modernize` ([`docs/03-code-insights.md`](03-code-insights.md); prepare it beforehand).

**38-56 min, code track** (workstation, work copy from `caldova-workcopy`):

| Min | Demo | Prompt / command | Source |
|---|---|---|---|
| 38-44 | Portfolio assessment of all 13 apps | `Assess modernization readiness.` | `demos/assessment/README.md` |
| 44-48 | Database assessment (SQL Server catalog is live in the container) | `Assess this application's SQL migration readiness using its scoped local config.` | `demos/databases/README.md` |
| 48-54 | Oracle -> PostgreSQL for Home, validated with JDBC against throwaway containers | `Migrate Home from Oracle to PostgreSQL; validate real JDBC paths locally.` | `demos/pgsql/README.md` |
| 54-56 | Rulebook-guided plan, **plan only** | `Plan Asset Manager for App Service Managed Instance and SQL Hyperscale under the central rulebook.` | `demos/rulebooks/README.md` |

All of those guides are in `/opt/caldova/caldova-ignite-demo/demos/` on the workstation. Show the **legacy Home app
live** first: `caldova-status` (healthy containers) and `curl -s http://127.0.0.1:18091/actuator/health`.

**56-60 min, close.** Recap the thread and the cost of the environment (see [cost analysis](02-cost-analysis.md)):
a day of demo ~ $3 (`lite`). Next step: 2-week pilot with the appliance on their real estate, or a hands-on hackathon.

## Code track: commands on the workstation

```bash
caldova-status                 # containers + Home health
caldova-workcopy               # disposable git copy in ~/work/caldova on branch modernize-demo + .local/repos.json
cd ~/work/caldova
gh auth login                  # once
modernize                      # interactive: Assess -> Plan -> Execute
```

`modernize assess` needs **absolute** repository paths; `caldova-workcopy` writes them to `.local/repos.json`.
Passwords are in `/opt/caldova/.env` (`cat` it on the VM, never paste in chat or slides). Re-initialize databases with
`caldova-down --purge && caldova-up` (changing passwords does not update existing volumes).

**Execution rewrites code.** Run `Execute` only in the disposable branch, only after reviewing `plan.md`, and
authorize any deployment separately. If you deployed `-DeployTarget`, the Oracle -> PostgreSQL validation can use the
Flexible Server (its firewall allows the workstation's public IP only); otherwise it uses a local container.

## Known gotchas

- Catalyst agent and the modernization agent are **preview**; features and model eligibility change. Keep prompts
  close to the rehearsed set and have screenshots.
- Imported servers: no dependency data, no migration, no right-sizing unless the utilization columns are kept.
- The Auto web app is Windows/IIS Express only; it does not run on the Linux workstation. Its database does.
- Bastion **Developer** supports one VM session at a time and browser SSH only. To open the Home UI from a laptop you
  need Bastion Standard with tunneling (`-BastionSku Standard`); otherwise use `curl` on the VM.
- Caldova sources carry **no upstream license**: this repo clones them at a pinned commit at deploy time and never
  redistributes them. Do not copy them into a public repo.
- Auto-shutdown at 19:00 stops the VMs; Docker containers restart automatically on the next start.
- Oracle XE and SQL Server Developer images are for demo/dev use only; read their license terms before pulling.
