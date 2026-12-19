# Das bestehende Terraform-Labor mit einer vorgegebenen Gruppe betreiben

Stand 19. Dezember 2026. Nur für das optionale Profil `Infra` und einen **neuen Versuch**. Beim Profil `Operate` stellt der Administrator das Labor selbst bereit. Die hier beschriebene Konvertierung ist für dieses Profil gesperrt.

## Ausgangsmaterial und Vertrauensgrenze

Der Administrator erstellt die isolierte Ressourcengruppe, eine separate Agentenidentität, die Rechte und die Richtlinie. Der Agent bekommt das öffentliche `agent.json` und die geprüfte Laborversion. Der verwendete Stand des vorherigen Repositories ist `main` mit der Kurzrevision `6e97e41`. Die vollständige SHA-256-Prüfsumme der dafür vorgesehenen Datei `HPC8364-ADCS-Labor.zip` vom 18. Dezember lautet

```text
476e7f1025f492549e188b48bf85abee354b0888068b0a763569cdc952cb8913
```

Das [Konvertierungsskript](../access/Initialize-AgentWorkspace.ps1) verarbeitet genau dieses Archiv. Auch bei einer entpackten Kopie wird die Original-ZIP als Referenz benötigt. Es startet keine Git-Hooks, Terraform-Provider oder Skripte aus dem Archiv. Es übernimmt lediglich die PowerShell-Laufzeitdateien, das Terraform-Modul, die Provider-Lockdatei und `.gitignore`. Der Agent kann Änderungen in seiner neuen Kopie entwickeln. Für eine andere Basisversion müssen die Änderungen geprüft und die Konvertierung erneut getestet werden. Niemals einen fehlerhaften Hash einfach ersetzen.

Die Arbeitskopie liegt in einem geschützten Verzeichnis auf einem isolierten Runner. Keine Admin-Azure-CLI-Sitzung, gemeinsamen Runner-Verzeichnisse, Terraform-Steuerdateien aus einer fremden Arbeitskopie, unkontrollierten Provider-Spiegel oder fremden Git-Workflows zulassen. Das Agentenprofil `Infra` kann die Inhalte der eigenen Labor-VMs und den eigenen Terraform-State einschließlich DSRM-Kennwort und späterer HPC-Schlüssel kontrollieren. Für die tatsächliche Autorisierung zählen Entra, Azure-Rollen, Azure Policy und die Trennung von anderen Systemen. Die Schutzabfragen in Terraform helfen gegen Bedienfehler. Wer den Quelltext ändern darf, kann auch diese Abfragen ändern.

## Einmalig beim Agenten vorbereiten

Die folgenden Befehle gehen vom entpackten Zugriffsrepository, einem neuen privaten Ziel und einer ausdrücklich geprüften Terraform-Installation 1.11.4 aus. Der Konverter ruft nur `terraform fmt` auf, das das erzeugte HCL parst und formatiert. Er überschreibt keine bestehende Arbeitskopie. Der alternative Parameter `-Source ./hpc-azure-ad -ReleaseArchive ./HPC8364-ADCS-Labor.zip` vergleicht zusätzlich die für die Ausführung benötigten Dateien mit dem entpackten Quellverzeichnis.

```powershell
$manifest = (Resolve-Path ./agent.json).Path
& ./access/Initialize-AgentWorkspace.ps1 -Source ./HPC8364-ADCS-Labor.zip `
    -Manifest $manifest -Destination ./lab
