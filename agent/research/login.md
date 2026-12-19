# Die Agentensitzung in GitHub Actions

[Connect-Agent.ps1](../access/Connect-Agent.ps1) meldet die verwaltete Identität in einem einzelnen PowerShell-Prozess an und begrenzt die lokale Azure-CLI-Konfiguration auf dessen Laufzeit. Den zugrunde liegenden Vertrauensaufbau beschreibt [Agentenidentität, OIDC und Azure SQL](identity.md).

## Voraussetzungen

1. Einen frischen, isolierten Linux-Runner für genau einen Job mit PowerShell ab 7.4 und einer Azure CLI mit [`az login --federated-token`](https://learn.microsoft.com/en-us/cli/azure/reference-index#az-login) bereitstellen. Für den Infrastrukturaufbau Terraform 1.11.4 und die geprüften Anbieter verwenden. Auf dem Runner dürfen keine Administratoranmeldung, Instanzidentität mit weiteren Rechten oder fremden Geheimnisse verfügbar sein.
2. In einem dedizierten, vertrauenswürdigen GitHub-Repository den Branch `main` sowie das [Environment](https://docs.github.com/en/actions/reference/workflows-and-actions/deployments-and-environments) schützen. Nur `main` zur Bereitstellung zulassen, unabhängige Freigabe und Reviews für Workflow, verwendete Actions und Skripte erzwingen. Den Agenten von Freigabe und Pflege dieser Regeln ausschließen.
3. Der Job wird per `workflow_dispatch` ausgelöst und ist mit genau diesem Environment verknüpft. Nur dieser Job erhält `id-token: write`. Bei Checkout `contents: read` hinzufügen und das Hinterlegen von Git-Zugangsdaten abschalten. Keine wechselnden Fremdaktionen, Pull-Request-Inhalte, Benutzerkommandos oder Debug-Protokolle verwenden.
4. Das vom Administrator erzeugte `agent.json` unverändert und integritätsgeschützt bereitstellen. Es enthält die Zielkennungen und das [exakte Subjekt](https://docs.github.com/en/actions/reference/security/oidc#immutable-subject-claims). Das private Betriebsverzeichnis mit Schlüsseln und Zustandsdateien separat bereitstellen. Es gehört weder ins Repository noch in die Jobprotokolle, Caches oder regulären CI-Artefakte.

**Die Sicherheitsgrenze liegt außerhalb des Skripts.** Jeder Prozess im berechtigten Job kann eine eigene OIDC-Bestätigung anfordern. Die lokalen Prüfungen schützen vor Verwechslungen. Erst die unabhängige Kontrolle von Repository, Branch und Environment sowie die Azure-Rechte begrenzen den Agenten. Ein Environment-Subjekt grenzt ohne zusätzliche Regeln keinen einzelnen Workflow ein.

## Einstieg im freigegebenen Job

Die folgenden Beispiele gehen vom Stamm der Erweiterung aus. Ein Aufruf ohne `-Run` prüft die Anmeldung und entfernt den temporären CLI-Ordner unmittelbar wieder. In demselben Prozess jeweils einen Skriptblock für die freigegebenen Schritte ausführen.

```powershell
& ./access/Connect-Agent.ps1 -Manifest ./agent.json
```

Für das Profil `Operate` mit einer vorbereiteten Übergabe und einem eigenen privaten Arbeitsverzeichnis auf demselben Dateisystem kann so ein Test gestartet werden.

```powershell
& ./access/Connect-Agent.ps1 -Manifest ./agent.json -Run {
    & ./access/Invoke-OperatorLab.ps1 -Manifest ./agent.json `
        -Repository /private/lab/hpc-azure-ad -Handoff /private/lab/handoff -Action Test
}
```

Für das Profil `Infra` nach der Vorbereitung der separaten Arbeitskopie beispielsweise die Initialisierung und Validierung starten.

```powershell
& ./access/Connect-Agent.ps1 -Manifest ./agent.json -Run {
    terraform -chdir=/private/lab/agent/infra init -input=false -lockfile=readonly
    if ($LASTEXITCODE) { throw 'Providerinitialisierung fehlgeschlagen' }
    terraform -chdir=/private/lab/agent/infra validate
    if ($LASTEXITCODE) { throw 'Validierung fehlgeschlagen' }
}
```

Die Beispiele setzen bereits eingerichtete private Pfade voraus. Bei einem neuen Job das Betriebsverzeichnis ausschließlich aus einer geschützten und konsistenten Kopie wiederherstellen. Einen begonnenen Vorgang vor der Wiederholung abgleichen. Eine neue Anmeldung stellt keine Laborzustände wieder her.

## Welche Prüfungen und Erneuerungen laufen

- Der [GitHub-Kontext](https://docs.github.com/en/actions/reference/workflows-and-actions/variables) muss zum geschützten Hauptbranch und zur manuellen Auslösung passen. Das Skript ruft die Bestätigung nur über HTTPS an der [GitHub-Actions-Domain](https://docs.github.com/en/actions/reference/runners/self-hosted-runners) ohne Weiterleitung ab. Es prüft Aussteller, Zielgruppe, Subjekt, Repository, gegebenenfalls stabile IDs, Jobumgebung, Branch, Ereignis, Commit, Lauf-ID und Zeitgrenzen. Diese Vorprüfung liest die Claims. Die Signaturprüfung erfolgt durch Microsoft Entra bei der Anmeldung.
- Die CLI-Anmeldung muss genau das festgelegte Abonnement liefern. `az account show` prüft anschließend Mandant, Azure Public Cloud, Status, Typ des Dienstprinzipals und Client-ID. Weitere Abonnements führen zum Stopp. Das allein schließt zusätzliche Rechte innerhalb des Abonnements oder auf Datenebene nicht aus.
- Der Controller ruft in diesem Prozess `az account get-access-token` für ARM und gegebenenfalls Azure SQL auf. Ein auf den Skriptaufruf begrenzter Alias erneuert die Anmeldung bei der nächsten Tokenanfrage nach 25 Minuten. Bei einer fehlgeschlagenen Tokenanfrage holt er einmal eine frische Bestätigung und wiederholt nur die Anfrage. Das ist eine lokale Strategie für die [variablen Laufzeiten](https://learn.microsoft.com/en-us/entra/identity-platform/access-tokens#token-lifetime). Die Erneuerung gilt weder für gestartete Fremdprozesse noch für direkt aufgerufene CLI-Binärdateien.
- Der [AzureRM-Provider](https://github.com/hashicorp/terraform-provider-azurerm/blob/v5.16.0/website/docs/guides/service_principal_oidc.html.markdown#L130-L146) verwendet separat die dynamischen GitHub-OIDC-Variablen. Das Skript setzt `ARM_USE_OIDC=true`, `ARM_USE_CLI=false`, `ARM_USE_MSI=false` und `ARM_USE_AKS_WORKLOAD_IDENTITY=false`. Es entfernt für diese Sitzung konkurrierende Zugangsdaten, Datei- und Endpunktvorgaben sowie Azure-DevOps-Variablen. Microsoft Entra prüft die tatsächliche Föderation.

## AzureRM 5.16.0 mit eingeschränkten Rechten

AzureRM 5 lehnt [jede nicht leere Belegung](https://github.com/hashicorp/terraform-provider-azurerm/blob/v5.16.0/internal/provider/provider.go#L483-L485) von `ARM_PROVIDER_ENHANCED_VALIDATION` ab. Auch der alte Wert `false` führt zum Fehler. Das Skript entfernt diese Variable und `ARM_SKIP_PROVIDER_REGISTRATION` im Prozess. Auch bei direkten Terraform-Aufrufen außerhalb des Wrappers vorher die veralteten Variablen aus der Umgebung entfernen.

| Umgebung während der Sitzung | Wirkung |
|---|---|
| `ARM_RESOURCE_PROVIDER_REGISTRATIONS=none` | Der Administrator registriert die benötigten Anbieter vorab. Der Agent erhält kein Registrierungsrecht. |
| `ARM_PROVIDER_ENHANCED_VALIDATION_RESOURCE_PROVIDERS=false` | Ohne zusätzliche manuelle Registrierungen entfällt der [Aufbau des Provider-Caches](https://github.com/hashicorp/terraform-provider-azurerm/blob/v5.16.0/internal/resourceproviders/registration.go#L24-L30). |
| `ARM_PROVIDER_ENHANCED_VALIDATION_LOCATIONS=false` | Für die Standortprüfung im Provider ist keine zusätzliche abonnementweite Auflistung nötig. Die Freigabe und das Terraform-Modul binden den Standort. |
| `ARM_PROVIDER_ENHANCED_VALIDATION_PREFLIGHT_ENABLED=false` | Der Agent führt während der Planung keine optionale Azure-Preflight-Validierung aus. Der [administrative Vorabtest für VisualStudio50](vs50-preflight.md) bleibt aktiv. |

Der [Migrationsleitfaden](https://github.com/hashicorp/terraform-provider-azurerm/blob/v5.16.0/website/docs/guides/5.0-upgrade-guide.html.markdown#enhanced-validation) beschreibt diese Einzelschalter. Die [Terraform-Konfiguration](../../infra/versions.tf) fixiert die Einstellungen ebenfalls. Manche Azure-Fehler werden damit erst beim Anwenden erkannt. Ein Plan kann dennoch mit den Rechten des Agenten Azure-Daten lesen. Die serverseitige Azure Policy und RBAC bleiben wirksam.

## Grenzen und Teststand

Die kurzlebige Bestätigung ist beim CLI-Login technisch Teil der Prozessargumente. Sie kann von ausreichend berechtigten Prozessen eingesehen werden. Die [CLI-Konfiguration](https://learn.microsoft.com/en-us/cli/azure/azure-cli-configuration) einschließlich Anmeldedaten liegt in einem neuen temporären Ordner mit Modus `0700`. Ein vorhandener expliziter CLI-Konfigurationsordner wird abgewiesen. Bei normalem Ende oder Ausnahme entfernt das Skript seinen Ordner. Harter Prozessabbruch und Restdaten auf dem Datenträger erfordern das Verwerfen des isolierten Runners. Weder den Bestätigungstext noch den Inhalt eines Azure-Tokens ausgeben. Das Ende der Sitzung entzieht keine Rollen und macht bereits ausgegebene Tokens nicht sofort ungültig.

[Login.Tests.ps1](../tests/Login.Tests.ps1) verwendet eine lokale CLI-Attrappe und synthetische Claims. Unter Linux wurden unter anderem beide Subjektformate, falsche Zielidentitäten, zusätzliche Abonnements, abgelaufene oder unpassende Bestätigungen, die simulierte Erneuerung nach 65 Minuten und die Bereinigung bei Fehlern geprüft. Die Tests setzen zudem die veraltete Variable auf `false`, alle drei neuen Prüfschalter auf `true` und die Registrierung auf `all`. Der kontrollierte Prozess muss die isolierten Werte erhalten. Bei Erfolg und simulierter Unterbrechung müssen die ursprünglichen Einstellungen wiederhergestellt werden.

Im zusammengeführten Repository führt derselbe Test den unveränderten Controller `Invoke-Lab.ps1` in einer temporären Kopie aus. Für eine bereits eingerichtete Domäne prüft er das Zusammenspiel mit den vier VM-Abfragen, vier Managed Run Commands, dem Entfernen der Befehle und einer verweigerten optionalen Graph-Abfrage. Auch die erneute SQL-Tokenanforderung der Originalfunktion `Get-OperatorToken` wurde getestet. Dabei waren Terraform, Azure CLI und die ARM-Antworten simuliert. Ein echter GitHub- und Azure-Lauf mit Tokenwechsel, SQL-Zugriff und Rollenentzug ist noch erforderlich.
