metadata description = 'Private DNS zones for every private endpoint, linked to the workload VNet.'

param vnetId string
param tags object

@description('Zone names. In a hub-and-spoke tenant these usually live in the hub; see README for using existing zones.')
param zoneNames array

resource zones 'Microsoft.Network/privateDnsZones@2024-06-01' = [
  for zone in zoneNames: {
    name: zone
    location: 'global'
    tags: tags
  }
]

resource links 'Microsoft.Network/privateDnsZones/virtualNetworkLinks@2024-06-01' = [
  for (zone, i) in zoneNames: {
    parent: zones[i]
    name: 'link-${uniqueString(vnetId)}'
    location: 'global'
    tags: tags
    properties: {
      registrationEnabled: false
      virtualNetwork: {
        id: vnetId
      }
    }
  }
]

@description('Zone name to resource ID.')
output zoneIds object = toObject(zoneNames, zone => zone, zone => resourceId('Microsoft.Network/privateDnsZones', zone))
