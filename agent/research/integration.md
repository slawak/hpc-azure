# Die Erweiterung in die Git-Historie des Labors aufnehmen

Der Schritt ist optional. Er kombiniert das frühere AD-CS-Labor und den freigegebenen Stand dieser Erweiterung lokal. Er erstellt weder eine Anmeldung noch Azure-Ressourcen. Für die spätere Arbeitskopie des Profils `Infra` weiterhin das **unveränderte ursprüngliche ZIP** verwenden. Der eigentliche [Terraform-Konverter](terraform.md) erwartet dessen festgelegten Hash.

## Voraussetzungen

- PowerShell 7.4 oder neuer und eine vertrauenswürdige lokale Git-Installation.
- Das entpackte Erweiterungsrepository einschließlich seines eigenen `.git`-Verzeichnisses und seines geprüften Commits. Den Administratorzugriff getrennt vom Agenten verwalten. Keinen ungeprüften Code aus einem Agentenbranch mit administrativen Rechten ausführen.
- Das ursprüngliche `HPC8364-ADCS-Labor.zip` vom 18. Dezember 2026. Ein neu gepacktes Archiv mit demselben Inhalt hat in der Regel eine andere Prüfsumme. Die Prüfungen im Skript unverändert lassen.
- Ein neues Ziel in einem privaten lokalen Verzeichnis. Ein vorhandener Ordner wird abgelehnt. Die Integration gehört in eine gewöhnliche lokale Sitzung ohne Azure-Anmeldung, ohne produktive Zugangsdaten und ohne erhöhte Rechte.

## Einmalig zusammenführen

Im Stamm des entpackten Erweiterungsrepositorys ausführen. Pfade an den Speicherort des früheren Archivs anpassen.

```powershell
$zip = (Resolve-Path ../HPC8364-ADCS-Labor.zip).Path
$dest = Join-Path (Split-Path $PWD.Path -Parent) 'hpc-azure-ad'
$result = ./Join-LabRepository.ps1 -LabZip $zip -Destination $dest
$result | Format-List destination,previousMain,main,workgroup,extension,files,published
```

Das Ergebnis ist eine neue Arbeitskopie direkt in `$dest`. Der ursprüngliche Laborcontroller bleibt unter `Invoke-Lab.ps1`. Die [Erweiterung](../README.md) liegt unter `agent/`. Deren Befehle mit `./access/…` sind aus dem Verzeichnis `agent/` auszuführen. Ein separater ursprünglicher Erweiterungscheckout bleibt für eine erneute Zusammenführung erhalten. Das Skript richtet keinen Remote ein und führt keinen Push aus.

| Prüfschritt | Erwarteter Befund |
|---|---|
| SHA-256 des Originalarchivs | `476e7f1025f492549e188b48bf85abee354b0888068b0a763569cdc952cb8913` |
| `main` | Genau ein neuer Commit mit Elterncommit `6e97e41…`. Alle Änderungen befinden sich in `agent/`. Der neue Hash hängt unter anderem von der Commitzeit ab. |
| `workgroup` | Die volle ursprüngliche Commit-ID mit Präfix `1b8a8c3` bleibt unverändert. |
| Erweiterungsstand | Nur zulässige reguläre Dateien aus dem festgestellten [Git-Baum](https://git-scm.com/docs/git-ls-tree) des Erweiterungscommits. Änderungen im Index oder im Arbeitsverzeichnis werden ausgelassen. Die Nachricht des neuen Commits enthält die Herkunftsrevision. Die separate Git-Historie der Erweiterung bleibt im Quellrepository. |
| Dateien und Geheimnisse | Die Erweiterung übernimmt die geprüften Pfade für Skripte, Rollendefinitionen, Tests, Beispiele und Dokumentation sowie `README.md`, `.gitignore` und das Integrationsskript. Kein zusätzliches `.git`, kein `.lab`, keine Plan- oder State-Dateien und kein `agent.json`. Eine Dateiliste und die Prüfung auf PEM-Schlüssel ersetzen keine inhaltliche Prüfung freigegebener Skripte und Dokumente. |

Die Integration liest die [Git-Objekte](https://git-scm.com/docs/git-cat-file) direkt. Die Git-Prozesse verwenden ein leeres Konfigurationsverzeichnis, einen leeren Hookpfad, keinen Pager und keine Anmeldedaten aus der Umgebung. Das Skript kontrolliert vor und nach dem Commit beide Zweige, die Arbeitskopie und die Objektintegrität mit [git fsck](https://git-scm.com/docs/git-fsck). Die Blob-IDs des übernommenen Inhalts müssen exakt übereinstimmen. Bei einem Fehler wird der temporäre Aufbau entfernt.

## Teststand

Der [Integrationstest](../tests/Join.Tests.ps1) erzeugt zwei künstliche Repositories und ein eigenes Testarchiv in einem temporären Verzeichnis. Eine Kopie des Skripts ist ausschließlich dort auf die Testrevisionen festgelegt. Das Produktivskript muss das Testarchiv ablehnen. Geprüft wurden unter anderem Elternhistorie, unveränderter zweiter Zweig, Binärdaten, Änderungen außerhalb von HEAD, fremde Git-Umgebungsvariablen, Verzeichnisschutz, Hooks und Remotes.

Das vorherige Originalarchiv war bei der lokalen Prüfung nicht verfügbar. Aus dem eigenständigen, bereits committeten Erweiterungsrepository lassen sich beide Originalprüfungen in temporären Verzeichnissen ohne Azure-Anmeldung ausführen. Die zweite Prüfung benötigt zusätzlich Terraform 1.11.4.

```powershell
./tests/Join.Tests.ps1 -LabZip $zip
./tests/Workspace.Tests.ps1 -LabZip $zip
```
