# Infrastruktur für das Azure-Labor mit AD DS

Der [Hauptleitfaden](../README.md) verbindet Terraform mit den PowerShell-Schritten. Dieses Verzeichnis enthält die Azure-Ressourcen. Terraform stellt vier Windows-VMs, Netzwerk, DNS-Anbindung, Datenträger und Azure SQL bereit. Anschließend richtet PowerShell den eigenen Forest `hpc.test` mit dem NetBIOS-Namen `HPCLAB` ein, nimmt die drei HPC-VMs in die Domäne auf und installiert HPC Pack.

**Eigene Umgebung für den AD-Versuch verwenden.** Die Arbeitsgruppenvariante im Git-Zweig `workgroup` besitzt ein anderes Inventar. Mit einem eigenen Checkout und leerem Terraform-State beginnen. Nie einen vorhandenen Arbeitsgruppen-State auf diesen Stand umstellen. Den Namensraum `hpc.test` nur in diesem isolierten Labor verwenden. Es werden weder öffentliche DNS-Registrierungen noch Vertrauensstellungen zur Unternehmensdomäne eingerichtet.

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

- Alle drei Anbieter müssen registriert sein. Terraform nimmt keine subscriptionweite Registrierung vor. Für die Standardeinstellung sind für vier VMs mindestens 16 freie vCPUs der Dsv5-Familie und insgesamt 16 freie regionale vCPUs erforderlich. Auch die Verfügbarkeit von Azure SQL, der öffentlichen NAT-IP und des VM-Images prüfen. Siehe [Azure-CLI für VMs](https://learn.microsoft.com/cli/azure/vm) und [Marketplace-Images](https://learn.microsoft.com/cli/azure/vm/image).
- Für reproduzierbare Durchläufe die in der Zielregion verfügbare konkrete `image_version` statt `latest` verwenden. Eine Änderung der Imageversion kann den Austausch bestehender VMs verursachen.
- Erforderlich sind die Rechte für eine eigene Ressourcengruppe, VMs und deren Run Commands, Netzwerk einschließlich Private DNS, den SQL-Server, seine Datenbanken und den Entra-Administrator. Die [Berechtigungen für Entra-only](https://learn.microsoft.com/azure/azure-sql/database/authentication-azure-ad-only-authentication-create-server) sind getrennt von der SQL-Administration zu prüfen. Ein Azure-Administrator sollte die tatsächlich delegierten Rechte prüfen. Die Konfiguration erstellt keine eigenen Rollen.
- Das angemeldete Terraform-Konto wird Entra-Administrator des dedizierten SQL-Servers. Bei Bedarf `sql_admin_name` auf den tatsächlichen Anzeigenamen oder UPN setzen. Die Objekt-ID kommt aus [azurerm_client_config](https://registry.terraform.io/providers/hashicorp/azurerm/5.16.0/docs/data-sources/client_config). Bei Benutzerwechsel kann ein neuer Apply den Administrator ändern. Für Terraform und die anschließende PowerShell-Provisionierung denselben Operator verwenden.

## Reihenfolge und DNS

1. **DC01** erhält die feste private Azure-Adresse `10.77.0.4`. Seine NIC übernimmt beim ersten Start die DNS-Vorgabe des VNet. Azure-DNS steht damit für den ersten Abruf des VM-Agents zur Verfügung. Ein [separater 32-GiB-Datenträger](https://learn.microsoft.com/en-us/azure/architecture/example-scenario/identity/adds-extend-domain) mit LUN 0 und deaktiviertem Hostcache ist für NTDS, Protokolle und SYSVOL reserviert. Er trägt den Namen `disk-<lab_id>-adds`. Bei unerwartetem Inhalt oder abweichender Zuordnung die Einrichtung abbrechen.
2. **HN01, CN01 und CN02** erhalten bereits über ihre [Netzwerkschnittstellen](compute.tf) ausschließlich `10.77.0.4` als DNS-Server. Zwischen Terraform-Apply und der Einrichtung von AD DS steht die Namensauflösung dort noch aus. Der Plattformkanal des VM-Agents zu [168.63.129.16](https://learn.microsoft.com/en-us/azure/virtual-network/what-is-ip-address-168-63-129-16) verwendet TCP 80 und 32526. Die NSG filtert diese Verbindung nicht. Der Gast muss sie erlauben. Erweiterungsdownloads und andere Dienste können trotzdem auf DNS angewiesen sein.
3. **Zuerst den DC bereitstellen.** Nach der Heraufstufung muss DC01 seinen lokalen DNS-Dienst nutzen und externe Anfragen an den [Azure-Resolver](https://learn.microsoft.com/en-us/azure/virtual-network/virtual-networks-name-resolution-for-vms-and-role-instances) unter `168.63.129.16` weiterleiten. Dadurch kann der DC auch die verknüpfte Private-DNS-Zone von Azure SQL auflösen. Auf Mitgliedern keine öffentlichen Ersatzresolver eintragen.
4. **Vor dem Beitritt** die Verfügbarkeit des VM-Agents und der AD-Dienste prüfen. Erwartet werden SRV-Einträge unter `_ldap._tcp.dc._msdcs.hpc.test` sowie die korrekte Auflösung des regulären SQL-Servernamens zur privaten IP. Bei verzögerter DNS-Bereitschaft auf erfolgreiche Auflösung warten, bevor die Mitgliedsknoten eingerichtet werden.

Das einzelne AD-System bildet einen gemeinsamen Ausfallpunkt für DNS und Domänenanmeldung. Die Konfiguration dient der Funktionsprüfung. Sie umfasst keine AD-Replikation und keinen Wiederherstellungsplan.

## Netz und Datenhaltung

| Grenze | Umsetzung |
|---|---|
| Drei HPC-VMs | HN01, CN01 und CN02 haben die privaten IPs 10.77.0.10 bis .12. Innerhalb dieser Gruppe sind die NSG-Regeln für HPC breit. Die Windows-Firewall ist separat zu kontrollieren. RDP und WinRM bleiben eingehend für alle vier VMs gesperrt. |
| Domänencontroller | [Mitglieder zu DC01](https://learn.microsoft.com/en-us/troubleshoot/windows-server/active-directory/config-firewall-for-ad-domains-and-trusts) über TCP 53, 88, 135, 389, 445, 464, 3268 und 49152–65535 für dynamisches RPC sowie UDP 53, 88, 123, 389, 464 und ICMP. Im gemeinsamen Subnetz werden beide Richtungen derselben Verbindung freigeschaltet. Rückantworten sind zustandsbehaftet erlaubt. DC01 erhält keine pauschale Freigabe zur Einleitung von Verbindungen zu HPC-Knoten. |
| Azure SQL Database | Ausschließlich HN01 darf TCP 1433 auf 10.77.1.10 erreichen. Das gilt auch nach erfolgreicher DNS-Auflösung durch DC01. [Proxy](https://learn.microsoft.com/azure/azure-sql/database/connectivity-connection-policy) hält die SQL-Verbindungen auf diesem Port. Für TLS immer den regulären Server-FQDN verwenden. Keine öffentliche SQL-Freigabe. |
| Ausgehend | Die einzige öffentliche IP ist dem NAT-Gateway zugeordnet. TCP 80/443 ist für Downloads, Statusabfragen und Agent-Kommunikation ins Internet erlaubt. NSGs bieten keine Filterung nach Domänennamen. Azure-Lizenzierung ist über TCP 1688 berücksichtigt. Die Azure-Plattformdienste für DNS, IMDS und VM-Agent haben eigene Regeln. |
| Identitäten | Nur HN01 hat eine systemseitig zugewiesene Identität. Lokale Prozesse auf HN01 können diese grundsätzlich über IMDS verwenden. Keine Benutzerjobs auf dem Head zulassen. Bei Austausch des Heads ändern sich die Identitätsdaten. Datenbankbenutzer vor einer erneuten Freigabe prüfen. |
| Zustand | Alle neun Kennwörter stehen im Terraform-State. Dazu zählen vier VM-Zugänge, das Wiederherstellungskennwort für Verzeichnisdienste (DSRM), drei getrennte AD-Zugänge für Beitritt, Setup und Jobs sowie das PFX-Kennwort. Die DC-Zugangsdaten nach der Heraufstufung als Domänengeheimnis schützen. Den State, Backups, Plan-Dateien und vollständige JSON-Ausgaben wie Geheimnisse behandeln. Für gemeinsam genutzte Umgebungen einen zugriffsbeschränkten, verschlüsselten Backend-Speicher mit Sperren einrichten. |

Die öffentliche Ausgabe `lab` enthält VM-Namen, vier Instanz-UUIDs in `vm_ids`, die privaten Adressen und beide Domänennamen. Die Instanz-UUID ist von der ARM-Ressourcenadresse zu unterscheiden. Ein neu erstellter DC mit demselben Namen kann einen anderen Forest enthalten. Bei geänderten IDs die frühere Installation und das Journal nicht automatisch weiterverwenden.

Neben den Kosten für die drei HPC-Gäste kommen die vierte Windows-VM, ihre Betriebssystemplatte und der separate Datenträger für AD DS hinzu. [sql.tf](sql.tf) verwendet einen logischen Azure-SQL-Server mit sieben einzelnen Datenbanken. Eine S3-, drei S1- und drei S0-Datenbanken werden separat abgerechnet. Die beiden HA-Kataloge sind hier als S0 dimensioniert. Vor dem Aufbau die [Leistungsstufen](https://learn.microsoft.com/azure/azure-sql/database/resource-limits-dtu-single-databases) und die [regionalen Preise](https://azure.microsoft.com/pricing/calculator/) prüfen. Gestoppte VMs beenden die Kosten für SQL, Datenträger, NAT, Private Endpoint und DNS nicht.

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
