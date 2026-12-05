metadata description = 'Log Analytics workspace and workspace-based Application Insights with Entra-only ingestion.'

param namePrefix string
param location string
param tags object

@minValue(30)
@maxValue(730)
param retentionInDays int

@description('Principals allowed to send telemetry with Entra auth.')
param telemetryPublisherPrincipalIds string[]

resource workspace 'Microsoft.OperationalInsights/workspaces@2026-03-01' = {
  name: 'log-${namePrefix}'
  location: location
  tags: tags
  properties: {
    sku: {
      name: 'PerGB2018'
    }
    retentionInDays: retentionInDays
    features: {
      // Queries and ingestion use Entra ID; workspace shared keys can't be used to read or write.
      disableLocalAuth: true
    }
  }
}

resource appInsights 'Microsoft.Insights/components@2020-02-02' = {
  name: 'appi-${namePrefix}'
  location: location
  tags: tags
  kind: 'web'
  properties: {
    Application_Type: 'web'
    WorkspaceResourceId: workspace.id
    IngestionMode: 'LogAnalytics'
    // Telemetry must be sent with an Entra token (the app's managed identity holds
    // Monitoring Metrics Publisher), so a leaked connection string can't inject data.
    DisableLocalAuth: true
  }
}

// Monitoring Metrics Publisher: required for Entra-authenticated ingestion when local auth is off.
var metricsPublisher = '3913510d-42f4-4e42-8a64-420c390055eb'

resource publishers 'Microsoft.Authorization/roleAssignments@2022-04-01' = [
  for principalId in telemetryPublisherPrincipalIds: {
    scope: appInsights
    name: guid(appInsights.id, principalId, metricsPublisher)
    properties: {
      principalId: principalId
      principalType: 'ServicePrincipal'
      roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', metricsPublisher)
    }
  }
]

output workspaceId string = workspace.id
output appInsightsName string = appInsights.name
