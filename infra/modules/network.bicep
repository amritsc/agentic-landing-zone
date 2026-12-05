metadata description = 'Spoke VNet for the agent workload: private endpoints, the app environment, and Foundry agent injection, each in its own subnet with its own NSG.'

@description('Prefix for resource names.')
param namePrefix string

param location string
param tags object

@description('Address space for the VNet. Must not overlap the hub or on-premises ranges it will peer with.')
param addressPrefix string

@description('Subnet for private endpoints.')
param privateEndpointSubnetPrefix string

@description('Subnet for the Container Apps environment (workload profiles need /27 or larger).')
param appSubnetPrefix string

@description('Subnet the Foundry Agent Service injects into. Must be delegated to Microsoft.App/environments.')
param agentSubnetPrefix string

@description('Route app egress through a NAT gateway with a static public IP instead of default outbound access.')
param enableNatGateway bool

var natIpName = 'pip-${namePrefix}-nat'
var natName = 'ng-${namePrefix}'

// Every subnet starts from the same deny-internet-inbound baseline. The platform defaults already
// deny it, but stating it makes the intent reviewable and survives someone adding an allow rule.
var denyInternetInbound = {
  name: 'deny-internet-inbound'
  properties: {
    priority: 4096
    direction: 'Inbound'
    access: 'Deny'
    protocol: '*'
    sourceAddressPrefix: 'Internet'
    sourcePortRange: '*'
    destinationAddressPrefix: '*'
    destinationPortRange: '*'
  }
}

var subnetDefs = [
  {
    name: 'snet-private-endpoints'
    prefix: privateEndpointSubnetPrefix
    delegation: ''
    extraRules: [
      {
        name: 'allow-vnet-https-inbound'
        properties: {
          priority: 100
          direction: 'Inbound'
          access: 'Allow'
          protocol: 'Tcp'
          sourceAddressPrefix: 'VirtualNetwork'
          sourcePortRange: '*'
          destinationAddressPrefix: 'VirtualNetwork'
          destinationPortRange: '443'
        }
      }
    ]
  }
  {
    name: 'snet-apps'
    prefix: appSubnetPrefix
    delegation: 'Microsoft.App/environments'
    extraRules: []
  }
  {
    name: 'snet-agents'
    prefix: agentSubnetPrefix
    delegation: 'Microsoft.App/environments'
    extraRules: []
  }
]

resource nsgs 'Microsoft.Network/networkSecurityGroups@2026-03-01' = [
  for s in subnetDefs: {
    name: 'nsg-${namePrefix}-${s.name}'
    location: location
    tags: tags
    properties: {
      securityRules: concat(s.extraRules, [denyInternetInbound])
    }
  }
]

resource natIp 'Microsoft.Network/publicIPAddresses@2026-03-01' = if (enableNatGateway) {
  name: natIpName
  location: location
  tags: tags
  sku: {
    name: 'Standard'
  }
  properties: {
    publicIPAllocationMethod: 'Static'
  }
}

resource nat 'Microsoft.Network/natGateways@2026-03-01' = if (enableNatGateway) {
  name: natName
  location: location
  tags: tags
  sku: {
    name: 'Standard'
  }
  properties: {
    idleTimeoutInMinutes: 4
    publicIpAddresses: [
      {
        // resourceId rather than natIp.id: both resources share one condition, and a symbolic
        // reference to a conditional resource is typed as possibly null.
        id: resourceId('Microsoft.Network/publicIPAddresses', natIpName)
      }
    ]
  }
  dependsOn: [natIp]
}

resource vnet 'Microsoft.Network/virtualNetworks@2026-03-01' = {
  name: 'vnet-${namePrefix}'
  location: location
  tags: tags
  properties: {
    addressSpace: {
      addressPrefixes: [addressPrefix]
    }
    subnets: [
      for (s, i) in subnetDefs: {
        name: s.name
        properties: {
          addressPrefix: s.prefix
          networkSecurityGroup: {
            id: nsgs[i].id
          }
          // No implicit internet egress. Apps leave through the NAT gateway; nothing else needs out.
          defaultOutboundAccess: false
          natGateway: enableNatGateway && s.name == 'snet-apps'
            ? { id: resourceId('Microsoft.Network/natGateways', natName) }
            : null
          // Makes NSG rules apply to private endpoints in this subnet.
          privateEndpointNetworkPolicies: s.name == 'snet-private-endpoints' ? 'Enabled' : 'Disabled'
          delegations: empty(s.delegation)
            ? []
            : [
                {
                  name: s.delegation
                  properties: {
                    serviceName: s.delegation
                  }
                }
              ]
        }
      }
    ]
  }
  dependsOn: [nat]
}

output vnetId string = vnet.id
output vnetName string = vnet.name
output privateEndpointSubnetId string = vnet.properties.subnets[0].id
output appSubnetId string = vnet.properties.subnets[1].id
output agentSubnetId string = vnet.properties.subnets[2].id
