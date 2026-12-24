# Das bestehende Terraform-Labor mit einer vorgegebenen Gruppe betreiben

Stand 19. Dezember 2026. Nur für das optionale Profil `Infra` und einen **neuen Versuch**. Beim Profil `Operate` stellt der Administrator das Labor selbst bereit. Die hier beschriebene Konvertierung ist für dieses Profil gesperrt.

## Ausgangsmaterial und Vertrauensgrenze

Der Administrator erstellt die isolierte Ressourcengruppe, eine separate Agentenidentität, die Rechte und die Richtlinie. Der Agent bekommt das öffentliche `agent.json` und die geprüfte Laborversion. Der verwendete Stand des vorherigen Repositories ist `main` mit der Kurzrevision `6e97e41`. Die vollständige SHA-256-Prüfsumme der dafür vorgesehenen Datei `HPC8364-ADCS-Labor.zip` vom 18. Dezember lautet

```text
476e7f1025f492549e188b48bf85abee354b0888068b0a763569cdc952cb8913
```

Das [Konvertierungsskript](../access/Initialize-AgentWorkspace.ps1) verarbeitet standardmäßig die 26 gebundenen Dateien aus dem [integrierten Git-Repository](integration.md). Die Option `-Source` akzeptiert alternativ den aktuell geprüften Stand als Verzeichnis oder das unveränderte Originalarchiv zusammen mit der [gebundenen Windows- und Providerkorrektur](integration.md). Es startet keine Git-Hooks, Terraform-Provider oder Skripte aus dem Archiv. Es übernimmt lediglich die PowerShell-Laufzeitdateien, das Terraform-Modul, die Provider-Lockdatei und `.gitignore`. Der Agent kann Änderungen in seiner neuen Kopie entwickeln. Für eine andere Basisversion müssen die Änderungen geprüft und die Konvertierung erneut getestet werden. Niemals einen fehlerhaften Hash einfach ersetzen.

Die Arbeitskopie liegt in einem geschützten Verzeichnis auf einem isolierten Runner. Keine Admin-Azure-CLI-Sitzung, gemeinsamen Runner-Verzeichnisse, Terraform-Steuerdateien aus einer fremden Arbeitskopie, unkontrollierten Provider-Spiegel oder fremden Git-Workflows zulassen. Das Agentenprofil `Infra` kann die Inhalte der eigenen Labor-VMs und den eigenen Terraform-State einschließlich DSRM-Kennwort und späterer HPC-Schlüssel kontrollieren. Für die tatsächliche Autorisierung zählen Entra, Azure-Rollen, Azure Policy und die Trennung von anderen Systemen. Die Schutzabfragen in Terraform helfen gegen Bedienfehler. Wer den Quelltext ändern darf, kann auch diese Abfragen ändern.

## Einmalig beim Agenten vorbereiten

Die folgenden Befehle gehen vom Unterordner `agent/`, einem neuen privaten Ziel außerhalb aller Git-Arbeitsbäume und einer ausdrücklich geprüften Terraform-Installation 1.11.4 aus. Der Konverter ruft nur `terraform fmt` auf, das das erzeugte HCL parst und formatiert. Er überschreibt keine bestehende Arbeitskopie.

```powershell
$manifest = (Resolve-Path /private/hpc/agent.json).Path
& ./access/Initialize-AgentWorkspace.ps1 -Manifest $manifest -Destination /private/hpc/lab
```

