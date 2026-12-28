<#
deploy-agent-access.ps1
Phase 2 of an AI agent build approved in GVAG. Creates the key vault
(kv-gvclinic-agent), stores the Jira webhook secret in it, creates the empty Logic
App (la-gvclinic-controlmap) with its own managed identity, and gives that identity
the two permissions on the request and nothing else: call the model, and read that
one secret. Ends with PASS only if the identity holds exactly those two.
Run from: Azure Cloud Shell (PowerShell) as the cloud-only @LinkITLLC.com admin
Run after: deploy-ai-model.ps1 and test-ai-model.ps1
Input:    -TicketKey GVAG-x  (asked for if left out), then the secret from flow I0
Evidence: $HOME/GV-Evidence/<ticket>-phase2-<date>.txt  (never holds the secret)
Rerun:    safe; anything that already exists is kept. Press Enter at the secret
prompt to keep the stored one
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
$VaultName        = "kv-gvclinic-agent"
$SecretName       = "jira-webhook-token"
$AgentName        = "la-gvclinic-controlmap"
$ModelRole        = "Cognitive Services OpenAI User"
$SecretRole       = "Key Vault Secrets User"
$MaxTries         = 20

# NOTE -- asked for before the transcript starts, so it can't end up in the evidence
do
{
    $secret = Read-Host "Jira webhook secret from flow I0 (Enter keeps the stored one)" -MaskInput
    $badSecret = $secret -and ($secret -like 'http*' -or $secret.Length -lt 10)
    if ($badSecret)
    {
        Write-Output "That isn't the secret. Copy the secret, not the URL."
    }
}
while ($badSecret)

function Confirm-Az($Action)
{
    if ($LASTEXITCODE -ne 0)
    {
        throw "$Action failed. Fix the error above, then run the script again."
    }
    Write-Output "DONE     $Action"
}

function Confirm-Owner($Name, $Owner)
{
    if ($Owner -and $Owner -ne $TicketKey)
    {
        throw "$Name already belongs to $Owner, not $TicketKey. Check the ticket number."
    }
}

New-Item -ItemType Directory -Path "$HOME/GV-Evidence" -Force | Out-Null
Start-Transcript -Path "$HOME/GV-Evidence/$TicketKey-phase2-$(Get-Date -Format yyyyMMdd-HHmm).txt" | Out-Null

