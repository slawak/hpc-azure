# Lauf 08 mit Microsoft Configuration Manager

Mit `McmStandard24` prüfst du, ob sich **HPC Pack 2019 Update 3, Build 6.3.8364.0**, über Configuration Manager verteilen lässt. Der Ablauf folgt [Lauf 07B](../docs/experiment-logs/20261220-07/README.md). Der Cluster startet mit einem Zertifikat der eigenen CA. Er muss nach dem Wechsel auf einen neuen Schlüssel erneut Jobs auf beiden Compute-Knoten ausführen.

**Im Labor erfolgreich abgeschlossen.** Der [Abschlussbericht](../docs/experiment-logs/20261221-08/README.md) dokumentiert alle 39 Schritte mit 64 bestätigten Gerätezuweisungen. Installation, sechs Neustarts, der vollständige Wechsel von v1 auf v2 und 14 Jobs mit 90 erfolgreichen Tasks sind belegt. Der Betrieb musste unter anderem die Richtlinienzustellung, den SQL-Aufbau und die Verifikation des Heads korrigieren. Die [Auswertung](Review.md) zeigt, welche Nachweise zur unbeaufsichtigten Wiederholung noch fehlen.

Für eine vorhandene Site stehen die [drei Clusterpakete](../sccm/README.md) und ein [eigenständiges Paket für die HPC Client Utilities](../sccm/docs/Betrieb-Client.md) bereit. Dieses Labor verwendet ein gemeinsames Paket. Seine Ergebnisdateien gelten für den hier beschriebenen Aufbau mit dem 8364-Vollmedium. Bei einem eigenen In-place-Test von 8363 die [Unterschiede zwischen Vollinstallation und KB5134825](../research/versions-8363-8364.md#konsequenzen-für-die-abnahme) berücksichtigen.

## Ausführungsweg wählen

- **[WSL-Agent mit eigenem Profil hpc-mcm](agent/README.md)**. Der Betreiber gibt Medien, Laborgruppe und befristete Rechte frei. Der Agent baut die Umgebung ohne Bastion auf, steuert die Site, prüft die Ergebnisse und entfernt die Arbeitsressourcen. Der Betreiber kontrolliert den Entzug und den endgültigen Abbau.
- **Manueller Betrieb**. Die folgenden Abschnitte beschreiben die einzelnen Arbeiten im Betreiberterminal und auf den Windows-Servern. Sie erklären auch die Schritte, die der Agent übernimmt.

Je Versuch nur einen Weg wählen. Die Server, das [Paketformat](common/Package.ps1), die Tasksequenzen und die Abnahmekriterien sind gemeinsam.

## Wie der manuelle Lauf funktioniert

1. Der Betreiber stellt sieben Windows-Server mit Terraform bereit. Eine eigenständige Azure Logic App überwacht den Löschtermin der Laborgruppe.
2. Der Betreiber richtet die Domäne, die beiden SQL-Instanzen, die Site H08 und vier Clients ein. Die CA bleibt außerhalb der Domäne.
3. Configuration Manager verteilt ein gemeinsames Paket. Die Clients prüfen die Zertifikate, initialisieren die HPC-Datenbanken, installieren HPC, wechseln die Bindungen und prüfen den Cluster mit echten Jobs.
4. Der Betreiber vergleicht die Nachweise auf CM01, exportiert die Ergebnisse und prüft den vollständigen Abbau.

| Host | Aufgabe | MCM-Ziel | vCPUs |
|---|---|---|---:|
| DC01 | AD DS und DNS für `hpc.test` | Nein | 2 |
| CA01 | Eigenständige AD-CS-Stamm-CA in einer Arbeitsgruppe | Nein | 2 |
| CM01 | Primäre Site H08, Management Point, Distribution Point und eigene Site-Datenbank | Koordinator | 4 |
| SQL01 | SQL Server 2022 für die sieben HPC-Datenbanken | Ja | 4 |
| HN01 | Head Node, Scheduler und Zugriff auf SQL01 | Ja | 4 |
| CN01 und CN02 | Zwei Compute-Knoten | Ja | 2 × 4 |

Der direkte [PowerShell-Weg](../README.md) bleibt separat nutzbar. Lauf 08 nutzt seinen eigenen Terraform-State, eigene Ressourcen und eigene Journale. Für diesen Lauf weder `Invoke-Lab.ps1` noch den Zugang von `VisualStudio50` verwenden. Die Rollen aus Lauf 06/07 bleiben unverändert. Für die automatisierte Variante vergibt der Betreiber einen [eigenen, befristeten Zugang](agent/access/Access.md).

## 1. Vor dem Start

- Auf einem geschützten Windows-Rechner PowerShell 7.4 oder neuer, Terraform 1.11.4 und Azure CLI bereitstellen. Auf den Servern mit erhöhter 64-Bit-Windows-PowerShell 5.1 arbeiten. Die Beispiele beginnen im Stamm der jeweiligen Arbeitskopie.
- Das [HPC-Vollmedium](https://www.microsoft.com/en-us/download/details.aspx?id=108895), SQL Server 2022, das SqlServer-Modul, die MCM-Evaluierungsbaseline und die passenden ADK-, WinPE- und Setup-Dateien gemäß [Medienliste](site/README.md) vorbereiten. Lizenzbedingungen, Versionskombinationen und Signaturen vorab prüfen. Keine Installationsmedien in Git ablegen.
- Ein vertrauenswürdiges Codesignaturzertifikat mit privatem Schlüssel auf dem Betreibergerät bereitstellen. Die Vertrauenskette und den Herausgeber auf allen vier Zielgeräten freigeben. Auch das Microsoft-DBA-Skript muss in der gewählten Richtlinie ausführbar sein. Der Signaturschlüssel bleibt beim Betreiber.
- Zuerst [lokal testen](Review.md). Erst danach [Kosten, Kontingente und Löschtermin prüfen und Terraform ausführen](infra/README.md). In Sweden Central müssen 24 regionale vCPUs frei sein, davon 12 DSv5 und 12 Dasv7. Bei 50 regionalen vCPUs dürfen also höchstens 26 anderweitig belegt sein. Für den beschriebenen RDP- und Dateitransferweg das kostenpflichtige Bastion Standard aktivieren. Voreinstellung ist aus.
- Die Frist läuft bereits während des Aufbaus. Medien vorbereiten, bevor der Timer startet. Vor jedem längeren Abschnitt die Restlaufzeit prüfen. Der Timer berücksichtigt keine laufenden Aufträge. Im ersten Versuch waren einschließlich Fehlerbehebung rund 11½ Stunden und eine Zugangsverlängerung nötig. Die Kosten und die Dauer eines störungsfreien Laufs separat ermitteln.

## 2. Domäne vorbereiten

Nach dem Apply in derselben Betreibersitzung fortfahren. `$lease` stammt aus der [Infrastrukturanleitung](infra/README.md). Die vollständige Terraform-Ausgabe enthält **Kennwörter im Klartext**. Für `$private` ein neues Verzeichnis auf einem verschlüsselten lokalen Laufwerk außerhalb des Checkouts verwenden. Kein Cloud-Sync, keine Transkripte oder Debugprotokolle.

```powershell
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
$runId = [guid]::NewGuid().ToString('N')
$labId = $lease.ResourceGroupName.Substring(3)
$private = Join-Path $env:LOCALAPPDATA "Hpc08-$runId"
if (Test-Path -LiteralPath $private) { throw 'Use an empty location.' }
$null = New-Item -ItemType Directory -Path $private
$me = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
icacls.exe $private /inheritance:r /grant:r "*$($me):(OI)(CI)F" '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-544:(OI)(CI)F'
$runtime = (New-Item -ItemType Directory -Path "$private\runtime").FullName
$out = (New-Item -ItemType Directory -Path "$private\packages").FullName
$inventory = Join-Path $private 'run08-inventory.json'
terraform -chdir=mcm/infra output -json | Set-Content -LiteralPath $inventory -Encoding utf8NoBOM
./mcm/Initialize-McmDomain.ps1 -InventoryPath $inventory -RuntimePath $runtime -RunId $runId -ConfirmLab $labId
```

[Initialize-McmDomain.ps1](Initialize-McmDomain.ps1) nutzt Azure Managed Run Command für AD, Domänenbeitritte und die Transportzertifikate. Die drei HPC-Mitglieder verwenden den [bestehenden AD-Ablauf](../src/Workflow.ps1). Für CM01 und SQL01 gibt es eine [eigene OU mit vorübergehender Delegierung](bootstrap/Join.ps1). Das Skript deaktiviert das Beitrittskonto und prüft DNS, Domäne und Setup-Identität. Lauf-ID, Pfade und Lease-Daten privat festhalten. Bei einem Abbruch zuerst offene Befehle und Journale abgleichen. Für eine Wiederaufnahme dieselben Werte verwenden.

## 3. Site und Clients einrichten

Befolge die [Site-Anleitung bis einschließlich Validate](site/README.md). Die lokale SQL-Instanz auf CM01 dient ausschließlich der Site. SQL01 bleibt bis zum Schritt `05-sql` ohne HPC-Kataloge. Das TLS-Zertifikat von SQL01 ist unabhängig von den HPC-Zertifikaten.

Auf CM01 die geprüften Skripte aus `mcm/site`, `mcm/common`, `mcm/orchestration` und `mcm/pki/Import-CertDrop.ps1` mit gleicher Ordnerstruktur ablegen. Die privaten Betreiberdaten bleiben auf dem Betreiberrechner. Für den Site-Administrator `HPCLAB\McmAdmin` gilt `credentials.value.mcm_admin_password`, für lokale Administratoren das jeweilige `credentials.value.vm_passwords`. Keine Kennwörter in die Kommandozeile schreiben.

Auf CM01 unter `HPCLAB\McmAdmin` aus dem Stamm dieser Skriptkopie die vier Geräte prüfen und die [geschützten Freigaben](orchestration/README.md) einmalig einrichten.

```powershell
$validatedDevices = @(& 'C:\Program Files\Hpc08SiteScripts\Initialize-Site.ps1' -Phase Validate)
$validatedDevices | Format-Table
.\mcm\orchestration\Initialize-McmShares.ps1
```

## 4. Paket bauen und übernehmen

Auf dem Betreiberrechner das [Paket](New-McmPackage.ps1) nur bei freigegebenen Lizenzbedingungen erzeugen. Das Skript kopiert sieben [Gastskripte aus Lauf 07](../src/guest/), die Adapter und das geprüfte ZIP. Die Tasksequenzen erhalten Skripte mit Unicode-Kodierung. Die Signatur erfolgt vor der Berechnung der Prüfsummen.

```powershell
$media = Read-Host 'Lokaler Pfad zum 8364-Vollmedium als ZIP'
$signer = Read-Host 'Fingerabdruck des Codesignaturzertifikats'
$package = ./mcm/New-McmPackage.ps1 -InventoryPath $inventory -RunId $runId -MediaPath $media `
    -OutputDirectory $out -SigningThumbprint $signer -AcceptHpcLicense
$package | Format-List
```

Nur den Ordner `$package.SourcePath` nach `C:\ProgramData\HpcMcm08\Source\<RunId>` auf CM01 kopieren. Zielrechte erben lassen. `RunId`, `Revision` und `LastStep` separat aus der vertrauenswürdigen Betreiberkonsole als `$runId`, `$revision` und `$lastStep` auf CM01 übernehmen. Die [Paketprüfung](common/Content.ps1) blockiert abweichende Dateien. Kennwörter, Terraform-Ausgaben, PFX und verschlüsselte Übergaben gehören nie ins Paket.

Für eine isolierte, bewusst unsignierte Laborprobe gibt es anstelle von `-SigningThumbprint` den Schalter `-AllowUnsignedLabScripts`. Er ist auch für jede Freigabe auf CM01 erforderlich. Damit läuft der betreffende PowerShell-Schritt mit Bypass. Diesen Modus getrennt von einer Abnahme unter `AllSigned` auswerten.

## 5. Tasksequenzen ausführen

Auf CM01 zuerst die **Vorschau** aus der [Steuerungsanleitung](orchestration/README.md) aufrufen. Die folgende Tabelle verbindet deren einzelne Freigaben mit den erforderlichen [Zertifikatsübergaben](pki/README.md). Der Betreiber arbeitet auf dem Betreiberrechner, der Site-Administrator auf CM01 und der lokale Datenbankadministrator auf SQL01.

| Reihenfolge | Voraussetzung und Handlung | Freigabe auf CM01 |
|---|---|---|
| 1 | Drei verschlüsselte `Access`-Dateien getrennt vom Paket übertragen und importieren | Bis `01-preflight`. Alle vier Geräte müssen bestehen |
| 2 | Betreiber erzeugt `Probe`. Die drei Übergaben auf CM01 importieren | Bis `02-probe`. Auf allen HPC-Knoten muss die Probe gültig sein |
| 3 | Betreiber gleicht die drei Belege ab und bestätigt `Issue`. Die CA sperrt die Probe. Neue Sperrliste, v1 und v2 übertragen | Bis `04-stage`. Alle drei Geräte müssen die Sperrung erkennen und v1 importieren |
| 4 | Auf SQL01 die [temporären SQL-Rechte](Sql.md) mit `EnableSqlInit` freigeben | Nur bis `05-sql`. Sieben leere Datenbanken und Rechteentzug nachweisen |
| 5 | Auf SQL01 **auch bei Abbruch** `RevokeSqlInit` ausführen. Erst nach bestätigtem Entzug fortfahren | Bis `$lastStep`. Standard ist `39-machine-sql` |

Der [Plan](common/Plan.ps1) umfasst im Standard **39 Schritte mit 64 gerätebezogenen Tasksequenzen**. Mehrere Geräte dürfen denselben Schritt parallel bearbeiten. Der nächste Schritt beginnt erst, wenn Site-Status und zugehörige Gerätebelege übereinstimmen. Setup und Bindungswechsel verwenden den nativen MCM-Neustart mit anschließender Prüfung des Bootzeitpunkts.

| Schritte | Was Configuration Manager ausführt |
|---|---|
| 06–13 | Head installieren, SQL prüfen, Cluster konfigurieren, CN01 und CN02 nacheinander installieren, Bindungen und Mitgliedschaft prüfen, erste gezielte Jobs starten |
| 14–21 | Unter v1 Dienste, Bindung und Datenbanken prüfen. Gezielte Jobs, automatische Zuteilung, acht Tasks und Parameter-Sweep ausführen. SQL-Zugriff als Computerkonto testen |
| 22–31 | v2 bereitstellen, Computes offline nehmen, CN01, CN02 und HN01 nacheinander umstellen, Dienste, Bindung und Datenbanken prüfen, Computes freigeben, gezielte Jobs wiederholen |
| 32–39 | Unter v2 alle Prüfungen aus 14–21 wiederholen. Die [Auftragsfolge aus 07B](../docs/experiment-logs/20261220-07/B/jobs.csv) ist die Referenz |

Die [HPC-Details](Hpc.md) beschreiben die Prüfkriterien. Beim Paketbau ergänzt `-ExerciseRollback` einen Rückwechsel auf v1 und erneut auf v2. `-Retire` fügt nach dem letzten SQL-Test eine Freigabe vor dem lokalen Entfernen von v1 hinzu. Bei `Issue` erlaubt `-SelfSignedV1` eine verkürzte Migration von selbstsignierter v1 auf CA-signierte v2. Nur die Probe wird bei der CA gesperrt.

## 6. Auswerten und abbauen

Vor dem Löschtermin die [Ergebnisse exportieren](Results.md). Im Standardlauf müssen **14 Jobs mit 90 Tasks und 6 bestätigte Neustarts** belegt sein. Nur die geprüften Dateien `summary.json`, `jobs.csv` und `reboots.csv` zur Auswertung weitergeben. Bei fehlenden Belegen bleibt die Abnahme offen.

Anschließend [Laborgruppe, Timer und Rolle entfernen und prüfen](infra/README.md#4-abbau-nachweisen). Wenn der Timer die Laborgruppe bereits gelöscht hat, kein weiteres Apply ausführen. Die Betreibergruppe und die Rolle müssen separat entfernt werden.
