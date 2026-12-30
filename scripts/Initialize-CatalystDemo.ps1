<#
.SYNOPSIS
  Pre-builds what can be scripted in an existing Catalyst project, after the appliance has discovered the lab:
    1. a group of the discovered servers and an Azure VM assessment (as on-premises sizing)
    2. a business case
    3. a web app (PaaS) assessment and a PaaS-first business case
  Idempotent. Creating the project and registering the appliance stay manual (portal + Azure device sign-in).
  CSV import is not scripted: an API upload was accepted but did not show in the portal, so use the portal.
.EXAMPLE
  ./scripts/Initialize-CatalystDemo.ps1
#>
[CmdletBinding()]
param(
    [string]$ProjectName,
    [string]$AzureLocation,
    [string]$Currency = 'USD'
)
. "$PSScriptRoot/LabCommon.ps1"
$cfg = Get-LabConfig
$rgId = "/subscriptions/$($cfg.SubscriptionId)/resourceGroups/$($cfg.CatalystResourceGroup)"
if (-not $AzureLocation) { $AzureLocation = $cfg.Location }

function Invoke-Arm([string]$Method, [string]$Path, $Body) {
    $url = "https://management.azure.com$Path"
    $azArgs = @('rest', '--method', $Method, '--url', $url, '-o', 'json')
    $file = $null
    if ($null -ne $Body) {
        $file = Join-Path $LabDir ('arm-{0}.json' -f [guid]::NewGuid().ToString('n'))
        $Body | ConvertTo-Json -Depth 8 | Set-Content $file -Encoding utf8
        $azArgs += @('--body', "@$file", '--headers', 'Content-Type=application/json')
    }
    try {
        $out = & az @azArgs 2>&1
        if ($LASTEXITCODE) { throw "$Method $Path failed: $(($out | ForEach-Object { "$_" }) -join ' ')" }
        $text = ($out | Where-Object { $_ -is [string] }) -join "`n"
        if ($text.Trim()) { $text | ConvertFrom-Json }
    } finally { if ($file) { Remove-Item $file -ErrorAction SilentlyContinue } }
}
function Get-ArmList([string]$Path) {
    $page = Invoke-Arm get $Path
    $page.value
    while ($page.nextLink) { $page = Invoke-Arm get ($page.nextLink -replace '^https://management\.azure\.com', ''); $page.value }
}

$resources = @(Get-ArmList "$rgId/resources?api-version=2021-04-01")
$project = $resources | Where-Object { $_.type -eq 'Microsoft.Migrate/migrateProjects' -and (-not $ProjectName -or $_.name -eq $ProjectName) } | Select-Object -First 1
if (-not $project) { throw "No Catalyst project in $($cfg.CatalystResourceGroup). Create it in the portal first (docs/lab/portal-steps.md)." }
$assessmentProject = $resources | Where-Object type -eq 'Microsoft.Migrate/assessmentProjects' | Select-Object -First 1
if (-not $assessmentProject) { throw 'The project has no assessment project yet. Register the appliance and wait for discovery.' }
$ap = $assessmentProject.id
Write-Ok "Project $($project.name), assessment project $($assessmentProject.name)"

# --- 1. Discovered servers -> group -> assessment ------------------------------------------------------
Write-Step 'Group + Azure VM assessment'
$api = 'api-version=2019-10-01'
$machines = @(Get-ArmList "$ap/machines?$api" | Where-Object { $_.properties.displayName -like 'CALD-*' -and $_.properties.displayName -ne 'CALD-APPLIANCE' })
if (-not $machines) { throw 'No CALD-* servers in the assessment project yet. Wait for discovery.' }
$group = "$ap/groups/caldova-platform"
$existing = @(Get-ArmList "$ap/groups?$api") | Where-Object name -eq 'caldova-platform'
if (-not $existing) { $null = Invoke-Arm put "$($group)?$api" @{ properties = @{} } }
$current = Invoke-Arm get "$($group)?$api"
if ([int]$current.properties.machineCount -lt $machines.Count) {
    $null = Invoke-Arm post "$group/updateMachines?$api" @{ properties = @{ operationType = 'Add'; machines = @($machines.id) } }
    for ($i = 0; $i -lt 30; $i++) {
        Start-Sleep -Seconds 10
        $current = Invoke-Arm get "$($group)?$api"
        if ($current.properties.groupStatus -eq 'Completed' -and [int]$current.properties.machineCount -ge $machines.Count) { break }
    }
}
Write-Ok "Group caldova-platform: $($current.properties.machineCount) servers"

