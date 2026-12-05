metadata description = 'One private endpoint plus its DNS zone group, so the service resolves to a private IP inside the VNet.'

param name string
param location string
param tags object
param subnetId string
param targetResourceId string

@description('Private link sub-resource, e.g. account, searchService, blob, vault.')
param groupId string

param dnsZoneIds array

resource endpoint 'Microsoft.Network/privateEndpoints@2026-05-01' = {
  name: name
  location: location
  tags: tags
  properties: {
    subnet: {
      id: subnetId
    }
    privateLinkServiceConnections: [
      {
        name: name
        properties: {
          privateLinkServiceId: targetResourceId
          groupIds: [groupId]
        }
      }
    ]
  }
}

resource dnsGroup 'Microsoft.Network/privateEndpoints/privateDnsZoneGroups@2026-05-01' = {
  parent: endpoint
  name: 'default'
  properties: {
    privateDnsZoneConfigs: [
      for zoneId in dnsZoneIds: {
        name: replace(last(split(zoneId, '/')), '.', '-')
        properties: {
          privateDnsZoneId: zoneId
        }
      }
    ]
  }
}
