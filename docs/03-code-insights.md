# Linking Catalyst and GitHub Copilot modernization (profile `full`)

The two halves of the demo meet on one application, **Caldova Auto** (ASP.NET MVC, .NET Framework 4.7.1):

```
 appliance discovers                       modernize reads                      Catalyst shows
 CALD-WEB01 / IIS site "CaldovaAuto"  -->  the same app's source code      -->  code changes on that web app
 -> CALD-SQL01 / database CaldovaAuto      (caldova-ignite-demo, apps/auto)     and in its assessment
```

This uses Catalyst's preview feature
[code insights with GitHub Copilot modernization](https://learn.microsoft.com/azure/migrate/add-copilot-code-insights).

## What is already in place

* `host/45-Deploy-CaldovaAuto.ps1` (build stage `auto-app`, needs `-AcceptSqlExpressLicense`) builds Auto from the
  pinned commit, without changing its source, and serves it on `CALD-WEB01` port **8090**. Its database is on
  `CALD-SQL01` with a dedicated login. To add it to a lab built earlier, run from your machine:
  ```powershell
  pwsh -Command ". ./scripts/LabCommon.ps1; Invoke-LabHostScript -Name '45-Deploy-CaldovaAuto.ps1'"
  ```
* Sign-in for the app: `./scripts/Get-LabCredentials.ps1` (users `customer`, `adjuster`). To see it, open
  `http://192.168.100.20:8090` in a browser on `cmdemo-hv01`.
* The workstation has `modernize`, `gh` and the Azure CLI (`az`).

## Steps

1. **Wait for discovery.** In the project, open **Explore inventory -> Web apps** and look for `CaldovaAuto`.
   Web app discovery refreshes periodically, so a newly deployed site can take up to a day to appear.
2. **Download the config.** Select `CaldovaAuto` -> **Add code insights** -> **GitHub Copilot modernization** ->
   *At scale code assessment with automated report upload* -> **Download**.
3. **Sign in on the workstation** (Bastion SSH to `cmdemo-ws01`):
   ```bash
   gh auth login
   az login --use-device-code
   caldova-workcopy            # once; creates ~/work/caldova
   ```
4. **Point the config at the code.** Paste the downloaded JSON into `~/work/insights.json` and fill in its
   placeholders: a repository name such as `caldova-auto` in the app's `repos` list, and in the `repos` section the
   local path `/home/labadmin/work/caldova/apps/auto` (or the GitHub URL
   `https://github.com/nishanil/caldova-ignite-demo.git`).
5. **Assess and upload:**
   ```bash
   cd ~/work && modernize assess --source ~/work/insights.json
   ```
   Expect `Distribution complete: 1/1 app(s) distributed`. You need the *Decide and Plan Expert* role or higher on the
   project (Owner is enough).
6. **Show the result.** The web app's **Code changes** column reads **Available**. Recalculate the assessment to see the
   findings and any change in readiness.

If the upload fails, use the manual path: run the assessment, ZIP the `report.json`, and choose *Single code assessment
with manual report upload* in the portal.

## CSV and the live app

Server CSV import carries server attributes only (no application columns). In the `full` profile import
`estate/caldova-estate-import-full.csv`, which leaves out the two made-up Auto servers because Auto now runs for real.
To group servers into an application, use **Explore applications** in the project.
