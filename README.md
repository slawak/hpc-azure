# HPC Pack 2019 auf Azure testen

**Build 6.3.8364.0 · Windows Server 2025 · 1 Head · 2 Computes · Azure SQL Database**

Dieses kurzlebige Labor untersucht, ob ein unbeaufsichtigtes Setup, ein Schlüsselwechsel mit geplantem Ausfall und zwei gezielte HPC-Jobs zusammen funktionieren. Terraform erzeugt die Infrastruktur. PowerShell steuert die Gäste über [Azure Managed Run Command](https://learn.microsoft.com/azure/virtual-machines/windows/run-command-managed). Die öffentliche [Vorlage ohne Domäne](https://github.com/Azure/hpcpack-template/blob/dea762e0b8150a2fcf9788a8226a48e74f9cd366/Bicep/new-1hn-wincn-no-ad.bicep) dient als Orientierung.

## AzureRM 5.16.0 · Vergleichszweig ohne AD

[Provider](infra/versions.tf) und [Lockdatei](infra/.terraform.lock.hcl) verwenden AzureRM 5.16.0. Der [Private-DNS-Link](infra/sql.tf) bezieht die vollständige Zonen-ID. Vor dem Start die frühere Umgebungsvariable `ARM_PROVIDER_ENHANCED_VALIDATION` entfernen, etwa mit `Remove-Item Env:ARM_PROVIDER_ENHANCED_VALIDATION -ErrorAction SilentlyContinue`. Für einen neuen Versuch ein eigenes Arbeitsverzeichnis mit leerem State verwenden. Ältere Pläne verwerfen. [Migrationsleitfaden von HashiCorp](https://github.com/hashicorp/terraform-provider-azurerm/blob/v5.16.0/website/docs/guides/5.0-upgrade-guide.html.markdown) · [Prüfstand](research/pruefstand.md).

Dieser Zweig bleibt ein eigenständiges Vergleichslabor. [VisualStudio50 auf main](https://github.com/slawak/hpc-azure/blob/main/agent/VisualStudio50.md) enthält die Agentenrechte und den automatischen Abbau. In der Arbeitsgruppenvariante die Übernahme des flüchtigen PFX-Schlüssels unter Windows PowerShell 5.1 vorab separat prüfen. Bei der AD-Variante musste dafür der [Importweg](https://github.com/slawak/hpc-azure/blob/main/research/certificates.md) geändert werden.

**Prüfstand 18.12.2026.** Lokale Tests und statische Prüfung des [Originalmediums](https://www.microsoft.com/en-us/download/details.aspx?id=108895) sind erfolgt. Ein vollständiger Azure-Lauf steht aus. Vor der Bereitstellung müssen `validate` und der vollständige Terraform-Test auf einem Host mit funktionierenden Provider-Prozessen bestehen. [Laborbericht als Markdown](docs/HPC8364-Azure-Laborbericht.md) · [PDF](docs/HPC8364-Azure-Laborbericht.pdf) · [Offene Prüfungen](docs/Abnahme.md).

## 1. Vor dem Start

- Nur in einer isolierten Testsubscription der öffentlichen Azure-Cloud mit neuem State und leeren Katalogen einsetzen. Keine produktiven Daten, keine Peering-Verbindung. Microsoft plant das [Supportende am 27.08.2027](https://learn.microsoft.com/en-us/powershell/high-performance-computing/hpc-pack-2019-retirement-migration-guide?view=hpc19-ps).
- Auf dem Bedienrechner Git, [Terraform](https://developer.hashicorp.com/terraform/install) ab 1.11.4 und unter 2.0, [Azure CLI](https://learn.microsoft.com/cli/azure/install-azure-cli) und [PowerShell](https://learn.microsoft.com/powershell/scripting/install/installing-powershell) ab 7.4 installieren. Auf den VMs wird Windows PowerShell 5.1 x64 verwendet. Kein lokales HPC-Modul erforderlich.
- In ein privates Verzeichnis auf verschlüsseltem Datenträger entpacken. Mit `git fsck --full` und `git status --short` die enthaltene Git-Kopie prüfen. Der Standard ist lokaler State. **Terraform-State, Sicherungen und Plan-Dateien enthalten Kennwörter.** Vollständige JSON-Ausgaben, PFX und Diagnoselogs weder teilen noch einchecken. Keine Transkription oder Debug-Protokollierung. Unter Windows muss bereits der übergeordnete Ordner per ACL geschützt sein. Für mehrere Bediener ein gesichertes [Backend mit Sperren](https://developer.hashicorp.com/terraform/language/backend/azurerm) planen. Ein einzelner Controller verwaltet dieses Labor.
- [Infrastruktur und Rechte](infra/README.md) prüfen. Vorgesehen sind drei `Standard_D4s_v5` in `westeurope`, zwölf vCPUs der Familie, en-US Gen2, Secure Boot, vTPM. Die VMs haben ausschließlich private IPs. Ausgehende Downloads benötigen NAT. HN01 erhält eine systemseitig zugewiesene Identität.
- **Kosten vorab prüfen.** Ein logischer [Azure-SQL-Server](infra/sql.tf) mit sieben separat abgerechneten Datenbanken, drei Windows-VMs, Datenträger, NAT mit öffentlicher IP, Private Endpoint und DNS fallen an. Azure SQL Managed Instance, AD DS und eine eigene PKI sind außerhalb dieses Versuchs. Budget und Abbauzeitpunkt festlegen. Das Labor hat keine automatische Ablaufzeit.

## 2. Lokal prüfen

Alle Beispiele im Repository-Stamm in `pwsh` ausführen. Beim ersten Fehler stoppen. Die Terraform-Befehle unten benötigen Zugang zum Provider-Register oder einen passenden Spiegel. Für die Tests ist kein Azure-Login erforderlich.

```powershell
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
./tests/Run.ps1
terraform -chdir=infra fmt -check -recursive
terraform -chdir=infra init -backend=false -input=false -lockfile=readonly
terraform -chdir=infra validate
terraform -chdir=infra test -filter=tests/lab.tftest.hcl
```

[Prüfprotokoll und zusätzliche Schema-Prüfung](research/pruefstand.md) dokumentieren die lokal getesteten Grenzen. Die optionale Medienprüfung verwendet eine selbst geladene, unveränderte ZIP-Datei. `-CheckAuthenticode` nur unter Windows angeben. Für die zusätzliche SQL-Syntaxprüfung die passende .NET-8-DLL von [Microsoft ScriptDom](https://www.nuget.org/packages/Microsoft.SqlServer.TransactSql.ScriptDom/180.154.0) entpacken und den Pfad übergeben. Weder Medium noch DLL sind im Repository enthalten.

```powershell
./tests/Run.ps1 -MediaPath '/path/HPCPack2019Update3-Full-v8364.zip'
./tests/Run.ps1 -ScriptDomDll '/path/lib/net8.0/Microsoft.SqlServer.TransactSql.ScriptDom.dll'
```

## 3. Infrastruktur bereitstellen

Für Terraform und PowerShell dasselbe Konto verwenden. Abweichende `ARM_*`-Anmeldedaten aus anderen Projekten vorher ausschließen. [Registrierung der Ressourcenanbieter, Quoten und Image](infra/README.md) kontrollieren. Für reproduzierbare Wiederholungen `TF_VAR_image_version` auf eine konkret verfügbare Version setzen. Alternativ [terraform.tfvars.example](infra/terraform.tfvars.example) lokal als `infra/terraform.tfvars` mit korrekter Subscription-ID anlegen. Diese Datei hat Vorrang vor Umgebungsvariablen.

```powershell
az login --output none
$sub = Read-Host 'GUID der isolierten Testsubscription'
az account set --subscription $sub
az account show --query '{name:name,id:id,tenant:tenantId}' -o table
$env:TF_VAR_subscription_id = $sub
terraform -chdir=infra init -input=false -lockfile=readonly
terraform -chdir=infra plan -out=lab.tfplan
```

Plan auf richtige Subscription, Region, fehlende Löschungen, SQL-Administrator und die erwarteten Ressourcen prüfen. Die nächste Zeile führt den gespeicherten Plan **ohne weitere Bestätigung kostenpflichtig** aus.

```powershell
terraform -chdir=infra apply lab.tfplan
Remove-Item -LiteralPath ./infra/lab.tfplan
$lab = terraform -chdir=infra output -json lab | ConvertFrom-Json
$lab | Format-List lab_id, resource_group, vm_names, sql_fqdn, sql_private_ip
```

## 4. HPC installieren, rotieren und testen

Erst die Microsoft-Lizenzbedingungen zum [Vollmedium](https://www.microsoft.com/en-us/download/details.aspx?id=108895) prüfen. `-AcceptHpcLicense` bestätigt die Entscheidung des Bedieners gegenüber diesem Controller. Das Skript erzeugt v1 bereits **vor** dem ersten Setup, weil das Setup den Fingerabdruck braucht. Jede VM lädt das geprüfte ZIP selbst. Für die erste Abnahme die Schritte einzeln ausführen und nach jedem Schritt die Ergebnisse kontrollieren.

```powershell
$id = $lab.lab_id
./Invoke-Lab.ps1 -LabId $id -Action Install -AcceptHpcLicense
./Invoke-Lab.ps1 -LabId $id -Action Rotate
./Invoke-Lab.ps1 -LabId $id -Action Test
```

`Install` testet bereits beide Compute Nodes mit v1. `Rotate` erzeugt v2, verteilt und prüft das Zertifikat, nimmt die Computes für Jobs offline, schaltet CN01, CN02 und HN01 nacheinander um und startet sie neu. Danach folgen erneut SQL-, Dienst-, Zertifikats- und Jobtests. `Test` reicht je einen weiteren `hostname.exe`-Job pro Compute ein. Ein Test erzeugt also Jobhistorie.

**Optionaler Rückfallversuch** bei weiterhin vertrauenswürdiger v1 und v2. Bei Erfolg bleibt v2 für den erneuten Wechsel vorhanden. Bei Kompromittierung das isolierte Labor abbauen.

```powershell
./Invoke-Lab.ps1 -LabId $id -Action Rollback
./Invoke-Lab.ps1 -LabId $id -Action Rotate
```

**Endgültige Freigabe zur Entfernung von v1.** Ab Beginn der Bereinigungsphase besteht kein automatischer Rückweg. `Retire` prüft v2, entfernt v1 auf den VMs und nach erneuten Tests die lokale v1-PFX. Sicherungskopien sind separat zu behandeln.

```powershell
./Invoke-Lab.ps1 -LabId $id -Action Retire
Get-Content ".lab/$id/evidence.jsonl" | ForEach-Object { $_ | ConvertFrom-Json } |
    Where-Object action -eq Job | ForEach-Object { $_.result.jobs } |
    Format-Table job_id, target, hostname, allocated_nodes, state, exit_code
```

Für einen späteren Vollversuch einschließlich endgültigem Entfernen der alten Generation kann statt der Einzelaktionen unmittelbar nach Terraform dieser Aufruf verwendet werden.

```powershell
./Invoke-Lab.ps1 -LabId $lab.lab_id -Action All -AcceptHpcLicense
```

Bei Status `done` prüft `All` nur noch die aktive Generation mit neuen Jobs. Das Labor modelliert **genau einen Wechsel v1 → v2** mit optionalen Rückfallproben. Neue VMs oder eine weitere Generation erfordern einen frischen Versuch. Ablauf, Zertifikatsnamen und Adressen sind bewusst auf drei feste VMs ausgelegt.

## 5. Fehler und Wiederaufnahme

[Diagnose und Abnahmeliste](docs/Abnahme.md) zuerst lesen. Unter `.lab/<lab_id>/` liegen die verschlüsselten PFX-Dateien, `state.json` mit Prüfpunkten, `evidence.jsonl` für erfolgreiche Schritte und die lokale Sperrdatei. Dasselbe Arbeitsverzeichnis benutzen. Keine parallelen Änderungen. `Install`, `Rotate`, `Rollback` und `Retire` jeweils mit derselben Aktion fortsetzen. Nach einem Rollback-Abbruch ausdrücklich `Rollback` wiederholen. Die Installation stoppt bei einem ungeklärten Gastbeleg, falscher Identität oder bereits befülltem Katalog.

**Wenn `pending.json` existiert**, hat der Controller keinen sicheren Endzustand bestätigt. In einer frischen Shell zuerst die richtige Subscription wählen und `$lab` und `$id` erneut aus der sicheren Ausgabe `lab` lesen. Diese Abfrage konstruiert die Azure-Adresse aus dem Terraform-Inventar und zeigt nur Statusfelder.

```powershell
$pending = Get-Content ".lab/$id/pending.json" -Raw | ConvertFrom-Json
if ($pending.node -notin 'HN01','CN01','CN02' -or
    $pending.command -notmatch '^hpc-[a-z]+-[a-f0-9]{12}$') { throw 'Eintrag prüfen' }
az vm run-command show --subscription $lab.subscription_id -g $lab.resource_group `
    --vm-name $lab.vm_names.($pending.node) --run-command-name $pending.command --instance-view `
    --query '{state:instanceView.executionState,exit:instanceView.exitCode,provisioning:provisioningState}'
```

Erst nach Prüfung von ARM, Gastprozessen, Beleg und Bindungen einen eindeutig abgeschlossenen Befehl über Azure entfernen und `pending.json` in eine private Nachweisdatei umbenennen. Bei unklarer Lage, Timeout oder fehlendem Beleg keine parallele Wiederholung starten. Ein 404 allein belegt keinen abgebrochenen Gastprozess. Keine Sicherheitsprüfung abschalten. Im Zweifel das Wegwerflabor nach geklärtem Prozessende kontrolliert abbauen.

## 6. Ressourcen abbauen

Nur den passenden State dieses Labors benutzen. Prüfnachweise vorher geschützt sichern. Den vollständigen Löschplan auf genau diese Laborressourcen prüfen. `terraform destroy` zeigt den Plan erneut an und verlangt eine Bestätigung.

```powershell
terraform -chdir=infra plan -destroy
terraform -chdir=infra destroy
terraform -chdir=infra state list
az group exists --subscription $lab.subscription_id --name $lab.resource_group
```

Erwartet werden keine verbleibenden Ressourcen im State und `false` für die Gruppe. Auch bei abgebrochenem Aufbau den State und die Testsubscription auf Reste prüfen. Erst danach lokale Schlüssel, alte Pläne, State-Kopien und gegebenenfalls das geschützte Arbeitsverzeichnis nach Aufbewahrungsregeln entfernen. Eine VM zu stoppen beendet die SQL- und Netzkosten nicht.

## Orientierung im Repository

| Einstieg | Inhalt |
|---|---|
| [infra](infra/README.md) | Terraform, Provider-Lock, Netz, SQL und Tests |
| [Invoke-Lab.ps1](Invoke-Lab.ps1) · [Workflow](src/Workflow.ps1) | Eingangsprüfungen, Zustandswechsel und Rückfall |
| [Azure](src/Azure.ps1) · [Gast](src/guest/Main.ps1) | ARM, CMS, Status, Neustarts und Systemprüfungen |
| [Medium](research/medium.md) · [SQL](research/database.md) | Hashes, Signaturen, Installationsargumente und Datenbankrollen |
| [Zertifikate](research/certificates.md) · [Validierung](research/validation.md) | Profil, Wechsel und Registry-Befunde |
| [Ohne Domäne](research/nondomain.md) | Referenzvorlagen, Jobkonten und offene Annahmen |
| [Tests](tests/Run.ps1) · [CI](.github/workflows/validate.yml) | Lokale Tests, optionale Zusatzprüfungen und GitHub Actions ohne Azure-Zugang |
