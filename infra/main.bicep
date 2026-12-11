targetScope = 'subscription'

@allowed(['blue', 'green'])
param environment string

param location string
param releaseVersion string = 'v1'
param regionalRecovery bool = false

var appName = 'Horizon AI'
var appSlug = 'horizon-ai'
var groupBaseName = 'rg-cc17-${appSlug}-${environment}'
var groupName = regionalRecovery ? '${groupBaseName}-${location}' : groupBaseName
var planResourceName = 'asp-${appSlug}-${environment}'
var webAppPrefix = 'app-${appSlug}-${environment}'
var tags = {
  project: appName
  environment: environment
  managedBy: 'Bicep'
  release: releaseVersion
  demoStatus: 'verified'
}

resource group 'Microsoft.Resources/resourceGroups@2024-03-01' = {
  name: groupName
  location: location
  tags: tags
}

module plan 'modules/app-service-plan.bicep' = {
  name: 'plan-${uniqueString(deployment().name)}'
  scope: group
  params: {
    name: planResourceName
    location: location
    tags: tags
  }
}

module web 'modules/web-app.bicep' = {
  name: 'web-${uniqueString(deployment().name)}'
  scope: group
  params: {
    name: '${webAppPrefix}-${uniqueString(subscription().subscriptionId, groupName)}'
    location: location
    tags: tags
    planId: plan.outputs.id
    appName: appName
    environment: environment
  }
}

output resourceGroup string = group.name
output planName string = planResourceName
output webAppName string = web.outputs.name
output publicUrl string = web.outputs.url
