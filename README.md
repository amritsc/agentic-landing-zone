# agentic-landing-zone

Bicep for the infrastructure an enterprise agent workload runs on: Foundry, AI Search, Storage and
Key Vault behind private endpoints, Entra-only auth with managed identities, an agent content
safety policy with prompt shields, and diagnostics on everything. Parameterized for dev and prod.

[![CI](https://github.com/amritsc/agentic-landing-zone/actions/workflows/ci.yml/badge.svg)](https://github.com/amritsc/agentic-landing-zone/actions/workflows/ci.yml)

## Why this exists

The usual agent demo uses API keys, public endpoints and one resource group with everything open.
That's fine for a prototype, but it's the first thing a security review rejects. The gap between that
demo and "approved for production" is mostly the same handful of decisions every time. This repo makes
them once, explains them, and tests that they stay made.

## What gets deployed

| Resource | Configuration that matters |
| --- | --- |
| **Foundry** (AI Services account + project) | Private only, `disableLocalAuth`, optional Agent Service network injection, model deployments bound to the RAI policy |
| **RAI policy** `agent-baseline` | Base `Microsoft.DefaultV2`; Hate/Sexual/Self-harm/Violence at Medium on prompt and completion; **Jailbreak** and **Indirect Attack** prompt shields blocking; protected material |
| **AI Search** | Private only, Entra only, managed identity, semantic ranker; 3 replicas in prod |
| **Storage** | Private only, no shared keys, no anonymous access, private-link-only copy scope, soft delete |
| **Key Vault** | RBAC, purge protection, private only |
| **Container Apps** | Internal environment in the VNet, the agent app runs as a user-assigned identity, zone redundant in prod |
| **Network** | VNet with three subnets (private endpoints, apps, Foundry agents), an NSG on each, no default outbound access, NAT gateway for app egress |
| **Private DNS** | Zones for Foundry, OpenAI, AI Services, Search, Blob and Key Vault, linked to the VNet |
| **Monitoring** | Log Analytics and App Insights, both Entra-only ingestion; diagnostic settings on every data service |

### Who can do what

| Principal | Role | On |
| --- | --- | --- |
| Agent identity (user-assigned) | Azure AI User, Cognitive Services OpenAI User | Foundry |
| | Search Index Data Reader | Search |
| | Storage Blob Data Reader | Storage |
| | Key Vault Secrets User | Key Vault |
| | Monitoring Metrics Publisher | App Insights |
| Foundry project (system) | Search Index Data Reader, Storage Blob Data Reader | Search, Storage |
| Search (system) | Cognitive Services OpenAI User, Storage Blob Data Reader | Foundry, Storage |

Every data role is a **reader** role. A test fails if anyone grants a contributor role.

## Architecture

```mermaid
flowchart TB
    subgraph RG["Resource group (one per environment)"]
        subgraph VNet["vnet: 10.40.0.0/16"]
            subgraph APPS["snet-apps /23 (delegated: Container Apps)"]
                CA["Agent app<br/>internal ingress<br/>user-assigned identity"]
            end
            subgraph AGENTS["snet-agents /24 (delegated)"]
                INJ["Foundry Agent Service<br/>network injection"]
            end
            subgraph PES["snet-private-endpoints /24"]
                PE1[PE: Foundry]
                PE2[PE: Search]
                PE3[PE: Blob]
                PE4[PE: Key Vault]
            end
        end
        NAT[NAT gateway<br/>static egress IP]
        DNS[(Private DNS zones)]
        F[Foundry account + project<br/>RAI policy: agent-baseline]
        S[AI Search]
        ST[Storage]
        KV[Key Vault]
        LA[Log Analytics + App Insights]
    end

    CA --> PE1 & PE2 & PE3 & PE4
    INJ --> PE2 & PE3
    PE1 --> F
    PE2 --> S
    PE3 --> ST
    PE4 --> KV
    APPS --> NAT --> Internet((Internet))
    VNet -.-> DNS
    F & S & ST & KV & CA -. diagnostics .-> LA
```

## Quickstart

You'll need the Azure CLI with Bicep (`az bicep install`) and, to deploy, Owner or User Access
Administrator on the target resource group, because the template creates role assignments.

**Validate without deploying.** Compiling, linting and running the baseline tests needs no Azure access:

```bash
scripts/build.sh          # lint every file + compile; any warning fails
uv run pytest             # security baseline tests against build/main.json
```

**Preview against a real subscription.** This creates nothing:

```bash
az group create -n rg-agents-dev -l eastus2
az deployment group validate -g rg-agents-dev -f infra/main.bicep -p infra/main.dev.bicepparam
az deployment group what-if  -g rg-agents-dev -f infra/main.bicep -p infra/main.dev.bicepparam
```

**Deploy:**

```bash
az deployment group create -g rg-agents-dev -f infra/main.bicep -p infra/main.dev.bicepparam
```

Add model deployments in the `.bicepparam` file first. They're empty by default because model
names and versions vary by region and change over time:
`az cognitiveservices model list -l <region> -o table`.

**Running a real agent:** set `agentImage` to your image, for example
[mcp-azure-pricing-server](https://github.com/amritsc/mcp-azure-pricing-server)'s Dockerfile, with
`agentPort = 8000`. The app receives endpoints (never keys) as environment variables: `AZURE_AI_ENDPOINT`,
`AZURE_SEARCH_ENDPOINT`, `AZURE_STORAGE_BLOB_ENDPOINT`, `AZURE_KEY_VAULT_URI`, and `AZURE_CLIENT_ID`
for `DefaultAzureCredential`.

## dev vs prod

| Setting | dev | prod |
| --- | --- | --- |
| Search | basic, 1 replica | standard, 3 replicas (read/write SLA) |
| Storage | LRS | ZRS |
| Container Apps | scale to zero, single zone | min 2 replicas, zone redundant |
| Log retention | 30 days | 180 days |
| Address space | 10.40.0.0/16 | 10.41.0.0/16 (both can peer to one hub) |

Everything security-related is identical in both. It isn't a parameter at all.

## Threat model

[docs/THREAT-MODEL.md](docs/THREAT-MODEL.md) covers the assets, trust boundaries, nine threats with the
control and test for each, and an explicit list of what this template **doesn't** defend against:
unfiltered egress, public telemetry ingestion, no WAF in front, platform-managed keys, and indexer
shared private links.

## Tradeoffs

- **The security baseline is hardcoded, not parameterized.** `publicNetworkAccess`, `disableLocalAuth`,
  shared keys and RBAC mode are literals. A parameter would invite someone to flip it for a demo and
  forget. `tests/test_policy.py` fails the build if any of them changes.
- **Tests run on the compiled ARM, not on Bicep source.** Testing the JSON the platform will receive
  catches problems that hide behind expressions and modules. Bicep lint covers style, and the tests
  cover intent.
- **Private DNS zones live in the workload resource group.** That makes the template deployable on its
  own. In hub-and-spoke, swap them for your hub's central zones (see the threat model).
- **NAT gateway, not Azure Firewall.** A firewall belongs in a shared hub, not in every workload. The
  NAT gateway replaces retired default outbound access with an explicit, static egress IP that a hub
  firewall can later take over.
- **Read-only data roles for the agent.** Ingestion (writing indexes and uploading documents) should be a
  separate pipeline identity. The agent that talks to users doesn't need write access, and with
  injection risk it shouldn't have it.
- **Indirect Attack shields on.** For an agent that reads documents and tool output, cross-domain
  prompt injection is the top risk, so the policy blocks it rather than only annotating.
- **No model deployments by default.** A pinned model version would make the template fail as soon as
  that version retires in your region. Explicit parameters fail visibly at review time instead.
- **Deploy-time validation, not a live deployment in CI.** CI lints, compiles and tests the template
  with no Azure credentials. `what-if` against a subscription is the next step, with OIDC to a sandbox.

## License

MIT
