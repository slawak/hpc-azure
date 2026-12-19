"""Optional check when Terraform provider processes cannot use local sockets.

This tests a deliberately smaller module, not infra/ itself. Use the real
variables, topology, output expressions and invalid-input runs. Substitute local
fixture values at the provider boundary. Never load a provider or an Azure token.
"""

import os
import re
import subprocess
import tempfile
from pathlib import Path

INFRA = Path(__file__).resolve().parents[1] / "infra"

FIXTURE = """
locals {
  suffix   = "1234abcd"
  operator = "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa"
  vms = {for key in keys(local.nodes) : key => {
    name     = "${local.lab_id}-${lower(key)}"
    identity = key == "HN01" ? [{ principal_id = "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb" }] : []
  }}
  passwords = {for key in concat(keys(local.nodes), ["job", "pfx"]) :
    key => {result = sensitive("fixture-${key}")}
  }
}
"""

# Explicit substitutions make a changed interface fail rather than contacting
# Azure. Resource dependencies have no meaning in this isolated expression test.
SUBSTITUTIONS = {
    "random_id.lab.hex": "local.suffix",
    "azurerm_resource_group.lab.name": '"rg-${local.lab_id}"',
    "azurerm_resource_group.lab.location": "var.location",
    "azurerm_windows_virtual_machine.node": "local.vms",
    "azurerm_mssql_server.lab.fully_qualified_domain_name": '"sql-hpc8364-1234abcd.database.windows.net"',
    "data.azurerm_client_config.current.object_id": "local.operator",
    "random_password.lab": "local.passwords",
}


def read(name: str) -> str:
    return (INFRA / name).read_text(encoding="utf-8")


def project() -> str:
    # Top-level locals precede resources in these two files.
    blocks = [read(name).split("\nresource ", 1)[0] for name in ("main.tf", "sql.tf")]
    outputs = re.sub(r"(?ms)^  depends_on = \[.*?^  \]\n", "", read("outputs.tf"))
    text = "\n".join([read("variables.tf"), *blocks, outputs])
    for actual, fixture in SUBSTITUTIONS.items():
        if actual not in text:
            raise ValueError(f"Check the providerless fixture after a contract change: {actual}")
        text = text.replace(actual, fixture)
    if re.search(r'(?m)^\s*(resource|data|module|terraform|provider)\s', text):
        raise ValueError("Projection must contain only variables, locals and outputs")
    return text + FIXTURE


def cases() -> str:
    suite = read("tests/lab.tftest.hcl")
    failures = suite[suite.index('run "reject_placeholder"'):]
    if 'command = apply' in failures or failures.count("expect_failures") < 3:
        raise ValueError("Check negative test cases before running the projection")
    return """
variables {
  subscription_id = "11111111-2222-3333-4444-555555555555"
}
run "projected_contract" {
  command = plan
  assert {
    condition = (
      output.lab.lab_id == "hpc8364-1234abcd" &&
      output.lab.sql_admin == local.operator &&
      output.lab.head_principal_id == local.vms.HN01.identity[0].principal_id &&
      toset(keys(output.lab.vm_names)) == toset(["HN01", "CN01", "CN02"]) &&
      toset(keys(output.lab.vm_names)) == toset(keys(output.credentials.vm_passwords)) &&
      issensitive(output.credentials) &&
      length(toset(concat(values(output.lab.private_ips), [output.lab.sql_private_ip]))) == 4 &&
      length(local.sql_databases) == 7 && local.sql_databases.HPCScheduler == "S3"
    )
    error_message = "Projected inventory, secret boundary or database sizing changed."
  }
}
""" + failures


def main() -> None:
    print("PROJECTION ONLY: no provider schemas, resource validation or Azure operations.", flush=True)
    env = {k: v for k, v in os.environ.items() if not k.startswith(("TF_", "ARM_", "AZURE_"))}
    env["CHECKPOINT_DISABLE"] = "1"
    with tempfile.TemporaryDirectory(prefix="hpc-projection-") as directory:
        root = Path(directory)
        (root / "projection.tf").write_text(project(), encoding="utf-8")
        (root / "projection.tftest.hcl").write_text(cases(), encoding="utf-8")
        # No init or backend. This module has no plugin dependencies.
        for command in ["validate", "test"]:
            subprocess.run(["terraform", command, "-no-color"], cwd=root, env=env, check=True)


if __name__ == "__main__":
    main()
