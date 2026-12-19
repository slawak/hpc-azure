# Azure-Infrastruktur für das HPC-Labor

Das [Terraform-Modul](main.tf) erstellt standardmäßig vier Windows-Server, ein privates Netzwerk und einen Azure-SQL-Server mit sieben Datenbanken. Mit `workgroup_ca = true` kommt im [lokalen WSL-Profil](../agent/LocalCodex.md) CA01 als fünfte private VM mit Azure-DNS und eigener Betriebssystemplatte hinzu. Nach `terraform apply` übernimmt [PowerShell](../README.md#3-domäne-einrichten) die Einrichtung der Domäne und des Clusters.

Diese Seite beschreibt die Einstellungen für den [manuellen Aufbau](../README.md#manueller-aufbau). Für den [Agentenbetrieb](../agent/README.md) legt der Administrator die Laborgruppe vorab an. Für [VisualStudio50](../agent/VisualStudio50.md) gelten eigene VM-Größen und ein eigener Plan.

## Vor dem ersten Plan

Melde dich mit der Azure CLI am Testabonnement an. Prüfe die folgenden Punkte in der Zielregion. Die Abfragen lesen nur die Konfiguration.

```powershell
$sub = az account show --query id -o tsv
$region = 'swedencentral'
$urn = 'MicrosoftWindowsServer:WindowsServer:2025-datacenter-g2:latest'

foreach ($provider in 'Microsoft.Compute', 'Microsoft.Network', 'Microsoft.Sql') {
    az provider show --subscription $sub --namespace $provider --query '[namespace,registrationState]'
}
az vm image show --subscription $sub --location $region --urn $urn
az vm list-skus --subscription $sub --location $region --size Standard_D4s_v5 --all --output table
az vm list-usage --subscription $sub --location $region --output table
```

### Kapazität und Kosten

- Alle drei Ressourcenanbieter müssen `Registered` melden. Das [Modul](versions.tf) registriert keine Anbieter im Abonnement.
- Prüfe die Verfügbarkeit des [Windows-Images](https://learn.microsoft.com/cli/azure/vm/image), der VM-Größe und der [Quoten](https://learn.microsoft.com/cli/azure/vm). Vier `Standard_D4s_v5` benötigen 16 freie vCPUs der Familie Dsv5 und dieselbe freie Kapazität in der Region. Mit CA01 sind es jeweils 20 vCPUs.
- Kalkuliere die Kosten für vier Windows-VMs und fünf Datenträger (lokal fünf VMs und sechs Datenträger), NAT-Gateway, öffentliche IP, privaten Endpunkt, DNS und [sieben einzelne Datenbanken](sql.tf). Azure rechnet eine S3-, drei S1- und drei S0-Datenbanken getrennt ab. Prüfe [Leistungsstufen](https://learn.microsoft.com/azure/azure-sql/database/resource-limits-dtu-single-databases) und [Preise](https://azure.microsoft.com/pricing/calculator/) vor dem Aufbau.

### Rechte und Anmeldung

Verwende für Terraform und die anschließenden PowerShell-Aufrufe dasselbe Konto. Es braucht Rechte für die Ressourcengruppe, VMs einschließlich Run Command, Netzwerk, privates DNS, SQL-Server, Datenbanken und den [Microsoft-Entra-Administrator für SQL](https://learn.microsoft.com/azure/azure-sql/database/authentication-azure-ad-only-authentication-create-server).

Terraform trägt die [Objekt-ID des angemeldeten Kontos](https://registry.terraform.io/providers/hashicorp/azurerm/5.16.0/docs/data-sources/client_config) als SQL-Administrator ein. Ein Wechsel des Kontos kann diese Zuordnung bei einem erneuten `apply` ändern. Das Modul vergibt keine Azure-Rollen.

### Einstellungen anpassen

Lass `ARM_PROVIDER_ENHANCED_VALIDATION` in der Shell ungesetzt. Das Modul legt die [Prüfungen des Providers](versions.tf) fest.

Für den Standardlauf reicht die Abonnement-ID aus der [Hauptanleitung](../README.md#2-infrastruktur-planen-und-erstellen). Passe bei Bedarf die [Variablen](variables.tf) vor dem Plan an. Verwende entweder `TF_VAR_<Name>` oder eine lokale Kopie von [terraform.tfvars.example](terraform.tfvars.example) als `infra/terraform.tfvars`. Die Datei hat Vorrang. Ersetze darin die Beispiel-ID.

| Variable | Verwendung |
|---|---|
| `location`, `vm_size` | Region und gemeinsame VM-Größe. Passe auch die Abfragen oben an. |
| `image_version` | Setze für wiederholbare Tests die verfügbare Versionsnummer anstelle von `latest`. Ein späterer Wechsel kann VMs ersetzen. |
| `prefix` | Kurzer Namensanfang für die Labor-ID. Terraform ergänzt einen zufälligen Wert. |
| `sql_admin_name` | Anzeigename des SQL-Administrators. Die Objekt-ID bestimmt, wer sich anmelden kann. |

Wenn die Voraussetzungen erfüllt sind, erstelle den [Terraform-Plan](../README.md#2-infrastruktur-planen-und-erstellen). Verwende pro Labor ein eigenes Arbeitsverzeichnis und einen leeren State.

## Warum die Domäne vor dem Cluster eingerichtet wird

1. **DNS für DC01.** Beim Start nutzt DC01 den DNS-Dienst des virtuellen Netzwerks. Der [zusätzliche Datenträger](compute.tf) mit 32 GiB an LUN 0 ist für die AD-Datenbank, Protokolle und SYSVOL reserviert. Er hat keinen Hostcache. Prüfe vor der Einrichtung die Zuordnung und brich bei unerwarteten Daten ab.
2. **DNS für die Mitglieder.** HN01, CN01 und CN02 verwenden ab dem ersten Start ausschließlich DC01 (`10.77.0.4`). Bis der DNS-Dienst dort läuft, können Namensauflösung und Downloads auf den drei VMs fehlschlagen. Der VM-Agent benötigt den [Azure-Plattformkanal](https://learn.microsoft.com/en-us/azure/virtual-network/what-is-ip-address-168-63-129-16) über TCP 80 und 32526.
3. **Domänenbeitritt.** Nach der Einrichtung nutzt DC01 den eigenen DNS-Dienst. Anfragen für externe Namen leitet er an den [Azure-Resolver](https://learn.microsoft.com/en-us/azure/virtual-network/virtual-networks-name-resolution-for-vms-and-role-instances) `168.63.129.16` weiter. Prüfe den SRV-Eintrag `_ldap._tcp.dc._msdcs.hpc.test` und die private SQL-Adresse. Lass auf den Mitgliedern ausschließlich DC01 als DNS-Server eingetragen.

Fällt DC01 aus, fehlen DNS und Domänenanmeldung. Dieses Labor hat nur einen Domänencontroller.

## Netzwerk und SQL

Die [Netzwerkregeln](security.tf) gelten für alle VMs im [Labornetz](network.tf). Prüfe auf den VMs zusätzlich die Windows-Firewall.

| Verbindung | Regel |
|---|---|
| Verwaltung | Eingehendes RDP und WinRM sind gesperrt. Der Controller verwendet Azure Run Command. |
| HN01, CN01 und CN02 untereinander | Der Verkehr zwischen den drei HPC-Adressen ist weitgehend freigegeben. DC01 und CA01 gehören nicht zu dieser Gruppe. |
| HPC-Server zu DC01 | Für [Active Directory](https://learn.microsoft.com/en-us/troubleshoot/windows-server/active-directory/config-firewall-for-ad-domains-and-trusts) sind TCP 53, 88, 135, 389, 445, 464, 3268 und 49152–65535 sowie UDP 53, 88, 123, 389, 464 und ICMP erlaubt. |
| HN01 zu Azure SQL | Nur HN01 darf TCP 1433 auf `10.77.1.10` erreichen. Die Verbindung nutzt den [Proxy-Modus](https://learn.microsoft.com/azure/azure-sql/database/connectivity-connection-policy). Verwende für TLS den regulären Servernamen aus `lab.sql_fqdn`. |
| Ausgehend | Die öffentliche IP gehört zum NAT-Gateway. TCP 80 und 443 erlauben auch Zugriffe auf andere Internetseiten. TCP 1688 ist für die Windows-Aktivierung vorgesehen. |

HN01 hat als einzige VM eine verwaltete Identität. Lokale Prozesse können deren SQL-Rechte über den Azure-Metadatendienst nutzen. Führe Benutzerjobs deshalb nur auf CN01 und CN02 aus.

## Terraform-State und Übergabe an PowerShell

Die [Ausgabe](outputs.tf) `lab` enthält Namen, IP-Adressen und alle VM-IDs. PowerShell vergleicht die IDs mit Azure. Eine neu erstellte VM kann denselben Namen und eine andere ID haben. Verwende dann ein neues Labor mit eigenem Journal.

Der State enthält alle VM-Kennwörter, das Kennwort zur Wiederherstellung der Verzeichnisdienste, drei Domänenkennwörter und das PFX-Kennwort. Schütze State, Sicherungen und Plan-Dateien wie Zugangsdaten. Zeige nur `terraform -chdir=infra output -json lab` an. Die vollständige JSON-Ausgabe enthält auch die geheimen Werte.

## Prüfungen ohne Azure-Anmeldung

Die [Befehle in Schritt 1](../README.md#1-umgebung-vorbereiten) laden die festgelegten Provider. Die [Testsuite](tests/lab.tftest.hcl) prüft in einem simulierten Aufbau die Ausgaben, das Netz und die Sicherheitseinstellungen. Ein weiterer Test prüft die fünfte VM CA01. Drei Tests prüfen ungültige Eingaben.

Bei gesperrten Unix-Sockets unter Linux kannst du die [Loopback-Tests](../research/loopback.md) verwenden. Für eine Teilprüfung ohne Provider steht im Repository-Stamm `python3 tests/terraform_projection.py` zur Verfügung. Sie wertet nur Variablen, lokale Werte und Ausgabeausdrücke aus.
