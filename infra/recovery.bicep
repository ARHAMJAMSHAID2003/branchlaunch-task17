targetScope = 'subscription'

param location string
param releaseVersion string
@allowed(['blue', 'green'])
param sourceEnvironment string

var tags = {
  project: 'Horizon AI'
  environment: 'recovery'
  managedBy: 'Bicep'
  release: releaseVersion
}
var groupName = 'rg-cc17-horizon-ai-recovery-${location}'
var planResourceName = 'asp-horizon-ai-recovery-${location}'

resource group 'Microsoft.Resources/resourceGroups@2024-03-01' = {
  name: groupName
  location: location
  tags: tags
}

module plan 'modules/app-service-plan.bicep' = {
  name: 'recovery-plan'
  scope: group
  params: {
    name: planResourceName
    location: location
    tags: tags
  }
}

module web 'modules/web-app.bicep' = {
  name: 'recovery-web'
  scope: group
  params: {
    name: 'app-horizon-ai-recovery-${uniqueString(subscription().subscriptionId, group.name)}'
    location: location
    tags: tags
    planId: plan.outputs.id
    appName: 'Horizon AI'
    environment: sourceEnvironment
  }
}

output resourceGroup string = group.name
output planName string = planResourceName
output webAppName string = web.outputs.name
output publicUrl string = web.outputs.url
