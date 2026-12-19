# Reproduzierbare lokale Prüfungen

Stand 18.12.2026. Die Protokolle enthalten keine echten Azure-Ressourcen. Die erwarteten Cloud-Nachweise sind in [Abnahme.md](../docs/Abnahme.md) separat aufgeführt. Die Testskripte erzeugen nur temporäre Testdaten. Die vollständigen Befehle für Terraform und PowerShell stehen in der [README](../README.md).

## Stand der Migration vom 19. Dezember 2026

Mit AzureRM 5.16.0 und Terraform 1.11.4 gelangen die schreibgeschützte Initialisierung über den lokalen Spiegel, Formatprüfung, Schemaabgleich, die vier isolierten Terraform-Tests und die Workflow-Prüfung mit actionlint. Die PowerShell-Suites unter Linux liefen mit ScriptDom und ohne das optionale Installationsmedium. Die Provider starteten in der lokalen Sandbox weder bei `validate` noch beim vollständigen Mock-Test. Den aktuellen [CI-Lauf des Workgroup-Zweigs](https://github.com/slawak/hpc-azure/actions/workflows/validate.yml?query=branch%3Aworkgroup) gesondert prüfen. Das historische Prüfprotokoll vom 18. Dezember bezieht sich auf den vorherigen Provider.

## Umfang und Grenzen vom 18. Dezember 2026

| Werkzeug | Durchgeführt | Einordnung |
|---|---|---|
| PowerShell 7.6.9 auf Linux | Alle 18 PS1-Dateien geparst, alle acht Suites einschließlich der optionalen Medien- und SQL-Prüfung ausgeführt | Windows PowerShell 5.1 und echte HPC-Cmdlets sind in diesem Lauf nicht verfügbar. |
| [PSScriptAnalyzer](https://github.com/PowerShell/PSScriptAnalyzer) 1.24.0 | `Invoke-ScriptAnalyzer -Path ./src -Recurse` | Hinweise insbesondere zu Positionsargumenten, ShouldProcess, Klartextverarbeitung, Write-Host und Singularformen. Sensible PFX- und Gastargumente liegen kurzzeitig als Strings vor. Das CLI unterstützt keinen allgemeinen WhatIf-Modus. |
| [ScriptDom](https://www.nuget.org/packages/Microsoft.SqlServer.TransactSql.ScriptDom/180.154.0) 180.154.0 | 22 unterschiedliche Batches aus dem generierten SQL im Modus SqlAzure geparst | SQL-Syntax überprüft. Keine Anmeldung an einem Datenbankserver, keine semantische Prüfung der Berechtigungen. |
| Microsoft-ZIP | Unverändertes [Vollmedium](medium.md) mit 372 Einträgen und sieben ausgewählten Komponenten kontrolliert. Zwei beschädigte oder falsche Testarchive wurden abgewiesen. | Windows-Authenticode steht aus. Die separate Signaturprüfung unter Linux verwendet die in der Medienanalyse beschriebenen Vertrauensanker und Sperrlisten. |
| Terraform 1.11.4 | `fmt -check -recursive`, `init -backend=false -lockfile=readonly` mit lokalem Provider-Spiegel, statischer Schemaabgleich und vier isolierte Tests erfolgreich | Beim Init meldet der Spiegel „unauthenticated“. Für den eigenen Durchlauf die von Terraform gegen den [Provider-Ursprung](https://developer.hashicorp.com/terraform/language/files/dependency-lock) geprüfte Lockdatei verwenden und unerwartete Änderungen untersuchen. |
| Terraform mit Providern | `validate` sowie `test -filter=tests/lab.tftest.hcl` auf dem Originalmodul aufgerufen | Beide Provider-Prozesse meldeten beim Start `listen unix … socket: operation not permitted`. Der erste Mock-Lauf scheiterte vor den Assertions, drei wurden übersprungen. Dieser Ablauf muss in einer geeigneten Umgebung erfolgreich wiederholt werden. |
| GitHub Actions | Lokale Kontrolle mit [actionlint 1.7.12](https://github.com/rhysd/actionlint/releases/tag/v1.7.12) | [Workflow](../.github/workflows/validate.yml) mit fixierter Checkout-Revision, Terraform-Prüfung, PowerShell-Tests auf Linux und Windows sowie Parserprüfung unter 5.1. Kein GitHub-Lauf ausgelöst. |

## Statische Ergänzung für Terraform

Die im Repository enthaltene [statische Prüfung](../tests/azurerm_schema.py) wertet keine Ressourcen aus. Sie vergleicht HCL-Feldnamen, verschachtelte Blöcke sowie Pflichtfelder und berechnete Felder mit dem [veröffentlichten Schema](https://github.com/hashicorp/terraform-provider-azurerm/blob/v5.16.0/.release/provider-schema.json). Das Skript kontrolliert dessen Bytes vor dem Parsen per SHA-256. Es erfordert ein lokales Python mit `python-hcl2==8.3.0`. Die [isolierte Prüfung](../tests/terraform_projection.py) benötigt nur Python 3 und Terraform. Beide sind optional.

```sh
curl -fsSL -o /tmp/hpc-lab-azurerm.json \
  https://raw.githubusercontent.com/hashicorp/terraform-provider-azurerm/v5.16.0/.release/provider-schema.json
python3 tests/azurerm_schema.py /tmp/hpc-lab-azurerm.json
python3 tests/terraform_projection.py
```

Erwartet werden bei diesem Git-Stand acht TF-Dateien, 19 AzureRM-Ressourcendeklarationen, eine Datenquelle und 206 geprüfte Felder. `for_each` kann aus einer Deklaration mehrere Ressourcen erzeugen. Die beiden Random-Deklarationen wurden zusätzlich separat gegen die Dokumentation zu [random_id](https://github.com/hashicorp/terraform-provider-random/blob/v3.7.2/docs/resources/id.md) und [random_password](https://github.com/hashicorp/terraform-provider-random/blob/v3.7.2/docs/resources/password.md) abgeglichen. Der isolierte Test prüft die Ausgaben sowie die Ablehnung einer leeren Beispiel-GUID, eines ungültigen Präfixes und einer unzulässigen Imageversion.

## Ausgewählte Negativtests

- [ARM](../tests/Azure.Tests.ps1) simuliert ein verlorenes PUT-Ergebnis, HTTP 403 und 429, falsche Knoten, unvollständige Antworten sowie Timeout. `pending.json` muss einen weiteren Befehl blockieren, bis der Zustand abgeglichen wurde.
- [Controller](../tests/Controller.Tests.ps1) prüft in einer temporären Kopie unter anderem falsche Subscription, fehlende Lizenzbestätigung und geänderte Identität. Der reale Ablauf wird dort durch einen Stub ersetzt.
- [Workflow](../tests/Workflow.Tests.ps1) prüft eine unterbrochene Installation, Boot-Zeitstempel, Rückfall nach Teilrotation, erneutes Stilllegen nach einem ungeklärten Resume und verhinderte Schlüsselentfernung bei falscher Jobausgabe.
- [Datenbanken](../tests/Database.Tests.ps1) prüfen die Leerheit unmittelbar vor dem Head-Setup nochmals. Ein früherer Prepare-Erfolg könnte veraltet sein. Das schützt nicht vor parallelen Änderungen nach dieser Abfrage.
- [Validierung](../tests/Validation.Tests.ps1) kontrolliert den Wert 2 und den Registry-Typ in zwei simulierten Ansichten. [Zertifikate](../tests/Certificates.Tests.ps1) prüfen Schlüsselbesitz, Namensprofil, Dateischutz, Wechsel und Rückfall. [Cluster](../tests/Cluster.Tests.ps1) prüft Job- und Knotenzustände über Testdoubles.

## Referenzen mit unterschiedlichem Stand

Die [Azure-CLI-Referenz](https://learn.microsoft.com/en-us/cli/azure/vm/run-command?view=azure-cli-latest#az-vm-run-command-show) führt für `show` die Option `--instance-view`. Im [VM-Leitfaden](https://learn.microsoft.com/en-us/azure/virtual-machines/windows/run-command-managed) gibt es dazu ein Beispiel mit `--expand instanceView`. Für die manuelle Diagnose gilt die Hilfe der installierten CLI. Der Controller verwendet direkt die [ARM-API](https://learn.microsoft.com/en-us/rest/api/compute/virtual-machine-run-commands/get-by-virtual-machine?view=rest-compute-2025-04-01) mit `$expand=instanceView`.
