metadata description = 'Foundry (AI Services) account and project: private only, Entra-only, with an agent content safety policy.'

import { allLogsTo, roleAssignment } from 'diagnostics.bicep'

param name string
param location string
param tags object
param logAnalyticsWorkspaceId string

@description('Subnet for Foundry Agent Service network injection. Empty string to skip injection.')
param agentSubnetId string

@description('Model deployments, e.g. [{ name: "chat", model: { format: "OpenAI", name: "<model>", version: "<version>" }, sku: { name: "GlobalStandard", capacity: 50 } }].')
param modelDeployments array

param roleAssignments roleAssignment[]

@description('Search service the project connects to with Entra auth (agent knowledge tool).')
param searchServiceId string

resource account 'Microsoft.CognitiveServices/accounts@2026-09-01' = {
  name: name
  location: location
  tags: tags
  kind: 'AIServices'
  sku: {
    name: 'S0'
  }
  identity: {
    type: 'SystemAssigned'
  }
  properties: {
    customSubDomainName: name
    allowProjectManagement: true
    // Security baseline: these are deliberately not parameters. See docs/THREAT-MODEL.md.
    publicNetworkAccess: 'Disabled'
    disableLocalAuth: true
    networkAcls: {
      defaultAction: 'Deny'
      bypass: 'AzureServices'
    }
    networkInjections: empty(agentSubnetId)
      ? null
      : [
          {
            scenario: 'agent'
            subnetArmId: agentSubnetId
            useMicrosoftManagedNetwork: false
          }
        ]
  }
}

resource project 'Microsoft.CognitiveServices/accounts/projects@2026-09-01' = {
  parent: account
  name: 'agents'
  location: location
  tags: tags
  identity: {
    type: 'SystemAssigned'
  }
  properties: {
    displayName: 'Agent workload'
    description: 'Project for the agent workload in this landing zone.'
  }
}

resource searchConnection 'Microsoft.CognitiveServices/accounts/projects/connections@2026-09-01' = {
  parent: project
  name: 'search'
  properties: {
    category: 'CognitiveSearch'
    target: 'https://${last(split(searchServiceId, '/'))}.search.windows.net'
    authType: 'AAD'
    metadata: {
      ApiType: 'Azure'
      ResourceId: searchServiceId
      location: location
    }
  }
}

// Content safety for agents: stricter than the platform default on harm categories, plus prompt
// shields for direct jailbreaks and indirect attacks hidden in retrieved documents or tool output.
var harmCategories = ['Hate', 'Sexual', 'Selfharm', 'Violence']

resource safety 'Microsoft.CognitiveServices/accounts/raiPolicies@2026-09-01' = {
  parent: account
  name: 'agent-baseline'
  properties: {
    basePolicyName: 'Microsoft.DefaultV2'
    mode: 'Default'
    contentFilters: concat(
      flatten(map(harmCategories, category => [
        { name: category, enabled: true, blocking: true, severityThreshold: 'Medium', source: 'Prompt' }
        { name: category, enabled: true, blocking: true, severityThreshold: 'Medium', source: 'Completion' }
      ])),
      [
        { name: 'Jailbreak', enabled: true, blocking: true, source: 'Prompt' }
        { name: 'Indirect Attack', enabled: true, blocking: true, source: 'Prompt' }
        { name: 'Protected Material Text', enabled: true, blocking: true, source: 'Completion' }
        { name: 'Protected Material Code', enabled: true, blocking: false, source: 'Completion' }
      ]
    )
  }
}

// The account accepts one deployment write at a time.
@batchSize(1)
resource deployments 'Microsoft.CognitiveServices/accounts/deployments@2026-09-01' = [
  for d in modelDeployments: {
    parent: account
    name: d.name
    sku: d.sku
    properties: {
      model: d.model
      raiPolicyName: safety.name
      versionUpgradeOption: 'OnceCurrentVersionExpired'
    }
  }
]

resource assignments 'Microsoft.Authorization/roleAssignments@2022-04-01' = [
  for ra in roleAssignments: {
    scope: account
    name: guid(account.id, ra.principalId, ra.roleDefinitionId)
    properties: {
      principalId: ra.principalId
      principalType: ra.principalType
      roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', ra.roleDefinitionId)
    }
  }
]

resource diagnostics 'Microsoft.Insights/diagnosticSettings@2021-05-01-preview' = {
  scope: account
  name: 'to-log-analytics'
  properties: allLogsTo(logAnalyticsWorkspaceId)
}

output id string = account.id
output name string = account.name
output endpoint string = account.properties.endpoint
output principalId string = account.identity.principalId
output projectName string = project.name
output projectPrincipalId string = project.identity.principalId
output safetyPolicyName string = safety.name
