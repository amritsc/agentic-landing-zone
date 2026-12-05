metadata description = 'Key Vault for the few secrets an agent still needs (third-party API keys): RBAC, purge protection, private only.'

import { allLogsTo, roleAssignment } from 'diagnostics.bicep'

param name string
param location string
param tags object
param logAnalyticsWorkspaceId string
param roleAssignments roleAssignment[]

resource vault 'Microsoft.KeyVault/vaults@2026-05-15' = {
  name: name
  location: location
  tags: tags
  properties: {
    tenantId: tenant().tenantId
    sku: {
      family: 'A'
      name: 'standard'
    }
    // Azure RBAC instead of access policies, so vault access shows up in the same place as everything else.
    enableRbacAuthorization: true
    enableSoftDelete: true
    softDeleteRetentionInDays: 90
    enablePurgeProtection: true
    publicNetworkAccess: 'Disabled'
    networkAcls: {
      defaultAction: 'Deny'
      bypass: 'None'
    }
  }
}

resource assignments 'Microsoft.Authorization/roleAssignments@2022-04-01' = [
  for ra in roleAssignments: {
    scope: vault
    name: guid(vault.id, ra.principalId, ra.roleDefinitionId)
    properties: {
      principalId: ra.principalId
      principalType: ra.principalType
      roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', ra.roleDefinitionId)
    }
  }
]

resource diagnostics 'Microsoft.Insights/diagnosticSettings@2021-05-01-preview' = {
  scope: vault
  name: 'to-log-analytics'
  properties: allLogsTo(logAnalyticsWorkspaceId)
}

output id string = vault.id
output name string = vault.name
output uri string = vault.properties.vaultUri
