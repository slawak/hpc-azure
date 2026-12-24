# HPC Pack 2019 auf Azure testen

[Quellarchive und Release Candidates](docs/Releases.md) · [Lauf 10A–10E, Ablauf und offene Standortanbindung](run10/README.md)

Für **Microsoft Configuration Manager (MCM)** stehen zwei Einstiege bereit.

- [HPC für eine bestehende Site paketieren](sccm/README.md). Für den Cluster gibt es Setup, Management und Betrieb. Das [separate Clientpaket](sccm/docs/Betrieb-Client.md) installiert ausschließlich die Client Utilities. Die [Abnahme der signierten Pakete](sccm/docs/Run10.md) am Standort steht noch aus.
- [Ein eigenes Labor mit Site und SQL Server aufbauen](mcm/README.md). Im [abgeschlossenen MCM-Versuch](docs/experiment-logs/20261221-08/README.md) liefen vor und nach dem Wechsel des CA-Zertifikats insgesamt 14 Jobs mit 90 erfolgreichen Tasks. Während des Aufbaus waren Eingriffe nötig.

Die folgende Anleitung beschreibt den direkten PowerShell-Weg mit Azure SQL.

Mit diesem Labor installierst du **HPC Pack 2019 Update 3 (6.3.8364.0)** auf Windows Server 2025. Der Cluster besteht aus einem Head Node und zwei Compute-Knoten. Er nutzt eine eigene Active-Directory-Domäne und Azure SQL Database.

Der Test zeigt, ob der Cluster nach einem Zertifikatswechsel weiter Jobs ausführt. Vor und nach dem Wechsel muss auf jedem Compute-Knoten ein Job unter `HPCLAB\hpcjob` mit Exitcode 0 enden. Mit einer eigenen Zertifizierungsstelle kannst du zusätzlich die Sperrung des alten Zertifikats prüfen.

**[Lauf 09 mit eigenem HPC-Client](docs/Run09.md)** ergänzt den direkten PowerShell-Aufbau aus 07B um eine sechste VM. Ein Domänenbenutzer sendet Jobs von CL01 an den Head. Der Test prüft Berechtigungen, Zertifikatsvertrauen, SQL-Sitzungen und Ergebnisse vor und nach der Rotation. Die Anleitung beschreibt die separate Freigabe und den Abbau im lokalen Agentenprofil.

