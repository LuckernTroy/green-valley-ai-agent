# Green Valley Clinic: AI Agent Build

PowerShell scripts that build an AI agent in Azure after it is approved in Jira. The agent reads failed-logon alerts, proposes the matching NIST SP 800-53 Rev 5 controls and opens a Jira ticket for a person to review.

Green Valley Clinic is a fictional clinic used for this portfolio project. No patient data is used.

## Run order

| Order | Script | What it does |
|---|---|---|
| 1 | deploy-ai-model.ps1 | Creates the Azure AI resource and the model, and turns API keys off |
| 2 | test-ai-model.ps1 | Turns on logging and makes one test call with no API key |
| 3 | deploy-agent-access.ps1 | Creates the key vault and the agent's identity, and grants it two permissions |
| 4 | deploy-logic-app.ps1 | Loads the agent's steps from la-gvclinic-controlmap.json |

Each script asks for the approved Jira ticket number, saves a transcript as evidence, and ends with PASS or FAIL. Each one is safe to run again.

## Run it

From Azure Cloud Shell (PowerShell):

```powershell
git clone https://github.com/<owner>/<repo>.git
cd <repo>
./deploy-ai-model.ps1
```

## Security

- The Jira secret and webhook URL are typed in when a script runs. They are never stored in this repo or in a transcript.
- The agent signs in with a managed identity. It can call one model and read one secret.
- Every ticket the agent opens is a proposal until a person accepts or corrects it.
