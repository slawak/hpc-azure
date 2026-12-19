# Azure Policy für den isolierten Infrastrukturversuch

Das Profil `Infra` kombiniert die [erlaubten ARM-Aktionen](../access/Infra.actions.json) mit einer [Deny-Regel](../access/Guard.rules.json). Die Definition liegt in der Subscription. Der Administrator weist sie ausschließlich der dedizierten Labor-Ressourcengruppe zu. Die Definition verleiht keinerlei Zugriffsrechte. Ihre [Zuweisung](https://learn.microsoft.com/azure/governance/policy/concepts/scope) erfasst dort auch Änderungen durch Administratoren und andere Identitäten. Für `Operate` entsteht keine neue Richtlinie.

Die [Bindungen](../access/Access.Model.ps1) verwenden `All` und `Default`. Die Regel hat typbezogene Bedingungen. Der Ausschluss fremder Ressourcenarten beruht primär auf der Rollendefinition und der leeren, exklusiv reservierten Gruppe. Keine weiteren Rollenzuweisungen an die Identität und keine fremden Ressourcen in die Gruppe aufnehmen.

## Was Azure bei Schreibvorgängen abweisen soll

| Bereich | Prüfkriterium |
|---|---|
| Region und VM-Namen | Region des Administrators für die aufgeführten regionalen Typen. Die vier erlaubten VM-Namen bestehen aus der festgelegten Labor-ID und genau einem der Suffixe `-dc01`, `-hn01`, `-cn01`, `-cn02`. Auch eine neue Zufalls-ID mit gleichem Präfix wäre eine Abweichung. |
| VM | Ausgewählte Größen, Microsoft Windows Server mit SKU `2025-datacenter-g2`. Keine benutzerzugewiesene Identität, nur der Head darf eine Systemidentität haben. Keine über die VM eingebetteten NIC-Konfigurationen. Extensions und Scale Sets sind gesperrt. Managed Run Command bleibt möglich und erlaubt Gastadministration. |
| Datenträger | OS-Disk und einzelne Managed Disks bis 256 GiB, soweit die Größe im geprüften Modell erscheint. UltraSSD und PremiumV2 gesperrt. Nur DC01 darf die vorgesehene zusätzliche Platte `disk-<labId>-adds` über `Attach` einbinden. |
| Netzgrenzen | Nur das Labor-VNet, keine Peerings als Kind oder inline. Keine öffentliche IP an einer NIC, auch bei mehreren IP-Konfigurationen. Nur `pip-<labId>-egress` als statische Standard-IP. Das NAT-Gateway `nat-<labId>` darf anfangs ungebunden sein und dann nur diese IP referenzieren. Keine öffentlichen Präfixe, Load Balancer, Application Gateways, VNet Gateways oder Bastion Hosts. |
| Private Link | Nur `pe-<labId>-sql` mit genau einer automatischen Verbindung zum vorgegebenen SQL-Server in genau dieser Ressourcengruppe. Keine manuelle Verbindung. Nur die private DNS-Zone `privatelink.database.windows.net` und `link-<labId>` zum eigenen VNet. Private DNS ist global. |
| SQL-Server | `sql-<labId>`, öffentlicher Zugriff deaktiviert, Entra-only und die festgelegte Objekt-ID als Administrator. Keine benutzerzugewiesene Serveridentität, keine Firewall- oder VNet-Regeln. |
| Datenbanken | Feste Zuordnung nach [sql.tf](../../infra/sql.tf). S3 für HPCScheduler. S1 für HPCManagement, HPCReporting und HPCMonitoring. S0 für HPCDiagnostics, HPCHAStorage und HPCHAWitness. Systemdatenbank `master` ausgenommen. Keine benutzerzugewiesene Datenbankidentität. |
| Freigabeprobe | Zugelassen sind die NSG-Namen `nsg-<labId>-nodes` und `nsg-<labId>-sql`. Eine NSG mit dem reservierten Namen `deny-probe-<labId>` muss gerade wegen dieser Zuweisung abgewiesen werden. Ein allgemeines HTTP 403 oder eine andere Richtlinie genügt nicht. |

## Validierung vor Betrieb

1. Die Rollen und die Parametrisierung mit den Terraform-Deklarationen abgleichen. Nur benötigte VM-Größen angeben. Die Verweise auf VNet, PIP, AD-Disk und SQL-Server sind feste vollständige Ressourcen-IDs.
2. Der Administrator kann nach der Azure-Anmeldung alle verwendeten [Provider-Aliase](https://learn.microsoft.com/azure/governance/policy/concepts/definition-structure-alias) rein lesend prüfen. Dafür ist kein agentenseitiges Recht auf Subscription-Ebene vorgesehen. Ein ungültiger Alias kann laut [Microsoft](https://learn.microsoft.com/azure/governance/policy/concepts/policy-applicability) die Anwendbarkeit beeinträchtigen.

    ```powershell
    ./agent/tests/Guard.Tests.ps1 -CheckAliasesInSubscription $subscriptionId
    ```

3. Bei der Freigabe die tatsächliche Zuweisung, Propagierung und [Deny-Wirkung](https://learn.microsoft.com/azure/governance/policy/concepts/effect-deny) nachweisen. Die NSG-Probe prüft den Weg zur Richtlinie. Sie liefert keinen Funktionsnachweis für einzelne SQL-, VM- oder Netzwerkbedingungen.
4. Im Wegwerflabor die erste Erstellung und Änderung mit den festgelegten API-Versionen prüfen. [AzureRM 4.50 für Server](https://github.com/hashicorp/terraform-provider-azurerm/blob/v4.50.0/internal/services/mssql/mssql_server_resource.go) setzt beim Anlegen die Angaben zum Entra-Administrator inline. [Der Datenbank-Provider](https://github.com/hashicorp/terraform-provider-azurerm/blob/v4.50.0/internal/services/mssql/mssql_database_resource.go) sendet den SKU-Namen. Azure kann bei GET und PATCH andere Darstellungen liefern, insbesondere für Administratorangaben oder SQL-SKUs. Die strikte Prüfung kann legitime Änderungen blockieren. In diesem Fall mit dem Administrator die Operation prüfen und die Regeln angepasst testen. Keine pauschale Ausnahme einrichten.
5. Mit der festen Zuordnung und Azure Activity Log belegen, dass die vier Gastnamen, SQL-SID, Sperre des öffentlichen Zugangs sowie NICs und Private Link dem Plan entsprechen. Richtlinienkonflikte mit erzwungenen VM-Erweiterungen sind vor dem Versuch zu klären.

## Lokale Nachweise und Grenzen

[Guard.Tests.ps1](../tests/Guard.Tests.ps1) wertet den tatsächlich ausgelieferten JSON-Regelbaum mit 69 lokalen Fällen aus. Namen, Image-Angaben und Datenbankgrößen stammen direkt aus den mitgelieferten Terraform-Deklarationen. Der Regressionstest unterscheidet den Namen des NAT-Gateways vom öffentlichen IP-Namen mit dem Zusatz `-egress`. Die Tests verwenden normalisierte Aliaswerte und einen kleinen Auswerter für die verwendeten [Operatoren](https://learn.microsoft.com/azure/governance/policy/concepts/definition-structure-policy-rule). Alle Fälle bestanden. Die Datei entsprach lokal dem [Microsoft-JSON-Schema](https://schema.management.azure.com/schemas/2020-10-01/policyDefinition.json). Pro Array werden höchstens drei der fünf zulässigen `field count`-Ausdrücke genutzt. Die Regel enthält 82 Vergleichsbedingungen und 50 Funktionsaufrufe und bleibt unter den [Grenzen von Azure Policy](https://learn.microsoft.com/azure/governance/policy/concepts/definition-structure-policy-rule#policy-rule-limits). Die 31 anbieterspezifischen Aliase waren in einer [öffentlichen Sekundärreferenz](https://policyalias.mats.codes/) vorhanden. Der optionale Abgleich lief lokal gegen diese Daten mit einer simulierten CLI. Eine Ausführung gegen die Zielsubscription und eine tatsächliche Azure-Policy-Auswertung stehen aus.

**Verbleibender Schaden im Labor.** Die Richtlinie schützt keine Gastkonten, Datenbankinhalte oder Zertifikatschlüssel. Sie verhindert weder die vom Rollenumfang zugelassenen Löschungen noch beliebige ausgehende Datenübertragung über NAT, schädliche VM-Befehle, Änderungen an internen NSG-Regeln oder die wiederholte kostenpflichtige Bereitstellung erlaubter Ressourcen. Die Zahl ungebundener Disks und zusätzlicher privater Netzwerkkarten bleibt offen. Ein Budget mit Alarmierung ersetzt keine technische Kostenobergrenze. Bei diesen Risiken das schmalere Profil verwenden oder Änderungen im administrativ geprüften Prozess ausführen.
