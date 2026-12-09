targetScope = 'subscription'

@minLength(2)
@maxLength(20)
param appName string
@allowed(['dev', 'staging', 'prod'])
param environment string
param location string
@allowed(['rg-cc17-branchlaunch-dev', 'rg-cc17-branchlaunch-staging', 'rg-cc17-branchlaunch-prod'])
param resourceGroupName string
param businessName string
param branchName string
param owner string
param costCenter string
param businessUnit string
param campaignTitle string
param campaignAnnouncement string
param releaseLabel string
param appVersion string
@description('Stable naming salt. Change only if Azure cannot release the previous DNS name after deletion.')
@maxLength(16)
param nameInstance string = 'primary'
@description('Approved existing private Blob container HTTPS URL. Empty disables Azure inquiry storage.')
param inquiryBlobUrl string = ''
@description('Comma-separated catalog IDs. Empty enables the full branch assortment.')
param availableProducts string = ''
@allowed(['1.2','1.3'])
param minimumTlsVersion string = '1.2'

var suffix = uniqueString(subscription().subscriptionId, resourceGroupName, appName, nameInstance)
var tags = {
  project: 'BranchLaunch'
  environment: environment
  owner: owner
  costCenter: costCenter
  managedBy: 'Bicep'
  businessUnit: businessUnit
  release: releaseLabel
}

resource group 'Microsoft.Resources/resourceGroups@2024-03-01' = {
  name: resourceGroupName
  location: location
  tags: tags
}
module plan 'modules/app-service-plan.bicep' = {
  name: 'plan-${uniqueString(deployment().name)}'
  scope: group
  params: {
    name: 'asp-${appName}-${environment}'
    location: location
    tags: tags
  }
}
module web 'modules/web-app.bicep' = {
  name: 'web-${uniqueString(deployment().name)}'
  scope: group
  params: {
    name: 'app-${appName}-${environment}-${suffix}'
    location: location
    tags: tags
    planId: plan.outputs.id
    minimumTlsVersion: minimumTlsVersion
    settings: {
      BUSINESS_NAME: businessName
      BRANCH_NAME: branchName
      CAMPAIGN_TITLE: campaignTitle
      CAMPAIGN_ANNOUNCEMENT: campaignAnnouncement
      APP_VERSION: appVersion
      APP_ENV: environment
      INQUIRY_BLOB_URL: inquiryBlobUrl
      AVAILABLE_PRODUCTS: availableProducts
      NODE_ENV: 'production'
      SCM_DO_BUILD_DURING_DEPLOYMENT: 'false'
    }
  }
}

output resourceGroup string = group.name
output groupId string = group.id
output planName string = plan.outputs.name
output planId string = plan.outputs.id
output appNameOut string = web.outputs.name
output appId string = web.outputs.id
output publicUrl string = web.outputs.url
output resourceLocation string = location
output deploymentEnvironment string = environment
