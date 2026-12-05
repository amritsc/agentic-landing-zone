# Threat model

This covers what this landing zone defends against, how, and what it deliberately leaves to you. It
describes the infrastructure, not your agent's code. The format is lightweight STRIDE: assets, trust
boundaries, then threats.

## Assets

| Asset | Where it lives | Why it matters |
| --- | --- | --- |
| Grounding documents | Storage `documents` container, Search indexes | Often internal or sensitive, and the agent quotes them back to users |
| Model access | Foundry account and deployments | Spend, and the ability to generate content under your name |
| Third-party secrets | Key Vault | API keys for systems the agent calls |
| Conversation and tool telemetry | Log Analytics, Application Insights | Contains prompts and responses, so it's as sensitive as the documents |
| The agent's identity | User-assigned managed identity | Whatever it can do, a compromised agent can do |

## Trust boundaries

```mermaid
flowchart LR
    subgraph Internet
        U[Users / callers]
        X[Attacker]
    end
    subgraph Azure["Azure (control plane: ARM, Entra ID)"]
        subgraph VNet["Workload VNet (no inbound from internet)"]
            CA[Agent app<br/>internal Container Apps]
            AG[Foundry agent<br/>network injection]
            PE[Private endpoints]
        end
        F[Foundry account]
        S[AI Search]
        ST[Storage]
        KV[Key Vault]
        M[Azure Monitor]
    end
    U -. "your gateway (not included)" .-> CA
    CA --> PE
    AG --> PE
    PE --> F & S & ST & KV
    CA -- "Entra token, public endpoint" --> M
    CA -- "egress via NAT gateway" --> Internet
    X -. "blocked: public access disabled" .-> F & S & ST & KV
```

1. **Internet → workload.** Nothing in the template accepts inbound internet traffic. The app
   environment is internal-only, and every data service has `publicNetworkAccess: Disabled`.
2. **Workload → data services.** This boundary is crossed only through private endpoints, and only
   with Entra tokens.
3. **Workload → internet.** Egress goes through one NAT gateway with a static IP. It is **not filtered**
   (see below).
4. **Operators → control plane.** ARM and Entra ID. Whoever can write role assignments in this resource
   group controls everything above.

## Threats and mitigations

| # | Threat (STRIDE) | Mitigation in this template | Verified by |
| --- | --- | --- | --- |
| T1 | **Information disclosure:** data services reached from the internet with a stolen credential | `publicNetworkAccess: Disabled` and `networkAcls.defaultAction: Deny` on Foundry, Search, Storage and Key Vault; private DNS zones so names resolve to private IPs inside the VNet | `test_data_plane_is_private` |
| T2 | **Spoofing:** a leaked API key, account key or SAS used to read data or call models | Local auth disabled everywhere: `disableLocalAuth` on Foundry and Search, `allowSharedKeyAccess: false` on Storage, RBAC-only Key Vault, Entra-only ingestion on Log Analytics and App Insights. There are no keys to leak. | `test_local_auth_is_disabled`, `test_no_key_or_secret_retrieval_anywhere` |
| T3 | **Elevation of privilege:** a compromised agent (prompt injection, RCE in a tool) uses its identity to change or exfiltrate data | The agent identity gets **read-only** data roles: Search Index Data Reader, Storage Blob Data Reader, Key Vault Secrets User, plus model invoke rights. It can't write indexes, delete blobs or manage secrets. | `test_workload_identity_has_only_read_roles_on_data` |
| T4 | **Tampering:** indirect prompt injection planted in a retrieved document or tool output steers the agent | The RAI policy enables the **Indirect Attack** and **Jailbreak** prompt shields, blocking, on top of `Microsoft.DefaultV2`. The read-only roles (T3) cap what a steered agent can do. | `test_agent_content_safety_includes_prompt_shields` |
| T5 | **Harmful output** under the organization's name | Harm categories filter at Medium on both prompt and completion, and protected-material text detection is blocking | same |
| T6 | **Repudiation:** no record of who called what | Diagnostic settings send all log categories and metrics to Log Analytics for Foundry, Search, Blob, Key Vault and the app environment. Entra auth means every call has a principal. | `test_every_data_service_sends_diagnostics` |
| T7 | **Information disclosure:** lateral movement inside the VNet | Each subnet has its own NSG with explicit deny-internet-inbound. Private endpoint network policies are enabled, so NSGs apply to PEs. | `test_every_subnet_has_an_nsg_and_no_default_outbound` |
| T8 | **Denial of wallet:** runaway model spend | Deployments have explicit capacity (TPM) in the parameter file. Model access needs a role, not a key. | review |
| T9 | **Tampering:** secrets deleted or rolled back | Key Vault soft delete (90 days) and purge protection. Blob soft delete for blobs and containers (14 days). | `test_key_vault_uses_rbac_and_purge_protection` |

## What this does not defend against

This list is part of the design, not a to-do list I forgot. Each item is a deliberate scope cut with a
pointer to the usual fix.

- **Unfiltered egress.** The NAT gateway gives a predictable source IP but allows any destination. An
  agent that fetches URLs or calls tools can reach the whole internet, and so can an attacker who
  hijacks it. *Fix:* route `snet-apps` through Azure Firewall in your hub with an FQDN allowlist. For
  Foundry hosted agents, add an RAI `egressPolicy` (default Deny) to the policy.
- **Telemetry over public endpoints.** Ingestion to Azure Monitor uses public endpoints, authenticated
  with Entra. *Fix:* Azure Monitor Private Link Scope (AMPLS), which affects how the whole VNet resolves
  monitor endpoints, so do it at the hub.
- **No front door.** The agent app is internal-only and nothing exposes it. *Fix:* Application Gateway
  with WAF, or API Management, in the hub. Put authentication there, not only in the app.
- **Platform-managed encryption keys.** Data is encrypted at rest with Microsoft-managed keys.
  *Fix:* customer-managed keys in Key Vault Premium/Managed HSM if your compliance regime requires them.
- **Search indexers over private link.** Indexers and integrated vectorization reach Storage and Foundry
  through **shared private links**, which need approval on the target side and aren't created here.
  Until you add them, populate indexes by pushing documents from inside the VNet.
- **Prompt injection, fully.** Prompt shields reduce it, but no classifier stops it. The durable controls
  are least privilege (T3), human confirmation on consequential tools, and evals that include attack
  cases.
- **Control-plane compromise.** Anyone with Owner or User Access Administrator on the resource group can
  undo all of this. *Fix:* PIM for those roles, plus Azure Policy at the management group (deny public
  network access, require `disableLocalAuth`) so the guarantees don't depend on this template alone.
- **DNS in hub-and-spoke.** The template creates private DNS zones in the workload resource group,
  which is right for a standalone deployment. In a hub-and-spoke tenant, use the hub's central zones
  instead, or name resolution will split.
- **Supply chain of the agent image.** Image signing, scanning and a private registry are out of scope.
  The placeholder image is a public Microsoft sample.

## Residual risk summary

With this template deployed as is, a data service can be reached only from inside the VNet, and only
with an Entra token for a principal that holds an explicit role. The largest remaining risks are agent
behavior (injection and egress) and control-plane permissions. Both need controls outside an IaC
template: hub firewalling, Azure Policy, PIM, and evaluation of the agent itself.
