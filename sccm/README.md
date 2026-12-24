# HPC Pack 2019 mit Microsoft Configuration Manager verteilen

Dieses Verzeichnis enthält die vollständigen Paketquellen für **HPC Pack 2019 Update 3, Build 6.3.8364.0, auf Windows Server 2025 x64**. Ein gemeinsamer Paketstand unterstützt einen Head und zwei bis acht Compute-Knoten mit einem dedizierten SQL Server. Nach der Installation bleiben die Werkzeuge für Prüfung, Zertifikatswechsel, Rückwechsel und Jobabnahme verfügbar.

Das aktuelle Produkt heißt [Microsoft Configuration Manager](https://learn.microsoft.com/de-de/lifecycle/products/microsoft-configuration-manager), hier als MCM abgekürzt. SCCM steht für die frühere Bezeichnung System Center Configuration Manager. Der Verzeichnisname `sccm/` bleibt als Einstieg erhalten. Die PowerShell-Schnittstellen heißen ConfigurationManager und ConfigMgr.

**Im MCM-Labor belegt** sind Installation und Wechsel zwischen zwei CA-Zertifikaten mit einem Head und zwei Computes. Die [Ergebnisse](https://github.com/slawak/hpc-azure/blob/2717840293c8cf4de9f604dc09ad84215ee70a24/docs/experiment-logs/20261221-08/README.md) umfassen sechs Neustarts und 90 erfolgreiche Tasks in 14 Jobs. Das Labor nutzte ein gemeinsames Paket und erforderte manuelle Eingriffe.

**Für die vier Pakete steht die Abnahme auf einer realen Site noch aus.** Der [Prüfplan für Lauf 10](docs/Run10.md) umfasst auch Rückwechsel, externe Zertifikate und im erweiterten Profil die Stilllegung. Die Offline-Tests erzeugen keine Azure-Ressourcen.

**Auf CL01 belegt** sind die [Installation per PowerShell und drei Jobs](https://github.com/slawak/hpc-azure/blob/fdf0097f2dd1716642852295bc6e8ed489f76986/docs/experiment-logs/20261222-09/README.md) mit CA-Vertrauen. Für die Clientfreigabe fehlen unter anderem die eindeutige Ablehnung des zweiten Kontos und die Prüfung nach der Rotation.

## Drei Clusterpakete und ein eigenständiges Clientpaket

| Paket | Ziel | Aufgabe | Betriebshandbuch |
|---|---|---|---|
| Management | Dedizierte Verwaltungsstation | Zertifikate erzeugen und importieren, Aufträge signieren, MCM steuern und Belege prüfen | [Markdown](docs/Betrieb-Management.md) · [PDF](docs/Betrieb-Management.pdf) |
| Operations | Head und alle Computes | Lokale Werkzeuge installieren, Zertifikate bereitstellen, wechseln und kontrollieren, SQL und Jobs prüfen | [Markdown](docs/Betrieb-Operations.md) · [PDF](docs/Betrieb-Operations.pdf) |
| Setup | Head und alle Computes | Signiertes Microsoft-Vollmedium prüfen, still installieren, lokale Wiederholung sperren und nach Neustart verifizieren | [Markdown](docs/Betrieb-Setup.md) · [PDF](docs/Betrieb-Setup.pdf) |
| Client | Separater Domänenrechner | Ausschließlich Client Utilities unter SYSTEM installieren und prüfen. Benutzer melden sich zur Jobabnahme separat an. | [Markdown](docs/Betrieb-Client.md) · [PDF](docs/Betrieb-Client.pdf) |

Das **[Designhandbuch](docs/Design.md) · [PDF](docs/Design.pdf)** erläutert Topologie, Vertrauensgrenzen, Abhängigkeiten, Berechtigungen und Fehlerbehandlung.

## Bei Störungen und Rückwechsel

| Situation | Anlaufstelle |
|---|---|
| Die betroffene Tasksequenz in der Konsole finden | [Management, Abschnitte 7 und 8](docs/Betrieb-Management.md) erläutert die Zuordnung von Plan, Tasksequenz, Bereitstellung und Gerätebeleg. |
| Setup, SQL-Initialisierung oder Neustart unterbrochen | [Setup, Abschnitte 5 und 8](docs/Betrieb-Setup.md) führt durch die einzelnen Installationsschritte, die Diagnose und den Wiederanlauf. |
| Zertifikatswechsel abgebrochen, aktueller Stand unklar | [Operations, Abschnitt 8.4](docs/Betrieb-Operations.md#84-recovery-nach-einem-unterbrochenen-wechsel) unterscheidet den Verlust der Beobachtung vom Fehler am Gerät. Bei gemischten Bindungen keinen weiteren Wechsel beauftragen. |
| Vollständig abgenommene Generation B auf A zurückführen | [Operations, Abschnitt 6.2](docs/Betrieb-Operations.md#62-rückwechsel-von-b-nach-a) beschreibt die Voraussetzungen, die Befehle und die Freigabe vor und nach den Neustarts. |

Der [Entscheidungsbaum](docs/Recovery.png) fasst die Wahl zwischen Wiederaufnahme, Reparatur und Zertifikats-Rollback zusammen. `-Through` ist eine Ausführungsgrenze und kann Bereitstellungen anlegen. Ein aktiver Vorgang bleibt auch nach Zeitablauf gesperrt. Keine Auftragsdateien oder Marker löschen, um einen neuen Plan zu erzwingen.

## Nur die Client Utilities installieren

Für einen bereits eingerichteten Cluster mit CA-Zertifikat reicht ein eigener Build. CL01 benötigt einen MCM-Client, öffentliches CA-Vertrauen und Zugriff auf den Head. CL01 erhält keine Clusterrolle, keine SQL-Anmeldung und keinen privaten HPC-Schlüssel.

```powershell
.\Build.ps1 -ClientPath .\examples\Client.json -CheckOnly
```

[Clientprofil](examples/Client.json) und [Site-Ziel](examples/Site-Client.json) anpassen. Das [Clienthandbuch](docs/Betrieb-Client.md) beschreibt den signierten Build, die Veröffentlichung über [Publish-HpcClient](ConfigMgr/Client.ps1), die Tasksequenz mit bedingtem Neustart, den getrennten Benutzertest und die Wiederherstellung. Hierfür ist keine Veröffentlichung der drei Clusterpakete erforderlich.

## Cluster installieren und ersten Job starten

1. **Stand übernehmen.** `sccm/` kann einzeln kopiert werden. Alle folgenden Kommandos starten in diesem Verzeichnis. Den freigegebenen Git-Commit und alle betrieblichen Prüfsummen getrennt dokumentieren.
2. **Umgebung vorbereiten.** Domäne und DNS, MCM-Site, Clients, SQL-Standardinstanz mit sieben vorbereiteten Datenbanken, Firewalls und Dienstkonten gemäß [Setup](docs/Betrieb-Setup.md) abnehmen. Die Umgebung wird durch die Pakete nicht angelegt.
3. **Inventar festlegen.** [Cluster.json](examples/Cluster.json) und [Site.json](examples/Site.json) bzw. [Cluster-8.json](examples/Cluster-8.json) und [Site-8.json](examples/Site-8.json) in ein privates Arbeitsverzeichnis kopieren. Alle Beispielwerte ersetzen. Gerätesammlungen und Zugriff auf die [verschlüsselte Übergabe](docs/Transport.md) prüfen.
4. **Prüfen und bauen.** Auf einer vertrauenswürdigen Windows-Signierstation das [Vollmedium von Microsoft](https://www.microsoft.com/en-us/download/details.aspx?id=108895) bereitstellen. [Build.ps1](Build.ps1) erzeugt aus geprüften Dateien je einen Ordner Setup, Operations und Management sowie die gemeinsame `Release.json`.
5. **Veröffentlichen.** Nach unabhängiger Bestätigung des Release-Hashs das gesamte Ergebnis in eine neue geschützte UNC-Quelle übernehmen. [Publish-HpcRelease](ConfigMgr/Publish.ps1) verteilt die drei Pakete und weist zuerst nur die Management-Werkzeuge der vorgesehenen Station zu. Siehe [Management, Abschnitte 3 und 4](docs/Betrieb-Management.md).
6. **Installieren.** Auf der Verwaltungsstation die erste gemeinsame Generation erstellen und `New-HpcOrders -Mode Install` mit allen erforderlichen Parametern verwenden. Den öffentlichen Plan prüfen. Den Hash unabhängig bestätigen und mit `Invoke-HpcRollout` verteilen. Bei 1+2 kann der Betreiber mit `-Through 3` vor dem ersten Setup pausieren.
7. **Abnehmen.** Installationsstatus, Gerätebelege, SQL-Proben und Jobresultate prüfen. Erst nach vollständigem Abschluss die betriebliche Freigabe erteilen.
8. **Betreiben.** Für `Stage`, `Rotate`, `Rollback`, `Validate` und `Retire` die passenden Aufträge ausstellen und mit [Invoke-HpcOperations](docs/Betrieb-Operations.md) starten. Diese Befehle verwenden die installierten Werkzeuge und den geschützten SMB-Austausch. MCM verteilt die Software. Die Zertifikatswechsel, Neustarts bei Rotation und Jobprüfungen laufen unabhängig vom MCM-Client.

## Prüfungen ohne Site

PowerShell ab Version 7.4 genügt für die Offline-Tests. Unter Windows läuft zusätzlich die Prüfung in Windows PowerShell 5.1 x64. Der zweite Befehl kontrolliert das Beispielprofil und die Skriptquellen. Ohne Medium prüft er keinen Microsoft-Installer.

```powershell
pwsh -NoLogo -NoProfile -File ./tests/Run.ps1
pwsh -NoProfile -File ./Build.ps1 -ClusterPath ./examples/Cluster.json -CheckOnly
```

## Signierten Release-Stand für den Cluster erstellen

Windows PowerShell 5.1 x64 mit vertrauenswürdigem Herausgeberzertifikat für Codesignatur und Zugriff auf dessen privaten Schlüssel verwenden. Das Ausgabeverzeichnis muss neu sein. Die Beispielpfade vorab durch die tatsächlichen Pfade ersetzen.

```powershell
$build = @{
    ClusterPath = 'D:\Freigabe\Cluster.json'
    MediaPath = 'D:\Media\HPCPack2019Update3-Full-v8364.zip'
    OutputDirectory = 'D:\Release\8364-A'
    SigningThumbprint = Read-Host 'Freigegebener Codesignatur-Thumbprint'
}
.\Build.ps1 -ClusterPath $build.ClusterPath -MediaPath $build.MediaPath -CheckOnly
.\Build.ps1 @build
```

Für eine freigegebene Zeitstempelstelle zusätzlich `TimeStampServer` setzen. Niemals die gesamte Arbeitskopie als Paketquelle veröffentlichen. Das Repository enthält weder Microsoft-Medium noch private Schlüssel, Kennwörter oder kundenspezifische Freigaben. Der Signiervorgang und die MCM-Objektanlage bleiben installationsspezifisch.

## Zertifikate im Betrieb

Die [PKI-Funktionen](docs/PKI.md) unterstützen selbstsignierte Zertifikate, AD CS mit direktem oder später genehmigtem Antrag, externe PFX/P12-Dateien, Antworten auf einen lokal erzeugten CSR und einen vorhandenen Maschinenbestand mit privatem Schlüssel. Eine öffentliche CER-Datei ohne passenden privaten Schlüssel reicht für HPC nicht aus. Alle Geräte benötigen dieselbe Generation mit den freigegebenen Namen.

Ein Wechsel besteht aus **Stage** und anschließend **Rotate**. Die alte Generation bleibt zunächst erhalten. **Rollback** erfordert einen vollständig bekannten Zustand, einen gültigen Vorgänger und die umgekehrte Richtung. **Validate** prüft ohne Bindungsänderung. **Retire** erfordert zusätzliche Freigabe und akzeptiert ausschließlich selbst verwaltete Vorgänger. Bei einem Teilwechsel die [Wiederherstellungsanleitung](docs/Betrieb-Operations.md) beachten.

## Technische Referenzen

- [Site, Berechtigungen und Gerätesammlungen](docs/Provider.md)
- [Transportzertifikate, SMB und ACLs](docs/Transport.md)
- [Profil und Schlüssel für HPC](docs/PKI.md) und [lokale Zertifikatspeicher](docs/NodeCert.md)
- [Setup und SQL-Prüfungen](docs/Setup.md) sowie [Scheduler und Jobtypen](docs/Cluster.md)
- [Prüfplan](docs/Run10.md) und [unabhängige Auswertung](tests/Confirm-Run10.ps1)

## Handbücher neu erzeugen

Die PDF-Quellen und beide Diagramme liegen in `docs/`. Zum Neuaufbau Python 3.10 oder höher, Pandoc 3, PyMuPDF, ReportLab 4 und DejaVu Sans einschließlich Mono verwenden. Graphviz ist nur nach Änderungen der Diagrammquellen erforderlich. Die Verweise im PDF zeigen standardmäßig auf den Paketbranch. Beim Wechsel des Zielbranches dem Renderer die neue Dokumentenbasis über `--base` übergeben.

```sh
dot -Tpng docs/Topologie.dot -o docs/Topologie.png
dot -Tpng docs/Recovery.dot -o docs/Recovery.png
python docs/render.py
```
