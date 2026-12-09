# Cost analysis: what it costs to keep this demo up in your subscription

Indicative **pay-as-you-go retail list prices, Sweden Central, USD**, pulled from the
[Azure Retail Prices API](https://prices.azure.com) on 2026-12-09. Sweden Central is the default because the ARM
template preflight-validated there; on the authoring subscription West Europe was not accepting new customers and
France Central / North Europe had no D4s v5 / E8s v6 capacity, so **run `Deploy-Demo.ps1` early** (its preflight checks
this). For reference, West Europe is ~8-13 % more expensive (D4s v5 $0.23/h, E8s v6 Windows $1.006/h) and East US 2
E8s v6 is ~3 % cheaper. Prices also differ by agreement (EA/MCA, reservations, Hybrid
Benefit). Treat this as a planning number and confirm in the
[pricing calculator](https://azure.microsoft.com/pricing/calculator/) or Cost Management. Taxes and
discounts are not included. The one-off figures below assume the VMs are **deallocated** whenever nobody is
using them.

## Unit prices used

| Item | SKU / size | Price | Notes |
|---|---|---|---|
| Modernization workstation | D4s v5 (4 vCPU, 16 GB), Ubuntu | **$0.204 /h** | Runs Docker, SQL Server 2019, Oracle XE, Maven builds |
| Hyper-V lab host (profile `full`) | E8s v6 (8 vCPU, 64 GB), Windows Server | **$0.931 /h** | Nested virtualization; 16 nested VMs |
| Same, with Azure Hybrid Benefit | E8s v6 at the Linux rate | $0.563 /h | Requires your own Windows Server licenses with SA |
| Workstation OS disk | Premium SSD P10, 128 GB | $21.68 /month | Billed while the VM is stopped |
| Host OS disk | Premium SSD P10, 128 GB | $21.68 /month | Billed while the VM is stopped |
| Host data disk | Premium SSD P20, 512 GB | $80.54 /month | Billed while the VM is stopped |
| Public IP (one per VM, outbound only) | Standard static IPv4 | $0.005 /h = $3.65 /month | Billed while the VM is stopped |
| Azure Bastion | **Developer** | **$0** | Browser SSH/RDP to one VM at a time |
| Azure Bastion | Basic / Standard | $0.19 /h / $0.29 /h (= $139 / $212 per month) | Always-on charge; delete between sessions |
| Container Registry (`-DeployTarget`) | Basic | $0.1666 /day = ~$5.1 /month | |
| PostgreSQL Flexible Server (`-DeployTarget`) | Burstable B1ms + 32 GB | ~$17 /month | Estimate, not returned by the API query; verify in the calculator |
| Container Apps environment (`-DeployTarget`) | Consumption | ~$0-5 /month | No base fee; apps scale to zero, you pay for active vCPU/memory seconds |
| Log Analytics (`-DeployTarget`) | PerGB2018, 1 GB/day cap | ~$0-2 /month | First 5 GB/month are free; the cap bounds worst case |

Free by design: Azure Catalyst / Azure Migrate discovery, import, business case, assessment and the Catalyst agent
(the agent is a preview feature that requires Azure Copilot to be enabled by a tenant admin).

## Always-on cost per month (730 h)

| Profile | Compute | Disks + IPs | **Total / month** |
|---|---|---|---|
| `lite` | $149 | $25 | **~$174** |
| `lite` + `-DeployTarget` | $149 | $25 + ~$22-27 target | **~$196-201** |
| `full` (Windows list price) | $680 + $149 | $131 | **~$960** |
| `full` with Hybrid Benefit | $411 + $149 | $131 | **~$691** |
| `full` + `-DeployTarget` | | | add ~$22-27 |

**Do not leave `full` running.** It is 5x the cost of `lite` and almost all of it is the 64 GB Windows host.

## Realistic scenarios (auto-shutdown at 19:00 and `Set-DemoPower.ps1 -Action Stop` between sessions)

| Scenario | Hours running | Estimated cost |
|---|---|---|
| **Demo day**, `lite` (build, rehearse, present, delete the RG the same day) | ~10 h | **~$3** |
| **Prep week + demo**, `lite` (5 days x 8 h, RG kept 7 days) | 40 h | **~$14** |
| **One working month**, `lite`, 8 h x 22 days, never deleted | 176 h | **~$61** |
| `lite` **parked** (stopped, RG kept) | 0 h | **~$25 /month** (disk + IP) |
| **Demo day**, `full` (2 h build + session, RG deleted after) | 12 h host + 10 h workstation | **~$18** |
| **Prep week + demo**, `full` (RG kept 7 days) | 45 h host + 40 h workstation | **~$81** |
| One working month, `full` | 176 h | **~$331** ($266 with Hybrid Benefit) |
| `full` **parked** (stopped, RG kept) | 0 h | **~$131 /month** (the 512 GB P20 is $80 of it) |

## Where the money goes and how to cut it

1. **Delete the resource group the day after the demo** (`./scripts/Set-DemoPower.ps1 -Action Remove`). Parked `full`
   still costs ~$131/month; parked `lite` ~$25/month. Rebuild is fully scripted (~25 min `lite`, ~100 min `full`).
2. **Auto-shutdown is on by default** (19:00 Romance Standard Time, `-AutoShutdownTime ''` disables it). It stops a
   forgotten VM from costing a whole night; it does not stop the disks.
3. **Stay on `lite` unless the customer insists on a live appliance / replication.** The runbook's recommended
   path imports `estate/caldova-estate-import.csv`, which shows discovery, business case, assessment, the agent and wave
   plan without the Hyper-V host. Add `full` only for a pre-recorded or live cutover segment.
4. **Right-size the host** for `full`: `-HostVmSize Standard_E8s_v5` or a different region can be cheaper; the 16-VM
   estate needs >= 64 GB RAM, so do not go lower without dropping nested VMs in `lab.settings.json`.
5. **Spot** is attractive for the workstation (D4s v5 Spot is roughly -80 %) but an eviction mid-demo would kill
   running containers and any uncommitted `modernize` work. Use it only for rehearsal. **Never use Spot for the Hyper-V
   host**: an eviction during the 100-minute build or during replication corrupts the run.
6. **Bastion**: stay on Developer (free). Basic/Standard are billed per hour even when idle; only choose Standard if you
   need `az network bastion tunnel` to browse the Home app UI from your laptop, and delete it afterwards.
7. **Shrink the host data disk** (`hostDataDiskGB`, default 512) if you drop nested VMs; P10 (128 GB) is $21.68 vs $80.54.
8. **Tag-based cleanup**: everything is tagged `purpose=catalyst-modernization-demo`; use it in Cost Management to prove
   what the demo cost and to find strays.

## Costs outside the template

| Cost | Who pays | Magnitude |
|---|---|---|
| GitHub Copilot requests used by `modernize assess / plan / execute` | Your Copilot plan (premium requests / credits) | Assessment of all 13 apps and database assessment can consume a noticeable number of premium requests; run the long ones before the demo and show saved results |
| Catalyst replication and test migration (`full` only) | Your subscription | Replica storage + the temporary test VMs in `snet-migrated` (small VMs, cents per hour); delete the replication and test VMs afterwards, the Recovery Services vault blocks RG deletion until replication is stopped |
| SQL Server 2022 Express / Windows evaluation / Debian images (`full`) | Free (evaluation or Express licenses) | The Windows Server evaluation lasts 180 days |
| Outbound data transfer | Your subscription | First 100 GB/month free; container image pulls and package feeds are inbound |
| Oracle XE and SQL Server Developer container images | Free for demo use | Check the license terms linked in the upstream README |

## Verify what you actually spend

```powershell
az consumption usage list --start-date (Get-Date).AddDays(-7).ToString('yyyy-MM-dd') --end-date (Get-Date).ToString('yyyy-MM-dd') `
  --query "[?contains(instanceName,'cmdemo')].{name:instanceName,cost:pretaxCost}" -o table
```

or use *Cost Management -> Cost analysis* filtered on the tag `purpose = catalyst-modernization-demo` and the resource
group. Set a budget alert on the resource group before the first deployment.
