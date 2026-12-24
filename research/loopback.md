# Provider-Tests über TCP auf dem lokalen Rechner

Wenn Terraform beim Start des Providers mit `listen unix … operation not permitted` abbricht, kann die [Sandbox-Variante](https://slawak.github.io/opentofu-sandbox-enabled/) die lokale Kommunikation auf `127.0.0.1` verlegen. Terraform und OpenTofu bleiben die regulären CLIs. Der Test verwendet zwei separat gebaute Community-Provider. **Nur für Tests in einem isolierten, entbehrlichen Arbeitsbereich ohne Zugangsdaten verwenden.**

## Aufruf im Repository-Stamm

Unter Linux AMD64 oder ARM64 werden PowerShell ab 7.4, Terraform, `/usr/bin/env` und für den Download `curl` benötigt. `TMPDIR` muss beschreibbar sein, die Ausführung von Programmen erlauben und außerhalb von Git-Arbeitsbäumen liegen. Für die zusätzliche OpenTofu-Prüfung muss `tofu` im Suchpfad stehen. Beide Prozesse müssen lokale TCP-Verbindungen aufbauen dürfen.

```powershell
# Nur Providerprüfungen, alle drei Laborvarianten
./agent/tests/Test-ProviderModule.ps1 -LoopbackProviders

# Zusätzlich OpenTofu validieren
./agent/tests/Test-ProviderModule.ps1 -LoopbackProviders -WithOpenTofu

# Alternativ im Anschluss an die Labor- oder Agententests
./tests/Run.ps1 -LoopbackProviders
./agent/tests/Run.ps1 -LoopbackProviders -WithOpenTofu
```

Die Beispiele sind Alternativen. Alle drei Einstiegspunkte starten dieselbe Zusatzprüfung. `-Edition VisualStudio50` bei `Test-ProviderModule.ps1` begrenzt den Agententeil auf das Guthabenprofil. Das Basismodul und der lokale Random-Test bleiben enthalten. `-SchemaPath` ist ein separater statischer Modus.

Beim ersten Aufruf ist keine Vorinstallation der Provider erforderlich. Jeder Online-Lauf lädt das festgelegte Archiv erneut. Für einen Offline-Lauf das [AMD64-Archiv](https://github.com/slawak/opentofu-sandbox-enabled/releases/download/upstream-f8d9ad838b337094/providers-linux-amd64.tar.gz) oder das [ARM64-Archiv](https://github.com/slawak/opentofu-sandbox-enabled/releases/download/upstream-f8d9ad838b337094/providers-linux-arm64.tar.gz) unverändert außerhalb des Repositorys ablegen und seinen Pfad übergeben.

```powershell
./agent/tests/Test-ProviderModule.ps1 -LoopbackProviders `
    -LoopbackArchive '/private/cache/providers-linux-amd64.tar.gz' -WithOpenTofu
```

## Welche Prüfungen das ermöglicht

| Prüfung | Umfang |
|---|---|
| Terraform | `validate` für das unveränderte HCL im temporären Basismodul sowie die generierten [Agentenmodule](../agent/tests/Test-ProviderModule.ps1). Die [Testdatei](../infra/tests/lab.tftest.hcl) und die abgeleiteten Tests verwenden [Mock-Provider](https://developer.hashicorp.com/terraform/language/tests/mocking). Das Basismodul prüft neun Fälle. Hinzu kommen Standard (1), VisualStudio50 (2), Local07 (2) und Client09 (4). |
| VisualStudio50 | Ein zusätzlicher Testlauf mit `command = plan` prüft die tatsächliche Terraform-Ausgabe mit fiktiven Providerdaten. Erwartet werden ausschließlich 41 Erstellungen, davon 32 Azure-Ressourcen und neun Passwörter. Die Laborgruppe bleibt außerhalb der verwalteten Ressourcen. Ein `test_plan` enthält weniger Metadaten als der [gespeicherte Erstplan](../agent/research/vs50-plan.md). Der Test erteilt keine Bereitstellungsfreigabe. |
| Random | Das [lokale Testmodul](../tests/Loopback.Random.ps1) übernimmt nur die beiden Random-Ressourcen und die Knotenzuordnung. Zwei lokale Apply-Läufe erzeugen eine vier Byte lange ID und unterschiedliche, als sensibel markierte Kennwörter. Das Vier-VM-Labor hat neun Kennwörter, Lauf 09 mit CL01 und CA01 hat 14. Geprüft werden Länge, Zeichenklassen und erlaubte Zeichen. Nach jedem Apply muss ein neuer Plan Exitcode 0 liefern. Der Test verwirft beide Ausgabeströme und entfernt den temporären State. |
| Providerschemata | Die CLIs laden die Schemas über die lokalen Providerprozesse. Der Test prüft die Pflichtangabe `private_dns_zone_id` und die Kennzeichnung des Kennwortergebnisses als sensibel. |
| Optionales OpenTofu | [`tofu validate -no-tests`](https://opentofu.org/docs/cli/commands/validate/) prüft dieselben fünf Module. Die Terraform-Testdateien werden nur von Terraform ausgeführt. Es gibt keine Übernahme oder Konvertierung des Terraform-State. |

## Vertrauensgrenze und Updates

[Terraform](https://developer.hashicorp.com/terraform/cli/config/config-file#development-overrides-for-provider-developers) und [OpenTofu](https://opentofu.org/docs/cli/config/config-file/) überspringen bei `dev_overrides` die übliche Paketprüfung. Die Warnung über Entwicklungsprovider ist in diesem Modus zu erwarten. Die SHA-256-Werte der Community-Archive gelten nur für diesen Prüfpfad. Die offiziellen Provider-Prüfsummen und die [Laufzeitfreigabe](../agent/access/Lab.files.json) bleiben unverändert.

- Die [Testkonfiguration](../tests/loopback.providers.json) bindet das [Release upstream-f8d9ad838b337094](https://github.com/slawak/opentofu-sandbox-enabled/releases/tag/upstream-f8d9ad838b337094), beide Archivprüfsummen und die Quell-Commits von [AzureRM 5.16.0](https://github.com/hashicorp/terraform-provider-azurerm/commit/187f8bf14f3854a60d47942ec23f9fd979e011d1) und [Random 3.9.1](https://github.com/hashicorp/terraform-provider-random/commit/b59b1791a688fe2737b5b70ab05fdd0a4190190e). Der Download folgt keinem beweglichen `latest`-Verweis.
- Die [Prüfung](../tests/Loopback.ps1) weist ein falsches Archiv vor dem Entpacken ab. Sie übernimmt nur die zwei Binärdateien und das Manifest. Sie führt keine mitgelieferten Shellskripte aus und gleicht beide Versionen mit der Terraform-Lockdatei ab.
- Die Testprozesse erhalten eine temporäre CLI-Konfiguration und ein eigenes Home-Verzeichnis. Für den Providerstart werden nur die benötigten Umgebungsvariablen weitergegeben. Vorhandene Terraform-Overrides, Variablen und Debug-Einstellungen für diese Sitzung entfernen. Keine globale `~/.terraformrc` verändern. Bei Bedarf einen eigenen sauberen Runner verwenden. Einen auf dem Rechner erreichbaren Metadatendienst oder andere Netzressourcen isoliert diese Prozessumgebung allein nicht.
- Beim nächsten Versionswechsel im [Release-Verzeichnis](https://slawak.github.io/opentofu-sandbox-enabled/releases.json) nach exakt passenden Versionen suchen. Quell-Commits, Patch, [Build](https://github.com/slawak/opentofu-sandbox-enabled/tree/d2dc9bd6c9eaf40660ea1a72cf98e9a014292d51) und [Prüfsummen](https://github.com/slawak/opentofu-sandbox-enabled/releases/download/upstream-f8d9ad838b337094/SHA256SUMS) des gewählten Releases prüfen. Danach die Testkonfiguration aktualisieren. Bei geänderten Terraform-Tests vor Aktualisierung des Testdatei-Hashes in [Test-ProviderModule.ps1](../agent/tests/Test-ProviderModule.ps1) alle Provider und Testläufe prüfen. Eine fehlende passende Community-Version blockiert den optionalen Test. Die reguläre [CI](../.github/workflows/validate.yml) verwendet weiterhin die offiziellen Pakete.

## Nachweis vom 19. Dezember 2026

Unter Linux AMD64 liefen Terraform 1.11.4 und OpenTofu 1.13.12 mit dem oben genannten Upstream-Paket. Die Provider meldeten bei einer separaten Schemaabfrage für beide Verbindungen TCP über `127.0.0.1` und automatische gegenseitige TLS-Authentifizierung. Sowohl die automatische Ausweichverbindung als auch `PLUGIN_FORCE_TCP=1` funktionierten. Der Runner verwendet die explizite TCP-Option.

Beide CLIs akzeptierten alle drei Laborvarianten. In einer unabhängigen Gegenprobe mit den beiden alten AzureRM-4-Feldern im DNS-Link meldeten beide CLIs die fehlende Zonen-ID und die zwei unzulässigen Argumente. Alle sieben regulären Mock-Fälle, der zusätzliche Erstplan und der lokale Random-Test bestanden. Die ARM64-Archivprüfsumme, das Manifest und die Architektur der Binärdateien wurden geprüft. Auf ARM64 fand keine Ausführung statt.

Azure, AD DS, AD CS und HPC wurden in diesem Versuch nicht bereitgestellt. Maßgeblich für den Cloudtest bleibt die [Abnahme im Zielabonnement](../agent/VisualStudio50.md).
