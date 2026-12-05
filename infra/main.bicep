metadata description = 'Landing zone for an enterprise agent workload: private networking, Entra-only auth with managed identities, content safety, and diagnostics everywhere.'

targetScope = 'resourceGroup'

@allowed(['dev', 'prod'])
param environmentName string

param location string = resourceGroup().location

@description('Short workload name used in resource names.')
@maxLength(10)
param workloadName string = 'agents'

@description('VNet address space. Pick a range that does not overlap your hub or on-premises networks.')
param addressPrefix string = '10.40.0.0/16'

@description('Inject Foundry Agent Service into the agent subnet so hosted agents reach private resources.')
param enableAgentNetworkInjection bool = true

@description('Model deployments for the Foundry account. Empty by default because model names and versions are region- and time-specific; see main.dev.bicepparam.')
param modelDeployments array = []

@description('Agent container image. The default placeholder serves a hello page on port 80.')
param agentImage string = 'mcr.microsoft.com/k8se/quickstart:latest'

@description('Port the agent container listens on.')
param agentPort int = 80

// Environment differences live in one table so a reviewer can see what prod buys.
var settings = {
  dev: {
    searchSku: 'basic'
    searchReplicas: 1
    storageSku: 'Standard_LRS'
    minReplicas: 0
    zoneRedundant: false
    logRetentionDays: 30
  }
  prod: {
    searchSku: 'standard'
    searchReplicas: 3 // 3+ replicas for the read/write SLA
    storageSku: 'Standard_ZRS'
    minReplicas: 2
    zoneRedundant: true
    logRetentionDays: 180
  }
}
var env = settings[environmentName]

var token = uniqueString(subscription().id, resourceGroup().id, workloadName, environmentName)
var prefix = '${workloadName}-${environmentName}'
var tags = {
  workload: workloadName
  environment: environmentName
  managedBy: 'bicep'
  source: 'github.com/amritsc/agentic-landing-zone'
}

// Built-in role definition IDs (stable GUIDs across tenants).
var roles = {
  azureAiUser: '53ca6127-db72-4b80-b1b0-d745d6d5456d'
  cognitiveServicesOpenAiUser: '5e0bd9bd-7b93-4f28-af87-19fc36ad61bd'
  searchIndexDataReader: '1407120a-92aa-4202-b7e9-c0e197c71c8f'
  storageBlobDataReader: '2a2b9908-6ea1-4ae2-8e65-a410df84e7d1'
  keyVaultSecretsUser: '4633458b-17de-408a-b874-0445c86b69e6'
}

var privateDnsZones = [
  'privatelink.cognitiveservices.azure.com'
  'privatelink.openai.azure.com'
  'privatelink.services.ai.azure.com'
  'privatelink.search.windows.net'
  'privatelink.blob.${environment().suffixes.storage}'
  'privatelink.vaultcore.azure.net'
]

// ---------------------------------------------------------------------------------------------
// Foundation: identity, monitoring, network
// ---------------------------------------------------------------------------------------------

resource agentIdentity 'Microsoft.ManagedIdentity/userAssignedIdentities@2024-11-30' = {
  name: 'id-${prefix}-agent'
  location: location
  tags: tags
}

module monitoring 'modules/monitoring.bicep' = {
  name: 'monitoring'
  params: {
    namePrefix: prefix
    location: location
    tags: tags
    retentionInDays: env.logRetentionDays
    telemetryPublisherPrincipalIds: [agentIdentity.properties.principalId]
  }
}

module network 'modules/network.bicep' = {
  name: 'network'
  params: {
    namePrefix: prefix
    location: location
    tags: tags
    addressPrefix: addressPrefix
    privateEndpointSubnetPrefix: cidrSubnet(addressPrefix, 24, 1)
    appSubnetPrefix: cidrSubnet(addressPrefix, 23, 1) // 10.40.2.0/23
    agentSubnetPrefix: cidrSubnet(addressPrefix, 24, 4)
    enableNatGateway: true
  }
}

module dns 'modules/private-dns.bicep' = {
  name: 'private-dns'
  params: {
    vnetId: network.outputs.vnetId
    tags: tags
    zoneNames: privateDnsZones
  }
}

// ---------------------------------------------------------------------------------------------
// Data and secrets
// ---------------------------------------------------------------------------------------------

module keyVault 'modules/key-vault.bicep' = {
  name: 'key-vault'
  params: {
    name: 'kv-${token}'
    location: location
    tags: tags
    logAnalyticsWorkspaceId: monitoring.outputs.workspaceId
    roleAssignments: [
      {
        principalId: agentIdentity.properties.principalId
        roleDefinitionId: roles.keyVaultSecretsUser
        principalType: 'ServicePrincipal'
      }
    ]
  }
}

module storage 'modules/storage.bicep' = {
  name: 'storage'
  params: {
    name: 'st${token}'
    location: location
    tags: tags
    skuName: env.storageSku
    logAnalyticsWorkspaceId: monitoring.outputs.workspaceId
    roleAssignments: [
      {
        principalId: agentIdentity.properties.principalId
        roleDefinitionId: roles.storageBlobDataReader
        principalType: 'ServicePrincipal'
      }
    ]
  }
}

module search 'modules/search.bicep' = {
  name: 'search'
  params: {
    name: 'srch-${token}'
    location: location
    tags: tags
    sku: env.searchSku
    replicaCount: env.searchReplicas
    logAnalyticsWorkspaceId: monitoring.outputs.workspaceId
    roleAssignments: [
      {
        principalId: agentIdentity.properties.principalId
        roleDefinitionId: roles.searchIndexDataReader
        principalType: 'ServicePrincipal'
      }
    ]
  }
}

