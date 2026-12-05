metadata description = 'Internal Container Apps environment and the agent app, running as a user-assigned managed identity.'

param namePrefix string
param location string
param tags object
param subnetId string
param logAnalyticsWorkspaceId string
param identityId string
param identityClientId string

@description('Application Insights component the app sends telemetry to (with Entra auth).')
param appInsightsName string

@description('Container image for the agent workload. The default is a placeholder that serves a hello page.')
param image string

@description('Port the container listens on (80 for the placeholder image, 8000 for mcp-azure-pricing-server).')
param targetPort int

@minValue(0)
@maxValue(10)
param minReplicas int

param zoneRedundant bool

@description('Plain (non-secret) settings for the app: service endpoints, never keys.')
param environmentVariables object

resource appInsights 'Microsoft.Insights/components@2020-02-02' existing = {
  name: appInsightsName
}

resource environment 'Microsoft.App/managedEnvironments@2026-07-01' = {
  name: 'cae-${namePrefix}'
  location: location
  tags: tags
  properties: {
    vnetConfiguration: {
      infrastructureSubnetId: subnetId
      // Internal: the environment gets a private IP only. Front it with your own gateway if
      // anything outside the VNet must call it.
      internal: true
    }
    zoneRedundant: zoneRedundant
    workloadProfiles: [
      {
        name: 'Consumption'
        workloadProfileType: 'Consumption'
      }
    ]
    // Logs flow through diagnostic settings (Entra auth), not a workspace shared key.
    appLogsConfiguration: {
      destination: 'azure-monitor'
    }
  }
}

resource environmentDiagnostics 'Microsoft.Insights/diagnosticSettings@2021-05-01-preview' = {
  scope: environment
  name: 'to-log-analytics'
  properties: {
    workspaceId: logAnalyticsWorkspaceId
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
}

resource app 'Microsoft.App/containerApps@2026-07-01' = {
  name: 'ca-${namePrefix}-agent'
  location: location
  tags: tags
  identity: {
    type: 'UserAssigned'
    userAssignedIdentities: {
      '${identityId}': {}
    }
  }
  properties: {
    managedEnvironmentId: environment.id
    workloadProfileName: 'Consumption'
    configuration: {
      activeRevisionsMode: 'Single'
      ingress: {
        external: false
        targetPort: targetPort
        transport: 'http'
        allowInsecure: false
      }
    }
    template: {
      containers: [
        {
          name: 'agent'
          image: image
          resources: {
            cpu: json('0.5')
            memory: '1Gi'
          }
          env: concat(
            [
              // DefaultAzureCredential picks the user-assigned identity from this variable.
              { name: 'AZURE_CLIENT_ID', value: identityClientId }
              // Not a secret on its own: local auth is off, so ingestion still needs an Entra token.
              { name: 'APPLICATIONINSIGHTS_CONNECTION_STRING', value: appInsights.properties.ConnectionString }
            ],
            map(items(environmentVariables), kv => { name: kv.key, value: kv.value })
          )
        }
      ]
      scale: {
        minReplicas: minReplicas
        maxReplicas: 5
      }
    }
  }
}

output environmentId string = environment.id
output appName string = app.name
output appFqdn string = app.properties.configuration.ingress.fqdn
