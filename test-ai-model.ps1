<#
test-ai-model.ps1
Finishes Phase 1 of an AI agent build approved in GVAG. Sends the AI resource's
audit and request logs to law-gvclinic-monitoring, gives the signed-in admin the
role needed to call the model, then calls it once with an Entra ID token and no
API key. Ends with PASS when the model answers.
    Run from: Azure Cloud Shell (PowerShell) as the cloud-only @LinkITLLC.com admin
    Run after: deploy-ai-model.ps1
    Input:    -TicketKey GVAG-x  (asked for if left out)
    Evidence: $HOME/GV-Evidence/<ticket>-phase1-test-<date>.txt
    Rerun:    safe; the logging and the role are kept if they already exist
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
$AccountName      = "aoai-gvclinic-agent"
$DeploymentName   = "gvc-controlmap"
$WorkspaceName    = "law-gvclinic-monitoring"
$DiagnosticName   = "diag-aoai-to-law"
$RoleName         = "Cognitive Services OpenAI User"
$MaxTries         = 20

function Confirm-Az($Action)
{
    if ($LASTEXITCODE -ne 0)
    {
        throw "$Action failed. Fix the error above, then run the script again."
    }
    Write-Output "DONE     $Action"
}

New-Item -ItemType Directory -Path "$HOME/GV-Evidence" -Force | Out-Null
Start-Transcript -Path "$HOME/GV-Evidence/$TicketKey-phase1-test-$(Get-Date -Format yyyyMMdd-HHmm).txt" | Out-Null

try
{
    Write-Output "STARTED  $((Get-Date).ToUniversalTime().ToString('u'))"
    az account set --subscription $SubscriptionName
    Confirm-Az "Subscription set to $SubscriptionName"

    $account = az cognitiveservices account show --name $AccountName --resource-group $ResourceGroup -o json | ConvertFrom-Json
    Confirm-Az "Lookup of $AccountName"
    if ($account.tags.Ticket -ne $TicketKey)
    {
        throw "$AccountName belongs to $($account.tags.Ticket), not $TicketKey. Check the ticket number."
    }

    $workspaceId = az resource list --name $WorkspaceName --resource-type "Microsoft.OperationalInsights/workspaces" --query "[0].id" -o tsv
    if (-not $workspaceId)
    {
        throw "Workspace $WorkspaceName not found in $SubscriptionName."
    }
    $logs = '[{"category":"Audit","enabled":true},{"category":"RequestResponse","enabled":true}]'
    az monitor diagnostic-settings create --name $DiagnosticName --resource $account.id --workspace $workspaceId --logs $logs -o none
    Confirm-Az "Audit and RequestResponse logs sent to $WorkspaceName"

    $adminId = az ad signed-in-user show --query id -o tsv
    az role assignment create --assignee-object-id $adminId --assignee-principal-type User --role $RoleName --scope $account.id -o none
    Confirm-Az "Role for the signed-in admin: $RoleName"

    $token   = az account get-access-token --resource "https://cognitiveservices.azure.com" --query accessToken -o tsv
    $request = @{
        Method      = "Post"
        Uri         = "https://$AccountName.openai.azure.com/openai/v1/chat/completions"
        Headers     = @{ Authorization = "Bearer $token" }
        ContentType = "application/json"
        Body        = @{
            model                 = $DeploymentName
            max_completion_tokens = 1000
            messages              = @(@{ role = "user"; content = "Reply with the single word OK." })
        } | ConvertTo-Json -Depth 5
        ErrorAction = "Stop"
    }

    # NOTE -- a new role takes a few minutes to work; until then the call returns 401 or 403
    $answer = $null
    for ($try = 1; $try -le $MaxTries -and -not $answer; $try++)
    {
        try
        {
            $answer = (Invoke-RestMethod @request).choices[0].message.content
        }
        catch
        {
            $code = [int]$_.Exception.Response.StatusCode
            if ($code -notin 401, 403)
            {
                throw
            }
            Write-Output "WAITING  the role isn't active yet ($code), trying again in 30 seconds ($try of $MaxTries)"
            Start-Sleep -Seconds 30
        }
    }

    if ($answer -match 'OK')
    {
        Write-Output "PASS     $TicketKey  $DeploymentName answered '$($answer.Trim())' with an Entra ID token and no API key"
    }
    else
    {
        Write-Output "FAIL     $TicketKey  no usable answer from $DeploymentName. Answer: '$answer'"
    }
}
catch
{
    Write-Output "STOP     $($_.Exception.Message) $($_.ErrorDetails.Message)"
}
finally
{
    Remove-Variable token, request -ErrorAction SilentlyContinue
    Write-Output "ENDED    $((Get-Date).ToUniversalTime().ToString('u'))"
    Stop-Transcript | Out-Null
}