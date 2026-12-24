# McmStandard24 in Sweden Central

Dieses Terraform-Modul stellt die sieben Windows-Server für [Lauf 08](../README.md) bereit. Verwende pro Versuch eine neue Betreiberkopie und einen leeren, geschützten Arbeitsbereich. Der State aus Lauf 07 gehört in ein anderes Verzeichnis. Die PowerShell-Beispiele starten im Repository-Stamm. Die Befehle mit Azure-Zugriff sind ausschließlich für den Betreiber bestimmt.

| Maschinen | Adressen | Größe pro VM | vCPUs gesamt |
|---|---|---|---:|
| DC01 und CA01 | 10.77.0.4 und .5 | Standard_D2s_v5 | 4 |
| CM01 und SQL01 | 10.77.0.6 und .7 | Standard_D4s_v5 | 8 |
| HN01, CN01 und CN02 | 10.77.0.10 bis .12 | Standard_D4as_v7 | 12 |

Alle VMs verwenden Windows Server 2025 Datacenter Gen2, Secure Boot, vTPM und beschleunigte Netzwerke. Auf DC01 bleibt die separate 32-GiB-Datenplatte an SCSI-LUN 0 mit deaktiviertem Hostcache für [Forest.ps1](../../src/guest/Forest.ps1). CM01 erhält eine 256-GiB-Systemplatte. Freien Platz und Partitionsgröße vor dem Kopieren der Medien prüfen. Die drei HPC-VMs brauchen ein [NVMe- und MANA-fähiges Image](https://learn.microsoft.com/azure/virtual-machines/sizes/lifecycle/sizes-v6-v7-modernization-plan). Für reproduzierbare Läufe die in der Region verfügbare Image-Version in `TF_VAR_image_version` als `x.y.z` festlegen. Die Voreinstellung ist `latest`.

## Abweichungen für den kombinierten Lauf 10

Für [Lauf 10](../../sccm/docs/Run10.md) gilt der eigene [Zugriffsablauf](../agent/access/Access.md#lauf-10). Die übrigen Beispiele hier zeigen Lauf 08. Die einzige neu angelegte Gruppe erhält `hpcRun=10`, `hpcCleanup=Agent` und `hpcImageVersion`. Die Vorprüfung ermittelt die verfügbare Version des [Windows-Images in der Region](https://learn.microsoft.com/rest/api/compute/virtual-machine-images/list). Die Lease, Azure Policy und der Terraform-Plan binden diese Version für alle neun VMs. Bestehende Belegung in Sweden Central und neue 28 vCPUs dürfen bei der Vorprüfung zusammen 30 vCPUs nicht überschreiten. Der Test reserviert keine Kapazität für parallele Änderungen am Abonnement.

Die Lease von 48 Stunden begrenzt den Zugang. Sie löst keine Löschung aus. Bei einem fehlgeschlagenen Agentenabbau muss die Aufsicht den [manuellen Notabbau](../agent/access/Access.md#manueller-notabbau) übernehmen. Kosten werden nur geschätzt und dokumentiert. Eine Guthabenabfrage oder Änderung des Ausgabenlimits findet in Lauf 10 nicht statt.

| Zusätzliche Maschine | Adresse | Größe | Aufgabe |
|---|---|---|---|
| CL01 | 10.77.0.8 | Standard_D2s_v5 | Aufträge als normale Domänenbenutzer |
| OPS01 | 10.77.0.9 | Standard_D2s_v5 | Paketverwaltung, Zertifikatsaufträge und direkte Befehle |

Neun VMs benötigen insgesamt 28 freie vCPUs, davon 16 DSv5 und 12 Dasv7. CA01 bleibt als isolierte Labor-CA in der Arbeitsgruppe. Die sechs weiteren NSG-Regeln erlauben in beiden Richtungen die Scheduler-Verbindung von CL01 zum Head, RPC und SMB von OPS01 zu CM01 sowie den HTTP-Abruf der Sperrliste von CA01 durch OPS01, CL01 und die drei Clusterknoten. Nur HN01 erreicht SQL01 auf TCP 1433. Bastion bleibt aus. Der Terraform-Plan umfasst 28 Azure-Objekte und 18 Kennwörter. Die beiden neuen Testkonten haben getrennte Anmeldedaten.

## 1. Ablauf, Kosten und Rechte prüfen

Der Betreiber braucht PowerShell 7.4+, Azure CLI mit interaktiv angemeldetem Benutzer im richtigen Mandanten und Terraform 1.11.4. Er benötigt Leserechte für SKUs und Kontingente, Rechte zum Anlegen zweier Gruppen, der Logic App, einer benutzerdefinierten RBAC-Rolle und der Rollenzuweisung sowie zur Bereitstellung der Ressourcen. Die Ressourcenanbieter Microsoft.Compute, Microsoft.Network und Microsoft.Logic müssen registriert sein. Keine produktiven Netze koppeln. Den Administratorzugriff, die Azure-CLI-Sitzung, die private Betreiberkopie und den State keinem Agenten überlassen.

Die Lease erstellt die Gruppen und den Zeitgeber. Bei [Ausführung mit dem WSL-Agenten](../agent/README.md) nach Schritt 2 mit der leeren Gruppe zur [Freigabe](../agent/access/Access.md) wechseln. Der Betreiber richtet dort eine eigene Rolle und eine [Azure Policy für Lauf 08](../agent/access/Guard.md) ein. Für den manuellen Weg bleiben Bereitstellung und Löschung beim Betreiber. Hier begrenzt Terraform die Größen, direkte ARM-Aufrufe erhalten durch das Modul allein keine Policy. Die Rechte und Kostenvorgaben von VisualStudio50 gelten in beiden Varianten nicht.

1. Im [Preisrechner](https://azure.microsoft.com/pricing/calculator/) Windows, SQL-Lizenzen, Datenträger, NAT, IPs, ausgehenden Verkehr, Logic App und gegebenenfalls Bastion berücksichtigen. Restguthaben, Ausgabenlimit und Nutzungsrechte prüfen.
2. Skript und Modul zuerst ohne Azure-Zugriff testen. Beim folgenden Aufruf prüft `-WhatIf` Kontingente und Namenskonflikte mit Lesezugriffen. Die Kostenschätzung ist optional. Wer sie nutzen möchte, übergibt `-EstimatedHourlyUsd` und `-RemainingUsd` gemeinsam. Der Vergleich berücksichtigt 30 zusätzliche Minuten und 10 % Reserve. Die automatische Löschung bleibt unabhängig davon aktiv.
3. [VM-Kontingente](https://learn.microsoft.com/azure/virtual-machines/quotas) gelten pro Region und pro Familie. Bei 50 regionalen vCPUs dürfen höchstens 26 anderweitig belegt sein. Zusätzlich müssen 12 DSv5-, 12 Dasv7-vCPUs und sieben VM-Plätze frei sein. Die Skripte lesen die Familienzuordnung aus dem regionalen SKU-Katalog. Kompatible Werte garantieren keine freie physische Kapazität.

```powershell
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
az account show --query '{Name:name,Subscription:id,Tenant:tenantId}' -o table
$account = @{
    SubscriptionId = Read-Host 'GUID des Testabos'
    TenantId = Read-Host 'GUID des Testmandanten'
}
./mcm/infra/New-McmLease.ps1 @account -LifetimeMinutes 480 -WhatIf
```

## 2. Unabhängigen Abbau einrichten

```powershell
$lease = ./mcm/infra/New-McmLease.ps1 @account -LifetimeMinutes 480
$lease | Format-List
```

Die Ausgabe mit Laufkennung, Gruppen, Rollen-ID und Ablaufzeit im privaten Betriebsprotokoll sichern. Die Zeit läuft ab Einrichtung, einschließlich Bereitstellung und MCM-Installation. Den Ablauf vor Beginn des nächsten großen Schritts prüfen. Ein laufender Auftrag verschiebt den Termin nicht.

- Die Gruppe `rg-hpcmcm08-<id>` ist ausschließlich für diesen Versuch. Die Gruppe `rg-hpcmcmctl08-<id>` enthält die unabhängige Logic App mit eigener systemseitiger Identität.
- Der Timer nutzt die [geprüften Aktionen aus dem VS50-Modul](../../agent/access/VS50.Watchdog.ps1) für die Laborgruppe. Die Identität darf auf genau dieser Gruppe lesen und die Gruppe löschen. Sie prüft alle drei Minuten den Zeitpunkt, die ARM-ID und die drei Marker `hpcLease`, `hpcLab` und `hpcExpiry`. Ab Fälligkeit löscht sie die **gesamte Laborgruppe mit allen Ressourcen**. Keine weiteren Ressourcen dort ablegen.
- Den Timer außerhalb der Laborgruppe überwachen. Locks, RBAC-Änderungen, beschädigte Tags oder Dienstfehler können den Abbau verhindern. Die Betreibergruppe und benutzerdefinierte Rolle bleiben bis Schritt 4 erhalten.
- Bei Fehlern während der Einrichtung vorerst keine VMs bereitstellen. Bereits erstellte Gruppen und Rolle anhand der vor dem ersten Schreibzugriff ausgegebenen IDs prüfen. Bei unvollständiger Einrichtung die leere Laborgruppe nach Prüfung manuell entfernen und anschließend Schritt 4 mit der GUID der Rolle als Lease-ID ausführen.

## 3. Zuerst den Plan prüfen, dann bereitstellen

In einer frischen Sitzung ohne fremde ARM-Anmeldevariablen oder Provider-Overrides arbeiten. Die PowerShell-Variablen aus Schritt 1 und 2 müssen vorhanden sein. Erst nach einem erfolgreichen Timer-Lauf und abgeschlossener RBAC-Replikation fortfahren. Der folgende Test verlangt eine leere Laborgruppe und einen erfolgreichen Lauf der aktuellen Workflow-Version innerhalb der letzten zehn Minuten. Bei fehlender Bestätigung warten und die **Prüfung** wiederholen.

```powershell
./mcm/infra/Test-McmCapacity.ps1 @account -ResourceGroupName $lease.ResourceGroupName
$env:TF_VAR_subscription_id = $account.SubscriptionId
$env:TF_VAR_resource_group_name = $lease.ResourceGroupName

# Optional für die interaktive Site-Einrichtung und Übertragung der Medien
$env:TF_VAR_enable_bastion = 'true'

terraform -chdir=mcm/infra init -input=false -lockfile=readonly
terraform -chdir=mcm/infra validate
terraform -chdir=mcm/infra plan -input=false -out=run08.tfplan
```

Den Plan nur bei korrekten Namen, Größen und Netzregeln freigeben. Erwartet werden ausschließlich neue Ressourcen, keine Änderungen oder Löschungen. Ohne Bastion sind es 24 Azure-Ressourcen und 14 Kennwörter, mit Bastion drei Azure-Ressourcen mehr. Ein gespeicherter Plan ist vertraulich und kann veralten. Vor dem Apply erneut die Frist prüfen und nur einen aktuellen Plan verwenden.

```powershell
./mcm/infra/Test-McmCapacity.ps1 @account -ResourceGroupName $lease.ResourceGroupName
terraform -chdir=mcm/infra apply -input=false run08.tfplan
terraform -chdir=mcm/infra output lab
```

`lab` enthält das Inventar. `credentials` enthält die getrennten Kennwörter, einschließlich `mcm_admin_password` und `mcm_join_password`. Terraform-State, Plan und vollständige JSON-Ausgaben enthalten Klartextgeheimnisse. Nur in einem verschlüsselten, zugriffsbeschränkten Bereich verarbeiten. Keine Übernahme ins MCM-Quellpaket, in Git oder in CI-Protokolle.

### Netz und Betreiberzugang

[security.tf](security.tf) erlaubt die AD-Verbindungen der fünf Mitglieder, die HPC-interne Kommunikation und von den vier [MCM-Clients](https://learn.microsoft.com/intune/configmgr/core/plan-design/hierarchy/ports) zu CM01 TCP 80, 443, 445 und 10123. Nur HN01 darf TCP 1433 auf SQL01 erreichen. Die TLS-Prüfung übernimmt [die SQL-Konfiguration](../Sql.md). CA01 bleibt in der Arbeitsgruppe. Keine VM hat eine öffentliche IP oder verwaltete Identität. NAT erlaubt ausgehenden Webverkehr zu beliebigen öffentlichen Zielen und Windows-Aktivierung zu den angegebenen Endpunkten. Die NSG ist kein FQDN-Filter.

Standardmäßig ist Bastion deaktiviert. Für die Beispiele mit lokaler Anmeldung auf CM01, SQL01 und den drei HPC-Hosts im obigen Beispiel den kostenpflichtigen [Bastion-Standardzugang](https://learn.microsoft.com/azure/bastion/vm-upload-download-native) einschalten. Dazu gehören die separate öffentliche IP des Bastion-Dienstes, der native Client und Dateiübertragung. Nur aus dem Bastion-Subnetz 10.77.1.0/26 ist TCP 3389 zu den fünf Mitgliedern freigegeben. DC01 und CA01 bleiben ausgeschlossen. Für die Übertragung unter Windows einen nativen RDP-Client verwenden und ausschließlich die jeweils freigegebenen Dateien übertragen. Auf dem Ziel die Hashes kontrollieren.

```powershell
$group = $lease.ResourceGroupName
$labId = $group.Substring(3)
$target = az vm show --subscription $account.SubscriptionId --resource-group $group --name "$labId-cm01" --query id -o tsv
az network bastion rdp --subscription $account.SubscriptionId --resource-group $group --name "bas-$labId" --target-resource-id $target
```

## 4. Abbau nachweisen

Nach der Beweissicherung den State derselben Betreiberkopie kontrollieren und möglichst vor Ablauf selbst abbauen. Terraform verwaltet die Laborgruppe als Datenquelle. Die leere Gruppe entfernt der Timer zum vorgesehenen Zeitpunkt. Für einen vorzeitigen Abschluss nach geprüftem Destroy die leere Laborgruppe im Portal anhand von Abo, Name und Lease-Tag prüfen und manuell löschen.

```powershell
terraform -chdir=mcm/infra destroy
terraform -chdir=mcm/infra state list
az group exists --subscription $account.SubscriptionId --name $lease.ResourceGroupName
```

Hat der Timer bereits gelöscht, kein erneutes Apply ausführen. Nach bestätigter Abwesenheit der Laborgruppe den Timer und seine Rolle entfernen. Bei einem Fehler die verbliebenen Ressourcen und eventuelle Sperren prüfen. Danach den privaten State und die zugriffsrelevanten Dateien nach der lokalen Aufbewahrungsregel vernichten.

```powershell
./mcm/infra/Remove-McmLease.ps1 @account -LeaseId $lease.LeaseId
az group exists --subscription $account.SubscriptionId --name $lease.ControlGroupName
```

## Offline-Tests

```powershell
pwsh -NoProfile -File ./mcm/infra/tests/Lease.Tests.ps1
terraform -chdir=mcm/infra fmt -check -recursive
terraform -chdir=mcm/infra init -backend=false -lockfile=readonly -input=false
terraform -chdir=mcm/infra validate
terraform -chdir=mcm/infra test -filter=tests/profile.tftest.hcl
```

Die Initialisierung benötigt die signierten Provider. Die Tests benutzen ausschließlich simulierte Azure-Antworten. Sie prüfen unter anderem Netzwerkregeln, den Bastion-Schalter, Kontingentengpässe, falsche Gruppen, abgelaufene Marker und die Trennung von Timer und Zielgruppe. Ein Live-Test der konkret verfügbaren SKUs, der Windows-Images und der tatsächlichen Löschung bleibt erforderlich.
