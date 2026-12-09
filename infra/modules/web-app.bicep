param name string
param location string
param tags object
param planId string
param settings object
param minimumTlsVersion string

resource app 'Microsoft.Web/sites@2024-04-01' = {
  name: name
  location: location
  kind: 'app,linux'
  identity: {
    type: 'SystemAssigned'
  }
  tags: tags
  properties: {
    serverFarmId: planId
    httpsOnly: true
    siteConfig: {
      linuxFxVersion: 'NODE|24-lts'
      appCommandLine: 'node server.cjs'
      alwaysOn: false
      ftpsState: 'Disabled'
      minTlsVersion: minimumTlsVersion
      scmMinTlsVersion: minimumTlsVersion
      appSettings: [for entry in items(settings): {
        name: entry.key
        value: string(entry.value)
      }]
    }
  }
}
resource ftp 'Microsoft.Web/sites/basicPublishingCredentialsPolicies@2024-04-01' = {
  parent: app
  name: 'ftp'
  properties: {
    allow: false
  }
}
resource scm 'Microsoft.Web/sites/basicPublishingCredentialsPolicies@2024-04-01' = {
  parent: app
  name: 'scm'
  properties: {
    allow: false
  }
}
output id string = app.id
output name string = app.name
output url string = 'https://${app.properties.defaultHostName}'
