metadata description = 'Shared diagnostic settings shape: all logs and all metrics to Log Analytics.'

@export()
@description('Diagnostic settings properties that send every log category group and all metrics to a workspace.')
func allLogsTo(workspaceId string) object => {
  workspaceId: workspaceId
  logs: [
    {
      categoryGroup: 'allLogs'
      enabled: true
    }
  ]
  metrics: [
    {
      category: 'AllMetrics'
      enabled: true
    }
  ]
}

@export()
@description('A role assignment to create on a resource.')
type roleAssignment = {
  @description('Object ID of the principal (usually a managed identity).')
  principalId: string

  @description('Built-in role definition GUID.')
  roleDefinitionId: string

  principalType: 'ServicePrincipal' | 'User' | 'Group'
}
