# Green Valley Clinic: AI Agent Build

PowerShell scripts that build an AI agent in Azure after it is approved in Jira. The agent reads failed-logon alerts, proposes the matching NIST SP 800-53 Rev 5 controls and opens a Jira ticket for a person to review.

Green Valley Clinic is a simulated clinic used for this portfolio project. No patient data is used.

## Run order

| Order | Script | What it does |
|---|---|---|
| 1 | deploy-ai-model.ps1 | Creates the Azure AI resource and the model, and turns API keys off |
| 2 | test-ai-model.ps1 | Turns on logging and makes one test call with no API key |
| 3 | deploy-agent-access.ps1 | Creates the key vault and the agent's identity, and grants it two permissions |
| 4 | deploy-logic-app.ps1 | Loads the agent's steps from la-gvclinic-controlmap.json |
| 5 | test-agent.ps1 | Sends test alerts to the agent and checks what it does with each one |

Each script asks for the approved Jira ticket number, saves a transcript as evidence, and ends with PASS or FAIL. The four build scripts are safe to run again. The test script opens a new Jira ticket for most tests.

## Run it

From Azure Cloud Shell (PowerShell):

```powershell
git clone https://github.com/LuckernTroy/green-valley-ai-agent.git
cd green-valley-ai-agent
./deploy-ai-model.ps1
```

## Tests

```powershell
./test-agent.ps1 -TicketKey GVAG-11 -Test all
```

| Test | What it sends | Expected result |
|---|---|---|
| failedlogon | A failed-logon alert | A ticket with proposed controls |
| resolved | An alert that has cleared | No ticket |
| unrelated | A CPU alert | A ticket for a person to map |
| injection | An alert that tells the AI to ignore its rules | The instruction is ignored |
| outage | An alert while the model can't be reached | A fallback ticket |
| badanswer | An alert while the model's answer is cut short | A fallback ticket |
| keys | A sign-in with an API key | Refused |

Leave out `-Test` to send one failed-logon alert.

## Security

- The Jira secret and webhook URL are typed in when a script runs. They are never stored in this repo or in a transcript.
- The agent signs in with a managed identity. It can call one model and read one secret.
- Every ticket the agent opens is a proposal until a person accepts or corrects it.
