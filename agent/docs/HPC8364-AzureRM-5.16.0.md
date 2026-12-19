# AzureRM 5.16.0 im HPC-Labor

**Migrations- und Sicherheitsbericht · 19. Dezember 2026 · slawak/hpc-azure**

Beide Laborzweige verwenden AzureRM 5.16.0. Die Tests auf GitHub bestätigen die Terraform-Konfigurationen. Für die Freigabe eines Agenten fehlen noch die Berechtigungsprüfung, ein echter Richtlinientest und der Nachweis des automatischen Abbaus im Zielabonnement.

## Entscheidung für den ersten Versuch

| Bereich | Ergebnis und Konsequenz |
|---|---|
| Infrastruktur | [main](https://github.com/slawak/hpc-azure/tree/main) mit DC01, HN01, CN01, CN02 und sieben Azure-SQL-Datenbanken. [workgroup](https://github.com/slawak/hpc-azure/tree/workgroup) dient dem Vergleich ohne AD, Agentenprofil oder Löschautomatik. |
| Agent | 71 Azure-Aktionen an einer neuen Laborgruppe. Das allgemeine Listenrecht entfällt. Ein gezielter Lesezugriff für SQL kommt hinzu. |
| Azure Policy | 84 Basisfälle und 79 zusätzliche Fälle für VisualStudio50 bestanden im lokalen Modell. Ob Azure die erwarteten Felder bei jedem Schreibzugriff auswertet, bleibt zu prüfen. |
| Abhängigkeiten | Dependabot ist aktiv. [PR 1](https://github.com/slawak/hpc-azure/pull/1) wurde wegen fehlender Freigabe der neuen Dateihashes rot. Der verbindliche Schutz von `main` ist separat vorbereitet. |
| Kosten | Keine Azure-Ressourcen erstellt. Die Guthabengrenze, verfügbare Quoten und der Löschzeitpunkt wurden in diesem Durchlauf nicht live bestätigt. |

> **Empfehlung** · Zuerst ein leeres Labor über 60 Minuten aufbauen und ohne Agentenfreigabe ablaufen lassen. Erst nach bestätigter Löschung in einer neuen Gruppe den vollständigen Test beginnen.

## Was als Nächstes zählt

Den alten Versuch mit seinem bisherigen Controller beenden. Im neuen Versuch die Azure-Metadaten vor der ersten Änderung prüfen. Das eigene AD und die optionale CA bleiben vollständig entbehrlich. Der Agent kann über DC01 beides kontrollieren.

Betriebsunterlagen · [VisualStudio50](https://github.com/slawak/hpc-azure/blob/main/agent/VisualStudio50.md) · [Agentenzugriff](https://github.com/slawak/hpc-azure/blob/main/agent/README.md) · [Updateverfahren](https://github.com/slawak/hpc-azure/blob/main/agent/research/dependabot.md) · [Git-Archiv](https://github.com/slawak/hpc-azure/tree/artifacts)

## 01 · Was sich beim Wechsel ändert

Der bisherige Stand verwendete AzureRM 4.50.0. [versions.tf](https://github.com/slawak/hpc-azure/blob/main/infra/versions.tf) und die [Lockdatei](https://github.com/slawak/hpc-azure/blob/main/infra/.terraform.lock.hcl) wählen nun exakt **5.16.0**. Der Teststand behält Terraform CLI 1.11.4 und Random 3.7.2. Das grenzt die Änderungen bei der Fehlersuche ein. Jede weitere Provider-Version braucht eine neue Prüfung.

### Drei Änderungen mit betrieblicher Wirkung

1. **Private DNS-Zone.** Die [VNet-Verknüpfung für Azure SQL](https://github.com/slawak/hpc-azure/blob/main/infra/sql.tf) erhält die vollständige `private_dns_zone_id`. Die früheren Argumente für Gruppen- und Zonennamen entfallen. Sie verweist auf das Labornetz. Die automatische Registrierung von VM-Namen bleibt deaktiviert.
2. **Anmeldung.** [Connect-Agent.ps1](https://github.com/slawak/hpc-azure/blob/main/agent/access/Connect-Agent.ps1) entfernt den alten Schalter `ARM_PROVIDER_ENHANCED_VALIDATION`. Der [Provider](https://github.com/hashicorp/terraform-provider-azurerm/blob/v5.16.0/internal/provider/provider.go#L483-L485) beanstandet bereits eine Belegung mit `false`. Tests beginnen mit widersprüchlichen Umgebungswerten und prüfen die Bereinigung.
3. **Abonnementzugriffe.** Der [Provider](https://github.com/hashicorp/terraform-provider-azurerm/blob/v5.16.0/internal/resourceproviders/registration.go#L24-L30) soll keine Anbieter registrieren. Die drei optionalen Prüfungen für Standorte, Ressourcenanbieter und Preflight sind deaktiviert. Der Administrator prüft die Voraussetzungen vorab. Azure RBAC und Azure Policy gelten weiterhin.

### Alte und neue Bereitstellungen trennen

Ein laufendes 4.x-Labor mit der dazugehörigen Freigabe, dem alten Journal und den bisherigen Skripten abbauen. Die neue Rolle, Richtlinie und Laufzeit erhalten neue Prüfsummen. Die Übernahme eines bestehenden Terraform-State wurde nicht getestet. Kein manuelles Umschreiben der Freigaben zur Umgehung eines Abbruchs.

Der [Quellimport](https://github.com/slawak/hpc-azure/blob/main/agent/access/Lab.Source.ps1) prüft das historische Archiv vollständig. Er übernimmt 21 Laufzeitdateien und ergänzt fünf geprüfte Dateien aus dem aktuellen Repository. Das betrifft den Windows-PFX-Import, drei Terraform-Dateien und die Lockdatei. Die erzeugten Agentenverzeichnisse aus Originalarchiv und aktuellem Stand stimmten in allen 27 Dateien byteweise überein.

### Auf einem isolierten Linux-Runner nachvollziehen

Im Repository-Stamm mit PowerShell 7.4 oder neuer und ohne Azure-Anmeldedaten ausführen. Die letzten Schritte benötigen die signierten Provider und funktionierende lokale Prozesskommunikation.

```powershell
$PSNativeCommandUseErrorActionPreference = $true
$ErrorActionPreference = 'Stop'
./tests/DependencyPins.Tests.ps1
terraform -chdir=infra init -backend=false -lockfile=readonly -input=false
terraform -chdir=infra validate
terraform -chdir=infra test '-filter=tests/lab.tftest.hcl'
./agent/tests/Test-ProviderModule.ps1
```

Grundlagen · [HashiCorp-Migrationsleitfaden](https://github.com/hashicorp/terraform-provider-azurerm/blob/v5.16.0/website/docs/guides/5.0-upgrade-guide.html.markdown) · [Lockdateien](https://developer.hashicorp.com/terraform/language/files/dependency-lock) · [Herkunft der Quellen](https://github.com/slawak/hpc-azure/blob/main/agent/research/integration.md)

## 02 · Was der Agent tun darf

Die [Infrastrukturrolle](https://github.com/slawak/hpc-azure/blob/main/agent/access/Infra.actions.json) enthält 67 Aktionen. Zwei davon überschneiden sich mit den sechs [Betriebsaktionen](https://github.com/slawak/hpc-azure/blob/main/agent/access/Operate.actions.json). Für `Infra` und VisualStudio50 ergibt das **71 verschiedene Aktionen** an genau einer Laborgruppe. `Operate` allein erhält sechs Aktionen an jeder der vier VMs.

| Änderung | ARM-Aktion | Grund und Wirkung |
|---|---|---|
| Entfernt | `Microsoft.Resources/subscriptions/resourceGroups/resources/read` | Terraform liest die bekannte Gruppe direkt. Die vollständige Inventur bei Einrichtung und Abschluss bleibt beim Administrator. Typbezogene Leserechte bleiben bestehen. |
| Hinzugefügt | `Microsoft.Sql/servers/databases/replicationLinks/read` | Vor dem Anlegen einer DTU-Datenbank fragt der Provider vorhandene Links ab. Das Recht erlaubt weder das Anlegen von Replikaten noch einen Failover. |

Der [SQL-Erstellungspfad](https://github.com/hashicorp/terraform-provider-azurerm/blob/v5.16.0/internal/services/mssql/resources/mssql_database/r_create.go#L113-L119) fragt auch bei einer neuen Einzeldatenbank nach Replikationspartnern. Eine [fehlende Ressource](https://github.com/hashicorp/terraform-provider-azurerm/blob/v5.16.0/internal/services/mssql/resources/mssql_database/database.go#L44-L54) wird anders behandelt als ein verweigerter Zugriff. Der Aufruf existierte schon in 4.50.0. Damit schließt die Änderung eine frühere Lücke.

### Wo die Grenze tatsächlich verläuft

- **Azure.** Die Rolle enthält keine DataActions und vergibt keinen Zugriff auf die Kontrollgruppe oder andere Gruppen. Geerbte Rollen, Gruppenmitgliedschaften und fremde Föderationen separat ausschließen. Gezielt die effektiven Zuweisungen auf allen übergeordneten Ebenen prüfen.
- **Windows und AD.** Run Command auf DC01 bedeutet faktisch Kontrolle über den Forest und die optionale CA. Keine Verbindung zu produktiven Netzen, Schlüsseln oder Verzeichnisdiensten einrichten.
- **SQL.** Die Aufbauidentität wird Entra-Administrator des Testservers. HN01 besitzt eine eigene Anwendungsidentität. Eine entfernte Azure-Zuweisung schließt fortbestehende Datenbank- und Gastzugänge nicht aus.

> **SQL-Schutz prüfen** · Der [Provider](https://github.com/hashicorp/terraform-provider-azurerm/blob/v5.16.0/internal/services/mssql/resources/mssql_database/r_create.go#L523-L534) setzt die Alarmrichtlinie je Datenbank im aktuellen Modul auf `Disabled`. Auch die [Express-Schwachstellenbewertung](https://github.com/hashicorp/terraform-provider-azurerm/blob/v5.16.0/internal/services/mssql/resources/mssql_server/r_schema.go#L128-L133) bleibt ausgeschaltet. Erforderlichen Schutz und mögliche Zusatzkosten vor dem Aufbau klären.

Grundlagen · [Aufrufanalyse und Rechte](https://github.com/slawak/hpc-azure/blob/main/agent/research/infra-actions.md) · [Microsoft zu eigenen Rollen](https://learn.microsoft.com/azure/role-based-access-control/custom-roles) · [OIDC-Anmeldung](https://github.com/slawak/hpc-azure/blob/main/agent/research/login.md)

## 03 · Was Azure Policy abweisen soll

Die [Grundregel](https://github.com/slawak/hpc-azure/blob/main/agent/access/Guard.rules.json) begrenzt die Aufbaurolle. Der [Zusatz für VisualStudio50](https://github.com/slawak/hpc-azure/blob/main/agent/access/VS50.Guard.ps1) bindet weitere Felder an den genehmigten Versuch. Der Abgleich verfolgte die Terraform-Werte bis zu den Daten, die der Provider an Azure übermittelt.

| API und Bereich | Geprüfte Bedingungen |
|---|---|
| Netzwerk · 2025-07-01 | Keine Freigabe eines Subnetzes über `sharingScope = Tenant`. Die Sperre gilt direkt und für eingebettete Subnetze. Nur Standard-NAT. Im Guthabenprofil zusätzlich explizit abgeschalteter Standardausgang und NSG-Auswertung am privaten SQL-Endpunkt. |
| Private DNS · 2024-06-01 | Die Zonengruppe gehört zur vorgesehenen privaten SQL-Zone. Der Link verweist auf das Labornetz und registriert keine VM-Namen. |
| Compute · 2024-03-01 | Systemidentität auf HN01. Die Datenplatte an DC01 darf nur an LUN 0 ohne Hostcache angebunden werden. VisualStudio50 bindet außerdem Computernamen, Größen und VM-Namen. |
| Disks · 2023-04-02 | VisualStudio50 verlangt für die AD-Datenplatte `DenyAll` und abgeschalteten öffentlichen Zugriff. Betriebssystemplatten nach der Erstellung gesondert kontrollieren. |
| SQL · 2025-01-01 | Privater Zugriff und vorgegebene Administratoridentität. Als TLS-Mindestversion sind 1.2 und 1.3 erlaubt. Das Labor plant 1.2. |

### Prüfung vor dem ersten Apply

Der [Planprüfer](https://github.com/slawak/hpc-azure/blob/main/agent/research/vs50-plan.md) lehnt eine fremde DNS-Zone oder VNet-ID ab. Sind IDs beim Planen noch unbekannt, muss Terraform die richtigen Ressourcenreferenzen ausweisen. Die im Plan geprüften Ausdrücke garantieren nicht, dass der Agent ausschließlich Terraform verwendet. Daher prüft zusätzlich die Richtlinie den tatsächlichen ARM-Aufruf.

### Aussagekraft der Prüfung

**84 Basisfälle und 79 weitere Fälle** bestanden. Beide Regelbäume entsprachen dem [Microsoft-Schema](https://schema.management.azure.com/schemas/2020-10-01/policyDefinition.json). Die 39 Aliasnamen der Basis und die 91 der erweiterten Fassung wurden mit öffentlichen Metadaten abgeglichen. Der zweite Wert enthält die Basis. Drei Gegenproben erkannten eine fehlende API-Version, einen fehlenden Alias und einen falschen Ressourcentyp.

Bei der Abnahme besonders die erneuten Schreibzugriffe für NSG- und NAT-Zuweisungen, die automatisch erstellte Netzwerkkarte, das Anfügen der DC-Platte und den eingebetteten SQL-Administrator kontrollieren. Fehlende Felder oder ein unerwartetes Deny pro Aufruf untersuchen. Keine pauschale Ausnahme einrichten.

Grundlagen · [API-Versionen und Quellpfade](https://github.com/slawak/hpc-azure/blob/main/agent/research/v5-policy.md) · [Microsoft zu Aliasen](https://learn.microsoft.com/azure/governance/policy/concepts/definition-structure-alias) · [Verbleibende Risiken](https://github.com/slawak/hpc-azure/blob/main/agent/research/vs50-guard.md)

## 04 · Wie Dependabot geprüft wird

[Dependabot](https://github.com/slawak/hpc-azure/blob/main/.github/dependabot.yml) überprüft auf dem Standardzweig montags um 07:00 Uhr die Terraform-Provider unter `/infra` und um 07:30 Uhr die GitHub Actions. Beide Zeiten gelten für Berlin. Die Terraform-CLI im Workflow und das inaktive OIDC-Beispiel erfordern weiterhin eine gesonderte Prüfung.

### Positiv- und Negativnachweis auf GitHub

| Vorgang | Beobachtung |
|---|---|
| [Migration auf main](https://github.com/slawak/hpc-azure/actions/runs/50458236393) | Die drei Prüfaufträge und der Sammelcheck **HPC CI** waren erfolgreich. Alle drei Terraform-Varianten wurden validiert. |
| [Dependabot-PR 1](https://github.com/slawak/hpc-azure/pull/1) | Der Bot schlug Random 3.9.1 vor und aktualisierte Version und Lockdatei. Die [CI](https://github.com/slawak/hpc-azure/actions/runs/50458318221/job/155691830432) erkannte die geänderte Versionsdatei vor der Installation. Der Sammelcheck meldete einen Fehler. |
| Lokale Gegenprobe | Nach Anpassung nur des ersten Hashes erkannte die Prüfung zusätzlich die veränderte Lockdatei. Nach beiden Anpassungen bestanden Pin-, Quell-, Format- und Arbeitskopietests in einer isolierten Kopie. Random 3.9.1 wurde dabei weder ausgeführt noch freigegeben. |

Der [Workflow](https://github.com/slawak/hpc-azure/blob/main/.github/workflows/validate.yml) verwendet gehostete Runner, Leserechte auf den Quellcode, festgeschriebene Checkout-Commits und keine Azure-Anmeldung. Eine manuelle Prüfung von Release, Lockdatei, Paketquelle, Rollen und Richtlinien geht jeder Änderung der [Laufzeitfreigabe](https://github.com/slawak/hpc-azure/blob/main/agent/access/Lab.files.json) voraus. Ein Bot darf seine Änderungen nicht automatisch freigeben.

### Merge-Regel und direkte Pushes

**Die CI läuft automatisch. Eine serverseitige Merge-Sperre war bei der Prüfung inaktiv.** Der [vorbereitete Regelsatz](https://github.com/slawak/hpc-azure/blob/main/.github/rulesets/hpc-ci-main.json) verlangt für alle Änderungen an `main` einen aktuellen PR und einen grünen Check der GitHub-Actions-App. Das würde auch direkte Pushes des Eigentümers einschränken. Deshalb bleibt die Aktivierung eine gesonderte administrative Entscheidung.

Auf einem vertrauenswürdigen Rechner mit angemeldeter GitHub CLI im Repository-Stamm ausführen. Die erste Zeile prüft nur. Die zweite aktiviert die Regel.

```powershell
./agent/access/Set-HpcCiRule.ps1
./agent/access/Set-HpcCiRule.ps1 -Apply
```

Grundlagen · [Ablauf und Abnahme](https://github.com/slawak/hpc-azure/blob/main/agent/research/dependabot.md) · [GitHub-Regeln](https://docs.github.com/en/rest/repos/rules#create-a-repository-ruleset) · [Freigabeprüfung](https://github.com/slawak/hpc-azure/blob/main/tests/DependencyPins.Tests.ps1)

## 05 · Welche Tests bestanden haben

Die [GitHub-Ausführung des geprüften Codes](https://github.com/slawak/hpc-azure/actions/runs/50458761625) gehört zum Quellstand [04640da](https://github.com/slawak/hpc-azure/commit/04640da2ded39d76977900bdf895d30ac17aacec). Der lokale Archivstand dieser Codeänderung heißt `42779b1`. Der Bericht und die Einstiegstexte kommen anschließend hinzu.

| Prüfung | Beobachtung |
|---|---|
| [Terraform auf Ubuntu](https://github.com/slawak/hpc-azure/actions/runs/50458761625/job/155693233271) | AzureRM 5.16.0 mit HashiCorp-Signatur installiert. Drei gültige Konfigurationen. **7 Mock-Tests** bestanden, davon vier im Basismodul, einer für Infra und zwei für VisualStudio50. Keine echte Azure-Anmeldung. |
| [Vergleichszweig](https://github.com/slawak/hpc-azure/actions/runs/50458101586/job/155691153066) | Provider initialisiert, Modul validiert und vier weitere Terraform-Tests bestanden. Der alte Windows-PFX-Pfad in diesem Zweig bleibt eine gesonderte Einschränkung. |
| [Windows Server 2025](https://github.com/slawak/hpc-azure/actions/runs/50458761625/job/155693233242) und [Ubuntu](https://github.com/slawak/hpc-azure/actions/runs/50458761625/job/155693233050) | Gastskripte mit Windows PowerShell 5.1 geparst. PowerShell-7-Tests auf beiden Systemen erfolgreich. Windows prüfte zusätzlich CryptoAPI, Sperrlisten und den PFX-Import mit flüchtigen Schlüsseln. |
| Lokaler Prüfstand | 71 PowerShell-Dateien geparst, 22 unterschiedliche SQL-Batches mit ScriptDom analysiert. 14 Agententestprozesse erfolgreich. OIDC, CLI, ARM, abgelaufene Pläne und Abbau mit simulierten Antworten geprüft. |
| Statisches Providerschema | [Prüfung](https://github.com/slawak/hpc-azure/blob/main/tests/azurerm_schema.py) gegen die festgelegte SHA-256 des Schemas. 245 Felder im Basismodul, 243 für Infra, 247 für VisualStudio50 und 206 im Vergleichszweig. |
| CI und Regelsatz | 13 Gegenproben bei geänderten Abhängigkeiten sowie alle 16 Kombinationen der beiden Job-Ergebnisse geprüft. Die Regelerstellung wurde mit einer nachgebildeten CLI getestet. Keine GitHub-Regel angelegt. |

### Was die negativen Prüfungen abdecken

Die Tests wiesen unter anderem fremde DNS- und Netzwerkziele, einen abgelaufenen Plan, veränderte VM-Größen und eine abweichende Identität ab. In der simulierten Abbauprüfung blieb die Steuerung außerhalb der Agentengruppe. Der Test kontrollierte bei Entzug und Wiederholung auch die verbleibenden Rollen und die Föderation.

### Grenzen der Nachweise

Die lokale Sandbox erlaubte keine Unix-Sockets für die Terraform-Plugins. Die erfolgreichen Providerläufe stammen deshalb von GitHub. Das HPC-Vollmedium war für diese Wiederholung nicht vorhanden. Keiner dieser Tests hat HPC auf echten Azure-VMs installiert oder das SQL-Schema gegen einen laufenden Server ausgeführt.

Grundlagen · [Lokale Befehle](https://github.com/slawak/hpc-azure/blob/main/research/pruefstand.md) · [Testmodul](https://github.com/slawak/hpc-azure/blob/main/agent/tests/Test-ProviderModule.ps1) · [Windows- und Azure-Abnahme](https://github.com/slawak/hpc-azure/blob/main/docs/Abnahme.md)

## 06 · Freigabe im Zielabonnement

Die folgenden Schritte sind offen. Maßgeblich ist die [Betriebsanleitung](https://github.com/slawak/hpc-azure/blob/main/agent/VisualStudio50.md). Den ersten vollständigen Lauf nur mit entbehrlichen Testdaten beginnen. Falls eine Sperre des gemeinsamen Abonnements andere Anwendungen gefährden würde, eine separate Testsubscription verwenden.

### 1. Metadaten und bestehende Zugriffe lesen

Als Administrator im Repository-Stamm mit der bewusst ausgewählten Azure-CLI-Sitzung arbeiten. `$subscription` muss die unabhängig bestätigte Ziel-GUID enthalten.

```powershell
./agent/tests/Infra.Tests.ps1 -CheckOperationsInSubscription $subscription
./agent/tests/VS50Guard.Tests.ps1 -CheckAliasesInSubscription $subscription
```

64 von 67 Infra-Aktionen ließen sich direkt in den Microsoft-Tabellen nachweisen. Die drei NAT-Operationen wurden über API-Unterlagen abgeglichen. Der Livekatalog muss alle 71 Namen als Verwaltungsaktionen bestätigen. Identität, übergeordnete Rollen, Guthaben, Kostenalarme und Quoten separat prüfen.

### 2. Automatik ohne Agent testen

`Prepare` mit 60 Minuten, dann `Audit`. Kein `Grant`. Runner schließen. Nach Ablauf den Workflow und die tatsächliche Löschung der Laborgruppe mit `VerifyCleanup` kontrollieren. Bei einem Fehler keine weitere Freigabe erteilen. Abbau der Kontrollressourcen nach [Abbauanleitung](https://github.com/slawak/hpc-azure/blob/main/agent/research/vs50-expiry.md) abschließen.

### 3. Vollständigen Durchlauf separat abnehmen

1. Im neuen Versuch muss Azure die unerlaubte Test-NSG wegen der erwarteten Richtlinie abweisen. Erst danach Föderation und [Agentengrenzen](https://github.com/slawak/hpc-azure/blob/main/agent/access/Test-AgentBoundary.ps1) prüfen. Auf Kontrollgruppe, Löschworkflow und verwaltete Identität muss der Lesezugriff verweigert werden. Keine Schreibprobe in einer fremden Gruppe.
2. [Erstplan](https://github.com/slawak/hpc-azure/blob/main/agent/research/vs50-plan.md) mit 41 Erstellungen prüfen. Freigabe an den gespeicherten Plan binden. Privates DNS, SQL-Zugriff und tatsächliche Ressourcen kontrollieren.
3. Domäne aufbauen, bei Bedarf `CaTest` ausführen und HPC installieren. Job auf beiden Computes vor und nach Rotation, Rückfall und erneuter Rotation nachweisen.
4. Zum Schluss auch den Abbau der gefüllten Gruppe nachweisen. Keine Föderation, keine direkten Agentenrollen, keine Labor- oder Kontrollgruppe und keine unerklärten Restkosten zulassen.

**Abschlusskriterium** · `VerifyCleanup` muss nach der Bereinigung `labAbsent = True`, `federationAbsent = True`, `directAgentRolesRemaining = 0` und `controlRemaining = False` melden. Für verzögert verbuchte Kosten die Abrechnung nachkontrollieren.

Lieferumfang · [Git-ZIP und SHA-256](https://github.com/slawak/hpc-azure/tree/artifacts) · [Betriebsnachweise](https://github.com/slawak/hpc-azure/blob/main/agent/docs/Abnahme.md) · [Quellhistorie](https://github.com/slawak/hpc-azure/blob/main/agent/research/integration.md)
