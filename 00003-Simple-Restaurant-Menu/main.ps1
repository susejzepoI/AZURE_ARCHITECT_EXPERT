#Author:            Jesus Lopez Mesia
#Linkedin:          https://www.linkedin.com/in/susejzepol/
#Created date:      13-08-2026
#Modified date:     22-12-2026

[CmdletBinding()]
param (
    [Parameter(mandatory = $true)]
    [string]$SubscriptionId,
    [Parameter(mandatory = $true)]
    [string]$RestaurantName,
    [string]$EnvironmentTagName    = 'Environment',
    [Parameter(mandatory = $true)]
    [string]$EnvironmentValue
)

$pUserUpn                       = $(az ad signed-in-user show --query userPrincipalName -o tsv)
$pRestaurantName                = $RestaurantName.ToLower()
$pProject                       = '00003'
$pResourceGroupName             = "$($pProject)-$($pRestaurantName)-simple-restaurant-menu-$($EnvironmentValue)"
$pStorageAccountName            = "$($pProject)$($pRestaurantName)sa"
$pBlobStorageContainerName      = "$($RestaurantName)container"
$pWebAppName                    = "$($pProject)-$($RestaurantName)-webapp"
$pAppServicePlanName            = "$($pProject)-$($RestaurantName)-appserviceplan"
$pServicebusNamespaceName       = "$($pProject)-$($RestaurantName)-sbns"
$pLocation                      = 'chilecentral'
$pContainersName                = 'starters,mains,desserts,sides,non-alcoholic-beverages,alcoholic-beverages'
$pUserManagedIdentityName       = "$($pProject)umi"

#JLopez-2026/NOV/27: Throw an error if the EnvironmentValue is not one of the accepted values: 'Dev', 'Development', 'Prod' or 'Production'.

if ($EnvironmentValue.ToUpperInvariant() -notin @('DEV', 'DEVELOPMENT', 'PROD', 'PRODUCTION')) {
    throw "Invalid value for EnvironmentValue. Please specify one of the following: 'Dev', 'Development', 'Prod', or 'Production'."
}

Write-Host "Starting deployment for project: $($pProject)" -BackgroundColor Green
Write-Host "Using subscription: $($SubscriptionId)" -BackgroundColor Green
Write-Host "Resource Group: $($pResourceGroupName)" -BackgroundColor Green
Write-Host "Location: $($pLocation)" -BackgroundColor Green
Write-Host "Storage Account: $($pStorageAccountName)" -BackgroundColor Green
Write-Host "Blob storage container: $($pBlobStorageContainerName)" -BackgroundColor Green
Write-Host "Web App: $($pWebAppName)" -BackgroundColor Green
Write-Host "Service Bus Namespace: $($pServicebusNamespaceName)" -BackgroundColor Green

write-Host "Setting the subscription context to: $($SubscriptionId)" -BackgroundColor Green
az account set --subscription $SubscriptionId

