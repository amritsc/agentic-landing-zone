"""Security baseline as tests, run against the compiled ARM template.

`bicep lint` checks Bicep style; these check the security properties that make this a landing zone.
If someone parameterizes publicNetworkAccess or turns local auth back on, this file fails the build.

    az bicep build --file infra/main.bicep --outdir build && pytest
"""

from __future__ import annotations

import json
import re
from collections.abc import Iterator
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[1]
COMPILED = ROOT / "build" / "main.json"

PRIVATE_ONLY = {
    "Microsoft.CognitiveServices/accounts",
    "Microsoft.Search/searchServices",
    "Microsoft.Storage/storageAccounts",
    "Microsoft.KeyVault/vaults",
}
NEEDS_DIAGNOSTICS = {
    "Microsoft.CognitiveServices/accounts",
    "Microsoft.Search/searchServices",
    "Microsoft.Storage/storageAccounts/blobServices",
    "Microsoft.KeyVault/vaults",
    "Microsoft.App/managedEnvironments",
}


@pytest.fixture(scope="module")
def template() -> dict:
    if not COMPILED.is_file():
        pytest.skip("build/main.json missing: run `az bicep build --file infra/main.bicep --outdir build`")
    return json.loads(COMPILED.read_text())


def templates(root: dict) -> Iterator[dict]:
    """The root template and every nested module template."""
    yield root
    for res in resources(root):
        props = res.get("properties")
        nested = props.get("template") if isinstance(props, dict) else None
        if res.get("type") == "Microsoft.Resources/deployments" and isinstance(nested, dict):
            yield from templates(nested)


def resources(tpl: dict) -> list[dict]:
    # languageVersion 2.0 templates (used when Bicep types are imported) key resources by symbol.
    res = tpl.get("resources", [])
    items = list(res.values()) if isinstance(res, dict) else res
    # Skip anything that isn't a resource object (e.g. string expressions in some compiled shapes).
    return [r for r in items if isinstance(r, dict)]


def all_resources(root: dict) -> list[dict]:
    return [r for t in templates(root) for r in resources(t)]


def of_type(root: dict, kind: str) -> list[dict]:
    return [r for r in all_resources(root) if r.get("type") == kind and not r.get("existing")]


@pytest.mark.parametrize("kind", sorted(PRIVATE_ONLY))
def test_data_plane_is_private(template, kind):
    found = of_type(template, kind)
    assert found, f"no {kind} in template"
    for res in found:
        assert res["properties"]["publicNetworkAccess"] == "Disabled", kind


def test_local_auth_is_disabled(template):
    for kind in ("Microsoft.CognitiveServices/accounts", "Microsoft.Search/searchServices"):
        for res in of_type(template, kind):
            assert res["properties"]["disableLocalAuth"] is True, kind
    for res in of_type(template, "Microsoft.Storage/storageAccounts"):
        assert res["properties"]["allowSharedKeyAccess"] is False
        assert res["properties"]["allowBlobPublicAccess"] is False
    (insights,) = of_type(template, "Microsoft.Insights/components")
    assert insights["properties"]["DisableLocalAuth"] is True
    (workspace,) = of_type(template, "Microsoft.OperationalInsights/workspaces")
    assert workspace["properties"]["features"]["disableLocalAuth"] is True


def test_key_vault_uses_rbac_and_purge_protection(template):
    (vault,) = of_type(template, "Microsoft.KeyVault/vaults")
    assert vault["properties"]["enableRbacAuthorization"] is True
    assert vault["properties"]["enablePurgeProtection"] is True


def test_no_key_or_secret_retrieval_anywhere(template):
    text = json.dumps(template)
    assert not re.search(r"\blist(Keys|Secrets|ConnectionStrings|AdminKeys|QueryKeys)\(", text)


def test_every_data_service_sends_diagnostics(template):
    for tpl in templates(template):
        kinds = {r.get("type") for r in resources(tpl) if not r.get("existing")}
        for kind in kinds & NEEDS_DIAGNOSTICS:
            assert "Microsoft.Insights/diagnosticSettings" in kinds, f"{kind} has no diagnostic settings"


def test_every_subnet_has_an_nsg_and_no_default_outbound(template):
    (vnet,) = of_type(template, "Microsoft.Network/virtualNetworks")
    # Subnets compile to a property copy loop, so check the loop's per-item template.
    body = json.dumps(vnet["properties"])
    assert "networkSecurityGroup" in body
    assert '"defaultOutboundAccess": false' in body


def test_agent_content_safety_includes_prompt_shields(template):
    (policy,) = of_type(template, "Microsoft.CognitiveServices/accounts/raiPolicies")
    # Harm categories are expanded from a variable, so look across the module, not only the resource.
    module = next(t for t in templates(template) if policy in resources(t))
    text = json.dumps(module)
    for name in ("Jailbreak", "Indirect Attack", "Hate", "Selfharm"):
        assert name in text
    assert policy["properties"]["basePolicyName"] == "Microsoft.DefaultV2"


def test_app_environment_is_internal(template):
    (env,) = of_type(template, "Microsoft.App/managedEnvironments")
    assert env["properties"]["vnetConfiguration"]["internal"] is True
    (app,) = of_type(template, "Microsoft.App/containerApps")
    assert app["properties"]["configuration"]["ingress"]["external"] is False


def test_workload_identity_has_only_read_roles_on_data(template):
    text = json.dumps(template)
    contributor_roles = {
        "ba92f5b4-2d11-453d-a403-e96b0029c9fe": "Storage Blob Data Contributor",
        "8ebe5a00-799e-43f5-93ac-243d3dce84a7": "Search Index Data Contributor",
        "b86a8fe4-44ce-4948-aee5-eccb2c155cd7": "Key Vault Secrets Officer",
        "8e3af657-a8ff-443c-a75c-2fe8c4bcb635": "Owner",
        "b24988ac-6180-42a0-ab88-20f7382dd24c": "Contributor",
    }
    for guid, role in contributor_roles.items():
        assert guid not in text, f"{role} granted; the agent identity should only read data"
