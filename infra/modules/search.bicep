metadata description = 'Azure AI Search: private only, Entra-only, managed identity for indexers and vectorizers.'

import { allLogsTo, roleAssignment } from 'diagnostics.bicep'

param name string
param location string
param tags object
param logAnalyticsWorkspaceId string

@allowed(['basic', 'standard', 'standard2', 'standard3'])
param sku string

@description('3+ replicas for the 99.9% read/write SLA in prod; 1 is fine for dev.')
@minValue(1)
@maxValue(12)
param replicaCount int

param roleAssignments roleAssignment[]

resource search 'Microsoft.Search/searchServices@2026-11-01' = {
  name: name
  location: location
  tags: tags
  sku: {
    name: sku
  }
  identity: {
    type: 'SystemAssigned'
  }
  properties: {
    replicaCount: replicaCount
    partitionCount: 1
    hostingMode: 'Default'
    semanticSearch: 'standard'
    publicNetworkAccess: 'Disabled'
    // Entra ID only: no admin or query keys exist to leak.
    disableLocalAuth: true
    networkRuleSet: {
      bypass: 'None'
    }
  }
}

resource assignments 'Microsoft.Authorization/roleAssignments@2022-04-01' = [
  for ra in roleAssignments: {
    scope: search
    name: guid(search.id, ra.principalId, ra.roleDefinitionId)
    properties: {
      principalId: ra.principalId
      principalType: ra.principalType
      roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', ra.roleDefinitionId)
    }
  }
]

resource diagnostics 'Microsoft.Insights/diagnosticSettings@2021-05-01-preview' = {
  scope: search
  name: 'to-log-analytics'
  properties: allLogsTo(logAnalyticsWorkspaceId)
}

output id string = search.id
output name string = search.name
output principalId string = search.identity.principalId