Die MSI-Version des Servers und des Clients bleibt bei [Build 8363 und 8364](research/versions-8363-8364.md) auf `6.3.8328.0`. Lauf 09 prüft die Dateien jeder Rolle und schreibt die Ergebnisse in `versions.csv`. Die Dienst-EXE aus [Kapitel 28 des Betriebshandbuchs](docs/on-premises/HPC8364-Betriebshandbuch-OnPremises.md#k28) ist ein Zusatzcheck für eine Vollinstallation. Bei einem Update per KB5134825 kann sie auf dem alten Stand bleiben.

## Installation im eigenen Rechenzentrum

Das [Betriebshandbuch](docs/on-premises/HPC8364-Betriebshandbuch-OnPremises.md) beschreibt den Aufbau mit einem Head, acht Rechenknoten, einem eigenen SQL Server und einer Unternehmens-CA. Die [Firewall-Freigaben](docs/on-premises/HPC8364-Betriebshandbuch-OnPremises.md#k53) sind nach Quelle, Ziel und Dienst gegliedert. Gleiche die Regeln vor dem Domänenbeitritt mit dem Netzwerkteam ab und prüfe sie nach der Installation und jedem Zertifikatswechsel.

| Dokument | Bearbeitbare Quelle | PDF |
|---|---|---|
| Installation, Betrieb und Abnahme | [Markdown](docs/on-premises/HPC8364-Betriebshandbuch-OnPremises.md) | [Handbuch](docs/on-premises/HPC8364-Betriebshandbuch-OnPremises.pdf) |
| Ergebnisse und Entscheidung für den Standort | [PowerPoint](docs/on-premises/HPC8364-Management-OnPremises.pptx) | [Präsentation](docs/on-premises/HPC8364-Management-OnPremises.pdf) |

Im Labor mit zwei Rechenknoten gelangen die direkte Installation mit einem AD-CS-Zertifikat, dessen Erneuerung und die Umstellung eines bestehenden Clusters auf die eigene CA. Die [Messwerte](docs/on-premises/HPC8364-Betriebshandbuch-OnPremises.md#k44) zeigen, welche Funktionen geprüft wurden. Die [Standortabnahme](docs/on-premises/HPC8364-Betriebshandbuch-OnPremises.md#k41) umfasst zusätzlich die eigene Infrastruktur und die Fachanwendung.

## Ablauf

1. Wähle den Zugang, prüfe Kosten und Quoten und lege einen Löschtermin fest.
2. Erstelle mit **Terraform** das Netzwerk, vier virtuelle Maschinen (im lokalen WSL-Profil fünf) und sieben Datenbanken.
3. Starte das **PowerShell**-Skript. Es richtet die Domäne und DNS ein, nimmt die drei HPC-Server in die Domäne auf und installiert auf Wunsch die Zertifizierungsstelle.
4. Installiere HPC Pack ohne Benutzereingaben und prüfe die ersten Jobs.
5. Wechsle das Zertifikat von v1 auf v2. Prüfe die Jobs erneut, bevor du v1 entfernst.
6. Entziehe gegebenenfalls dem Agenten den Zugang. Lösche die Ressourcen und kontrolliere den Abbau.

## Zugriffsmodell wählen

| Vorhaben | Anleitung | Wer löscht das Labor? |
|---|---|---|
| Du baust das Labor selbst auf. | [Manueller Aufbau](#manueller-aufbau) | Du führst `terraform destroy` aus. |
| Codex baut und prüft das Labor in einer lokalen WSL-Sandbox. | [Lokaler Codex-Lauf](agent/LocalCodex.md) | Codex entfernt die Laborressourcen und prüft das Inventar. Gruppe und Dienstprinzipal bleiben für weitere Läufe bestehen. |
| Ein GitHub-Agent baut das Labor mit deinem Visual-Studio-Guthaben auf. | [VisualStudio50](agent/VisualStudio50.md) | Eine Azure Logic App beantragt die Löschung bei Fristablauf. Der Administrator prüft den Abbau und entfernt die Kontrollgruppe. |
| Ein GitHub-Agent baut das Labor in einer freigegebenen Ressourcengruppe auf. | [Infra](agent/README.md) | Der Administrator löscht die Laborgruppe nach dem Entzug der Rechte. |
| Ein Agent testet ein bereits installiertes Labor. | [Operate](agent/README.md) | Der Eigentümer löscht das Labor nach dem Entzug der Rechte. |

**VisualStudio50 löst die Löschung der ganzen Gruppe bei Fristablauf aus.** Teste für dieses Profil zuerst, ob Azure die leere Laborgruppe nach 60 Minuten ohne Agentenzugriff löscht. Der lokale Codex-Lauf entfernt die bereitgestellten Ressourcen beim Testabschluss. Alle Ressourcengruppen teilen sich Guthaben und Quoten. Plane Kosten für eine verzögerte Löschung ein.

Die Agentenprofile für den Aufbau und den Betrieb erlauben Befehle auf dem Domänencontroller. Damit kann der Agent die gesamte Labordomäne und ihre Zertifizierungsstelle kontrollieren. Folge durchgehend der gewählten Profilanleitung. Verwende für GitHub-Läufe ein privates Repository mit geschütztem Environment.

Für lokale Codearbeit in WSL richte die [Codex-Sandbox](agent/README.md#lokale-codex-sandbox-in-wsl) ein. Dort findest du auch den optionalen Azure-Lesetest mit eigener Identität in einer leeren Ressourcengruppe.

## Aufbau des Labors

| Komponente | Private IP | Aufgabe |
|---|---|---|
| DC01 | `10.77.0.4` | Domänencontroller für `hpc.test` (NetBIOS `HPCLAB`), DNS und bei vier VMs optional die Zertifizierungsstelle |
| CA01 (nur [lokales WSL-Profil](agent/LocalCodex.md)) | `10.77.0.5` | Eigenständige Zertifizierungsstelle außerhalb der Domäne |
| HN01 | `10.77.0.10` | Head Node. Verteilt Jobs und greift mit seiner verwalteten Identität auf SQL zu |
| CN01 und CN02 | `10.77.0.11` und `10.77.0.12` | Compute Nodes. Jeder führt einen eigenen Testjob aus |
| Azure SQL Database | `10.77.1.10` | Privater Endpunkt für einen logischen SQL-Server mit sieben Datenbanken |

[Invoke-Lab.ps1](Invoke-Lab.ps1) steuert die VMs über Azure Run Command. Die VMs haben keine öffentlichen IP-Adressen. Für Downloads nutzen sie ein NAT-Gateway. Nur HN01 darf den SQL-Endpunkt erreichen. [Netzwerk und Rechte im Detail](infra/README.md)

## Manueller Aufbau

[Vorbereitung](#1-umgebung-vorbereiten) · [Terraform](#2-infrastruktur-planen-und-erstellen) · [Domäne und CA](#3-domäne-einrichten) · [HPC und Jobs](#4-hpc-pack-installieren-und-jobs-prüfen) · [Zertifikatswechsel](#5-zertifikat-wechseln-und-erneut-testen) · [Abbau](#6-azure-ressourcen-löschen) · [Fehler und Wiederaufnahme](#fehler-und-wiederaufnahme)

Arbeite in einer PowerShell-Sitzung und stoppe beim ersten Fehler.

### 1. Umgebung vorbereiten

- Nutze ein isoliertes Testabonnement in Azure Public Cloud. Halte es von produktiven Netzen und bestehenden Domänen getrennt. Lege ein Budget und einen Löschtermin fest. Beachte das [Supportende von HPC Pack 2019](https://learn.microsoft.com/en-us/powershell/high-performance-computing/hpc-pack-2019-retirement-migration-guide?view=hpc19-ps).
- Installiere Git, [PowerShell ab 7.4](https://learn.microsoft.com/powershell/scripting/install/installing-powershell), [Azure CLI](https://learn.microsoft.com/cli/azure/install-azure-cli) und [Terraform](https://developer.hashicorp.com/terraform/install) ab 1.11.4 und unter 2.0. Die [Provider-Versionen](infra/versions.tf) sind festgelegt.
- Beginne in einem neuen, privaten Verzeichnis auf einem verschlüsselten Laufwerk. **Der Terraform-State enthält neun Kennwörter, mit CA01 zehn und mit CA01 und CL01 vierzehn.** Schütze auch Pläne, Sicherungen und das Verzeichnis `.lab` mit den privaten Schlüsseln. Deaktiviere Debug-Protokolle und PowerShell-Transkripte.

Wenn du noch keine Arbeitskopie hast, entpacke ein [geprüftes Quellarchiv](docs/Releases.md) im geschützten Verzeichnis. Alternativ genügt der aktuelle Stand des Standardbranches.

```powershell
git clone --depth 1 --single-branch https://github.com/slawak/hpc-azure.git
Set-Location ./hpc-azure
```

Starte alle weiteren Befehle im Stamm des Repositorys. Diese Prüfungen benötigen keine Azure-Anmeldung. Terraform lädt die Provider beim ersten Start.

```powershell
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
./tests/Run.ps1
terraform -chdir=infra fmt -check -recursive
terraform -chdir=infra init -backend=false -input=false -lockfile=readonly
terraform -chdir=infra validate
terraform -chdir=infra test '-filter=tests/lab.tftest.hcl'
```

Erwarte fünf erfolgreiche Terraform-Tests. Die [CI](.github/workflows/validate.yml) verwendet simulierte Azure-Ressourcen. Die [Abnahme in Azure](docs/Abnahme.md) steht noch aus.

<details>
<summary>Zusatztests für Installationsmedium, SQL und Linux mit gesperrten Unix-Sockets</summary>

Für die [Medienprüfung](research/medium.md) brauchst du das unveränderte Microsoft-ZIP, für die SQL-Syntaxprüfung die .NET-8-DLL von [ScriptDom](https://www.nuget.org/packages/Microsoft.SqlServer.TransactSql.ScriptDom/180.154.0). Passe die Pfade an. Unter Windows kannst du beim ersten Aufruf `-CheckAuthenticode` ergänzen.

```powershell
./tests/Run.ps1 -MediaPath '/path/HPCPack2019Update3-Full-v8364.zip'
./tests/Run.ps1 -ScriptDomDll '/path/lib/net8.0/Microsoft.SqlServer.TransactSql.ScriptDom.dll'
```

Bei gesperrten Unix-Sockets kannst du die [Loopback-Tests mit optionalem OpenTofu](research/loopback.md) auf einem isolierten Linux-System ohne Zugangsdaten ausführen. Die Community-Provider sind nur für diesen Test vorgesehen.

```powershell
./agent/tests/Test-ProviderModule.ps1 -LoopbackProviders
```

</details>

### 2. Infrastruktur planen und erstellen

Verwende für Terraform und PowerShell dasselbe Azure-Konto. Es wird Entra-Administrator des SQL-Servers. Starte ohne fremde `ARM_*`-Variablen und ohne lokale `.tfvars`-Dateien, die das gewählte Abonnement überschreiben könnten.

```powershell
az login --output none
$sub = Read-Host 'ID des Testabonnements'
az account set --subscription $sub
az account show --query '{name:name,id:id,tenant:tenantId}' -o table
$env:TF_VAR_subscription_id = $sub
```

Prüfe jetzt [Rechte, Ressourcenanbieter, Image und Quoten](infra/README.md#vor-dem-ersten-plan). Die [Standardwerte](infra/variables.tf) sehen vier `Standard_D4s_v5` in `swedencentral` vor. Dafür brauchst du 16 freie vCPUs der Dsv5-Familie und 16 freie regionale vCPUs.

```powershell
terraform -chdir=infra init -input=false -lockfile=readonly
terraform -chdir=infra plan '-out=lab.tfplan'
```

Kontrolliere Abonnement, Region, SQL-Administrator und Ressourcen im Plan. Er darf nur neue Laborressourcen enthalten. **Der nächste Befehl erzeugt Kosten und fragt beim gespeicherten Plan nicht erneut nach.**

```powershell
terraform -chdir=infra apply lab.tfplan
Remove-Item -LiteralPath ./infra/lab.tfplan
```

Lies nur die Ausgabe `lab` aus. Die VM-Namen enthalten die Labor-ID, zum Beispiel `<lab_id>-dc01`. Prüfe alle vier Namen und die private SQL-Adresse.

```powershell
$lab = terraform -chdir=infra output -json lab | ConvertFrom-Json
$id = $lab.lab_id
$lab | Format-List lab_id, resource_group, domain_fqdn, vm_names, sql_fqdn, sql_private_ip
```

### 3. Domäne einrichten

```powershell
./Invoke-Lab.ps1 -LabId $id -Action Domain
```

DC01 richtet die [Domäne und DNS](research/forest.md) ein. Danach treten HN01, CN01 und CN02 der Domäne bei. Warte auf **`State domain`**. Dann sind die [Beitritte](research/domain-join.md) geprüft und das auf 24 Stunden begrenzte Konto `hpcjoin` ist deaktiviert. Für die Installation verwendet das Skript `hpcsetup`, für die Jobs `hpcjob`.

#### Optionale Zertifizierungsstelle

Im [lokalen WSL-Profil](agent/LocalCodex.md) ist `CaTest` auf der separaten CA01 vor der Installation erforderlich. Die folgenden manuellen Befehle gelten für die Variante mit vier VMs. In [Versuch 04](docs/experiment-logs/20261219-04/README.md#where-the-ca-installation-failed) wollte Windows bei der CA-Einrichtung auf DC01 Stammvertrauen im AD veröffentlichen. Bei einer solchen Veröffentlichung den Versuch abbrechen.

Für selbstsignierte Zertifikate gehe direkt zu Schritt 4. Für eine eigene Stamm-CA mit Active Directory Certificate Services (AD CS) führe **vor der ersten Installation** diesen Schritt aus. Die Auswahl gilt für das gesamte Labor.

```powershell
./Invoke-Lab.ps1 -LabId $id -Action CaTest
$state = Get-Content ".lab/$id/state.json" -Raw | ConvertFrom-Json
$state.certificate_mode
$state.pki.probeState
```

Erwarte `Adcs` und `complete`. Alle drei HPC-Server müssen dasselbe Probezertifikat erst als gültig und nach der Sperrung als gesperrt erkennen. Der private CA-Schlüssel bleibt auf dem jeweiligen CA-Host. Für HPC wird ein separates Zertifikat ausgestellt.

[CA-Konfiguration](research/authority.md) · [Ausstellung und Sperrung](research/issuance.md) · [Vertrauen und Sperrlisten](research/trust.md)

### 4. HPC Pack installieren und Jobs prüfen

Prüfe die Lizenzbedingungen für das [Microsoft-Vollmedium](https://www.microsoft.com/en-us/download/details.aspx?id=108895). Verwende `-AcceptHpcLicense` nur, wenn du zustimmst.

```powershell
./Invoke-Lab.ps1 -LabId $id -Action Install -AcceptHpcLicense
```

`Install` erzeugt zuerst das gemeinsame Zertifikat v1. Die drei HPC-Server laden das ZIP selbst herunter und prüfen es. Nach dem [SQL-Setup](research/database.md) und der Installation starten zwei Jobs mit `hostname.exe` und `whoami.exe`. Bei Erfolg meldet das Skript **`State v1`**.

Lies nach jedem Test das letzte Jobpaar aus.

```powershell
$lastJob = Get-Content ".lab/$id/evidence.jsonl" | ForEach-Object { $_ | ConvertFrom-Json } |
    Where-Object action -eq 'Job' | Select-Object -Last 1
$lastJob.result.jobs | Format-Table job_id, target, hostname, allocated_nodes, identity, state, exit_code
```

Erwarte zwei verschiedene Job-IDs. Ziel, Hostname und zugewiesener Knoten müssen jeweils übereinstimmen, einmal für CN01 und einmal für CN02. Beide Jobs müssen unter `HPCLAB\hpcjob` mit `Finished` und Exitcode `0` enden.

### 5. Zertifikat wechseln und erneut testen

```powershell
./Invoke-Lab.ps1 -LabId $id -Action Rotate
./Invoke-Lab.ps1 -LabId $id -Action Test
```

`Rotate` verteilt v2, sperrt die Compute-Knoten vorübergehend für Jobs und schaltet nacheinander CN01, CN02 und HN01 um. Nach den Neustarts und erfolgreichen Jobs meldet das Skript **`State v2`**. `Test` startet zwei weitere Jobs. Prüfe die neuen IDs und Ergebnisse wie in Schritt 4.

Optional kannst du den Rückwechsel testen, solange du beiden Zertifikaten vertraust. Das Labor unterstützt genau diese beiden Generationen.

```powershell
./Invoke-Lab.ps1 -LabId $id -Action Rollback
./Invoke-Lab.ps1 -LabId $id -Action Rotate
```

**Entferne v1 erst nach erfolgreicher Prüfung.** Ab der Phase `retiring` ist kein Rückwechsel mehr möglich.

```powershell
./Invoke-Lab.ps1 -LabId $id -Action Retire
```

Mit AD CS sperrt das Skript zusätzlich v1 und prüft die Sperrung auf allen drei HPC-Servern. Nach den letzten erfolgreichen Jobs mit v2 entfernt es die lokale Datei `v1.pfx`. **`State done` beendet den Zertifikatswechsel. Die Azure-Ressourcen laufen weiter.**

<details>
<summary>Weitere Optionen für Zertifikate und automatisierte Durchläufe</summary>

- Bei vier VMs für AD CS ohne separate Probe ergänze beim ersten `Install` den Parameter `-CertificateMode Adcs`. Falls du `CaTest` gestartet hast, schließe die Probe zuerst ab.
- Für längere Läufe mit AD CS führe `Test` täglich, spätestens alle fünf Tage aus. Damit aktualisierst du bei Bedarf die Sperrliste auf den drei Servern. Es gibt keinen Hintergrunddienst dafür.
- Für einen vollständigen Lauf nach Terraform kannst du anstelle der Einzelschritte `./Invoke-Lab.ps1 -LabId $id -Action All -AcceptHpcLicense` verwenden. Das schließt die endgültige Entfernung von v1 ein. `All` unterstützt ebenfalls `-CertificateMode Adcs`. Im Zustand `done` startet ein erneuter Aufruf nur Prüfungen und Jobs.

[Steuerung der einzelnen Phasen](src/Workflow.ps1) · [Zertifikatsprofil](research/certificates.md) · [Prüfung der Zertifikate](research/validation.md)

</details>

### 6. Azure-Ressourcen löschen

Sichere die benötigten [Nachweise](docs/Abnahme.md) geschützt. Bestätige die Löschung erst, wenn der angezeigte Plan ausschließlich dieses Labor umfasst. Die Löschung entfernt auch alle Datenbanken, die Domäne und gegebenenfalls die CA.

```powershell
terraform -chdir=infra plan -destroy
terraform -chdir=infra destroy
terraform -chdir=infra state list
az group exists --subscription $lab.subscription_id --name $lab.resource_group
```

Die Ressourcenliste muss danach leer sein und `az group exists` muss `false` liefern. Prüfe auch nach einem abgebrochenen Aufbau die Ressourcen im Abonnement. Wenn du nur die VMs stoppst, zahlst du weiter für SQL, Datenträger und Netzwerk. Lösche die lokalen Schlüssel und State-Kopien erst nach der Kontrolle.

## Fehler und Wiederaufnahme

Verwende dieselbe Arbeitskopie, denselben Terraform-State und das Journal `.lab/<lab_id>/state.json`. Starte keine parallelen Aktionen. Nach einem Shellwechsel gehst du so vor.

1. Setze die beiden PowerShell-Variablen zur Fehlerbehandlung aus Schritt 1.
2. Melde dich wie in Schritt 2 am selben Abonnement an. Überspringe `plan` und `apply`.
3. Lies `$lab` und `$id` erneut aus und vergleiche die Labor-ID mit deinem Journal.

**Bei `pending.json` ist unklar, ob noch ein Befehl in der VM läuft.** Prüfe zuerst seinen Status.

```powershell
$pending = Get-Content ".lab/$id/pending.json" -Raw | ConvertFrom-Json
if ($pending.node -notin 'DC01','CA01','HN01','CN01','CN02' -or
    $pending.node -notin $lab.vm_names.PSObject.Properties.Name -or
    $pending.command -notmatch '^hpc-[a-z]+-[a-f0-9]{12}$') { throw 'Eintrag prüfen' }
. ./src/Azure.ps1
$vm = Get-LabVmUri -Lab $lab -Node $pending.node
$uri = "$vm/runCommands/$($pending.command)" + '?api-version=2025-04-01&$expand=instanceView'
$status = Invoke-LabArm -Method GET -Subscription $lab.subscription_id -Uri $uri
$status.properties.instanceView | Select-Object executionState, exitCode
$status.properties.provisioningState
```

Auch nach einem Timeout oder HTTP 404 kann der Prozess noch laufen. Gleiche Azure-Status, Prozesse in der VM und [Nachweise der betroffenen Phase](docs/Abnahme.md#fehler-eingrenzen) ab. Erst nach eindeutigem Abschluss darfst du den Run Command in Azure entfernen und `pending.json` geschützt umbenennen.

Setze eine unterbrochene PowerShell-Aktion nach der Klärung mit demselben Aufruf fort. Schließe eine angefangene CA-Probe mit `CaTest`, einen Rückwechsel mit `Rollback` und die Phase `retiring` mit `Retire` ab. Verwende nach einem VM-Austausch ein neues Labor.
