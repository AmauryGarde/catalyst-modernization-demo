// Catalyst + Modernization demo environment (resource-group scope).
//
//   lite  : Modernization workstation (Linux VM running the legacy Caldova stack + code tooling) + Bastion.
//           Catalyst discovery is shown through CSV import. This is the cheap, recommended default.
//   full  : lite + the Hyper-V "on-premises" lab host (nested 16-VM estate + Catalyst appliance) for live
//           discovery, dependency mapping, replication and test migration.
//
// deployTarget adds a small Azure landing zone (ACR, Container Apps environment, PostgreSQL Flexible
// Server, Log Analytics) so a modernized app can actually be deployed during the demo.
//
// The Hyper-V lab part is adapted from Balunywa/azure-catalyst-lab (MIT), see NOTICE.md.

targetScope = 'resourceGroup'

@description('Region for every resource. The Hyper-V host size must support nested virtualization.')
param location string = resourceGroup().location

@allowed(['lite', 'full'])
@description('lite = modernization workstation only; full = also the nested Hyper-V estate + Catalyst appliance.')
param profile string = 'lite'

@description('Also deploy the modernization target landing zone (ACR, Container Apps env, PostgreSQL, Log Analytics).')
param deployTarget bool = false

@description('Prefix for resource names (3-10 lowercase letters/digits).')
@minLength(3)
@maxLength(10)
param prefix string = 'cmdemo'

@description('Admin user for both VMs (sign in through Azure Bastion).')
param adminUsername string = 'labadmin'

@description('Admin password for both VMs and the PostgreSQL target server.')
@secure()
param adminPassword string

@description('Modernization workstation size. 16 GB RAM is the practical minimum (SQL Server + Oracle XE + Maven builds).')
param workstationVmSize string = 'Standard_D4s_v5'

@description('Hyper-V host size (profile=full): >= 8 vCPU and >= 64 GB RAM with nested virtualization.')
param hostVmSize string = 'Standard_E8s_v6'

@description('Data disk (GB) on the Hyper-V host that holds the nested VMs.')
param hostDataDiskGB int = 512

@description('Public GitHub URL of THIS repo. The Hyper-V host downloads its scripts from here (profile=full).')
param repoUrl string = 'https://github.com/AmauryGarde/catalyst-modernization-demo'

@description('Branch or tag of repoUrl to deploy.')
param repoRef string = 'main'

@description('Pinned commit of nishanil/caldova-ignite-demo cloned on the workstation.')
param caldovaRef string = '1e1ed5fa92c7ca7cb2d0edb2a762e1d85927f9e1'

@description('Install SQL Server 2022 Express on CALD-SQL01. Setting true accepts the Microsoft SQL Server license terms.')
param acceptSqlExpressLicense bool = false

@allowed(['Developer', 'Basic', 'Standard'])
@description('Developer is free (browser SSH/RDP to one VM at a time, not in every region). Standard adds native-client tunnels.')
param bastionSku string = 'Developer'

@description('Create a Standard public IP per VM for outbound internet (no inbound rules either way). Some managed tenants block public IPs; false relies on default outbound access instead.')
param usePublicIp bool = false

@description('Region for the Container Apps environment and PostgreSQL server. Both hit capacity errors in swedencentral (ManagedEnvironmentCapacityHeavyUsageError, RegionalAllocationFailed), so they are decoupled from the main region.')
param targetLocation string = 'northeurope'

@description('Daily auto-shutdown time (HHmm, 24h) for the VMs. Empty string disables it. Biggest single cost control.')
param autoShutdownTime string = '1900'

@description('Windows time zone id used for the shutdown schedule.')
param autoShutdownTimeZone string = 'Romance Standard Time'

var deployLab = profile == 'full'
var rawBase = replace(repoUrl, 'https://github.com/', 'https://raw.githubusercontent.com/')
var unique = uniqueString(resourceGroup().id)
var tags = { purpose: 'catalyst-modernization-demo', profile: profile }
var hostVmName = '${prefix}-hv01'
var wsVmName = '${prefix}-ws01'
// CRLF would break the shebang on Linux, so strip any carriage returns (Windows checkouts).
var workstationScript = replace(replace(loadTextContent('../modernization/linux/setup-workstation.sh'), '\r', ''), '__CALDOVA_REF__', caldovaRef)

