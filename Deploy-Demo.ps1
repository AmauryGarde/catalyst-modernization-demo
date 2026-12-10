<#
.SYNOPSIS
  Deploys the Catalyst + Modernization demo environment (infra + code workstation) in one command.
.DESCRIPTION
  Profiles
    lite (default)  Modernization workstation (Linux VM: legacy Caldova stack + modernize CLI) + Bastion.
                    Catalyst discovery is shown with the CSV in estate/. Cheapest option.
    full            lite + Hyper-V lab host that builds a 15-server on-prem estate and the Catalyst appliance
                    (live discovery, dependency map, replication, test migration). Needs -RepoUrl of a PUBLIC
                    GitHub copy of this repo, because the host downloads its build scripts from it.
  -DeployTarget adds ACR, Container Apps environment, PostgreSQL Flexible Server and Log Analytics.
.EXAMPLE
  ./Deploy-Demo.ps1 -Location swedencentral
.EXAMPLE
  ./Deploy-Demo.ps1 -Profile full -DeployTarget -RepoUrl https://github.com/me/catalyst-modernization-demo
#>
[CmdletBinding()]
param(
    [string]$SubscriptionId,
    [string]$Location = 'swedencentral',
    [string]$ResourceGroup = 'rg-cmdemo',
    [ValidateSet('lite', 'full')][string]$Profile = 'lite',
    [switch]$DeployTarget,
    [switch]$UsePublicIp,
    [string]$TargetLocation = 'northeurope',
    [string]$WorkstationVmSize = 'Standard_D4s_v5',
    [string]$HostVmSize = 'Standard_E8s_v6',
    [switch]$AcceptSqlExpressLicense,
    [ValidateSet('Developer', 'Basic', 'Standard')][string]$BastionSku = 'Developer',
    [string]$AutoShutdownTime = '1900',
    [string]$RepoUrl,
    [string]$RepoRef = 'main',
    [switch]$WhatIf,
    [switch]$SkipPreflight
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'scripts/LabCommon.ps1')
if ($PSVersionTable.PSVersion.Major -lt 7) { throw 'PowerShell 7+ is required (Azure Cloud Shell has it).' }
if (-not (Get-Command az -ErrorAction SilentlyContinue)) { throw 'Azure CLI (az) is required: https://aka.ms/installazurecli' }

Write-Step 'Azure login'
if ($SubscriptionId) { az account set --subscription $SubscriptionId | Out-Null; if ($LASTEXITCODE) { throw "Cannot select subscription $SubscriptionId" } }
$acct = az account show -o json 2>$null | ConvertFrom-Json
if (-not $acct) { throw "Not logged in. Run 'az login' first." }
$sub = $acct.id
Write-Ok "Subscription: $($acct.name) ($sub)"

if ($Profile -eq 'full' -and -not $RepoUrl) {
    $RepoUrl = (git -C $PSScriptRoot remote get-url origin 2>$null)
    if ($RepoUrl) { $RepoUrl = $RepoUrl -replace '\.git$', '' -replace '^git@github\.com:', 'https://github.com/' }
    if (-not $RepoUrl -or $RepoUrl -match 'OWNER') { throw "Profile 'full' needs -RepoUrl: the public GitHub URL of this repo (the Hyper-V host downloads its build scripts from it)." }
}
if (-not $RepoUrl) { $RepoUrl = 'https://github.com/AmauryGarde/catalyst-modernization-demo' }

Set-LabLocalSettings @{
    SubscriptionId = $sub; ResourceGroup = $ResourceGroup; Location = $Location; HostVmSize = $HostVmSize
    NamePrefix = 'cmdemo'; HostVmName = 'cmdemo-hv01'; AcceptSqlExpressLicense = [bool]$AcceptSqlExpressLicense
    Profile = $Profile
}

if (-not $SkipPreflight) {
    Write-Step "Preflight in $Location"
    $providers = 'Microsoft.Compute', 'Microsoft.Network', 'Microsoft.DevTestLab', 'Microsoft.Migrate', 'Microsoft.OffAzure', 'Microsoft.RecoveryServices'
    if ($DeployTarget) { $providers += 'Microsoft.ContainerRegistry', 'Microsoft.App', 'Microsoft.DBforPostgreSQL', 'Microsoft.OperationalInsights' }
    foreach ($ns in $providers) {
        $st = az provider show -n $ns --subscription $sub --query registrationState -o tsv 2>$null
        if ($st -ne 'Registered') { az provider register -n $ns --subscription $sub | Out-Null; Write-Ok "registering provider $ns" }
    }
    $usage = az vm list-usage -l $Location --subscription $sub -o json | ConvertFrom-Json
    $totalFree = ($usage | Where-Object { $_.name.value -eq 'cores' }) | ForEach-Object { [int]$_.limit - [int]$_.currentValue }
    $needed = 0
    $sizes = @($WorkstationVmSize); if ($Profile -eq 'full') { $sizes += $HostVmSize }
    foreach ($size in $sizes) {
        $sku = az vm list-skus -l $Location --size $size --resource-type virtualMachines --subscription $sub -o json 2>$null |
            ConvertFrom-Json | Where-Object name -eq $size | Select-Object -First 1
        if (-not $sku) { throw "$size is not offered in $Location. Try another -Location (northeurope, swedencentral, eastus2...) or size." }
        if ($sku.restrictions | Where-Object { $_.type -eq 'Location' }) { throw "$size is restricted for this subscription in $Location ($($sku.restrictions[0].reasonCode))." }
        $vcpu = [int](($sku.capabilities | Where-Object name -eq 'vCPUs').value)
        $needed += $vcpu
        $fam = $usage | Where-Object { $_.name.value -eq $sku.family }
        if ($fam -and ([int]$fam.limit - [int]$fam.currentValue) -lt $vcpu) { throw "Not enough $($sku.family) quota for $size in ${Location}: need $vcpu. Request more at https://aka.ms/quotas." }
        Write-Ok "$size ($vcpu vCPU) available"
    }
    if ($totalFree -lt $needed) { throw "Not enough regional vCPU quota in ${Location}: need $needed, free $totalFree." }
}

