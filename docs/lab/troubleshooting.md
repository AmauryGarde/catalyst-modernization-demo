# Troubleshooting

## Deployment

| Symptom | Fix |
|---|---|
| `Not enough vCPU quota` (preflight) | Request quota for the VM family at https://aka.ms/quotas, or use another region (`-Location`) or size (`-VmSize Standard_E8s_v5`). |
| `... is not offered in <region>` | The size isn't in that region. Try `eastus2`, `westus3`, `northeurope`, or another Intel v5/v6 size with ≥ 8 vCPU / 64 GB. |
| Bastion deployment fails | The free Developer SKU isn't in every region. `Deploy-Demo.ps1` retries with Basic automatically; in the portal, set `bastionSku = Basic`. |
| ARM64 or AMD sizes | Nested Hyper-V needs Intel VT-x exposed. Use Intel sizes (Dsv5/Esv5/Dsv6/Esv6). ARM64 laptops (for example Snapdragon) can't run this lab locally for the same reason. |

## Build (inside the VM)

* Progress is in `C:\Lab\status.json`, or run `./scripts/Get-LabStatus.ps1`. Per-stage logs are in `C:\Lab\logs\<stage>.log`, and bootstrap is in `C:\Lab\logs\00-bootstrap.log`.
* A stage is retried 3 times, after which the build stops with `state: failed`. Fix the cause, then resume. On the host (Bastion, elevated PowerShell), either:
  ```powershell
  Start-ScheduledTask CatalystLabBuild                       # resume from the failed stage
  powershell -File C:\Lab\repo\host\Start-LabBuild.ps1 -Reset members   # force a stage to re-run
  ```
* The `images` stage downloads a 9.5 GB Windows Server evaluation VHD. It usually takes 10–25 minutes.

### Gotchas the lab already handles (good to know if you adapt it)

| Issue | What the lab does |
|---|---|
| Debian's systemd-networkd sends a DUID DHCP client ID, so MAC reservations don't match. | The cloud-init network config sets `dhcp-identifier: mac` and matches `eth0` by name, not MAC, so it still works after migration to Azure. |
| On the WS2022 evaluation image, AD Web Services can come up **Disabled** after DC promotion. | Stage `dc` sets ADWS to Automatic and starts it. |
| Promotion with a DHCP-assigned DNS client can leave the DNS server with **no zones** (DNS event 708). | Stage `dc` creates the AD-integrated `caldova.local` and `_msdcs` zones, points the DC at itself and re-registers its SRV records. |
| `Set-NetConnectionProfile` fails on domain-joined guests. | Only *Public* networks are switched to Private. |
| The Azure Migrate installer prompts to remove IE and install Edge, then asks for confirmation. | IE is removed and Edge installed beforehand, and `Y` is piped to the single confirmation. The installer runs with `-Scenario HyperV -Cloud Public -PrivateEndpoint:$false`. |
| Windows PowerShell 5.1 `Get-Content -Raw` + `ConvertTo-Json` serialises strings as objects. | Role files are read with `[IO.File]::ReadAllText`. |
| Run Command returns at most 4 KB of output. | The inventory export is gzip + base64 encoded. |
| Corporate devices often block SSH/RDP to public IPs. | Every host action uses Azure Run Command, and the NSG has no inbound rules. |

## Catalyst appliance

### Services crash, fail to update, or "Could not deploy the required Azure artifacts"

Seen on this lab (nested VM on an Intel Emerald Rapids host): appliance services exit with .NET error `0x80131506`
(Application log), the auto-update reports *Failed to update some appliance services* (MSI error 1920), and MySQL,
PostgreSQL, Oracle and storage discovery show deployment errors.

Turning off hardware shadow stacks (CET) for the appliance's own executables stopped the crashes of the services
tested. **This disables a Windows exploit protection** for those programs: use it in this disposable lab only. In an
administrator PowerShell **inside CALD-APPLIANCE**:

```powershell
Get-ChildItem 'C:\Program Files\Microsoft Azure*','C:\Program Files\Azure Site Recovery*' -Recurse -Filter *.exe |
  Select-Object -Expand Name -Unique | ForEach-Object { Set-ProcessMitigation -Name $_ -Disable UserShadowStack }
Get-Service | Where-Object { $_.DisplayName -match 'Microsoft Azure' -and $_.StartType -eq 'Automatic' } | Start-Service
```

Then refresh the configuration manager and rerun the prerequisites. Run the commands again if the update adds new
executables. To undo, use `-Remove` instead of `-Disable UserShadowStack`.

### Services stopped after a VM start

All 16 nested VMs boot at once and appliance services can time out. Wait about 10 minutes, then run the
`Get-Service ... | Start-Service` line above on CALD-APPLIANCE.

### Zero-filled files in Windows guests

On one build, some files inside guests (the appliance installer zip and script, `C:\catlab\deps.json`, an IIS
`index.html`) were full-length but all zero bytes. The cause is unknown. Symptoms: the `appliance` stage fails, or
dependency checks show `0/0`. Delete and re-download the installer zip on CALD-APPLIANCE, rewrite the affected files
from `C:\Lab\.lab\ctx\<NAME>.json`, then run `Start-ScheduledTask CatalystLabBuild` on the host.

| Symptom | Fix |
|---|---|
| CALD-SQL01 port 1433 check fails; WEB01, TIME01, BI01 show a missing dependency | SQL Express was not installed. Deploy with `-AcceptSqlExpressLicense`. |
| Can't paste into CALD-APPLIANCE | Use the desktop `.rdp` shortcut and tick **Clipboard** in the connection prompt. |
| Hyper-V host validation fails | Use IP `192.168.100.1` with the `catdiscovery` account from `Get-LabCredentials.ps1`. WinRM 5985/5986 is open to the lab subnet only. |
| Windows servers show **Validation failed** / `CredentialNotProvided`; software inventory stuck at ~50% | The domain credential didn't validate. `ActiveDirectoryServerUnavailable` means the workgroup appliance can't resolve the domain: point its DNS at CALD-DC01 (the build does this). `InValid` means the username format is wrong: use domain `caldova.local` + username `Administrator`. Adding a **Windows (Non-domain)** `Administrator` credential also works. `scripts/03-Configure-ApplianceDiscovery.ps1` sets all of this up. |
| No dependency data | Needs validated guest credentials. Linux data appears first. The map fills in over a few hours of collection. |
| Inventory shows **Applications 0** | Applications are logical groupings, not servers. Run *Applications → Add applications → Auto discover applications* once inventory is complete, or import an *Application name* column via *Export all inventory* → *Import applications*. |
| CSV import warnings about OS names | Catalyst recognises names that contain an entry from its supported OS list. `05-Build-Cmdb.ps1` writes `Microsoft Windows Server 2022 (64-bit)` and `Debian GNU/Linux 12`. |
| Test migration fails on quota | The host uses 8 vCPUs. Test-migrate one 2-vCPU VM at a time, or raise the regional quota. |
