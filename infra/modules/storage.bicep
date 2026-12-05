metadata description = 'Storage for documents the agent retrieves: private only, no shared keys, no anonymous access.'

import { allLogsTo, roleAssignment } from 'diagnostics.bicep'

param name string
param location string
param tags object
param logAnalyticsWorkspaceId string

@allowed(['Standard_LRS', 'Standard_ZRS', 'Standard_GZRS'])
param skuName string

param roleAssignments roleAssignment[]

resource storage 'Microsoft.Storage/storageAccounts@2026-09-01' = {
  name: name
  location: location
  tags: tags
  kind: 'StorageV2'
  sku: {
    name: skuName
  }
  properties: {
    accessTier: 'Hot'
    publicNetworkAccess: 'Disabled'
    allowBlobPublicAccess: false
    // Entra ID only: account keys and SAS signed with them stop working.
    allowSharedKeyAccess: false
    defaultToOAuthAuthentication: true
    allowedCopyScope: 'PrivateLink'
    minimumTlsVersion: 'TLS1_2'
    supportsHttpsTrafficOnly: true
    networkAcls: {
      defaultAction: 'Deny'
      bypass: 'None'
    }
  }
}

resource blob 'Microsoft.Storage/storageAccounts/blobServices@2026-09-01' = {
  parent: storage
  name: 'default'
  properties: {
    deleteRetentionPolicy: {
      enabled: true
      days: 14
    }
    containerDeleteRetentionPolicy: {
      enabled: true
      days: 14
    }
  }
}

resource documents 'Microsoft.Storage/storageAccounts/blobServices/containers@2026-09-01' = {
  parent: blob
  name: 'documents'
  properties: {
    publicAccess: 'None'
  }
}

resource assignments 'Microsoft.Authorization/roleAssignments@2022-04-01' = [
  for ra in roleAssignments: {
    scope: storage
    name: guid(storage.id, ra.principalId, ra.roleDefinitionId)
    properties: {
      principalId: ra.principalId
      principalType: ra.principalType
      roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', ra.roleDefinitionId)
    }
  }
]

// Blob logs live on the blob service; the account itself only emits metrics.
resource blobDiagnostics 'Microsoft.Insights/diagnosticSettings@2021-05-01-preview' = {
  scope: blob
  name: 'to-log-analytics'
  properties: allLogsTo(logAnalyticsWorkspaceId)
}

output id string = storage.id
output name string = storage.name
output documentsContainer string = documents.name
