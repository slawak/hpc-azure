# Infrastruktur für das Azure-Labor

Der [Hauptleitfaden](../README.md) verbindet Terraform mit den PowerShell-Schritten. Dieses Verzeichnis enthält die Azure-Ressourcen. Terraform installiert selbst kein HPC Pack auf den Gästen.

## Vor dem ersten Plan

Verwende eine isolierte Testsubscription in der öffentlichen Azure-Cloud. Die Werte unten entsprechen den Standardwerten in [variables.tf](variables.tf). Die Befehle lesen nur die verfügbare Konfiguration. Sie reservieren keine Kapazität.

```powershell
$sub = az account show --query id -o tsv
$region = 'westeurope'
$urn = 'MicrosoftWindowsServer:WindowsServer:2025-datacenter-g2:latest'

foreach ($provider in 'Microsoft.Compute', 'Microsoft.Network', 'Microsoft.Sql') {
    az provider show --subscription $sub --namespace $provider --query '[namespace,registrationState]'
}
az vm image show --subscription $sub --location $region --urn $urn
az vm list-skus --subscription $sub --location $region --size Standard_D4s_v5 --all --output table
az vm list-usage --subscription $sub --location $region --output table
```

- Alle drei Anbieter müssen registriert sein. Terraform nimmt keine subscriptionweite Registrierung vor. Für die Standardeinstellung sind mindestens zwölf freie vCPUs der Dsv5-Familie und insgesamt zwölf freie regionale vCPUs erforderlich. Auch die Verfügbarkeit von Azure SQL, der öffentlichen NAT-IP und des VM-Images prüfen. Siehe [Azure-CLI für VMs](https://learn.microsoft.com/cli/azure/vm) und [Marketplace-Images](https://learn.microsoft.com/cli/azure/vm/image).
- Für reproduzierbare Durchläufe die in der Zielregion verfügbare konkrete `image_version` statt `latest` verwenden. Eine Änderung der Imageversion kann den Austausch bestehender VMs verursachen.
- Erforderlich sind die Rechte für eine eigene Ressourcengruppe, VMs und deren Run Commands, Netzwerk einschließlich Private DNS, den SQL-Server, seine Datenbanken und den Entra-Administrator. Die [Berechtigungen für Entra-only](https://learn.microsoft.com/azure/azure-sql/database/authentication-azure-ad-only-authentication-create-server) sind getrennt von der SQL-Administration zu prüfen. Ein Azure-Administrator sollte die tatsächlich delegierten Rechte prüfen. Die Konfiguration erstellt keine eigenen Rollen.
- Das angemeldete Terraform-Konto wird Entra-Administrator des dedizierten SQL-Servers. Bei Bedarf `sql_admin_name` auf den tatsächlichen Anzeigenamen oder UPN setzen. Die Objekt-ID kommt aus [azurerm_client_config](https://registry.terraform.io/providers/hashicorp/azurerm/5.16.0/docs/data-sources/client_config). Bei Benutzerwechsel kann ein neuer Apply den Administrator ändern. Für Terraform und die anschließende PowerShell-Provisionierung denselben Operator verwenden.

## Netz und Datenhaltung

| Grenze | Umsetzung |
|---|---|
| Drei VMs | HN01, CN01 und CN02 haben die privaten IPs 10.77.0.10 bis .12. Nur die drei Adressen können direkt miteinander kommunizieren. Innerhalb dieser Gruppe sind die NSG-Regeln für HPC breit. Die Windows-Firewall ist separat zu kontrollieren. RDP und WinRM bleiben am Subnetz gesperrt. |
| Azure SQL Database | Ausschließlich HN01 darf TCP 1433 auf 10.77.1.10 erreichen. [Proxy](https://learn.microsoft.com/azure/azure-sql/database/connectivity-connection-policy) hält die SQL-Verbindungen auf diesem Port. Für TLS immer den regulären Server-FQDN verwenden. Keine öffentliche SQL-Freigabe. |
| Ausgehend | Die einzige öffentliche IP ist dem NAT-Gateway zugeordnet. TCP 80/443 ist für Downloads, Statusabfragen und Agent-Kommunikation ins Internet erlaubt. NSGs bieten keine Filterung nach Domänennamen. Azure-Lizenzierung ist über TCP 1688 berücksichtigt. Die Azure-Plattformdienste für DNS, IMDS und VM-Agent haben eigene Regeln. |
| Identitäten | Nur HN01 hat eine systemseitig zugewiesene Identität. Lokale Prozesse auf HN01 können diese grundsätzlich über IMDS verwenden. Keine Benutzerjobs auf dem Head zulassen. Bei Austausch des Heads ändern sich die Identitätsdaten. Datenbankbenutzer vor einer erneuten Freigabe prüfen. |
| Zustand | Die Kennwörter für die lokalen VM-Administratoren, den Labortest und das Zertifikat stehen im Terraform-State. Den State, Backups, Plan-Dateien und vollständige JSON-Ausgaben wie Geheimnisse behandeln. Für gemeinsam genutzte Umgebungen einen zugriffsbeschränkten, verschlüsselten Backend-Speicher mit Sperren einrichten. |

[sql.tf](sql.tf) verwendet einen logischen Azure-SQL-Server mit sieben einzelnen Datenbanken. Eine S3-, drei S1- und drei S0-Datenbanken werden separat abgerechnet. Die beiden HA-Kataloge sind hier als S0 dimensioniert. Vor dem Aufbau die [Leistungsstufen](https://learn.microsoft.com/azure/azure-sql/database/resource-limits-dtu-single-databases) und die [regionalen Preise](https://azure.microsoft.com/pricing/calculator/) prüfen. Gestoppte VMs beenden die Kosten für SQL, Datenträger, NAT, Private Endpoint und DNS nicht.

## Prüfungen ohne Cloudzugriff

Aus dem Repository-Stamm mit Terraform 1.11.4 und den per Lockdatei fixierten Providern ausführen. Beim ersten Init werden die Provider geladen, sofern kein lokaler Spiegel konfiguriert ist.

```powershell
terraform -chdir=infra fmt -check -recursive
terraform -chdir=infra init -backend=false -lockfile=readonly -input=false
terraform -chdir=infra validate
terraform -chdir=infra test -filter=tests/lab.tftest.hcl
```

Die [Testsuite](tests/lab.tftest.hcl) verwendet zwei Mock-Provider. Ihr simuliertes Apply prüft den Datenvertrag sowie Netz- und Sicherheitseinstellungen. Drei weitere Läufe prüfen ungültige Eingaben. Auch Mock-Provider benötigen lokal ausführbare Plugins und deren Schemas.

Falls die Umgebung lokale Plugin-Sockets blockiert, prüft `python3 tests/terraform_projection.py` zusätzlich eine isolierte Kopie der Variablen, Locals und Ausdrücke für die Ausgaben mit festen Beispieldaten. Diese Teilprüfung bewertet keine Ressourcen und ersetzt weder die vollständige Testsuite noch einen echten Azure-Plan.
