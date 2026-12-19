# Reproduzierbare lokale Prüfungen

**Aktuell am 19.12.2026.** AzureRM 5.16.0 ist in [GitHub Actions](https://github.com/slawak/hpc-azure/actions/runs/50458236393) auf allen drei Modulvarianten validiert. Der [Migrationsbericht](../agent/docs/HPC8364-AzureRM-5.16.0.md) trennt diese Ergebnisse von der ausstehenden Azure-Abnahme. Die folgenden Werkzeugprotokolle dokumentieren den ursprünglichen Stand vom 18.12.2026. Die Protokolle enthalten keine echten Azure-Ressourcen. Die erwarteten Cloud-Nachweise sind in [Abnahme.md](../docs/Abnahme.md) separat aufgeführt. Die Testskripte erzeugen nur temporäre Testdaten. Die vollständigen Befehle für Terraform und PowerShell stehen in der [README](../README.md).

**Zusatzprüfung über TCP.** Bei gesperrten Unix-Sockets lässt sich die [Loopback-Variante](loopback.md) in einem isolierten Linux-Testsystem zuschalten. Terraform 1.11.4 und OpenTofu 1.13.12 validierten damit alle drei Module mit AzureRM 5.16.0 und Random 3.9.1. Die folgende Tabelle bleibt das Protokoll des ursprünglichen Tests.

## Umfang und Grenzen

| Werkzeug | Durchgeführt | Einordnung |
|---|---|---|
| PowerShell 7.6.9 auf Linux | 34 PS1-Dateien geparst. 16 von 17 Testsuiten unter Linux ausgeführt, einschließlich der optionalen Medien- und SQL-Prüfung. Windows-PFX-Test übersprungen | Windows PowerShell 5.1 und echte HPC-Cmdlets sind in diesem Lauf nicht verfügbar. |
| [PSScriptAnalyzer](https://github.com/PowerShell/PSScriptAnalyzer) 1.24.0 | `Invoke-ScriptAnalyzer -Path ./src -Recurse` | Hinweise insbesondere zu Positionsargumenten, ShouldProcess, Klartextverarbeitung, Write-Host und Singularformen. Das endgültige Ergebnis unter src umfasst 19 Warnungen, 38 Hinweise und keine Befunde der Kategorie Error. Sensible PFX- und Gastargumente liegen kurzzeitig als Strings vor. Der Gast wandelt die AD-Kennwörter unmittelbar nach der CMS-Entschlüsselung in schreibgeschützte SecureString-Objekte um und gibt sie anschließend frei. Das beseitigt bereits erzeugte JSON-Strings im Arbeitsspeicher nicht. Das CLI unterstützt keinen allgemeinen WhatIf-Modus. |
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

Erwartet werden bei diesem Git-Stand acht TF-Dateien, 21 AzureRM-Ressourcendeklarationen, eine Datenquelle und 245 geprüfte Felder. `for_each` kann aus einer Deklaration mehrere Ressourcen erzeugen. Die beiden Random-Deklarationen wurden zusätzlich separat gegen die Dokumentation zu [random_id](https://github.com/hashicorp/terraform-provider-random/blob/v3.9.1/docs/resources/id.md) und [random_password](https://github.com/hashicorp/terraform-provider-random/blob/v3.9.1/docs/resources/password.md) abgeglichen. Der isolierte Test prüft die Ausgaben sowie die Ablehnung einer leeren Beispiel-GUID, eines ungültigen Präfixes und einer unzulässigen Imageversion.

## AD-Prüfungen

- [Forest](../tests/Forest.Tests.ps1) kontrolliert Schutzbedingungen der Datenplatte, simulierte Heraufstufung, Konto- und OU-Prüfungen sowie den Entzug der Join-Delegation.
- [Member](../tests/Member.Tests.ps1) simuliert frischen Beitritt, falschen DNS-Server, fremde Domäne, Secure Channel und lokale Gruppen. [DomainCheck](../tests/DomainCheck.Tests.ps1) verwirft falsche Identität, mehrdeutige A-Records, eine öffentliche SQL-Adresse und Aktionen am falschen Server.
- Die Ablaufprüfung unterbricht einen Beitritt vor CN02 und die Überprüfung nach dem Sperren des Join-Kontos. Ein Wiederanlauf muss ohne erneute Heraufstufung und ohne erneute Delegation funktionieren. `whoami` mit dem Setup-Admin als Ergebnis muss die Freigabe zur Zertifikatsbereinigung verhindern.
- Der vollständige 8364-Download ist derselbe wie im Arbeitsgruppenversuch. Die Hash- und Konfigurationsprüfung wurde wiederholt. Die separate Signaturprüfung und die beiden negativen Archivproben stammen aus dem Medienreview dieses unveränderten Downloads.

## Optionale AD CS

- [CA](../tests/Authority.Tests.ps1) und [Ausstellung](../tests/Issuance.Tests.ps1) simulieren Registry, CA-Konsole und COM, prüfen den Schutz gegen fremde CA-Instanzen, Richtlinienänderungen, ungeprüfte Freigaben, doppelte Einreichung und unvollständige Sperrung.
- [Anträge](../tests/RequestPolicy.Tests.ps1) prüfen die Signatur und 756 einzelne Byteveränderungen sowie signierte Abweichungen. [Vertrauen](../tests/Trust.Tests.ps1) prüft das Sperrlistenformat und die erlaubten Windows-Urteile. OpenSSL akzeptierte die anfängliche Kette und meldete für dasselbe Blatt nach Sperrung Fehler 23.
- [Ablauf](../tests/Pki.Tests.ps1) verwendet den echten Controller mit einer temporären .NET-Stamm-CA, PKCS#10, signierten Blättern, verschlüsselten PFX-Dateien und vollständigen Sperrlisten. ARM, die CA-Datenbank und Windows werden ersetzt. Geprüft sind auch eine verlorene Antwort, ein geänderter Aussteller, eine defekte Signatur, ein fehlender Sperrnachweis und ein Rückfall vor `Retire`.
- Der [Windows-PFX-Test](../tests/WindowsPfx.Tests.ps1) übergibt die beiden PFX-Varianten über eine anonyme Pipe an Windows PowerShell 5.1. Er soll vor dem Azure-Versuch die CSR-Signatur unter Windows PowerShell und die Schlüsselübernahme in einen temporären CSP prüfen. Unter Linux übersprungen, ebenso der Windows-CryptoAPI-Test und Authenticode. Die Tests verändern keinen Maschinen-Zertifikatspeicher.
- Für die Abnahme sind ein **neues** Labor, ein erfolgreicher Versuch mit der Windows-Rolle unter SYSTEM, eine leere AD-Veröffentlichungsprüfung, echte Windows-Kettenergebnisse und spätere HPC-Jobs erforderlich. [Protokoll](../docs/Abnahme.md) und [Sperrstatus](trust.md) beschreiben die Grenzen.

## Ausgewählte Negativtests

- [ARM](../tests/Azure.Tests.ps1) simuliert ein verlorenes PUT-Ergebnis, HTTP 403 und 429, falsche Knoten, unvollständige Antworten sowie Timeout. `pending.json` muss einen weiteren Befehl blockieren, bis der Zustand abgeglichen wurde.
- [Controller](../tests/Controller.Tests.ps1) prüft in einer temporären Kopie unter anderem falsche Subscription, fehlende Lizenzbestätigung und geänderte Identität. Der reale Ablauf wird dort durch einen Stub ersetzt.
- [Workflow](../tests/Workflow.Tests.ps1) prüft eine unterbrochene Installation, Boot-Zeitstempel, Rückfall nach Teilrotation, erneutes Stilllegen nach einem ungeklärten Resume und verhinderte Schlüsselentfernung bei falscher Jobausgabe.
- [Datenbanken](../tests/Database.Tests.ps1) prüfen die Leerheit unmittelbar vor dem Head-Setup nochmals. Ein früherer Prepare-Erfolg könnte veraltet sein. Das schützt nicht vor parallelen Änderungen nach dieser Abfrage.
- [Validierung](../tests/Validation.Tests.ps1) kontrolliert den Wert 2 und den Registry-Typ in zwei simulierten Ansichten. [Zertifikate](../tests/Certificates.Tests.ps1) prüfen Schlüsselbesitz, Namensprofil, Dateischutz, Wechsel und Rückfall. [Cluster](../tests/Cluster.Tests.ps1) prüft Job- und Knotenzustände über Testdoubles.

## Referenzen mit unterschiedlichem Stand

Die [Azure-CLI-Referenz](https://learn.microsoft.com/en-us/cli/azure/vm/run-command?view=azure-cli-latest#az-vm-run-command-show) führt für `show` die Option `--instance-view`. Im [VM-Leitfaden](https://learn.microsoft.com/en-us/azure/virtual-machines/windows/run-command-managed) gibt es dazu ein Beispiel mit `--expand instanceView`. Für die manuelle Diagnose gilt die Hilfe der installierten CLI. Der Controller verwendet direkt die [ARM-API](https://learn.microsoft.com/en-us/rest/api/compute/virtual-machine-run-commands/get-by-virtual-machine?view=rest-compute-2025-04-01) mit `$expand=instanceView`.
