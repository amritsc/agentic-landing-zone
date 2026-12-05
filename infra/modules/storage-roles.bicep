metadata description = 'Role assignments on an existing storage account, for principals created after it (avoids a dependency cycle with the Foundry project).'

import { roleAssignment } from 'diagnostics.bicep'

param name string
param roleAssignments roleAssignment[]

resource target 'Microsoft.Storage/storageAccounts@2026-09-01' existing = {
  name: name
}

resource assignments 'Microsoft.Authorization/roleAssignments@2022-04-01' = [
  for ra in roleAssignments: {
    scope: target
    name: guid(target.id, ra.principalId, ra.roleDefinitionId)
    properties: {
      principalId: ra.principalId
      principalType: ra.principalType
      roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', ra.roleDefinitionId)
    }
  }
]