// ---------------------------------------------------------------------------------------------
// Foundry
// ---------------------------------------------------------------------------------------------

module foundry 'modules/ai-foundry.bicep' = {
  name: 'foundry'
  params: {
    name: 'ai-${token}'
    location: location
    tags: tags
    logAnalyticsWorkspaceId: monitoring.outputs.workspaceId
    agentSubnetId: enableAgentNetworkInjection ? network.outputs.agentSubnetId : ''
    modelDeployments: modelDeployments
    searchServiceId: search.outputs.id
    roleAssignments: [
      {
        principalId: agentIdentity.properties.principalId
        roleDefinitionId: roles.azureAiUser
        principalType: 'ServicePrincipal'
      }
      {
        principalId: agentIdentity.properties.principalId
        roleDefinitionId: roles.cognitiveServicesOpenAiUser
        principalType: 'ServicePrincipal'
      }
      {
        // Search calls the account for integrated vectorization.
        principalId: search.outputs.principalId
        roleDefinitionId: roles.cognitiveServicesOpenAiUser
        principalType: 'ServicePrincipal'
      }
    ]
  }
}

// The project and Search identities only exist once those resources do, so their data-plane
// access is granted afterwards instead of creating a dependency cycle.
module searchReaders 'modules/search-roles.bicep' = {
  name: 'search-readers'
  params: {
    name: search.outputs.name
    roleAssignments: [
      {
        principalId: foundry.outputs.projectPrincipalId
        roleDefinitionId: roles.searchIndexDataReader
        principalType: 'ServicePrincipal'
      }
    ]
  }
}

module storageReaders 'modules/storage-roles.bicep' = {
  name: 'storage-readers'
  params: {
    name: storage.outputs.name
    roleAssignments: [
      {
        principalId: foundry.outputs.projectPrincipalId
        roleDefinitionId: roles.storageBlobDataReader
        principalType: 'ServicePrincipal'
      }
      {
        // Search indexers read documents with the service's own identity.
        principalId: search.outputs.principalId
        roleDefinitionId: roles.storageBlobDataReader
        principalType: 'ServicePrincipal'
      }
    ]
  }
}

// ---------------------------------------------------------------------------------------------
// Private endpoints: every data-plane endpoint resolves to a private IP in the VNet
// ---------------------------------------------------------------------------------------------

// A constant list: loop collections must be known before deployment starts, so the target IDs
// (which come from module outputs) are looked up inside the loop body instead.
var endpointDefs = [
  {
    name: 'foundry'
    groupId: 'account'
    zones: [
      'privatelink.cognitiveservices.azure.com'
      'privatelink.openai.azure.com'
      'privatelink.services.ai.azure.com'
    ]
  }
  {
    name: 'search'
    groupId: 'searchService'
    zones: ['privatelink.search.windows.net']
  }
  {
    name: 'blob'
    groupId: 'blob'
    zones: ['privatelink.blob.${environment().suffixes.storage}']
  }
  {
    name: 'vault'
    groupId: 'vault'
    zones: ['privatelink.vaultcore.azure.net']
  }
]

module privateEndpoints 'modules/private-endpoint.bicep' = [
  for ep in endpointDefs: {
    name: 'pe-${ep.name}'
    params: {
      name: 'pe-${prefix}-${ep.name}'
      location: location
      tags: tags
      subnetId: network.outputs.privateEndpointSubnetId
      targetResourceId: {
        foundry: foundry.outputs.id
        search: search.outputs.id
        blob: storage.outputs.id
        vault: keyVault.outputs.id
      }[ep.name]
      groupId: ep.groupId
      dnsZoneIds: [for zone in ep.zones: dns.outputs.zoneIds[zone]]
    }
  }
]

// ---------------------------------------------------------------------------------------------
// Agent runtime
// ---------------------------------------------------------------------------------------------

module apps 'modules/container-apps.bicep' = {
  name: 'container-apps'
  params: {
    namePrefix: prefix
    location: location
    tags: tags
    subnetId: network.outputs.appSubnetId
    logAnalyticsWorkspaceId: monitoring.outputs.workspaceId
    identityId: agentIdentity.id
    identityClientId: agentIdentity.properties.clientId
    appInsightsName: monitoring.outputs.appInsightsName
    image: agentImage
    targetPort: agentPort
    minReplicas: env.minReplicas
    zoneRedundant: env.zoneRedundant
    environmentVariables: {
      AZURE_AI_ENDPOINT: foundry.outputs.endpoint
      AZURE_AI_PROJECT: foundry.outputs.projectName
      AZURE_SEARCH_ENDPOINT: 'https://${search.outputs.name}.search.windows.net'
      AZURE_STORAGE_BLOB_ENDPOINT: 'https://${storage.outputs.name}.blob.${environment().suffixes.storage}'
      AZURE_KEY_VAULT_URI: keyVault.outputs.uri
      APPLICATIONINSIGHTS_AUTHENTICATION_STRING: 'Authorization=AAD;ClientId=${agentIdentity.properties.clientId}'
    }
  }
  // Start the app only after its private endpoints exist, so first requests don't hit public DNS.
  dependsOn: [privateEndpoints]
}

output foundryEndpoint string = foundry.outputs.endpoint
output foundryProject string = foundry.outputs.projectName
output contentSafetyPolicy string = foundry.outputs.safetyPolicyName
output searchService string = search.outputs.name
output storageAccount string = storage.outputs.name
output keyVaultUri string = keyVault.outputs.uri
output agentIdentityClientId string = agentIdentity.properties.clientId
output agentAppFqdn string = apps.outputs.appFqdn