Write-Host "Deploying the resource group: $($pResourceGroupName)" -BackgroundColor Green
az deployment sub create `
    --name 'az-deploy-sub-01-rg' `
    --location $pLocation `
    --template-file '../infra/bicep/01.- resource-group/resource-group.bicep' `
    --parameters pName=$pResourceGroupName pLocation=$pLocation `
    --subscription $SubscriptionId

write-host "Deploying the User Managed Identity $($pUserManagedIdentityName)" -BackgroundColor Green
$umiPrincipalId = (
                    az deployment group create `
                        --name 'az-deploy-group-umi-01' `
                        --template-file '../infra/bicep/08.- User Managed Identity/simple-umi.bicep' `
                        --parameters location=$pLocation umiName=$pUserManagedIdentityName project=$pProject `
                        --resource-group $pResourceGroupName `
                        --query properties.outputs.userAssignedIdentityId.value `
                        --output tsv
                    )
Write-Host "User Managed Identity ID: $($umiPrincipalId)" -BackgroundColor Yellow

write-host "Deploying the account storage account $($pStorageAccountName)" -BackgroundColor Green
$ContainersName = (
    az deployment group create `
        --name 'az-deploy-group-sa-01' `
        --template-file '../infra/bicep/06.- Azure Blob Storage/umi-storage-account-StorageV2-Standard_LRS-Hot.bicep' `
        --parameters storageAccountName=$pStorageAccountName storageAccountLocaltion=$pLocation containerNames=$pContainersName userManagedIdentityId=$umiPrincipalId `
        --resource-group $pResourceGroupName `
        --query properties.outputs.outContainersCreated.value `
        --output tsv
)

if ($EnvironmentValue.ToUpperInvariant() -eq 'DEV' -or $EnvironmentValue.ToUpperInvariant() -eq 'DEVELOPMENT') 
{
    Write-Host "Assigning the 'Storage Blob Data Contributor' role to the current account." -BackgroundColor Green
    $storageAccountId = $(az storage account show --name $pStorageAccountName --resource-group $pResourceGroupName --query id -o tsv)
    az role assignment create `
        --assignee $pUserUpn `
        --role "Storage Blob Data Contributor" `
        --scope $storageAccountId
}
Write-host "Assigning the 'Storage Blob Data Contributor' role to the $($pUserManagedIdentityName)." -BackgroundColor Green
az role assignment create `
    --assignee $umiPrincipalId `
    --role "Storage Blob Data Contributor" `
    --scope $storageAccountId


Write-Host "Deploying the azure web app: $($pWebAppName)" -BackgroundColor Green
az deployment group create `
    --name 'az-deploy-group-web-app-01' `
    --template-file '../infra/bicep/07.- Azure Web App/umi-web-app-linux.bicep' `
    --parameters webAppName=$pWebAppName appServicePlanName=$pAppServicePlanName location=$pLocation userManagedIdentityId=$umiPrincipalId `
    --resource-group $pResourceGroupName

Write-host "Building the web app project and publishing it to the Azure Web App: $($pWebAppName)" -BackgroundColor Green   
$publishDirectory = ".\publish"
$appDeploymentDirectory = ".\app.zip"
cd ".\simple-restaurant-menu-web"
dotnet publish -c Release -o $publishDirectory
Compress-Archive -Path "$publishDirectory\*" -DestinationPath $appDeploymentDirectory -Force

write-host "Deploying the web app to Azure Web App: $($pWebAppName)" -BackgroundColor Green
az webapp deploy `
    --resource-group $pResourceGroupName `
    --name $pWebAppName `
    --src-path "$appDeploymentDirectory" `
    --type zip `
    --restart true
cd ..

Write-Host "Setting the BlobStorage__ServiceUri app setting for the web app: $($pWebAppName)" -BackgroundColor Green
$ContainerUri = $(az storage account show --name $pStorageAccountName --resource-group $pResourceGroupName --query "primaryEndpoints.blob" -o tsv)

az webapp config appsettings set `
    --resource-group $pResourceGroupName `
    --name $pWebAppName `
    --settings "BlobStorage__ServiceUri=$ContainerUri" `
    --output none

Write-Host "The following containers were created in the storage account: $($pStorageAccountName)" -BackgroundColor Yellow
$ContainersName | 
        ForEach-Object {
            Write-Host "Container: [$PSItem]"
            Write-Host "Uploading files into the container: $($PSItem)"
            $menu_option_path = "./images/$($PSItem)"
            Write-Host "Local path: $($menu_option_path)"

            ForEach($image in Get-ChildItem -Path $menu_option_path -name) 
            {
                $full_image_path = $($menu_option_path + "/" + $image)
                Write-Host "Found file: $($image)"
                
                try {
                    Write-Host "Uploading file: $($image) to container: $($PSItem) using login authentication..."
                    az storage blob upload `
                        --account-name $pStorageAccountName `
                        --container-name $PSItem `
                        --name "$($image)" `
                        --file "$($full_image_path)" `
                        --auth-mode login `
                        --overwrite true
                }
                catch {
                    Write-Host "Error uploading file: $($image) to container: $($PSItem). Error details: $_" -BackgroundColor Red
                    Write-Host "Uploading file: $($image) to container: $($PSItem) using default authentication..."
                    az storage blob upload `
                        --account-name $pStorageAccountName `
                        --container-name $PSItem `
                        --name "$($image)" `
                        --file "$($full_image_path)" `
                        --overwrite true
                }

            }

            Write-Host "All files uploaded to container: $($PSItem)" -BackgroundColor Yellow
        }

#JLopez-2026/NOV/27: If $EnvironmentValue is equal to 'Prod' or 'Production', then the storage account 
#                    public access should be disabled. Otherwise, it should be enabled for 'Dev' or 'Test' environments.
if ($EnvironmentValue.ToUpperInvariant() -eq 'PROD' -or $EnvironmentValue.ToUpperInvariant() -eq 'PRODUCTION') {
    Write-Host "Disabling public access to the storage account: $($pStorageAccountName)" -BackgroundColor Green
    az storage account update `
        --name $pStorageAccountName `
        --resource-group $pResourceGroupName `
        --public-network-access Disabled
}

Write-Host "Deployment completed successfully for project: $($pProject)" -BackgroundColor Green
Write-Host "Web App URL: https://$($pWebAppName).azurewebsites.net" -BackgroundColor Green