| Änderung | Wirkung |
|---|---|
| `data.azurerm_resource_group.lab` | Die bereits bereitgestellte [Ressourcengruppe](https://registry.terraform.io/providers/hashicorp/azurerm/5.16.0/docs/data-sources/resource_group) wird gelesen. Der Terraform-State des Agenten verwaltet nur die darin angelegten Ressourcen. `destroy` soll die Gruppe und die administrativen Schutzmaßnahmen erhalten. |
| `local.lab_id` und logischer SQL-Servername | Die beim Bootstrap erzeugte feste Labor-ID und `sql-<labId>` binden die Namen an die genehmigte Richtlinie. Die dann überflüssige `random_id.lab` entfällt. Der Zufallsgenerator für Kennwörter bleibt erhalten. |
| `agent.auto.tfvars.json` | Legt Subscription, Region, Präfix, VM-Größen und SQL-Anmeldenamen fest. Enthält keine Geheimnisse. Beim gewöhnlichen `Infra` muss `-VmSize` aus der genehmigten Liste stammen. Standard ist `Standard_D4s_v5`, sonst der erste genehmigte Eintrag. |
| Identitätsabgleich | [Terraform-Bedingungen](https://developer.hashicorp.com/terraform/language/meta-arguments/lifecycle#precondition) prüfen Größe, SQL-Namen, Präfix, Standort, Subscription sowie [Mandant, Client-ID und Objekt-ID](https://registry.terraform.io/providers/hashicorp/azurerm/5.16.0/docs/data-sources/client_config). Die zurückgegebene ARM-Gruppen-ID und die Region werden nochmals verglichen. |
| Anbieterregistrierung | [versions.tf](../../infra/versions.tf) deaktiviert die [Anbieterregistrierung](https://github.com/hashicorp/terraform-provider-azurerm/blob/v5.16.0/internal/resourceproviders/registration.go#L24-L30) und die erweiterten Vorprüfungen `locations`, `resource_providers` und `preflight_enabled`. Das begrenzt optionale Subscription-Aufrufe. Der Administrator prüft und registriert vorab. |
| OIDC | Die [Sitzung](../access/Connect-Agent.ps1) entfernt `ARM_PROVIDER_ENHANCED_VALIDATION`. Bereits die Belegung mit `false` ist [in v5 unzulässig](https://github.com/hashicorp/terraform-provider-azurerm/blob/v5.16.0/internal/provider/provider.go#L483-L485). Für die drei Nachfolgevariablen gilt jeweils `false`. |
| Privates DNS | [sql.tf](../../infra/sql.tf) referenziert die Zone über `private_dns_zone_id`. Ziel-ID, VNet und deaktivierte Registrierung sind Teil der [Planprüfung](vs50-plan.md). |
| SQL-Administration | Der Name bezeichnet die UAMI, die Administrator-ID stammt aus `data.azurerm_client_config.current.object_id`. Der [Provider](https://github.com/hashicorp/terraform-provider-azurerm/blob/v5.16.0/internal/services/mssql/resources/mssql_server/r_create.go#L88-L124) übermittelt die ID und den Anmeldenamen an Azure SQL. Die [dokumentierte UAMI-Zuordnung](https://registry.terraform.io/providers/hashicorp/azurerm/5.16.0/docs/resources/mssql_server) verwendet die Principal-ID. Diese SQL-Administratorrolle ist eine zusätzliche Berechtigung und muss beim Entzug separat berücksichtigt werden. |

Eine laufende Installation oder ein älterer Terraform-State darf nicht in diese Kopie verschoben werden. Die frühere Gruppenressource würde sonst beim nächsten Plan womöglich zur Löschung vorgeschlagen. Die Änderung der Labor-ID könnte weitere Ersetzungen auslösen. Auch der Namensraum des SQL-Servers ist global. Bei einem Konflikt den neuen Versuch über den Administrator neu planen.

## Sonderfall VisualStudio50

Dieses Profil nutzt weiterhin `Infra`. Nur `edition = VisualStudio50` aktiviert die zusätzlichen Prüfungen. Die Administratorin oder der Administrator erzeugt das zugehörige Manifest einschließlich des festen Zeitfensters. Der Agent startet denselben Konverter **ohne** `-VmSize`. Der Konverter ersetzt die einzelne Variable `vm_size` in der erzeugten Kopie durch `node_sizes`, prüft alle vier Schlüssel und bindet die komplette Zuordnung erneut in einer Terraform-Vorbedingung. Die Basisdateien im Repository bleiben unverändert.

| Knoten | Voreinstellung | Bei abweichendem Bedarf |
|---|---|---|
| DC01 | `Standard_D2s_v5` | Größe im administrativen Plan freigeben |
| HN01 | `Standard_D4s_v5` | Für die HPC- und SQL-Einrichtung zunächst die Voreinstellung verwenden |
| CN01 und CN02 | je `Standard_D2s_v5` | Für diese Funktionsprüfung einzeln planbar |

Jeder Eintrag muss sowohl im Manifest freigegeben sein als auch eine dieser beiden Größen benennen. Eine für CN01 genehmigte Größe erlaubt keinen Wechsel bei CN02. Ein zweites `tfvars`-Dokument oder ein CLI-Parameter mit geänderter Zuordnung lässt die Prüfung scheitern. Die Kosten einer anderen Konfiguration müssen vor einem neuen Versuch erneut bewertet werden.

Die vier Betriebssystemplatten heißen `os-<labId>-<host>` mit kleingeschriebenem Hostnamen. Die Plattengröße stammt aus dem Windows-Image. Für alle vier Platten wird `StandardSSD_LRS` verwendet. Die 32-GiB-Datenplatte von DC01 verbietet im [Datenträgerprofil](https://registry.terraform.io/providers/hashicorp/azurerm/5.16.0/docs/resources/managed_disk) den öffentlichen Netzwerkzugriff sowie den Netzwerkexport. Die Netzwerkschnittstelle des [privaten SQL-Endpunkts](https://registry.terraform.io/providers/hashicorp/azurerm/5.16.0/docs/resources/private_endpoint) heißt `nic-<labId>-sql`. Diese Namen ermöglichen gezielte Richtlinienprüfungen. Das Schema mit sieben SQL-Datenbanken bleibt erhalten.

### Zeitfenster und Kostenkontrolle

Der Konverter akzeptiert nur West Europe, 60 bis 360 volle Minuten und einen positiven Schätzwert bis zur Genehmigung von 1 bis 12 USD. Die generierten Terraform-Bedingungen prüfen diese Beträge und die Zeitspanne erneut. Die zugrunde liegenden Preisannahmen und die manuelle Restguthabenprüfung sind getrennte Schritte.

Der Konverter verlangt für `expiresUtc` einen Zeitpunkt in der Zukunft im Format `yyyy-MM-ddTHH:mm:ssZ`. Die Frist darf höchstens die freigegebene Laufzeit in der Zukunft liegen. Auch bei einer erneuten Konvertierung bleibt dieser absolute Zeitpunkt unverändert. Die 20 Azure-Ressourcenblöcke enthalten jeweils zwei Vergleiche mit der Frist. [plantimestamp()](https://developer.hashicorp.com/terraform/language/functions/plantimestamp) kontrolliert den Beginn der Planung. [timestamp()](https://developer.hashicorp.com/terraform/language/functions/timestamp) wird erst bei der Ausführung ausgewertet und kann so einen veralteten Plan abweisen. Beide verwenden den strikten Vergleich [timecmp(...) < 0](https://developer.hashicorp.com/terraform/language/functions/timecmp). Die Prüfungen liegen in der jeweiligen Ressource, damit sie den späteren Abbau nicht als Bedingung für das Lesen der Ressourcengruppe blockieren.

Eine bereits an Azure übermittelte Operation kann nach der Frist weiterlaufen. Auch ein teilweise erstelltes Labor kann Kosten verursachen. Die Prüfungen lesen keine Live-Abrechnung und erzwingen keinen automatischen Entzug von Rechten. Deshalb für diese Variante ausschließlich den [Plan- und Freigabeablauf](../access/Invoke-VS50Terraform.ps1) aus der [Hauptanleitung](../README.md) verwenden. Der administrative [Kosten- und Quotenabgleich](../access/VS50.Preflight.ps1), die unabhängige Bereinigung und die abschließende Ressourcenkontrolle bleiben erforderlich.

## Plan und Abnahme für gewöhnliches Infra

In einem geschützten, zugelassenen GitHub-Job die [Agentensitzung](../access/Connect-Agent.ps1) verwenden. Der folgende Ablauf legt keine Ressourcen an. Ausgaben und insbesondere der Plan sind vertraulich. Keine öffentlichen Logs oder automatischen Artefakt-Uploads verwenden.

```powershell
& ./access/Connect-Agent.ps1 -Manifest $manifest -Run {
    $PSNativeCommandUseErrorActionPreference = $true
    $ErrorActionPreference = 'Stop'
    terraform -chdir=/private/hpc/lab/infra init -input=false -lockfile=readonly
    terraform -chdir=/private/hpc/lab/infra validate
    terraform -chdir=/private/hpc/lab/infra plan -input=false '-out=lab.tfplan'
}
```

1. Prüfen, dass weder die Ressourcengruppe selbst noch Rollen, Richtlinien, Managementidentitäten oder ein zweites Netzwerk zur Erstellung, Änderung oder Löschung vorgesehen sind. Die vier VMs müssen exakt zur Labor-ID passen. Die Größen müssen genehmigt sein.
2. Prüfen, dass die sieben SQL-Datenbanken zum erwarteten Server gehören, der öffentliche Zugriff deaktiviert bleibt und nur die genehmigte Agentenidentität als Entra-Administrator für diesen Versuch gesetzt wird. Die gesonderte Head-Identität dient der späteren Anwendung. Bei unklarer Zuordnung stoppen.
3. Nur den geprüften Plan im selben gesicherten Arbeitsbereich freigeben. Terraform-State, `.lab`, die verschlüsselten PFX-Dateien und das Journal müssen für Folgeaufrufe und den Abbau geschützt erhalten bleiben. Die Laboranleitung enthält die Aktionen `Domain`, `CaTest`, `Install`, `Rotate`, `Test` und `Retire`. Sie müssen unter derselben Agentenidentität ausgeführt werden. Permanente API-Geheimnisse oder AD-Konten für den Dienstprinzipal sind hier nicht nötig.
4. Eine verweigerte Azure-Operation nach Anbieter, Ressourcen-ID und tatsächlichem Aufruf untersuchen. Nicht automatisch weitere Rechte vergeben. Anschließend den Abbau und den Entzug der Rechte nach der [Hauptanleitung](../README.md) durchführen.

## Umfang der lokalen Prüfung

[Workspace.Tests.ps1](../tests/Workspace.Tests.ps1) konvertiert die geprüften Laborquellen. Die Positivprüfung und zwölf Gegenproben mit der eingebauten Ressource `terraform_data` bestätigen die erwartete Abgrenzung. Veränderte Quellen, unzulässige Größen, fremde Identitäten und falsche Ziele wurden abgewiesen. Mit dem optionalen Originalarchiv vergleicht der Test die Ausgabedateien beider Quellen byteweise.

Für `VisualStudio50` liefen zusätzlich fünf Terraform-Fälle mit der eingebauten Ressource `terraform_data`. Ein aktueller Test-Apply gelang. Eine größere Compute-VM, eine zu hohe Kostenschätzung, ein abgelaufener Planungszeitpunkt und ein Apply nach Ablauf der Frist wurden erwartungsgemäß abgewiesen. Beim letzten Fall simuliert der Test eine frühere erfolgreiche Planung, indem er im temporären Testmodul einen früheren Zeitstempel einsetzt. Der tatsächliche Apply-Zeitvergleich bleibt aktiv. Weitere Negativfälle betreffen unzulässige Größen, fehlende oder zusätzliche Knoten, Zeitangaben mit Offset und falsche Kalendertage.

Die [Providerprüfung](../tests/Test-ProviderModule.ps1) verwendet den Konverter mit fiktiven Kennungen. Ohne Argumente initialisiert sie gesperrte Providerversionen, validiert das Modul und prüft `Standard`, `VisualStudio50`, `Local07` und `Client09` mit Mock-Providern. Die lokalen Varianten prüfen die Größe und den Umfang der Zuteilung. `Local07` verweigert CL01. `Client09` verweigert das Entfernen des Clients und Größenänderungen bei Servern und Client. Die Kreditvariante prüft dabei auch einen abgewiesenen Größenwechsel. Mit `-Edition VisualStudio50` lässt sich diese Suite einzeln starten. Die [CI-Konfiguration](../../.github/workflows/validate.yml) umfasst die Agententests. Die CI hat keine produktiven Azure-Zugangsdaten oder OIDC-Berechtigung. Zum separaten Nachweis in einer geeigneten Linux-Umgebung aus `agent/` aufrufen.

```powershell
./tests/Test-ProviderModule.ps1
```

Mit `-SchemaPath` führt das Skript die Syntaxprüfung der Test-HCL und den [statischen AzureRM-Abgleich](../../tests/azurerm_schema.py) durch. Der Download des Schemas und die Python-Abhängigkeiten sind im [Laborprüfstand](../../research/pruefstand.md) dokumentiert. Das unveränderte Modul bestand mit 245 Feldprüfungen, die normale Agentenfassung mit 243 und die Kreditvariante mit 247. Die vier zusätzlichen Felder betreffen die benannten OS-Platten, die SQL-Netzwerkschnittstelle und die beiden Zugriffseinstellungen der AD-Datenplatte. Die Azure-Gruppe wechselt dabei von einer Ressource zu einer Datenquelle. Die Providerinitialisierung bei der ursprünglichen AzureRM-Migration bestätigte die von HashiCorp signierten Versionen AzureRM 5.16.0 und Random 3.7.2. Für die konvertierte Fassung wurden dieselben Pakete anhand der Lockdatei geprüft und lokal gespiegelt.

[PR 1](https://github.com/slawak/hpc-azure/pull/1) aktualisiert Random in `main` auf **3.9.1**. Die [Änderung für UTF-8-Sonderzeichen](https://github.com/hashicorp/terraform-provider-random/blob/v3.9.1/CHANGELOG.md) betrifft die im [Modul](../../infra/main.tf) verwendete ASCII-Auswahl `_!-+` nicht. Alle 13 publizierten [SHA-256-Werte](https://releases.hashicorp.com/terraform-provider-random/3.9.1/terraform-provider-random_3.9.1_SHA256SUMS) sowie der entpackte Linux-AMD64-Paketinhalt stimmten mit der Lockdatei überein. Terraform 1.11.4 bestätigte die HashiCorp-Signatur bei der Initialisierung mit schreibgeschützter Lockdatei. Lediglich die beiden Laufzeithashes der Providerdateien änderten sich. Die Rollen und Azure Policy bleiben unverändert.

Der lokale Sandbox-Prozess durfte keinen Unix-Socket für den Provider öffnen. Im [GitHub-Test vom 19. Dezember 2026](https://github.com/slawak/hpc-azure/actions/runs/50458236393) liefen die Provider auf dem Ubuntu-Runner. Die Validierung aller drei Module sowie vier, ein und zwei Tests der jeweiligen Varianten mit simulierten Providern bestanden. Eine Azure-Anmeldung fand dabei nicht statt. Vor weiteren Versionswechseln die [Prüfschritte für Dependabot](dependabot.md) durchführen.

### Optional mit lokalen TCP-Verbindungen

Für isolierte Linux-Sandboxes mit blockierten Unix-Sockets aus `agent/` aufrufen. Der [Ablauf und die Sicherheitsgrenzen](../../research/loopback.md) beschreiben den Download, das Offline-Archiv und die optionale OpenTofu-Prüfung. Das zusätzliche Mock-Inventar für VisualStudio50 ersetzt keine Prüfung des gespeicherten Azure-Plans.

```powershell
./tests/Test-ProviderModule.ps1 -LoopbackProviders
```
