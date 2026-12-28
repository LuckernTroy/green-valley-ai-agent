<#
deploy-logic-app.ps1
Phase 3 of an AI agent build approved in GVAG. Loads the agent's steps from
la-gvclinic-controlmap.json into the empty Logic App (la-gvclinic-controlmap), gives
it the Jira webhook URL from flow I0, and sends its run logs to Log Analytics. Then
reads the Logic App back and passes only if every step is there, the secret is hidden
from run history and the identity is still the one that was approved. Nothing starts
the agent yet; the alert is connected after gate 2.
Run from: Azure Cloud Shell (PowerShell) as the cloud-only @LinkITLLC.com admin
Run after: deploy-agent-access.ps1
Needs:    la-gvclinic-controlmap.json in the same folder
Input:    -TicketKey GVAG-x  (asked for if left out), then the webhook URL from flow I0
Evidence: $HOME/GV-Evidence/<ticket>-phase3-<date>.txt  (never holds the URL)
Rerun:    safe, but it replaces any step changed by hand in the designer. Press
Enter at the URL prompt to keep the stored one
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
$AgentName        = "la-gvclinic-controlmap"
$DefinitionFile   = Join-Path $PSScriptRoot "la-gvclinic-controlmap.json"
$JiraHost         = "api-private.atlassian.com"
$WorkspaceName    = "law-gvclinic-monitoring"
$DiagnosticName   = "diag-la-to-law"
$HiddenSteps      = "Get_Jira_Token", "Send_to_Jira", "Send_to_Jira_Fallback"

if (-not (Test-Path $DefinitionFile))
{
    Write-Output "STOP     la-gvclinic-controlmap.json isn't here. Upload it next to this script, then run it again."
    return
}

# NOTE -- asked for before the transcript starts, so it can't end up in the evidence
do
{
    $url = "$(Read-Host "Jira webhook URL from flow I0 (Enter keeps the stored one)" -MaskInput)".Trim()
    $badUrl = $url -and (([uri]$url).Host -ne $JiraHost)
    if ($badUrl)
    {
        Write-Output "That isn't the webhook URL. Copy it from https:// onward."
    }
}
while ($badUrl)

function Confirm-Az($Action)
{
    if ($LASTEXITCODE -ne 0)
    {
        throw "$Action failed. Fix the error above, then run the script again."
    }
    Write-Output "DONE     $Action"
}

function Get-Step($Actions)
{
    foreach ($step in $Actions.PSObject.Properties)
    {
        [pscustomobject]@{
            Name   = $step.Name
            Hidden = $step.Value.runtimeConfiguration.secureData.properties -contains 'inputs'
        }
        if ($step.Value.actions)
        {
            Get-Step $step.Value.actions
        }
        if ($step.Value.else.actions)
        {
            Get-Step $step.Value.else.actions
        }
    }
}

New-Item -ItemType Directory -Path "$HOME/GV-Evidence" -Force | Out-Null
Start-Transcript -Path "$HOME/GV-Evidence/$TicketKey-phase3-$(Get-Date -Format yyyyMMdd-HHmm).txt" | Out-Null

try
{
    Write-Output "STARTED  $((Get-Date).ToUniversalTime().ToString('u'))"
    az account set --subscription $SubscriptionName
    Confirm-Az "Subscription set to $SubscriptionName"

    $subscriptionId = az account show --query id -o tsv
    $agentId = "/subscriptions/${subscriptionId}/resourceGroups/${ResourceGroup}/providers/Microsoft.Logic/workflows/${AgentName}"
    $uri     = "https://management.azure.com${agentId}?api-version=2019-05-01"

    $before = az rest --method get --uri $uri -o json | ConvertFrom-Json
    Confirm-Az "Lookup of $AgentName"
    if ($before.tags.Ticket -ne $TicketKey)
    {
        throw "$AgentName belongs to $($before.tags.Ticket), not $TicketKey. Check the ticket number."
    }

    if (-not $url)
    {
        $url = $before.properties.parameters.JiraWebhookUrl.value
    }
    if (-not $url)
    {
        throw "No webhook URL is stored yet. Run the script again and enter it."
    }

    $definition = Get-Content $DefinitionFile -Raw | ConvertFrom-Json
    $body = @{
        location   = $before.location
        tags       = $before.tags
        identity   = @{ type = "SystemAssigned" }
        properties = @{
            state      = "Enabled"
            definition = $definition
            parameters = @{ JiraWebhookUrl = @{ value = $url } }
        }
    }
    $bodyFile = New-TemporaryFile
    $body | ConvertTo-Json -Depth 50 | Set-Content $bodyFile
    az rest --method put --uri $uri --body "@$bodyFile" -o none
    Confirm-Az "Steps loaded into $AgentName"

    $workspaceId = az resource list --name $WorkspaceName --resource-type "Microsoft.OperationalInsights/workspaces" --query "[0].id" -o tsv
    if (-not $workspaceId)
    {
        throw "Workspace $WorkspaceName not found in $SubscriptionName."
    }
    $logs = '[{"category":"WorkflowRuntime","enabled":true}]'
    az monitor diagnostic-settings create --name $DiagnosticName --resource $agentId --workspace $workspaceId --logs $logs -o none
    Confirm-Az "Run logs sent to $WorkspaceName"

    $after = az rest --method get --uri $uri -o json | ConvertFrom-Json
    Confirm-Az "Read back $AgentName"

    $wanted = @(Get-Step $definition.actions)
    $actual = @(Get-Step $after.properties.definition.actions)
    $checks = [ordered]@{
        "Enabled"                       = $after.properties.state -eq "Enabled"
        "All $($wanted.Count) steps loaded" = $actual.Count -gt 0 -and -not (Compare-Object $wanted.Name $actual.Name)
        "Secret hidden in run history"  = @($actual | Where-Object { $_.Hidden -and $_.Name -in $HiddenSteps }).Count -eq $HiddenSteps.Count
        "Webhook URL points to Jira"    = ([uri]"$($after.properties.parameters.JiraWebhookUrl.value)").Host -eq $JiraHost
        "Same identity as approved"     = $after.identity.principalId -and $after.identity.principalId -eq $before.identity.principalId
    }
    $checks.GetEnumerator() | Select-Object @{ n = 'Check'; e = { $_.Key } }, @{ n = 'Result'; e = { if ($_.Value) { 'OK' } else { 'FAIL' } } } | Format-Table -AutoSize | Out-String -Width 120 | Write-Output

    if (@($checks.Values | Where-Object { -not $_ }).Count -eq 0)
    {
        Write-Output "PASS     $TicketKey  $AgentName is built and waiting; no alert is connected to it"
    }
    else
    {
        Write-Output "FAIL     $TicketKey  see the check marked FAIL above"
    }
}
catch
{
    Write-Output "STOP     $($_.Exception.Message)"
}
finally
{
    Remove-Variable url, body, before, after -ErrorAction SilentlyContinue
    if ($bodyFile)
    {
        Remove-Item $bodyFile -ErrorAction SilentlyContinue
    }
    Write-Output "ENDED    $((Get-Date).ToUniversalTime().ToString('u'))"
    Stop-Transcript | Out-Null
}