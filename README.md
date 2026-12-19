# HPC Pack 2019 mit eigener AD-Domäne und optionaler AD CS

**Windows Server 2025 · 6.3.8364.0 · DC01 · HN01 · CN01 und CN02 · Azure SQL Database**

## AzureRM 5.16.0 und automatische Updateprüfung

[Prüfbericht](agent/docs/HPC8364-AzureRM-5.16.0.md) · [PDF](agent/docs/HPC8364-AzureRM-5.16.0.pdf) · [Agentenrechte](agent/research/infra-actions.md) · [Azure Policy](agent/research/v5-policy.md) · [Dependabot und CI](agent/research/dependabot.md)

Beide Laborzweige verwenden AzureRM **5.16.0**. Auf `main` ist [Random 3.9.1](https://github.com/hashicorp/terraform-provider-random/blob/v3.9.1/CHANGELOG.md) festgelegt. Der Vergleichszweig `workgroup` bleibt bei Random 3.7.2. Für einen neuen Versuch einen leeren State und eine neue Freigabe verwenden. Ein bestehendes Labor zuerst mit dem dazugehörigen alten Controller und Journal geordnet abbauen. Bei manueller Anmeldung die alte Umgebungsvariable `ARM_PROVIDER_ENHANCED_VALIDATION` vor Terraform entfernen. Auch `false` ist [in v5 unzulässig](https://github.com/hashicorp/terraform-provider-azurerm/blob/v5.16.0/internal/provider/provider.go#L483-L485). Die älteren Berichte dokumentieren den jeweiligen damaligen Stand.

Dependabot prüft auf `main` wöchentlich Provider und GitHub Actions. Der Check **HPC CI** bewertet jeden PR ohne Azure-Anmeldung. Änderungen an den freigegebenen Laufzeitdateien vor dem Merge manuell prüfen. Die [optionale GitHub-Regel](agent/research/dependabot.md#den-check-für-main-verbindlich-machen) schränkt auch direkte Pushes ein und muss gesondert aktiviert werden.

## VisualStudio50 für das persönliche Azure-Testguthaben

[Schrittfolge zum Start](agent/VisualStudio50.md) · [Prüfbericht](agent/docs/HPC8364-VisualStudio50.md) · [PDF](agent/docs/HPC8364-VisualStudio50.pdf) · [Abbau und Wiederherstellung](agent/research/vs50-expiry.md)

Für einen eigenen Test mit 50 USD monatlichem Guthaben zuerst den einstündigen Löschversuch **ohne Agentenzugriff** durchführen. Das Profil begrenzt den Agenten auf eine frische Ressourcengruppe. Eine Azure Logic App in einer eigenen Kontrollgruppe beantragt spätestens beim ersten erfolgreichen Termin ab der festgelegten Frist die Löschung. Sie entfernt unabhängig davon die OIDC-Föderation. Der Administrator bestätigt den Abbau und räumt die Kontrollgruppe auf. Die Standardplanung für vier VMs und sieben Azure-SQL-Datenbanken ergibt 11,87 USD für sechs Stunden einschließlich Reserven. Kosten und Löschzeit sind nicht garantiert.

Dieses öffentliche Repository aktiviert nur Tests ohne Cloudzugriff. Azure-Zugang über das private, geschützte Environment gemäß Anleitung einrichten. Keine fremden Dienste im selben Abonnement riskieren. Die folgenden älteren Anleitungen für die allgemeinen Profile und den manuellen Aufbau enthalten keinen automatischen Azure-Abbau.

**Neu am 19.12.2026 · [Abgegrenzter Agentenzugriff](agent/README.md)**

Für einen eigenständigen Aufbau durch einen Agenten mit dem Profil `Infra` beginnen. Der Administrator legt die Laborgruppe und die getrennte Kontrollgruppe an. Der Agent verwendet nur die daraus abgeleitete Terraform-Arbeitskopie. Wer den Agenten für den Betrieb eines fertig eingerichteten Labors einsetzt, verwendet `Operate` und die private Übergabe. In beiden Fällen erlaubt der Zugriff auf DC01 die Kontrolle über die Wegwerfdomäne und deren optionale CA. Der folgende manuelle Aufbau bleibt der Weg für den vertrauenswürdigen Betreiber.

[Zugriffsbericht](agent/docs/HPC8364-ADCS-Agentenbericht.pdf) · [Prüfplan](agent/docs/Abnahme.md) · [Integration und Git-Historie](agent/research/integration.md)

Der Git-Zweig `main` baut eine neue, isolierte AD-DS-Gesamtstruktur `hpc.test` mit NetBIOS-Namen `HPCLAB` auf. DC01 stellt Active Directory und DNS bereit. Die drei HPC-Maschinen treten der Domäne bei. Danach installiert der Controller HPC Pack, rotiert das gemeinsame Kommunikationszertifikat und prüft auf beiden Computes Hostname und Ausführungsidentität.

**Optionaler CA-Test** · Direkt nach `Domain` mit [Abschnitt 4a](#4a-optionaler-test-mit-eigener-ca-auf-dc01) fortfahren. Ohne diese Auswahl bleiben die HPC-Zertifikate selbstsigniert. Die vier VMs und das Terraform-Modul sind in beiden Fällen gleich.

**Stand 18.12.2026.** Lokale Tests mit simulierten Windows- und Azure-Schnittstellen. Kein Deployment. [Bericht als Markdown](docs/HPC8364-ADCS-Laborbericht.md) · [PDF](docs/HPC8364-ADCS-Laborbericht.pdf) · [Abnahmeprotokoll](docs/Abnahme.md) · [Microsoft-Beispiel mit neuer Domäne](https://github.com/Azure/hpcpack-template/blob/dea762e0b8150a2fcf9788a8226a48e74f9cd366/Bicep/new-1hn-wincn-ad.bicep).

**Mit neuem Verzeichnis und leerem Terraform-State beginnen.** Der Zweig `workgroup` enthält das Vergleichslabor ohne AD, Agentenprofil oder Löschautomatik. Für einen Vergleich im Stamm `git worktree add ../hpc-workgroup workgroup` aufrufen. Vor einer Bereitstellung dort Umgebungsvariablen und Backend trennen. Beide Varianten haben überlappende Adressräume. Niemals einen bestehenden State oder ein Journal zwischen den Varianten übernehmen. Kein Peering, keine Vertrauensstellung und keine Synchronisierung mit einer vorhandenen Domäne.

| Host | Private IP | Zweck |
|---|---|---|
| DC01 | 10.77.0.4 | AD DS, DNS und optional die Labor-CA. 32 GiB Datenplatte an LUN 0, Cache None, im Gast F:. Kein HPC Pack. |
| HN01 | 10.77.0.10 | HPC-Verwaltung und Scheduler. Einzige VM mit Managed Identity und erlaubtem Azure-SQL-Zugriff. |
| CN01, CN02 | 10.77.0.11 und .12 | Vorinstallierte Domänenmitglieder mit gezielten Testjobs. |
| SQL-Endpunkt | 10.77.1.10 | Sieben Azure-SQL-Datenbanken über Private Link. Anmeldung weiterhin über Entra ID. |

## 1. Vor dem Start

- Nur in einer isolierten Testsubscription der öffentlichen Azure-Cloud mit neuem State und leeren Katalogen einsetzen. Keine produktiven Daten, keine Peering-Verbindung. Microsoft plant das [Supportende am 27.08.2027](https://learn.microsoft.com/en-us/powershell/high-performance-computing/hpc-pack-2019-retirement-migration-guide?view=hpc19-ps).
- Auf dem Bedienrechner Git, [Terraform](https://developer.hashicorp.com/terraform/install) ab 1.11.4 und unter 2.0, [Azure CLI](https://learn.microsoft.com/cli/azure/install-azure-cli) und [PowerShell](https://learn.microsoft.com/powershell/scripting/install/installing-powershell) ab 7.4 installieren. Auf den VMs wird Windows PowerShell 5.1 x64 verwendet. Kein lokales HPC-Modul erforderlich.
- In ein privates Verzeichnis auf verschlüsseltem Datenträger entpacken. Mit `git fsck --full` und `git status --short` die enthaltene Git-Kopie prüfen. Der Standard ist lokaler State. **Terraform-State, Sicherungen und Plan-Dateien enthalten neun Kennwörter, darunter DC-Admin und DSRM.** Vollständige JSON-Ausgaben, PFX und Diagnoselogs weder teilen noch einchecken. Keine Transkription oder Debug-Protokollierung. Unter Windows muss bereits der übergeordnete Ordner per ACL geschützt sein. Für mehrere Bediener ein gesichertes [Backend mit Sperren](https://developer.hashicorp.com/terraform/language/backend/azurerm) planen. Ein einzelner Controller verwaltet dieses Labor.
- [Infrastruktur und Rechte](infra/README.md) prüfen. Vorgesehen sind vier `Standard_D4s_v5` in `westeurope`, 16 vCPUs der Familie, en-US Gen2, Secure Boot, vTPM. Die VMs haben ausschließlich private IPs. Ausgehende Downloads benötigen NAT. HN01 erhält eine systemseitig zugewiesene Identität.
- **Kosten vorab prüfen.** Ein logischer [Azure-SQL-Server](infra/sql.tf) mit sieben separat abgerechneten Datenbanken, vier Windows-VMs, Datenträger, NAT mit öffentlicher IP, Private Endpoint und DNS fallen an. Azure SQL Managed Instance und eine eigene Zertifizierungsstelle sind außerhalb dieses Versuchs. Budget und Abbauzeitpunkt festlegen. Das Labor hat keine automatische Ablaufzeit.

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

**Optional bei gesperrten Unix-Sockets unter Linux** · [Loopback-Tests](research/loopback.md) laden geprüfte Community-Builds in ein temporäres Verzeichnis. Den folgenden Aufruf in einem isolierten Testsystem ohne Zugangsdaten verwenden. Für eine zusätzliche Validierung mit einer vorhandenen OpenTofu-CLI `-WithOpenTofu` ergänzen.

```powershell
./agent/tests/Test-ProviderModule.ps1 -LoopbackProviders
```

Auch `./tests/Run.ps1` und `./agent/tests/Run.ps1` akzeptieren diese Option. Für CI und die Bereitstellung weiterhin die regulären Provider mit der eingecheckten Lockdatei verwenden.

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
$lab | Format-List lab_id, resource_group, domain_fqdn, vm_names, sql_fqdn, sql_private_ip
```

## 4. Eigene Domäne separat prüfen

```powershell
$id = $lab.lab_id
./Invoke-Lab.ps1 -LabId $id -Action Domain
```

Der Controller prüft die vier VM-IDs gegen ARM. Auf DC01 initialisiert er **ausschließlich die überprüfte leere Labor-Datenplatte**, legt einen Forest mit DNS an und veranlasst den Neustart. DC01 leitet unbekannte Namen an 168.63.129.16 weiter. Erst danach starten die Beitritte von HN01, CN01 und CN02 in `OU=HPC,DC=hpc,DC=test`. Der Controller erwartet einen neuen Windows-Start pro beigetretenem Server.

| Identität | Berechtigungen |
|---|---|
| `HPCLAB\hpcjoin` | Zeitlich begrenztes Erstellen von Computerobjekten in der Labor-OU. Nach erfolgreicher Prüfung wird das Konto deaktiviert und die Delegation entfernt. |
| `HPCLAB\hpcsetup` | Lokaler Administrator auf den drei HPC-Servern. Übernimmt HPC-Setup und Administration. Keine Mitgliedschaft in Domain Admins. |
| `HPCLAB\hpcjob` | Reguläres Domänenkonto für die beiden Jobs. Als HPC User eingetragen. |

**Erwarteter Zustand** ist `domain`. Erst nach `Seal` und erfolgreicher Kontrolle von DC, DNS, gesichertem Domänenkanal, SQL-Namensauflösung und erhöhtem Setup-Konto auf allen Mitgliedern fortsetzen. `Domain` installiert kein HPC Pack. Eine Wiederholung prüft bei abgeschlossener Domäneneinrichtung den Istzustand. Beim ersten Durchlauf übernimmt auch `Install` oder `All` automatisch die Domäneneinrichtung. Alle Aktionen benötigen denselben privaten Controller-Ordner.

```powershell
Get-Content ".lab/$id/evidence.jsonl" | ForEach-Object { $_ | ConvertFrom-Json } |
    Where-Object action -in 'DirectoryCheck','DomainCheck' |
    Select-Object node, action, @{n='ready';e={$_.result.ready}}
```

Bei der ersten Einrichtung das auf 24 Stunden begrenzte Beitrittsfenster beachten. Bei einer fehlgeschlagenen Heraufstufung die geschützte `forest.json` auf DC01 sowie den Zustand der Datenplatte prüfen. Keine alte Domäne übernehmen, kein Konto automatisch reaktivieren und keine vorhandenen Computerobjekte wiederverwenden. [Forest und DNS](research/forest.md) · [Domänenbeitritt](research/domain-join.md) · [HPC-Rollen und Jobs](research/domain-cluster.md).

## 4a. Optionaler Test mit eigener CA auf DC01

Nur für eine **neue Wegwerfdomäne**. `CaTest` installiert und konfiguriert die [AD-CS-Rolle](https://learn.microsoft.com/en-us/powershell/module/adcsdeployment/install-adcscertificationauthority?view=windowsserver2025-ps) als eigenständige Online-Stamm-CA auf dem einzigen DC. Domänen- und CA-Administration teilen damit dieselbe Sicherheitsgrenze. Kein Einsatz im Unternehmensforest, keine Replikation des Vertrauensankers in andere Systeme. Es werden weder zusätzliche VMs noch IIS, Webregistrierung, Autoenrollment oder Zertifikatvorlagen benötigt.

```powershell
# Nur nach erfolgreichem Domain und vor dem ersten Install
./Invoke-Lab.ps1 -LabId $id -Action CaTest
$state = Get-Content ".lab/$id/state.json" -Raw | ConvertFrom-Json
$state.certificate_mode
$state.pki.probeState
Get-Content ".lab/$id/evidence.jsonl" | ForEach-Object { $_ | ConvertFrom-Json } |
    Where-Object action -in 'CaInstall','CaCheck','TrustCa','CaIssue','CheckIssued','CaRevoke','CheckRevoked' |
    Select-Object utc,node,action,@{n='Nachweis';e={$_.result | ConvertTo-Json -Compress}}
```

**Erfolgsbedingung.** Das Journal zeigt `domain`, `Adcs` und `complete`. Für dieselbe öffentliche Probe müssen HN01, CN01 und CN02 zunächst `CheckIssued` und nach der Sperrung jeweils `CheckRevoked` melden. Dazwischen liegt eine neue, signierte Vollsperrliste. Ein unbekannter Sperrstatus, eine abgelaufene Liste oder ein Zertifikatsfehler anderer Art zählen als Fehler. Das Testblatt wird nie als HPC-Schlüssel installiert. Ein erneuter Aufruf im Zustand `domain` prüft die bereits gesperrte Probe. Nach einem Abbruch das Journal und ggf. `pending.json` wie in Abschnitt 6 prüfen. Bei begonnenem Test muss dieser vor `Install` erfolgreich abgeschlossen werden.

**Den Modus einmal auswählen.** Nach `CaTest` genügen die normalen Befehle in Abschnitt 5. Wer nur das Ausstellen und Rotieren ohne separate Probe testen möchte, führt als ersten Installationsschritt `./Invoke-Lab.ps1 -LabId $id -Action Install -CertificateMode Adcs -AcceptHpcLicense` aus. Auch `All` akzeptiert `-CertificateMode Adcs` und führt die endgültige Sperrung von v1 automatisch aus. Die Auswahl ist an das Labor gebunden. Ein laufendes selbstsigniertes Labor kann damit nicht nachträglich umgestellt werden.

**Betrieb.** Der [Controller](src/Pki.ps1) legt den vollständigen öffentlichen CA-Nachweis beim ersten authentifizierten Zugriff auf DC01 im Journal fest. Der private CA-Schlüssel bleibt auf DC01. Private Antragsdateien `*.key` und `*.pfx` werden auf dem Bedienrechner verschlüsselt. Den gesamten Ordner vor Fremdzugriff schützen. Die Mitglieder erhalten nur die öffentliche CA als Vertrauensanker und eine lokale [Sperrliste](research/trust.md). `Test` erneuert und verteilt den Sperrlistenstand bei Bedarf und führt Jobs aus. Bei längeren Versuchen täglich, spätestens alle fünf Tage ausführen und kontrollieren. Es gibt keinen Hintergrunddienst für die Verteilung. Für die kurze Laborlaufzeit vor Ablauf der Blätter mit 59 Tagen Soll-Laufzeit abbauen.

[CA-Konfiguration](research/authority.md) · [Antragsprofil](research/request-policy.md) · [Ausstellung und Sperrung](research/issuance.md) · [Nachweise und Abbruchkriterien](docs/Abnahme.md).

## 5. HPC installieren, rotieren und testen

Erst die Microsoft-Lizenzbedingungen zum [Vollmedium](https://www.microsoft.com/en-us/download/details.aspx?id=108895) prüfen. `-AcceptHpcLicense` bestätigt die Entscheidung des Bedieners gegenüber diesem Controller. Das Skript erzeugt v1 bereits **vor** dem ersten Setup, weil das Setup den Fingerabdruck braucht. Jede der drei HPC-VMs lädt das geprüfte ZIP selbst. Für die erste Abnahme die Schritte einzeln ausführen und nach jedem Schritt die Ergebnisse kontrollieren.

```powershell
$id = $lab.lab_id
./Invoke-Lab.ps1 -LabId $id -Action Install -AcceptHpcLicense
./Invoke-Lab.ps1 -LabId $id -Action Rotate
./Invoke-Lab.ps1 -LabId $id -Action Test
```

`Install` testet bereits beide Compute Nodes mit v1. `Rotate` erzeugt v2, verteilt und prüft das Zertifikat, nimmt die Computes für Jobs offline, schaltet CN01, CN02 und HN01 nacheinander um und startet sie neu. Danach folgen erneut SQL-, Dienst-, Zertifikats- und Jobtests. `Test` startet auf jedem Compute einen Job, der `hostname.exe` und `whoami.exe` nacheinander ausführt. Ein Test erzeugt also Jobhistorie.

**Optionaler Rückfallversuch** bei weiterhin vertrauenswürdiger v1 und v2. Bei Erfolg bleibt v2 für den erneuten Wechsel vorhanden. Bei Kompromittierung das isolierte Labor abbauen.

```powershell
./Invoke-Lab.ps1 -LabId $id -Action Rollback
./Invoke-Lab.ps1 -LabId $id -Action Rotate
```

**Endgültige Freigabe zur Entfernung von v1.** Ab Beginn der Bereinigungsphase besteht kein automatischer Rückweg. `Retire` prüft v2, entfernt v1 auf den VMs und nach erneuten Tests die lokale v1-PFX. Im AD-CS-Modus sperrt der Controller nach der Entfernung auf den drei Mitgliedern nur die Seriennummer von v1. Erst nach bestätigter Sperrung auf allen drei Rechnern und erneuten v2-Jobs löscht er die lokale v1-PFX. Sicherungskopien sind separat zu behandeln.

```powershell
./Invoke-Lab.ps1 -LabId $id -Action Retire
Get-Content ".lab/$id/evidence.jsonl" | ForEach-Object { $_ | ConvertFrom-Json } |
    Where-Object action -eq Job | ForEach-Object { $_.result.jobs } |
    Format-Table job_id, target, hostname, identity, allocated_nodes, state, exit_code
```

Für einen späteren Vollversuch einschließlich endgültigem Entfernen der alten Generation kann statt der Einzelaktionen unmittelbar nach Terraform dieser Aufruf verwendet werden.

```powershell
./Invoke-Lab.ps1 -LabId $lab.lab_id -Action All -AcceptHpcLicense
```

Bei Status `done` prüft `All` die aktive Generation mit neuen Jobs und aktualisiert im CA-Modus das Vertrauen. Das Labor modelliert **genau einen Wechsel v1 → v2** mit optionalen Rückfallproben. Neue VMs oder eine weitere Generation erfordern einen frischen Versuch. Ablauf, Zertifikatsnamen und Adressen sind bewusst auf vier feste VMs ausgelegt.

## 6. Fehler und Wiederaufnahme

[Diagnose und Abnahmeliste](docs/Abnahme.md) zuerst lesen. Unter `.lab/<lab_id>/` liegen die verschlüsselten PFX-Dateien, `state.json` mit Prüfpunkten, `evidence.jsonl` für erfolgreiche Schritte und die lokale Sperrdatei. Dasselbe Arbeitsverzeichnis benutzen. Keine parallelen Änderungen. `Domain`, `Install`, `Rotate`, `Rollback` und `Retire` jeweils mit derselben Aktion fortsetzen. Nach einem Rollback-Abbruch ausdrücklich `Rollback` wiederholen. Die Installation stoppt bei einem ungeklärten Gastbeleg, falscher Identität oder bereits befülltem Katalog.

**Wenn `pending.json` existiert**, hat der Controller keinen sicheren Endzustand bestätigt. In einer frischen Shell zuerst die richtige Subscription wählen und `$lab` und `$id` erneut aus der sicheren Ausgabe `lab` lesen. Diese Abfrage konstruiert die Azure-Adresse aus dem Terraform-Inventar und zeigt nur Statusfelder.

```powershell
$pending = Get-Content ".lab/$id/pending.json" -Raw | ConvertFrom-Json
if ($pending.node -notin 'DC01','HN01','CN01','CN02' -or
    $pending.command -notmatch '^hpc-[a-z]+-[a-f0-9]{12}$') { throw 'Eintrag prüfen' }
az vm run-command show --subscription $lab.subscription_id -g $lab.resource_group `
    --vm-name $lab.vm_names.($pending.node) --run-command-name $pending.command --instance-view `
    --query '{state:instanceView.executionState,exit:instanceView.exitCode,provisioning:provisioningState}'
```

Erst nach Prüfung von ARM, Gastprozessen, Beleg und Bindungen einen eindeutig abgeschlossenen Befehl über Azure entfernen und `pending.json` in eine private Nachweisdatei umbenennen. Bei unklarer Lage, Timeout oder fehlendem Beleg keine parallele Wiederholung starten. Ein 404 allein belegt keinen abgebrochenen Gastprozess. Keine Sicherheitsprüfung abschalten. Im Zweifel das Wegwerflabor nach geklärtem Prozessende kontrolliert abbauen.

## 7. Ressourcen abbauen

**Der Abbau löscht auch den einzigen DC, die AD-Datenplatte und die private Gesamtstruktur einschließlich einer gegebenenfalls eingerichteten CA und ihrer Datenbank.** Nur den passenden State dieses Labors benutzen. Prüfnachweise vorher geschützt sichern. Den vollständigen Löschplan auf genau diese Laborressourcen prüfen. `terraform destroy` zeigt den Plan erneut an und verlangt eine Bestätigung.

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
| [CA](src/guest/Authority.ps1) · [PKCS#10](src/guest/RequestPolicy.ps1) · [Freigabe](src/guest/Issuance.ps1) · [Vertrauen](src/guest/Trust.ps1) | Optionale DC-Rolle, Antrag, Sperrung und Nachweise auf den drei Mitgliedern |
| [Zertifikate](research/certificates.md) · [Validierung](research/validation.md) | Profil, Wechsel und Registry-Befunde |
| [Domäne](research/forest.md) · [Beitritt](research/domain-join.md) · [Cluster](research/domain-cluster.md) | Konten, Mitgliedschaft, Vorlagen und Ausführungsnachweis |
| [Tests](tests/Run.ps1) · [CI](.github/workflows/validate.yml) | Lokale Tests, optionale Zusatzprüfungen und GitHub Actions ohne Azure-Zugang |