resource nsg 'Microsoft.Network/networkSecurityGroups@2023-11-01' = {
  name: '${prefix}-nsg'
  location: location
  tags: tags
  properties: { securityRules: [] } // no inbound access; use Bastion
}

resource vnet 'Microsoft.Network/virtualNetworks@2023-11-01' = {
  name: '${prefix}-vnet'
  location: location
  tags: tags
  properties: {
    addressSpace: { addressPrefixes: ['10.50.0.0/16'] }
    subnets: [
      { name: 'snet-host', properties: { addressPrefix: '10.50.1.0/24', networkSecurityGroup: { id: nsg.id }, defaultOutboundAccess: !usePublicIp } }
      { name: 'snet-migrated', properties: { addressPrefix: '10.50.2.0/24' } } // test-migrated VMs land here
      { name: 'snet-workstation', properties: { addressPrefix: '10.50.3.0/24', networkSecurityGroup: { id: nsg.id }, defaultOutboundAccess: !usePublicIp } }
      { name: 'AzureBastionSubnet', properties: { addressPrefix: '10.50.255.0/26' } }
    ]
  }
}

// ---------------------------------------------------------------------------------------------------
// Modernization workstation (always deployed)
// ---------------------------------------------------------------------------------------------------
resource wsPip 'Microsoft.Network/publicIPAddresses@2023-11-01' = if (usePublicIp) {
  name: '${wsVmName}-pip' // outbound internet only (image pulls, package feeds); the NSG allows no inbound
  location: location
  tags: tags
  sku: { name: 'Standard' }
  properties: { publicIPAllocationMethod: 'Static' }
}

resource wsNic 'Microsoft.Network/networkInterfaces@2023-11-01' = {
  name: '${wsVmName}-nic'
  location: location
  tags: tags
  properties: {
    ipConfigurations: [
      {
        name: 'ipconfig1'
        properties: {
          subnet: { id: '${vnet.id}/subnets/snet-workstation' }
          privateIPAllocationMethod: 'Dynamic'
          publicIPAddress: usePublicIp ? { id: wsPip.id } : null
        }
      }
    ]
  }
}

resource wsVm 'Microsoft.Compute/virtualMachines@2024-07-01' = {
  name: wsVmName
  location: location
  tags: union(tags, { role: 'modernization-workstation' })
  properties: {
    hardwareProfile: { vmSize: workstationVmSize }
    osProfile: {
      computerName: wsVmName
      adminUsername: adminUsername
      adminPassword: adminPassword
      customData: base64(workstationScript) // cloud-init runs the script as root on first boot
      linuxConfiguration: { disablePasswordAuthentication: false }
    }
    storageProfile: {
      imageReference: { publisher: 'Canonical', offer: '0001-com-ubuntu-server-jammy', sku: '22_04-lts-gen2', version: 'latest' }
      osDisk: { createOption: 'FromImage', diskSizeGB: 128, managedDisk: { storageAccountType: 'Premium_LRS' } }
    }
    networkProfile: { networkInterfaces: [{ id: wsNic.id }] }
  }
}

resource wsShutdown 'Microsoft.DevTestLab/schedules@2018-09-15' = if (!empty(autoShutdownTime)) {
  name: 'shutdown-computevm-${wsVmName}'
  location: location
  tags: tags
  properties: {
    status: 'Enabled'
    taskType: 'ComputeVmShutdownTask'
    dailyRecurrence: { time: autoShutdownTime }
    timeZoneId: autoShutdownTimeZone
    notificationSettings: { status: 'Disabled' }
    targetResourceId: wsVm.id
  }
}

