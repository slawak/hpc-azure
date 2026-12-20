# Lauf 08 auswerten

Nach Abschluss aller Tasksequenzen auf CM01 den lokalen Belegordner mit dem freigegebenen Paketplan vergleichen. Die Paketrevision muss aus der Freigabe des Betreibers stammen. Die drei Variablen im Beispiel bezeichnen den lokalen Quellordner des Pakets, dessen freigegebenen SHA-256-Wert und einen neuen Ausgabeordner außerhalb der Freigaben.

```powershell
.\mcm\orchestration\Export-McmResults.ps1 `
    -LedgerPath 'C:\ProgramData\HpcMcm08\Ledger' `
    -SourcePath $SourcePath `
    -ExpectedRevision $ExpectedRevision `
    -OutputDirectory $OutputDirectory
```

Der [Export](orchestration/Export-McmResults.ps1) braucht nur `Plan.json`, `Manifest.json` und den vollständigen privaten Ordner `Ledger`. Er wiederholt die [Prüfungen des Koordinators](orchestration/Checks.ps1) für Plan, Zielgeräte, Aufträge, Rückmeldungen, Zertifikate, SQL und Neustarts. Er prüft die archivierten Belege offline. Die Live-Abfrage des MCM-Status und die Prüfung der eigentlichen Paketdateien erfolgen beim Rollout. Der Export setzt eine vertrauenswürdige Betreiberkopie voraus.

| Ausgabe | Inhalt |
|---|---|
| `summary.json` | Anzahl der Schritte, Bereitstellungen, Jobs, Task-Ausführungen und Neustarts sowie Verteilung auf CN01 und CN02 |
| `jobs.csv` | Eine Zeile je geprüfter Aufgabe mit laufinterner Jobnummer, Ziel, Zuordnung, Ergebnis und gegebenenfalls Rechenwerten. Spalten wie in [Lauf 07](../docs/experiment-logs/20261220-07/B/jobs.csv) |
| `reboots.csv` | Geprüfte Neustarts nach Setup und Zertifikatswechsel, inklusive Rolle des Vorgangs, Build und Rückgabecode |

Der Standardlauf erwartet **14 Jobs, 90 Aufgaben und 6 Neustarts**. Beide Computes müssen an den größeren Aufgaben beteiligt sein. Der Scheduler darf die Aufteilung selbst wählen. Rückwechsel mit erneutem Wechsel auf v2 bringt vier weitere Jobs und sechs weitere Neustarts. Stilllegung ergänzt zwei weitere Jobs. Jeder zusätzliche Job ist ein Einzeltask.

Bei fehlenden oder widersprüchlichen Belegen entsteht keine Ausgabe. Dann zuerst das private Protokoll des betroffenen Schritts prüfen. Der Export erzeugt die öffentlichen Dateien aus fest ausgewählten Feldern. Interne Geräte- und Bereitstellungskennungen, Fingerabdrücke, Anmeldedaten und die Originaldateien bleiben auf CM01. Nur die drei geprüften Ausgabedateien weitergeben.
