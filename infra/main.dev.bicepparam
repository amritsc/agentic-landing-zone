using 'main.bicep'

param environmentName = 'dev'
param workloadName = 'agents'
param addressPrefix = '10.40.0.0/16'
param enableAgentNetworkInjection = true

// Model names and versions change by region and over time. Check what your region offers with
//   az cognitiveservices model list --location <region> -o table
// then add deployments here, e.g.
//   param modelDeployments = [
//     {
//       name: 'chat'
//       model: { format: 'OpenAI', name: '<model-name>', version: '<model-version>' }
//       sku: { name: 'GlobalStandard', capacity: 50 }
//     }
//   ]
param modelDeployments = []