// ---------------------------------------------------------------------------------------------------
// Hyper-V "on-premises" lab host (profile = full)
// ---------------------------------------------------------------------------------------------------
resource hostPip 'Microsoft.Network/publicIPAddresses@2023-11-01' = if (deployLab && usePublicIp) {
  name: '${hostVmName}-pip'
  location: location
  tags: tags
  sku: { name: 'Standard' }
  properties: { publicIPAllocationMethod: 'Static' }
}

resource hostNic 'Microsoft.Network/networkInterfaces@2023-11-01' = if (deployLab) {
  name: '${hostVmName}-nic'
  location: location
  tags: tags
  properties: {
    enableAcceleratedNetworking: true
    ipConfigurations: [
      {
        name: 'ipconfig1'
        properties: {
          subnet: { id: '${vnet.id}/subnets/snet-host' }
          privateIPAllocationMethod: 'Dynamic'
          publicIPAddress: usePublicIp ? { id: hostPip.id } : null
        }
      }
    ]
  }
}

resource hostVm 'Microsoft.Compute/virtualMachines@2024-07-01' = if (deployLab) {
  name: hostVmName
  location: location
  tags: union(tags, { role: 'hyperv-lab-host' })
  properties: {
    hardwareProfile: { vmSize: hostVmSize }
    osProfile: {
      computerName: hostVmName
      adminUsername: adminUsername
      adminPassword: adminPassword
      windowsConfiguration: {
        enableAutomaticUpdates: false
        patchSettings: { patchMode: 'Manual' } // no surprise reboots in the middle of replication
      }
    }
    storageProfile: {
      diskControllerType: 'NVMe'
      imageReference: { publisher: 'MicrosoftWindowsServer', offer: 'windowsserver2022', sku: '2022-datacenter-g2', version: 'latest' }
      osDisk: { createOption: 'FromImage', diskSizeGB: 128, managedDisk: { storageAccountType: 'Premium_LRS' } }
      dataDisks: [
        { lun: 0, createOption: 'Empty', diskSizeGB: hostDataDiskGB, caching: 'ReadOnly', managedDisk: { storageAccountType: 'Premium_LRS' } }
      ]
    }
    networkProfile: { networkInterfaces: [{ id: hostNic.id }] }
  }
}

// Installs Hyper-V + DHCP, downloads the repo and registers the build task, then reboots. The build
// (images, 16 nested VMs, AD, apps, appliance) continues after the reboot; see C:\Lab\status.json.
resource hostBootstrap 'Microsoft.Compute/virtualMachines/extensions@2024-07-01' = if (deployLab) {
  parent: hostVm
  name: 'catalyst-lab-bootstrap'
  location: location
  properties: {
    publisher: 'Microsoft.Compute'
    type: 'CustomScriptExtension'
    typeHandlerVersion: '1.10'
    autoUpgradeMinorVersion: true
    settings: {
      fileUris: ['${rawBase}/${repoRef}/host/00-Bootstrap.ps1']
    }
    protectedSettings: {
      commandToExecute: 'powershell -NoProfile -ExecutionPolicy Bypass -File 00-Bootstrap.ps1 -RepoUrl ${repoUrl} -RepoRef ${repoRef} -AcceptSqlExpressLicense ${acceptSqlExpressLicense ? '1' : '0'}'
    }
  }
}

resource hostShutdown 'Microsoft.DevTestLab/schedules@2018-09-15' = if (deployLab && !empty(autoShutdownTime)) {
  name: 'shutdown-computevm-${hostVmName}'
  location: location
  tags: tags
  properties: {
    status: 'Enabled'
    taskType: 'ComputeVmShutdownTask'
    dailyRecurrence: { time: autoShutdownTime }
    timeZoneId: autoShutdownTimeZone
    notificationSettings: { status: 'Disabled' }
    targetResourceId: hostVm.id
  }
}

// ---------------------------------------------------------------------------------------------------
// Bastion (shared)
// ---------------------------------------------------------------------------------------------------
resource bastionPip 'Microsoft.Network/publicIPAddresses@2023-11-01' = if (bastionSku != 'Developer') {
  name: '${prefix}-bastion-pip'
  location: location
  tags: tags
  sku: { name: 'Standard' }
  properties: { publicIPAllocationMethod: 'Static' }
}

