# Estate crosswalk: Catalyst (infrastructure) <-> Modernize (code)

`caldova-estate-import.csv` models **Caldova Insurance's** on-premises estate as it would be exported from a CMDB:
one server per application of the 13-app portfolio in
[`nishanil/caldova-ignite-demo`](https://github.com/nishanil/caldova-ignite-demo), plus the database servers.
Import it in Catalyst (**Discover -> Import using CSV**) and the servers you assess are the same applications whose
source code the Modernize CLI assesses on the workstation (`/opt/caldova/caldova-ignite-demo/apps/<app>`).

The utilization, disk and network columns are filled in so the business case right-sizes instead of sizing as-is.
Servers are typed `Virtual` on `VMware` (a CSV import without a server type / hypervisor shows virtualization as
"Not applicable" in the business case). Before the demo, re-download the
[official CSV template](https://go.microsoft.com/fwlink/?linkid=2109031), diff the header row and check the
OS name strings (`Ubuntu Linux`, `Red Hat Enterprise Linux 7`, ...) against the supported list.

> Data is synthetic. IPs are RFC 1918, hostnames are invented.

| Server(s) | Application (`apps/`) | Stack today | Why it matters in the story | Catalyst lane | Modernize lane (code) |
|---|---|---|---|---|---|
| CALD-AUTO-WEB01 | `auto` | ASP.NET MVC, .NET Framework 4.7.1, IIS | Customer-facing Auto claims portal | Replatform candidate (App Service) | Upgrade to modern .NET, cloud-readiness |
| CALD-AUTO-SQL01 | Auto database | SQL Server 2019, 2 disks | Source of the *database assessment* demo | Azure SQL (MI / DB) in the assessment | Database assessment against the local catalog |
| CALD-ASSET-WEB01 | `asset-manager` | .NET Framework 4.5.1 on **Windows Server 2012 R2** | End-of-support OS: the "red" row in the business case | Rehost now to buy time, or modernize | Rulebook-guided plan: App Service Managed Instance + SQL Hyperscale |
| CALD-ASSET-SQL01 | Asset Manager database | SQL Server, 2 disks | Pairs with the web tier in one wave | Wave 1 with its web tier | Part of the same plan |
| CALD-HOME-APP01 | `home` | Java (Spring Boot), RHEL 7 | Runs live on the workstation (container) | Replatform to Container Apps | Assess, then Oracle -> PostgreSQL code conversion |
| CALD-HOME-ORA01 | Home database | Oracle XE, RHEL 7, 2 disks | Licensing / cost driver | Oracle is not a Catalyst native target: flag as blocker | Oracle -> Azure Database for PostgreSQL (schema in `demos/pgsql`) |
| CALD-COMM01, TRIAGE01, DOCS01, RENEW01, BILL01 | `agent-commissions`, `claims-triage`, `document-dispatch`, `policy-renewals`, `premium-billing` | .NET Framework 4.x services, Windows Server 2016/2019 | Five small, similar apps: the portfolio-assessment "batch" | Lift-and-shift wave 2 | Upgrade to .NET 8, containerize |
| CALD-NOTIF01, FRAUD01, LOSS01, REPAIR01, RISK01 | `claims-notifications`, `fraud-screening`, `loss-analytics`, `repair-network`, `risk-scoring` | Java 8-era Spring/Maven services, Ubuntu 18.04 | OS is out of standard support | Lift-and-shift wave 2 | Java upgrade, then Container Apps / AKS |

## How the two halves tell one story

* **Catalyst answers "what, how much, in which order".** Inventory, end-of-support risk (the 2012 R2 server and the
  RHEL 7 / Ubuntu 18.04 boxes), TCO, wave plan, landing-zone Terraform.
* **Modernize answers "how do we change the code".** Cloud-readiness issues, framework / Java upgrades,
  Oracle -> PostgreSQL, a rulebook-governed plan, and an execution branch.
* **The bridge is the server -> `apps/<folder>` mapping above.** A wave in Catalyst becomes a repo list for
  `modernize assess`; the assessment's target (App Service, Container Apps, PostgreSQL) feeds back into the
  Catalyst landing zone (`-DeployTarget` provisions a small version of it).

## What runs where (so nobody is surprised live)

| Piece | Runs on the workstation | Notes |
|---|---|---|
| Auto web | No | Windows + IIS Express + Visual Studio build only. Assessed from source; run it on a Windows laptop if you want to show the legacy UI |
| Auto database (SQL Server 2019) | Yes (`caldova-ignite-auto-sql`) | Port 11434 on loopback |
| Home web (Java) + Oracle XE | Yes (`caldova-ignite-home-web`, `caldova-ignite-home-oracle`) | Health: `http://127.0.0.1:18091/actuator/health` |
| 11 other apps | Source only | Assessment targets |
| Hyper-V estate (`full`) | Separate host VM | The generic 15-server "Catlab Retail" estate for live discovery / replication; not the Caldova servers |
