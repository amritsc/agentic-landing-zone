using 'main.bicep'

param environmentName = 'prod'
param workloadName = 'agents'
// A separate range from dev so both can peer to the same hub.
param addressPrefix = '10.41.0.0/16'
param enableAgentNetworkInjection = true
param modelDeployments = []

// Point at your agent image once it's in a registry the environment can pull from.
param agentImage = 'mcr.microsoft.com/k8se/quickstart:latest'
param agentPort = 80
