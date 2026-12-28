<#
deploy-ai-model.ps1
Phase 1 of an AI agent build approved in GVAG. Creates the Azure AI resource
(aoai-gvclinic-agent), the project for the compliance assistant and the model the
control-mapping agent calls, then turns off API keys so only Entra ID identities
can use it. The ticket key is tagged on the resource and used in the transcript
name, so Azure points back to the approval in Jira. Stops if the resource already
belongs to a different ticket.
Run from: Azure Cloud Shell (PowerShell) as the cloud-only @LinkITLLC.com admin
Input:    -TicketKey GVAG-x  (the request in Provision; asked for if left out)
Evidence: $HOME/GV-Evidence/<ticket>-phase1-<date>.txt
Rerun:    safe; anything that already exists is kept
#>
param
(
    [string] $TicketKey
)
while ($TicketKey -notmatch '^GVAG-\d+$')
{
    $TicketKey = Read-Host "Ticket number (GVAG-x)"
}

$TicketKey        = $TicketKey.ToUpper()
$SubscriptionName = "GreenValleyClinic_Test"
$ResourceGroup    = "RG-GreenValley-Network"
$Location         = "eastus"
$AccountName      = "aoai-gvclinic-agent"
$ProjectName      = "gvc-assistant"
$DeploymentName   = "gvc-controlmap"
$ModelName        = "gpt-5.4-mini"
$ModelVersion     = "2026-03-17"
$SkuName          = "DataZoneStandard"
$Capacity         = 10

function Confirm-Az($Action)
{
    if ($LASTEXITCODE -ne 0)
    {
        throw "$Action failed. Fix the error above, then run the script again."
    }
    Write-Output "DONE     $Action"
}

New-Item -ItemType Directory -Path "$HOME/GV-Evidence" -Force | Out-Null
Start-Transcript -Path "$HOME/GV-Evidence/$TicketKey-phase1-$(Get-Date -Format yyyyMMdd-HHmm).txt" | Out-Null

try
{
    Write-Output "STARTED  $((Get-Date).ToUniversalTime().ToString('u'))"
    az account set --subscription $SubscriptionName
    Confirm-Az "Subscription set to $SubscriptionName"

    $existing = az cognitiveservices account list --resource-group $ResourceGroup --query "[?name=='$AccountName'].name" -o tsv
    if ($existing)
    {
        $owner = az cognitiveservices account show --name $AccountName --resource-group $ResourceGroup --query tags.Ticket -o tsv
        if ($owner -and $owner -ne $TicketKey)
        {
            throw "$AccountName already belongs to $owner, not $TicketKey. Check the ticket number."
        }
    }
    else
    {
        # NOTE -- project management can't be added later, so it is set here
        az cognitiveservices account create --name $AccountName --resource-group $ResourceGroup --location $Location `
            --kind AIServices --sku S0 --custom-domain $AccountName --allow-project-management --yes -o none
    }
    Confirm-Az "AI resource $AccountName"

    az cognitiveservices account project create --name $AccountName --resource-group $ResourceGroup `
        --project-name $ProjectName --location $Location -o none
    Confirm-Az "Project $ProjectName"

    az cognitiveservices account deployment create --name $AccountName --resource-group $ResourceGroup `
        --deployment-name $DeploymentName --model-name $ModelName --model-version $ModelVersion --model-format OpenAI `
        --sku-name $SkuName --sku-capacity $Capacity -o none
    Confirm-Az "Model deployment $DeploymentName"

    $accountId = az cognitiveservices account show --name $AccountName --resource-group $ResourceGroup --query id -o tsv
    az resource update --ids $accountId --set properties.disableLocalAuth=true -o none
    Confirm-Az "API keys turned off"

    az tag update --resource-id $accountId --operation Merge --tags Ticket=$TicketKey ManagedBy=PowerShell -o none
    Confirm-Az "Resource tagged with $TicketKey"

    $account    = az cognitiveservices account show --name $AccountName --resource-group $ResourceGroup -o json | ConvertFrom-Json
    $deployment = az cognitiveservices account deployment show --name $AccountName --resource-group $ResourceGroup `
        --deployment-name $DeploymentName -o json | ConvertFrom-Json

    $result = [pscustomobject]@{
        Ticket       = $account.tags.Ticket
        Kind         = $account.kind
        ProjectsOn   = $account.properties.allowProjectManagement
        KeysOff      = $account.properties.disableLocalAuth
        Deployment   = $deployment.name
        Model        = $deployment.properties.model.name
        ModelVersion = $deployment.properties.model.version
        Sku          = $deployment.sku.name
        Capacity     = $deployment.sku.capacity
    }
    $result | Format-List | Out-String | Write-Output

    $pass = $result.Ticket -eq $TicketKey -and $result.Kind -eq "AIServices" -and $result.ProjectsOn -eq $true -and $result.KeysOff -eq $true -and
            $result.Model -eq $ModelName -and $result.ModelVersion -eq $ModelVersion -and
            $result.Sku -eq $SkuName -and $result.Capacity -eq $Capacity
    if ($pass)
    {
        Write-Output "PASS     $TicketKey  Phase 1 is built as approved"
    }
    else
    {
        Write-Output "FAIL     $TicketKey  a value above doesn't match the settings at the top of the script"
    }
}
catch
{
    Write-Output "STOP     $($_.Exception.Message)"
}
finally
{
    Write-Output "ENDED    $((Get-Date).ToUniversalTime().ToString('u'))"
    Stop-Transcript | Out-Null
}