try
{
    Write-Output "STARTED  $((Get-Date).ToUniversalTime().ToString('u'))"
    az account set --subscription $SubscriptionName
    Confirm-Az "Subscription set to $SubscriptionName"

    $account = az cognitiveservices account show --name $AccountName --resource-group $ResourceGroup -o json | ConvertFrom-Json
    Confirm-Az "Lookup of $AccountName"
    Confirm-Owner $AccountName $account.tags.Ticket

    foreach ($provider in "Microsoft.KeyVault", "Microsoft.Logic")
    {
        az provider register --namespace $provider --wait -o none
        Confirm-Az "Provider $provider registered"
    }

    $vault = az keyvault list --resource-group $ResourceGroup --query "[?name=='$VaultName'] | [0]" -o json | ConvertFrom-Json
    if ($vault)
    {
        Confirm-Owner $VaultName $vault.tags.Ticket
    }
    else
    {
        az keyvault create --name $VaultName --resource-group $ResourceGroup --location $Location `
            --enable-rbac-authorization true --tags Ticket=$TicketKey ManagedBy=PowerShell -o none
    }
    Confirm-Az "Key vault $VaultName"
    $vaultId = az keyvault show --name $VaultName --resource-group $ResourceGroup --query id -o tsv

    $adminId = az ad signed-in-user show --query id -o tsv
    az role assignment create --assignee-object-id $adminId --assignee-principal-type User `
        --role "Key Vault Secrets Officer" --scope $vaultId -o none
    Confirm-Az "Role for the signed-in admin: Key Vault Secrets Officer"

    # NOTE -- a new role takes a few minutes to work; until then the vault answers Forbidden
    $stored = $false
    for ($try = 1; $try -le $MaxTries -and -not $stored; $try++)
    {
        if ($secret)
        {
            $reply = az keyvault secret set --vault-name $VaultName --name $SecretName --value $secret -o none 2>&1
        }
        else
        {
            $reply = az keyvault secret show --vault-name $VaultName --name $SecretName --query name -o tsv 2>&1
        }
        if ($LASTEXITCODE -eq 0)
        {
            $stored = $true
        }
        elseif ("$reply" -match 'SecretNotFound')
        {
            throw "No secret is stored yet. Run the script again and enter it."
        }
        elseif ("$reply" -match 'Forbidden')
        {
            Write-Output "WAITING  the role isn't active yet, trying again in 30 seconds ($try of $MaxTries)"
            Start-Sleep -Seconds 30
        }
        else
        {
            throw "Storing the secret failed: $reply"
        }
    }
    if (-not $stored)
    {
        throw "The vault still refuses access. Wait a few minutes and run the script again."
    }
    Write-Output "DONE     Secret $SecretName is in $VaultName"

    $agent = az resource list --resource-group $ResourceGroup --name $AgentName --resource-type "Microsoft.Logic/workflows" --query "[0]" -o json | ConvertFrom-Json
    if ($agent)
    {
        Confirm-Owner $AgentName $agent.tags.Ticket
    }
    else
    {
        $body = @{
            location   = $Location
            tags       = @{ Ticket = $TicketKey; ManagedBy = "PowerShell" }
            identity   = @{ type = "SystemAssigned" }
            properties = @{
                state      = "Enabled"
                definition = @{
                    '$schema'      = "https://schema.management.azure.com/providers/Microsoft.Logic/schemas/2016-06-01/workflowdefinition.json#"
                    contentVersion = "1.0.0.0"
                    parameters     = @{}
                    triggers       = @{}
                    actions        = @{}
                    outputs        = @{}
                }
            }
        }
        $bodyFile = New-TemporaryFile
        $body | ConvertTo-Json -Depth 10 | Set-Content $bodyFile
        $subscriptionId = az account show --query id -o tsv
        $uri = "https://management.azure.com/subscriptions/${subscriptionId}/resourceGroups/${ResourceGroup}/providers/Microsoft.Logic/workflows/${AgentName}?api-version=2019-05-01"
        az rest --method put --uri $uri --body "@$bodyFile" -o none
    }
    Confirm-Az "Logic App $AgentName, empty, with its own identity"

    $agentId = az resource show --resource-group $ResourceGroup --name $AgentName --resource-type "Microsoft.Logic/workflows" --query identity.principalId -o tsv
    if (-not $agentId)
    {
        throw "$AgentName has no managed identity. Turn it on under Settings -> Identity, then run the script again."
    }

    $approved = @(
        [pscustomobject]@{ Role = $ModelRole;  Scope = $account.id }
        [pscustomobject]@{ Role = $SecretRole; Scope = "$vaultId/secrets/$SecretName" }
    )
    foreach ($item in $approved)
    {
        az role assignment create --assignee-object-id $agentId --assignee-principal-type ServicePrincipal `
            --role $item.Role --scope $item.Scope -o none
        Confirm-Az "Role for the agent: $($item.Role) on $(Split-Path $item.Scope -Leaf)"
    }

    for ($try = 1; $try -le 4; $try++)
    {
        $actual = @(az role assignment list --assignee-object-id $agentId --all --query "[].{Role:roleDefinitionName, Scope:scope}" -o json | ConvertFrom-Json)
        if ($actual.Count -ge $approved.Count)
        {
            break
        }
        Start-Sleep -Seconds 15
    }
    $actual | Select-Object Role, @{ n = 'On'; e = { Split-Path $_.Scope -Leaf } } | Format-Table -AutoSize | Out-String | Write-Output

    $difference = Compare-Object -ReferenceObject $approved -DifferenceObject $actual -Property Role, Scope
    if ($actual.Count -eq $approved.Count -and -not $difference)
    {
        Write-Output "PASS     $TicketKey  $AgentName holds exactly the two approved permissions"
    }
    else
    {
        Write-Output "FAIL     $TicketKey  the permissions above don't match the request"
    }
}
catch
{
    Write-Output "STOP     $($_.Exception.Message)"
}
finally
{
    Remove-Variable secret -ErrorAction SilentlyContinue
    if ($bodyFile)
    {
        Remove-Item $bodyFile -ErrorAction SilentlyContinue
    }
    Write-Output "ENDED    $((Get-Date).ToUniversalTime().ToString('u'))"
    Stop-Transcript | Out-Null
}