"""Static AzureRM argument name, computed fields, and required block checks.

Use only as an additional check for already parsed HCL. No expression evaluation,
cloud access, resource type inference or replacement for terraform validate.
Source https://github.com/hashicorp/terraform-provider-azurerm/blob/v5.16.0/.release/provider-schema.json
Install python-hcl2==8.3.0. Pass the provider-schema.json from the release below.
"""

import collections
import hashlib
import json
from pathlib import Path
import sys
import hcl2

root = Path(__file__).resolve().parents[1] / "infra"
if len(sys.argv) != 2:
    raise SystemExit(
        "usage: python3 tests/azurerm_schema.py /path/to/provider-schema.json"
    )
raw = Path(sys.argv[1]).read_bytes()
expected = "c9886afc3fcd7a267d3146b02d5b755e9c2d2d3e1eacf3ce95b1fab5620e5f8f"
if hashlib.sha256(raw).hexdigest() != expected:
    raise SystemExit("Schema bytes do not match the reviewed v5.16.0 download.")
provider = json.loads(raw)["providerSchema"]
stats = collections.Counter()
errors = []
meta = set(
    "count for_each depends_on provider lifecycle provisioner connection timeouts".split()
)


def test_block(path, body, schema, ignore=frozenset()):
    stats["blocks"] += 1
    fields = {
        key: [val]
        for key, val in body.items()
        if key not in ignore and key not in ("dynamic", "__is_block__", "__comments__")
    }
    for dynamic in body.get("dynamic", []):
        for name, blk in dynamic.items():
            label = name.strip('"')
            fields.setdefault(label, []).append(blk["content"])
    for name in sorted(set(fields) - set(schema)):
        errors.append(f"{path}.{name} has no matching schema entry")
    for name, attrs in schema.items():
        required = attrs.get("required")
        if required and name not in fields:
            errors.append(f"{path}.{name} is missing")
        if name not in fields:
            continue
        if attrs.get("computed") and not (required or attrs.get("optional")):
            errors.append(f"{path}.{name} is read only")
        stats["checked"] += 1
        nested = attrs.get("elem", {}).get("schema")
        if nested is None:
            continue
        for items in fields[name]:
            if isinstance(items, list):
                for block in items:
                    if isinstance(block, dict):
                        test_block(f"{path}.{name}", block, nested)
                    else:
                        errors.append(f"{path}.{name} is not a nested block")
            else:
                errors.append(f"{path}.{name} requires block syntax")


for path in sorted(root.glob("*.tf")):
    with path.open() as stream:
        parsed = hcl2.load(stream)
    stats["files"] += 1
    for blocks in parsed.get("provider", []):
        for name, body in blocks.items():
            if name.strip('"') == "azurerm":
                test_block(
                    str(path) + ":provider.azurerm", body, provider["schema"], {"alias"}
                )
    for typ, cat in [("resource", "resources"), ("data", "dataSources")]:
        for blocks in parsed.get(typ, []):
            for name, instances in blocks.items():
                name = name.strip('"')
                if not name.startswith("azurerm_"):
                    stats["non-azurerm-skipped"] += len(instances)
                    continue
                if name not in provider[cat]:
                    errors.append(f"unknown {typ} {name}")
                    continue
                for instance, body in instances.items():
                    stats[typ] += 1
                    address = name + "." + instance.strip('"')
                    print(f"{typ} {address}")
                    test_block(
                        f"{path}:{address}", body, provider[cat][name]["schema"], meta
                    )
if stats["resource"] == 0:
    errors.append("No AzureRM resources found")
print(f"AzureRM v5.16.0 schema SHA256 {hashlib.sha256(raw).hexdigest()}")
print(dict(stats))
for error in errors:
    print("ERROR:", error)
if errors:
    sys.exit(1)
print("Static AzureRM schema checks passed")