$sec = Get-LabSecrets
Write-Step "Resource group $ResourceGroup"
az group create -n $ResourceGroup -l $Location --subscription $sub --tags purpose=catalyst-modernization-demo -o none
if ($LASTEXITCODE) { throw 'Resource group creation failed' }

function Invoke-DemoDeployment([string]$Bastion) {
    $p = @{
        location = $Location; profile = $Profile; deployTarget = [bool]$DeployTarget; workstationVmSize = $WorkstationVmSize
        hostVmSize = $HostVmSize; adminPassword = $sec.HostAdminPassword; acceptSqlExpressLicense = [bool]$AcceptSqlExpressLicense
        bastionSku = $Bastion; autoShutdownTime = $AutoShutdownTime; repoUrl = $RepoUrl; repoRef = $RepoRef; usePublicIp = [bool]$UsePublicIp; targetLocation = $TargetLocation
    }
    $doc = @{ '$schema' = 'https://schema.management.azure.com/schemas/2019-04-01/deploymentParameters.json#'; contentVersion = '1.0.0.0'
              parameters = @{}; }
    foreach ($k in $p.Keys) { $doc.parameters[$k] = @{ value = $p[$k] } }
    $pf = Join-Path $LabDir 'deploy.parameters.json'
    $doc | ConvertTo-Json -Depth 6 | Set-Content $pf -Encoding utf8; Protect-LabFile $pf
    try {
        $verb = if ($WhatIf) { 'what-if' } else { 'create' }
        # Bicep warnings arrive on stderr; do not let them turn into terminating errors.
        $ErrorActionPreference = 'Continue'
        $out = az deployment group $verb -g $ResourceGroup -n cmdemo --subscription $sub `
            --template-file (Join-Path $PSScriptRoot 'infra/main.bicep') --parameters "@$pf" -o json 2>&1
        $rc = $LASTEXITCODE
        [pscustomobject]@{ ok = ($rc -eq 0); rc = $rc; text = ($out | ForEach-Object { "$_" }) -join "`n" }
    } finally { $ErrorActionPreference = 'Stop'; Remove-Item $pf -ErrorAction SilentlyContinue }
}

Write-Step "Deploying profile '$Profile'$(if ($DeployTarget) { ' + target landing zone' }) (Bastion $BastionSku)"
$r = Invoke-DemoDeployment $BastionSku
if (-not $r.ok -and $BastionSku -eq 'Developer' -and $r.text -match '(?i)bastion') {
    Write-Warning 'Bastion Developer SKU is not available here; retrying with Basic (~$0.19/hr).'
    $r = Invoke-DemoDeployment 'Basic'
}
if (-not $r.ok) { throw "Deployment failed (az exit code $($r.rc)):`n$($r.text)" }
if ($WhatIf) { $r.text; return }
Write-Ok 'Infrastructure deployed'
Set-LabState @{ DeployedUtc = (Get-Date).ToUniversalTime().ToString('s'); Profile = $Profile }

$ws = 'cmdemo-ws01'
Write-Host @"

  Credentials (VM user 'labadmin'):   ./scripts/Get-LabCredentials.ps1     (also .lab/secrets.json)

  1. Modernization workstation builds itself (~25 min after deployment):
       Portal -> $ResourceGroup -> $ws -> Connect -> Bastion (SSH), then:  caldova-status
  2. Catalyst: create a project and import estate/caldova-estate-import.csv (docs/01-runbook.md, section 'Prep').
$(if ($Profile -eq 'full') { "  3. Hyper-V lab builds for ~100 min:  ./scripts/Get-LabStatus.ps1 -Wait   then   ./tests/Test-CatalystLab.ps1" })

  Stop paying for compute between sessions:  ./scripts/Set-DemoPower.ps1 -Action Stop
  Delete everything:                         ./scripts/Set-DemoPower.ps1 -Action Remove

"@ -ForegroundColor Yellow
