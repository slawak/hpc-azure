# Lauf 08 über die Site H08 steuern

Dieser Pfad ist für die isolierte Testsite auf CM01 vorgesehen. Ein Lauf belegt die Site bis zum Abbau des Labors. Der Ablauf verwendet das Paket als gemeinsame Inhaltsquelle. Für jedes Ziel einer Planzeile gibt es eine eigene benutzerdefinierte Tasksequenz mit einer eigenen Bereitstellung. Dadurch kann CM01 eine Meldung eindeutig einem Gerät und einem Schritt zuordnen.

## 1. Voraussetzungen prüfen

- Auf CM01 als `HPCLAB\McmAdmin` eine erhöhte Windows PowerShell 5.1 (64 Bit) öffnen. Den geprüften Checkout aus der Sicht des Betreibers verwenden, getrennt von der Paketquelle.
- Die Site muss die vier genehmigten Clients mit eindeutigen ResourceIDs kennen. Die [Site-Prüfung](../site/) liefert die IDs. Standortzuweisung, Management Point, Verteilungspunkt, Boundary Group und Richtlinienabruf vor dem ersten Lauf prüfen. Beim signierten Paket die Signaturkette und den Herausgeber auf allen Clients vorab als vertrauenswürdig einrichten.
- Den automatischen Abbau unabhängig vom Koordinator sicherstellen. Nach Ablauf einer Bereitstellung können bereits gestartete Tasksequenzen noch laufen. Zeit für erneute Anmeldung, Inhaltstransfer und Abbau einplanen.

## 2. Freigaben einmalig einrichten

Aus dem Stamm des Checkouts vor der ersten Übergabe von Material ausführen.

```powershell
.\mcm\orchestration\Initialize-McmShares.ps1
```

Der Schritt verlangt einen neuen Ordner `C:\ProgramData\HpcMcm08`. Er setzt geschützte NTFS-Berechtigungen und erzwingt SMB-Verschlüsselung. Keinen vorhandenen Ordner als neuen Lauf verwenden.

| Verzeichnis unter HpcMcm08 | Zugriff |
|---|---|
| `Source\<RunId>` | Paket des Betreibers. Zugriff über `\\CM01.hpc.test\Hpc08Source$` für CM01$ und Administratoren nur lesend |
| `Evidence\<Node>` | Zugehöriges Computerkonto schreibt seine Belege über `\\CM01.hpc.test\Hpc08$` |
| `Evidence\private\<Node>` | Zugehöriges Computerkonto liest hier die für dieses Gerät verschlüsselten Übergaben. Administratoren auf CM01 stellen sie lokal zu |
| `Ledger` | Lokales Journal für Administratoren und SYSTEM. Kein Zugriff für Clientcomputer |

Das mit [New-McmPackage.ps1](../New-McmPackage.ps1) erzeugte Verzeichnis als Kopie mit geerbten Berechtigungen lokal in `Source` ablegen. Keine ACLs aus der Quelle übertragen. Die freigegebene Revision auf getrenntem Weg aus dem Build übernehmen. Die Zugangsumschläge für die HPC-Knoten vor Preflight einspielen.

## 3. Kontrolliert freigeben

Die Variablen aus der Paketfreigabe und den geprüften Ergebnissen der Site-Phase Validate setzen. Vor der ersten Bereitstellung alle vier Zuordnungen mit der Konsole abgleichen.

```powershell
$ids = @{}
foreach ($device in $validatedDevices) {
    $ids.Add($device.Name, [int]$device.ResourceID)
}
$params = @{
    SourcePath = "C:\ProgramData\HpcMcm08\Source\$runId"
    ExpectedRevision = $revision
    ResourceId = $ids
}
$rollout = '.\mcm\orchestration\Invoke-McmRollout.ps1'
& $rollout @params -ThroughStepId $lastStep
```

Ohne `-Execute` prüft das Skript die lokalen Dateien und zeigt die geplanten Schritte bis zum gewählten Ziel. Es kontaktiert die Site erst mit `-Execute`. Ein explizit unsigniertes Laborpaket erfordert bei jeder Freigabe den zusätzlichen Schalter `-AllowUnsignedLabScripts`. Diese Option verwendet Bypass nur im PowerShell-Schritt eines solchen Pakets.

Die folgenden Aufrufe jeweils einzeln nach der zugehörigen Bedienhandlung ausführen. `$lastStep` ist LastStep aus dem Paketbau. Für die erste Freigabe keine früheren Bereitstellungen oder Statusmeldungen übernehmen.