$assessment = "$group/assessments/as-on-premises"
if (-not (@(Get-ArmList "$group/assessments?$api") | Where-Object name -eq 'as-on-premises')) {
    $null = Invoke-Arm put "$($assessment)?$api" @{ properties = @{
        azureLocation = $AzureLocation; azureOfferCode = 'MSAZR0003P'; currency = $Currency
        azurePricingTier = 'Standard'; azureStorageRedundancy = 'LocallyRedundant'; azureDiskType = 'StandardOrPremium'
        azureHybridUseBenefit = 'Yes'; reservedInstance = 'None'; sizingCriterion = 'AsOnPremises'; scalingFactor = 1
        percentile = 'Percentile95'; timeRange = 'Day'; stage = 'InProgress'; discountPercentage = 0
        vmUptime = @{ daysPerMonth = 31; hoursPerDay = 24 }
        azureVmFamilies = @('D_series', 'Dsv3_series', 'Dv3_series', 'Ev3_series', 'Esv3_series', 'Fsv2_series', 'B_series')
    } }
}
for ($i = 0; $i -lt 30; $i++) {
    $a = Invoke-Arm get "$($assessment)?$api"
    if ($a.properties.status -in 'Completed', 'Invalid') { break }
    Start-Sleep -Seconds 10
}
Write-Ok "Assessment as-on-premises: $($a.properties.status), $($a.properties.numberOfMachines) servers, monthly compute $([math]::Round($a.properties.monthlyComputeCost)) + storage $([math]::Round($a.properties.monthlyStorageCost)) $Currency"

# --- 2. Business case (computes in the background) -----------------------------------------------------
Write-Step 'Business case'
$bcPath = "$ap/businessCases/caldova?api-version=2023-04-01-preview"
$bc = try { Invoke-Arm get $bcPath } catch { $null }
if (-not $bc) {
    $settings = @{ targetLocation = $AzureLocation; currency = $Currency; businessCaseType = 'OptimizeForCost'; workloadDiscoverySource = 'Appliance'; savingsOption = 'RI3Year' }
    $bc = Invoke-Arm put $bcPath @{ properties = @{ settings = @{ commonSettings = $settings; azureSettings = $settings } } }
}
Write-Ok "Business case 'caldova' requested (the report takes a while to compute; check it in the portal)"

# --- 3. Modernize: web app assessment (PaaS) + PaaS-first business case --------------------------------
Write-Step 'PaaS assessment + business case'
$webSite = $resources | Where-Object type -eq 'Microsoft.OffAzure/MasterSites' | Select-Object -First 1
$master = Invoke-Arm get "$($webSite.id)?api-version=2023-06-06"
$sites = @($master.properties.nestedSites) | Where-Object { $_ -match '/WebAppSites/' }
$apps = @($sites | ForEach-Object { Get-ArmList "$_/IisWebApplications?api-version=2023-06-06" } |
    Where-Object { $_.properties.displayName -ne 'Microsoft Azure Appliance Configuration Manager' })
if (-not $apps) { Write-Warning 'No web apps discovered yet; skipping the web app assessment.' }
else {
    $webPath = "$ap/webAppAssessments/caldova-modernize-webapp?api-version=2024-03-03-preview"
    $web = try { Invoke-Arm get $webPath } catch { $null }
    if (-not $web) {
        $list = ($apps | ForEach-Object { '"{0}"' -f $_.id.ToLower() }) -join ','
        $null = Invoke-Arm put $webPath @{ properties = @{
            scope = @{ scopeType = 'AzureResourceGraphQuery'; azureResourceGraphQuery = "migrateresources | where id in~ ($list) | extend id = tolower(id) | sort by id" }
            settings = @{
                azureLocation = $AzureLocation; currency = $Currency; environmentType = 'Production'; scalingFactor = 1; discountPercentage = 0
                sizingCriterion = 'PerformanceBased'; azureSecurityOfferingType = 'MDC'
                appSvcNativeSettings = @{ isolationRequired = $false }; appSvcContainerSettings = @{ isolationRequired = $false }; appSvcManagedInstanceSettings = @{ isolationRequired = $false }
                savingsSettings = @{ savingsOptions = 'SavingsPlan3Year'; azureOfferCode = 'SavingsPlan3Year' }
                billingSettings = @{ licensingProgram = 'Retail' }
                performanceData = @{ timeRange = 'Day'; percentile = 'Percentile95' }
            } } }
    }
    for ($i = 0; $i -lt 30; $i++) {
        $web = Invoke-Arm get $webPath
        if ($web.properties.details.status -in 'Completed', 'Invalid') { break }
        Start-Sleep -Seconds 10
    }
    Write-Ok "Web app assessment caldova-modernize-webapp: $($web.properties.details.status) ($($apps.Count) web apps)"
}
$paasPath = "$ap/businessCases/caldova-modernize?api-version=2023-04-01-preview"
$paas = try { Invoke-Arm get $paasPath } catch { $null }
if (-not $paas) {
    $settings = @{ targetLocation = $AzureLocation; currency = $Currency; businessCaseType = 'OptimizeForPaas'; workloadDiscoverySource = 'Appliance'; savingsOption = 'RI3Year' }
    $null = Invoke-Arm put $paasPath @{ properties = @{ settings = @{ commonSettings = $settings; azureSettings = $settings } } }
}
Write-Ok "Business case 'caldova-modernize' (PaaS first) requested"