resource bastion 'Microsoft.Network/bastionHosts@2024-01-01' = {
  name: '${prefix}-bastion'
  location: location
  tags: tags
  sku: { name: bastionSku }
  properties: bastionSku == 'Developer' ? {
    virtualNetwork: { id: vnet.id }
  } : {
    enableTunneling: bastionSku == 'Standard'
    ipConfigurations: [
      {
        name: 'ipconfig1'
        properties: {
          subnet: { id: '${vnet.id}/subnets/AzureBastionSubnet' }
          publicIPAddress: { id: bastionPip.id }
        }
      }
    ]
  }
}

// ---------------------------------------------------------------------------------------------------
// Modernization target landing zone (deployTarget = true)
// ---------------------------------------------------------------------------------------------------
resource law 'Microsoft.OperationalInsights/workspaces@2023-09-01' = if (deployTarget) {
  name: '${prefix}-law'
  location: location
  tags: tags
  properties: {
    sku: { name: 'PerGB2018' }
    retentionInDays: 30
    workspaceCapping: { dailyQuotaGb: 1 } // hard stop on runaway ingestion cost
  }
}

resource acr 'Microsoft.ContainerRegistry/registries@2023-07-01' = if (deployTarget) {
  name: '${prefix}acr${take(unique, 8)}'
  location: location
  tags: tags
  sku: { name: 'Basic' }
  properties: { adminUserEnabled: false }
}

resource acaEnv 'Microsoft.App/managedEnvironments@2024-03-01' = if (deployTarget) {
  name: '${prefix}-aca-env'
  location: targetLocation
  tags: tags
  properties: {
    appLogsConfiguration: {
      destination: 'log-analytics'
      logAnalyticsConfiguration: {
        customerId: law.properties.customerId
        sharedKey: law.listKeys().primarySharedKey
      }
    }
  }
}

resource pg 'Microsoft.DBforPostgreSQL/flexibleServers@2023-12-01-preview' = if (deployTarget) {
  name: '${prefix}-pg-${take(unique, 6)}-${targetLocation}'
  location: targetLocation
  tags: tags
  sku: { name: 'Standard_B1ms', tier: 'Burstable' }
  properties: {
    version: '16'
    availabilityZone: '1' // unpinned requests landed in a zone without B1ms capacity (RegionalAllocationFailed)
    administratorLogin: adminUsername
    administratorLoginPassword: adminPassword
    storage: { storageSizeGB: 32 }
    backup: { backupRetentionDays: 7, geoRedundantBackup: 'Disabled' }
    highAvailability: { mode: 'Disabled' }
    network: { publicNetworkAccess: 'Enabled' }
  }
}

// With a public IP only the workstation can reach the server. Without one, the workstation egresses from a
// Microsoft-owned address, so the only option short of private networking is the Azure-services rule (0.0.0.0).
resource pgWorkstationRule 'Microsoft.DBforPostgreSQL/flexibleServers/firewallRules@2023-12-01-preview' = if (deployTarget) {
  parent: pg
  name: usePublicIp ? 'workstation' : 'AllowAzureServices'
  properties: {
    startIpAddress: usePublicIp ? wsPip.properties.ipAddress : '0.0.0.0'
    endIpAddress: usePublicIp ? wsPip.properties.ipAddress : '0.0.0.0'
  }
}

output workstationVmName string = wsVm.name
output hostVmName string = deployLab ? hostVmName : ''
output bastionName string = bastion.name
output acrName string = deployTarget ? acr.name : ''
output containerAppsEnvironment string = deployTarget ? acaEnv.name : ''
output postgresServer string = deployTarget ? pg.name : ''
output note string = 'Workstation builds itself (~25 min): sudo tail -f /var/log/cmdemo-setup.log. Hyper-V lab (profile=full) builds for ~100 min: C:\\Lab\\status.json.'