| Zeitpunkt | Aufruf auf CM01 |
|---|---|
| Alle vier Zielgeräte genehmigt | `& $rollout @params -ThroughStepId 01-preflight -Execute` |
| [PKI](../pki/) hat das gültige Probeobjekt bereitgestellt | `& $rollout @params -ThroughStepId 02-probe -Execute -Resume` |
| Probe gesperrt, neue CRL und verschlüsselte Zertifikate bereitgestellt | `& $rollout @params -ThroughStepId 04-stage -Execute -Resume` |
| Auf SQL01 die kurzzeitige Initialisierungsberechtigung aktiviert | `& $rollout @params -ThroughStepId 05-sql -Execute -Resume` |
| Auf SQL01 den Rechteentzug geprüft | `& $rollout @params -ThroughStepId $lastStep -Execute -Resume` |

Bei optionaler Stilllegung pausiert der Ablauf auch nach der SQL-Prüfung im Anschluss an den zweiten Sweep. Vor dem erneuten Aufruf mit demselben Ziel die Belege, die aktuelle Bindung und die Freigabe zur Stilllegung prüfen. Ein PauseAfter-Schritt hält beim erstmaligen Abschluss selbst dann an, wenn das gewählte Ziel weiter hinten liegt.

## 4. Ergebnisse und Störungen

Der Koordinator prüft den Paketpfad, die Quellversion am Verteilungspunkt und die vier direkten Zuordnungen. Er erzeugt keine breiten Sammlungsregeln. Die Sammlung Alle Systeme begrenzt lediglich die neu angelegte Ein-Gerät-Sammlung. Nur diese Ein-Gerät-Sammlung erhält eine verpflichtende Client-Bereitstellung.

Ein angeforderter Neustart gehört zur Tasksequenz. Der Gast prüft den Rückgabecode, schreibt seinen lokalen Zustand und gibt bei erlaubtem Ergebnis 0 an den Schritt zurück. Beim anschließenden Restart Computer wählt Configuration Manager die installierte Windows-Instanz. Erst nach Verify mit geändertem Bootzeitpunkt entsteht der endgültige Beleg.

Jede neue Planzeile wartet auf den Status 1 je Gerät und den zugehörigen JSON-Beleg. Status 5, eine unpassende Identität, ein unbekannter Zustand oder ein abgelaufenes Wartefenster stoppen den Ablauf. Das Fenster beträgt standardmäßig 60 Minuten je Bereitstellung. Der Richtlinienimpuls kann den Abruf beschleunigen. Er bestätigt keinen Erfolg.

Bereits beim ersten Preflight in der Konsole die Anzeige und die Gerätezuordnung mit den Einträgen in `Ledger` vergleichen. Auf dem Client `smsts.log`, `PolicyAgent.log` und `CAS.log` prüfen. Auf CM01 bei Bedarf `distmgr.log` und `SMSProv.log` prüfen. Protokolle nicht ungeprüft veröffentlichen.

Bei Abbruch nach dem Speichern der Startabsicht sucht `-Resume` nur die bestehende Bereitstellung. Fehlt diese, muss der Betreiber den Zustand abgleichen. Ein fehlgeschlagener Schritt wird nicht automatisch neu zugewiesen. Bei abgebrochener SQL-Initialisierung die temporären Rechte unmittelbar auf SQL01 zurücknehmen. Eine abgebrochene Erstverteilung vor Anlage des Site-Journals verlangt ebenfalls einen manuellen Abgleich. Bei unklarem Zustand das isolierte Labor abbauen und frisch beginnen.

Das Journal schützt vor versehentlichen Wiederholungen und erkennt nachträgliche Änderungen an archivierten Belegen. Ein lokaler Administrator eines Clients kann innerhalb seiner eigenen Gerätegrenze falsche Meldungen erzeugen. Das Verfahren setzt deshalb kontrollierte Testmaschinen und Administratoren voraus.

## 5. Prüfung und Referenzen

`Test-Orchestration.ps1` prüft die Ablaufsteuerung in einer lokalen Simulation mit künstlichen Geräte-, Site- und Zertifikatsdaten. Die Simulation prüft keine echten Cmdlets des Site-Providers, keine SMB-ACLs und keine Neustarts. Diese Punkte bei der ersten Abnahme auf Windows einzeln belegen.

- [PowerShell-Schritt aus Paket](https://learn.microsoft.com/en-us/powershell/module/configurationmanager/new-cmtssteprunpowershellscript?view=sccm-ps)
- [Neustart über die Tasksequenz](https://learn.microsoft.com/en-us/powershell/module/configurationmanager/new-cmtsstepreboot?view=sccm-ps)
- [Bereitstellung und Ablaufdatum](https://learn.microsoft.com/en-us/powershell/module/configurationmanager/new-cmtasksequencedeployment?view=sccm-ps)
- [Status pro Gerät](https://learn.microsoft.com/en-us/intune/configmgr/develop/reference/core/servers/configure/sms_classicdeploymentassetdetails-server-wmi-class)
- [Status auf dem Verteilungspunkt](https://learn.microsoft.com/en-us/intune/configmgr/develop/reference/core/servers/configure/sms_packagestatusdistpointssummarizer-server-wmi-class)
