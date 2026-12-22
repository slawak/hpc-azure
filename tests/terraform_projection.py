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
    virtual_machine_id = uuidv5("dns", "${lower(key)}.hpc.test")
    identity = key == "HN01" ? [{ principal_id = "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb" }] : []
  }}
  passwords = {for key in concat(
    keys(local.nodes), ["job", "pfx", "setup", "join", "dsrm"],
    var.client_enabled ? ["submit", "deny", "client_join"] : []
  ) :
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
    "azurerm_mssql_server.lab.fully_qualified_domain_name": '"sql-hpcad8364-1234abcd.database.windows.net"',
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
    failures = suite[suite.index('run "reject_placeholder"'):suite.index('run "workgroup_ca"')]
    failures += suite[suite.index('run "reject_client_without_ca"'):]
    if 'command = apply' in failures or failures.count("expect_failures") != 5:
        raise ValueError("Check negative test cases before running the projection")
    return """
variables {
  subscription_id = "11111111-2222-3333-4444-555555555555"
}
run "projected_contract" {
  command = plan
  assert {
    condition = (
      output.lab.lab_id == "hpcad8364-1234abcd" &&
      output.lab.sql_admin == local.operator &&
      output.lab.head_principal_id == local.vms.HN01.identity[0].principal_id &&
      output.lab.domain_fqdn == "hpc.test" && output.lab.domain_netbios == "HPCLAB" &&
      output.lab.admin_user == "hpclabadmin" &&
      output.lab.private_ips.DC01 == "10.77.0.4" &&
      !contains(values(local.hpc_nodes), output.lab.private_ips.DC01) &&
      toset(keys(local.hpc_nodes)) == toset(["HN01", "CN01", "CN02"]) &&
      toset(keys(output.lab.vm_names)) == toset(["DC01", "HN01", "CN01", "CN02"]) &&
      alltrue([for key, value in output.lab.vm_names : value == "${output.lab.lab_id}-${lower(key)}"]) &&
      toset(keys(output.lab.vm_names)) == toset(keys(output.credentials.vm_passwords)) &&
      toset(keys(output.lab.vm_ids)) == toset(keys(output.lab.vm_names)) &&
      length(toset(values(output.lab.vm_ids))) == 4 &&
      alltrue([for k, id in output.lab.vm_ids : id == local.vms[k].virtual_machine_id]) &&
      issensitive(output.credentials) &&
      toset(keys(output.credentials)) == toset(["vm_passwords", "pfx_password", "job_password", "dsrm_password", "join_password", "setup_password"]) &&
      alltrue([for key in ["pfx", "job", "dsrm", "join", "setup"] :
        output.credentials["${key}_password"] == local.passwords[key].result
      ]) &&
      alltrue([for key in keys(local.nodes) :
        output.credentials.vm_passwords[key] == local.passwords[key].result
      ]) &&
      length(toset(concat(values(output.lab.private_ips), [output.lab.sql_private_ip]))) == 5 &&
      length(local.sql_databases) == 7 && local.sql_databases.HPCScheduler == "S3"
    )
    error_message = "Projected inventory, secret boundary or database sizing changed."
  }
}
run "projected_workgroup_ca" {
  command = plan
  variables {
    workgroup_ca = true
  }
  assert {
    condition = (
      output.lab.location == "swedencentral" &&
      length(output.lab.vm_names) == 5 &&
      output.lab.private_ips.CA01 == "10.77.0.5" &&
      !contains(values(local.hpc_nodes), output.lab.private_ips.CA01) &&
      toset(keys(output.credentials.vm_passwords)) == toset(keys(output.lab.vm_names))
    )
    error_message = "Expected an isolated fifth CA VM with a dedicated credential."
  }
}
run "projected_client_09" {
  command = plan
  variables {
    workgroup_ca = true
    client_enabled = true
  }
  assert {
    condition = (
      toset(keys(local.hpc_nodes)) == toset(["HN01", "CN01", "CN02"]) &&
      toset(keys(local.ad_members)) == toset(["HN01", "CN01", "CN02", "CL01"]) &&
      length(output.lab.vm_names) == 6 &&
      output.lab.private_ips.CL01 == "10.77.0.20" &&
      length(toset(concat(values(output.lab.private_ips), [output.lab.sql_private_ip]))) == 7 &&
      toset(keys(output.credentials.vm_passwords)) == toset(keys(output.lab.vm_names)) &&
      issensitive(output.credentials) && length(keys(output.credentials)) == 9 &&
      output.credentials.vm_passwords.CL01 == "fixture-CL01" &&
      alltrue([for k in ["submit", "deny", "client_join"] :
        output.credentials["${k}_password"] == "fixture-${k}"
      ])
    )
    error_message = "CL01 must be a separate domain member with four distinct credentials."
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
