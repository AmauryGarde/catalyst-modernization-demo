<#
.SYNOPSIS
  Pause, resume or delete the whole demo (workstation + Hyper-V host if deployed).
.EXAMPLE
  ./scripts/Set-DemoPower.ps1 -Action Stop      # deallocate VMs: compute billing stops, disks/IPs still billed
  ./scripts/Set-DemoPower.ps1 -Action Start
  ./scripts/Set-DemoPower.ps1 -Action Cost      # what is running now and a rough hourly burn
  ./scripts/Set-DemoPower.ps1 -Action Remove    # delete the resource group (asks first)
#>
[CmdletBinding()]
param([Parameter(Mandatory)][ValidateSet('Stop', 'Start', 'Cost', 'Remove')][string]$Action)

. "$PSScriptRoot/LabCommon.ps1"
$cfg = Get-LabConfig
$rg = $cfg.ResourceGroup
$vms = @(Invoke-Az vm list -g $rg -d --query '[].{name:name,size:hardwareProfile.vmSize,power:powerState}')
if (-not $vms) { throw "No VMs found in resource group $rg." }

switch ($Action) {
    'Stop' {
        Write-Step 'Deallocating VMs'
        $vms | ForEach-Object { Write-Host "  $($_.name)"; Invoke-Az vm deallocate -g $rg -n $_.name --no-wait | Out-Null }
        Write-Ok 'Requested. Disks, public IPs and Bastion (if not Developer) are still billed; see docs/02-cost-analysis.md'
    }
    'Start' {
        Write-Step 'Starting VMs'
        $vms | ForEach-Object { Write-Host "  $($_.name)"; Invoke-Az vm start -g $rg -n $_.name --no-wait | Out-Null }
        Write-Ok 'Requested. Nested VMs on the Hyper-V host auto-start; Docker containers restart on their own.'
    }
    'Cost' {
        $vms | Format-Table name, size, power
        Write-Host 'Indicative list prices: see docs/02-cost-analysis.md. Authoritative: Cost Management in the portal.'
    }
    'Remove' {
        $res = Invoke-Az resource list -g $rg
        Write-Host "Resource group $rg holds $(@($res).Count) resources:"
        $res | Group-Object type | ForEach-Object { '  {0,3}  {1}' -f $_.Count, $_.Name }
        Write-Host 'If you used Catalyst replication, stop it first or the Recovery Services vault blocks deletion.' -ForegroundColor Yellow
        if ((Read-Host 'Type the resource group name to delete it permanently') -ne $rg) { 'Cancelled.'; return }
        Invoke-Az group delete -n $rg --yes --no-wait | Out-Null
        Write-Ok 'Deletion started (~10 min). Also delete the Catalyst project RG if it lives elsewhere.'
    }
}
