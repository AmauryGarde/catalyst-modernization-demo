<#
.SYNOPSIS
  Pre-builds what can be scripted in an existing Catalyst project, after the appliance has discovered the lab:
    1. optional CSV import of the application servers that are not running live
    2. a group of the discovered servers and an Azure VM assessment (as on-premises sizing)
    3. a business case
  Idempotent. Creating the project and registering the appliance stay manual (portal + Azure device sign-in).
.EXAMPLE
  ./scripts/Initialize-CatalystDemo.ps1
  ./scripts/Initialize-CatalystDemo.ps1 -SkipImport
#>
[CmdletBinding()]
param(
    [string]$ProjectName,
    [string]$CsvPath,
    [string]$AzureLocation,
    [string]$Currency = 'USD',
    [switch]$SkipImport
)
. "$PSScriptRoot/LabCommon.ps1"
$cfg = Get-LabConfig
$rgId = "/subscriptions/$($cfg.SubscriptionId)/resourceGroups/$($cfg.CatalystResourceGroup)"
if (-not $CsvPath) { $CsvPath = Join-Path $LabRoot 'estate/caldova-estate-import-full.csv' }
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

# --- 1. CSV import of the application servers that are not running live --------------------------------
if (-not $SkipImport) {
    Write-Step "CSV import: $(Split-Path $CsvPath -Leaf)"
    $expected = @(Import-Csv $CsvPath).Count
    $solutionId = "$($project.id)/solutions/Servers-Discovery-ServerDiscovery_Import"
    $siteId = "$rgId/providers/Microsoft.OffAzure/importSites/cmdemoimportsite"
    $v = 'api-version=2023-06-06'
    $imported = @($resources | Where-Object { $_.type -eq 'Microsoft.OffAzure/ImportSites' })
    $done = if ($imported) { @(Get-ArmList "$siteId/machines?$v").Count } else { 0 }
    if ($done -ge $expected) { Write-Ok "already imported ($done servers)" }
    else {
        $null = Invoke-Arm put "$($solutionId)?api-version=2020-06-01-preview" @{ properties = @{ tool = 'ServerDiscovery_Import'; purpose = 'Discovery'; goal = 'Servers'; status = 'Active' } }
        $null = Invoke-Arm put "$($siteId)?$v" @{ location = $project.location ?? $cfg.Location; properties = @{ discoverySolutionId = $solutionId } }
        # The project only shows sites that its master site lists
        $master = $resources | Where-Object type -eq 'Microsoft.OffAzure/MasterSites' | Select-Object -First 1
        if ($master) {
            $m = Invoke-Arm get "$($master.id)?$v"
            if ($m.properties.sites -notcontains $siteId) {
                $m.properties.sites = @($m.properties.sites) + $siteId
                $null = Invoke-Arm put "$($master.id)?$v" @{ location = $m.location; properties = $m.properties }
            }
        }
        $upload = Invoke-Arm post "$siteId/importUri?$v"
        # Short-lived, write-only upload link issued by the service; never printed
        $null = Invoke-WebRequest -Method Put -Uri $upload.uri -InFile $CsvPath -ContentType 'text/csv' -Headers @{ 'x-ms-blob-type' = 'BlockBlob' }
        $jobPath = $upload.jobArmId
        for ($i = 0; $i -lt 40; $i++) {
            Start-Sleep -Seconds 15
            $job = try { Invoke-Arm get "$($jobPath)?$v" } catch { $null }
            if ($job.properties.jobResult -in 'Completed', 'CompletedWithWarnings', 'CompletedWithErrors', 'Failed') { break }
        }
        if ($job.properties.jobResult -notlike 'Completed*') { throw "CSV import did not complete: $($job.properties.jobResult)" }
        Write-Ok "$($job.properties.jobResult): $($job.properties.numberOfMachinesImported) servers imported"
    }
}

# --- 2. Discovered servers -> group -> assessment ------------------------------------------------------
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

# --- 3. Business case (computes in the background) -----------------------------------------------------
Write-Step 'Business case'
$bcPath = "$ap/businessCases/caldova?api-version=2023-04-01-preview"
$bc = try { Invoke-Arm get $bcPath } catch { $null }
if (-not $bc) {
    $settings = @{ targetLocation = $AzureLocation; currency = $Currency; businessCaseType = 'OptimizeForCost'; workloadDiscoverySource = 'Appliance'; savingsOption = 'RI3Year' }
    $bc = Invoke-Arm put $bcPath @{ properties = @{ settings = @{ commonSettings = $settings; azureSettings = $settings } } }
}
Write-Ok "Business case 'caldova' requested (the report takes a while to compute; check it in the portal)"