```

| Änderung | Wirkung |
|---|---|
| `data.azurerm_resource_group.lab` | Die bereits bereitgestellte [Ressourcengruppe](https://github.com/hashicorp/terraform-provider-azurerm/blob/v4.50.0/website/docs/d/resource_group.html.markdown) wird gelesen. Der Terraform-State des Agenten verwaltet nur die darin angelegten Ressourcen. `destroy` soll die Gruppe und die administrativen Schutzmaßnahmen erhalten. |
| `local.lab_id` und logischer SQL-Servername | Die beim Bootstrap erzeugte feste Labor-ID und `sql-<labId>` binden die Namen an die genehmigte Richtlinie. Vorhandene `random_id`-Ressourcen bleiben für andere Verwendungen im Modul erhalten. |
| `agent.auto.tfvars.json` | Enthält Subscription, Region und Präfix. Bei direkter Variable für `login_username` kommt der Name der Agentenidentität hinzu. Es enthält keine Zugangsdaten. Weitere Pflichtwerte und explizit erlaubte VM-Größen anhand von `infra/variables.tf`, `agent.json` und dem Plan prüfen. |
| Identitätsabgleich | [Terraform-Bedingungen](https://developer.hashicorp.com/terraform/language/meta-arguments/lifecycle#precondition) prüfen Präfix, Standort, Subscription sowie [Mandant, Client-ID und Objekt-ID](https://github.com/hashicorp/terraform-provider-azurerm/blob/v4.50.0/website/docs/d/client_config.html.markdown). Die zurückgegebene ARM-Gruppen-ID und die Region werden nochmals verglichen. |
| Anbieterregistrierung | [AzureRM 4.50.0](https://github.com/hashicorp/terraform-provider-azurerm/blob/v4.50.0/website/docs/index.html.markdown) erhält `resource_provider_registrations = "none"`. Die [OIDC-Sitzung](../access/Connect-Agent.ps1) setzt auch `ARM_PROVIDER_ENHANCED_VALIDATION=false`. Der [Providerpfad](https://github.com/hashicorp/terraform-provider-azurerm/blob/v4.50.0/internal/resourceproviders/registration.go#L25-L31) überspringt damit die betreffenden Abfragen auf Subscription-Ebene. Der Administrator registriert benötigte Anbieter vorab. |
| SQL-Administration | Der Name bezeichnet die UAMI, die Administrator-ID stammt aus `data.azurerm_client_config.current.object_id`. Der [Provider](https://github.com/hashicorp/terraform-provider-azurerm/blob/v4.50.0/internal/services/mssql/mssql_server_resource.go#L710-L734) übermittelt die ID und den Anmeldenamen an Azure SQL. Die [dokumentierte UAMI-Zuordnung](https://github.com/hashicorp/terraform-provider-azurerm/blob/v4.50.0/website/docs/r/mssql_server.html.markdown#L70-L73) verwendet die Principal-ID. Diese SQL-Administratorrolle ist eine zusätzliche Berechtigung und muss beim Entzug separat berücksichtigt werden. |

Eine laufende Installation oder ein älterer Terraform-State darf nicht in diese Kopie verschoben werden. Die frühere Gruppenressource würde sonst beim nächsten Plan womöglich zur Löschung vorgeschlagen. Die Änderung der Labor-ID könnte weitere Ersetzungen auslösen. Auch der Namensraum des SQL-Servers ist global. Bei einem Konflikt den neuen Versuch über den Administrator neu planen.

## Plan und Abnahme

In einem geschützten, zugelassenen GitHub-Job die [Agentensitzung](../access/Connect-Agent.ps1) verwenden. Der folgende Ablauf legt keine Ressourcen an. Ausgaben und insbesondere der Plan sind vertraulich. Keine öffentlichen Logs oder automatischen Artefakt-Uploads verwenden.

```powershell
& ./access/Connect-Agent.ps1 -Manifest $manifest -Run {
    $PSNativeCommandUseErrorActionPreference = $true
    $ErrorActionPreference = 'Stop'
    terraform -chdir=lab/infra init -input=false -lockfile=readonly
    terraform -chdir=lab/infra validate
    terraform -chdir=lab/infra plan -input=false -out=lab.tfplan
}
```

1. Prüfen, dass weder die Ressourcengruppe selbst noch Rollen, Richtlinien, Managementidentitäten oder ein zweites Netzwerk zur Erstellung, Änderung oder Löschung vorgesehen sind. Die vier VMs müssen exakt zur Labor-ID passen. Die Größen müssen genehmigt sein.
2. Prüfen, dass die sieben SQL-Datenbanken zum erwarteten Server gehören, der öffentliche Zugriff deaktiviert bleibt und nur die genehmigte Agentenidentität als Entra-Administrator für diesen Versuch gesetzt wird. Die gesonderte Head-Identität dient der späteren Anwendung. Bei unklarer Zuordnung stoppen.
3. Nur den geprüften Plan im selben gesicherten Arbeitsbereich freigeben. Terraform-State, `.lab`, die verschlüsselten PFX-Dateien und das Journal müssen für Folgeaufrufe und den Abbau geschützt erhalten bleiben. Die Laboranleitung enthält die Aktionen `Domain`, `CaTest`, `Install`, `Rotate`, `Test` und `Retire`. Sie müssen unter derselben Agentenidentität ausgeführt werden. Permanente API-Geheimnisse oder AD-Konten für den Dienstprinzipal sind hier nicht nötig.
4. Eine verweigerte Azure-Operation nach Anbieter, Ressourcen-ID und tatsächlichem Aufruf untersuchen. Nicht automatisch weitere Rechte vergeben. Anschließend den Abbau und den Entzug der Rechte nach der [Hauptanleitung](../README.md) durchführen.

## Umfang der lokalen Prüfung

[Workspace.Tests.ps1](../tests/Workspace.Tests.ps1) verwendet ein **synthetisches** ZIP. Nur eine temporäre Kopie des Konverters akzeptiert diese Testdaten. Die Produktionsfassung weist das ZIP zurück. Die Tests prüfen unter anderem ein geändertes Quellverzeichnis, eine bereits belegte Zielstruktur, ein fremdes Profil, falsche Gruppe, HCL-Einschleusung, ein unerwartetes Backend und den Ausschluss alter Geheimnisse.

Mit dem Originalarchiv kann der Agent zusätzlich die tatsächliche Konvertierung lokal prüfen. Hierbei werden temporäre Testkennungen verwendet. Terraform formatiert die HCL-Dateien, ohne eine Azure-Sitzung zu benötigen.

```powershell
./tests/Workspace.Tests.ps1 -LabZip ./HPC8364-ADCS-Labor.zip
```

Mit Terraform 1.11.4 wurden die erzeugten Bedingungen in einem lokalen Modul mit eingebauter `terraform_data`-Ressource geprüft. Eine korrekte und neun abweichende Kombinationen lieferten das erwartete Ergebnis. Das echte Basisarchiv stand in dieser Arbeitssitzung nicht zur Verfügung. Die konkrete Übernahme der HCL-Blöcke, `terraform validate` mit den vollständigen Providern, die Azure-Berechtigungen, die Richtlinienauswertung und SQL-Authentifizierung bleiben offen. Bei einer Abweichung keine Sicherheitsbedingungen entfernen. Die Quelldeklarationen mit der vorgesehenen Revision abgleichen.
