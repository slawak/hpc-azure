# Abhängigkeiten aktualisieren und die CI prüfen

Die [Dependabot-Konfiguration](../../.github/dependabot.yml) startet auf dem Standardzweig die [Versionsprüfungen](https://docs.github.com/en/code-security/how-tos/secure-your-supply-chain/secure-your-dependencies/configure-version-updates). Alle Updatevorschläge durchlaufen den [öffentlichen Prüfworkflow](../../.github/workflows/validate.yml). Die CI vergibt weder Freigaben noch führt sie einen Merge oder eine Azure-Bereitstellung aus. Sicherheitswarnungen und automatische Sicherheitsupdates sind gesonderte GitHub-Einstellungen.

| Quelle | Geplanter Termin in Europe/Berlin | Inhalt und Grenze |
|---|---|---|
| `terraform`, Verzeichnis `/infra` | Montags 07:00, höchstens drei offene Versions-PRs | Die beiden HashiCorp-Provider. Terraform CLI, der in Bash enthaltene Download und seine Prüfsumme sind separat zu pflegen. |
| `github-actions`, Wurzel `/` | Montags 07:30, höchstens zwei offene Versions-PRs | GitHub durchsucht `.github/workflows` und gegebenenfalls die Action in der Repository-Wurzel. Das [inaktive Beispiel](../examples/agent-check.yml) liegt außerhalb dieses Bereichs. |

Die [GitHub-Referenz](https://docs.github.com/en/code-security/reference/supply-chain-security/dependabot-options-reference) beschreibt die Zeitplanung und Verzeichnisse. Die [unterstützten Ökosysteme](https://docs.github.com/en/code-security/reference/supply-chain-security/supported-ecosystems-and-repositories) umfassen Terraform-Provider sowie über GitHub referenzierte Actions mit Commit-SHA. Für die administrative Kontrolle die Updateprotokolle im Dependency Graph unter **Dependabot** prüfen. Fehlende Pull Requests allein belegen keinen erfolgreichen Abruf.

## Einen Versions-PR prüfen

1. Die Änderung an Quelle und Zielversion mit dem offiziellen Release abgleichen. Nur einen geprüften Stand im isolierten Entwicklungsverzeichnis verwenden. Keine Azure-Anmeldung, kein früherer Terraform-State, keine Secrets. Die CI verwendet ausschließlich gehostete Runner mit Lesezugriff, deaktivierter Git-Credential-Persistenz und ohne OIDC-Berechtigung. Sie läuft auch für [Dependabot-PRs](https://docs.github.com/en/code-security/reference/supply-chain-security/troubleshoot-dependabot/dependabot-on-actions) und [Merge Queues](https://docs.github.com/en/actions/reference/workflows-and-actions/events-that-trigger-workflows#merge_group).
2. Bei **Provider-Updates** die exakten Versionen in [versions.tf](../../infra/versions.tf) mit der [Lockdatei](../../infra/.terraform.lock.hcl) abgleichen. Falls die Lockdatei fehlt oder veraltet ist, mit der geprüften Terraform CLI im sauberen Arbeitsverzeichnis über `terraform -chdir=infra providers lock -platform=linux_amd64` aktualisieren. Signaturmeldungen, Hashes und Änderungen für alle benötigten Plattformen kontrollieren. Für zusätzliche Ausführungsplattformen den Befehl um deren `-platform`-Argumente ergänzen. [HashiCorp zum Lockfile](https://developer.hashicorp.com/terraform/language/files/dependency-lock) und [zur Providerprüfung](https://developer.hashicorp.com/terraform/cli/commands/providers/lock).
3. Auswirkungen auf die [Agentenrechte](infra-actions.md), die [Azure Policy](guard.md), die [restriktive Variante](vs50-guard.md), [OIDC](login.md) und die [Planprüfung](vs50-plan.md) bewerten. Alle automatisch erzeugten IDs, neue REST-API-Versionen und zusätzliche Lesevorgänge prüfen. Ein grüner Test mit simulierten Providern beweist keine Azure-Berechtigung. Vor der Übernahme in die Betriebsumgebung einen eigenen Wegwerfversuch einplanen.
4. Bei **Action-Updates** die volle 40-stellige Commit-SHA im ursprünglichen [Checkout-Repository](https://github.com/actions/checkout) prüfen. Im öffentlichen Workflow und im inaktiven Beispiel denselben geprüften Wert hinterlegen. Die private Beispielanmeldung bleibt außerhalb von `.github/workflows`. Die [GitHub-Empfehlungen für Actions](https://docs.github.com/en/actions/reference/security/secure-use) gelten auch bei kleinen Updates.
5. Die [Dateiliste der geprüften Laufzeit](../access/Lab.files.json) erst nach inhaltlicher Prüfung und nur für genehmigte Änderungen aktualisieren. Dependabot kann keine Freigabe für diese Hashes erteilen. Eine Änderung der Provider mit veralteten Hashes oder eine abweichende Checkout-SHA lässt den ersten CI-Lauf absichtlich fehlschlagen. Auf dem geprüften PR-Zweig korrigieren oder den gesamten geprüften Stand in einem eigenen PR vorlegen. Keine pauschale Neuberechnung aller Freigaben im Bot-Job.

Mit PowerShell 7.4 oder neuer und Terraform 1.11.4 aus dem Repository-Stamm prüfen. Der erste Befehl zeigt die für die beiden Providerdateien berechneten Hashes an. Für die Agententests wird Linux benötigt.

```powershell
Get-FileHash -Algorithm SHA256 -LiteralPath 'infra/versions.tf','infra/.terraform.lock.hcl' |
    Format-List Path,Hash
./tests/DependencyPins.Tests.ps1
terraform -chdir=infra fmt -check -diff -recursive
if ($LASTEXITCODE) { throw 'Formatierung prüfen' }
terraform -chdir=infra init -backend=false -lockfile=readonly -input=false
if ($LASTEXITCODE) { throw 'Provider oder Lockdatei prüfen' }
terraform -chdir=infra validate
if ($LASTEXITCODE) { throw 'Terraform-Konfiguration prüfen' }
terraform -chdir=infra test '-filter=tests/lab.tftest.hcl'
if ($LASTEXITCODE) { throw 'Terraform-Mocks prüfen' }
./agent/tests/Test-ProviderModule.ps1
./agent/tests/Run.ps1
./tests/Run.ps1
```

## Den Check für main verbindlich machen

Der Job **HPC CI** bündelt Terraform und beide PowerShell-Plattformen. Er wird mit [`always()` und `needs`](https://docs.github.com/en/pull-requests/how-tos/merge-and-close-pull-requests/troubleshooting-required-status-checks) auch nach fehlgeschlagenen Vorgängern ausgewertet und akzeptiert ausschließlich Erfolg. Das Basismodul muss alle neun Mock-Tests bestehen. Für die Agentenmodule gelten die eigenen Prüfungen der erwarteten Testanzahl. Eine bewusst erweiterte Suite erfordert einen entsprechenden Abgleich.

Der eingecheckte [Regelsatz](../../.github/rulesets/hpc-ci-main.json) ist eine Vorlage. Nur ein **aktiver serverseitiger Regelsatz** macht die Prüfung beim Merge verbindlich. Vor einer Aktivierung mindestens einen erfolgreichen Lauf des neuen Checks und die bislang geltenden Regeln kontrollieren. Keine doppelte Regel importieren.

### Installation per GitHub CLI

Der [Installer](../access/Set-HpcCiRule.ps1) ist ausschließlich für den Administrator von [slawak/hpc-azure](https://github.com/slawak/hpc-azure) auf github.com vorgesehen. Ein separates Administratorkonto mit interaktiv angemeldeter [GitHub CLI](https://cli.github.com/manual/gh_auth_login) und PowerShell 7.4 oder neuer in einer vertrauenswürdigen Kopie verwenden. Keine Token in Umgebungsvariablen oder Argumenten. Niemals aus CI, aus dem Agentenarbeitsverzeichnis oder aus einem fremden Pull Request ausführen.

```powershell
# Im Repository-Stamm. Standardmäßig nur lesende GitHub-API-Aufrufe.
./agent/access/Set-HpcCiRule.ps1
# Erst nach Prüfung des Ergebnisses und der gewünschten Wirkung auf main.
./agent/access/Set-HpcCiRule.ps1 -Apply
```

Der erste Aufruf meldet `Dry run` oder einen bereits installierten Regelsatz. Vor der Erstellung prüft das Skript die Repository- und Inhaber-ID, Adminrechte, die SHA-256-Prüfsumme der Vorlage, einen eindeutigen [erfolgreichen Check](https://docs.github.com/en/rest/checks/runs#list-check-runs-for-a-git-reference) der erwarteten GitHub-App für den aktuellen Hauptzweig sowie den zugehörigen erfolgreichen [Workflowlauf](https://docs.github.com/en/rest/actions/workflow-runs#get-a-workflow-run) aus `.github/workflows/validate.yml`. Nur ein Push- oder manuell gestarteter Lauf auf `main` zählt. Unmittelbar vor dem POST liest der Installer den Branch erneut. `-Apply` legt höchstens einen Regelsatz an und liest ihn zurück. Gleichzeitige administrative Änderungen sind dabei auszuschließen.

Bei einem Konflikt mit bereits bestehendem Schutz, abweichenden Regeln oder unklarer Rückmeldung den Zustand in GitHub kontrollieren. Der Installer ändert oder entfernt keine bestehende Regel. Er löscht bei einem Rücklesefehler auch keine neu angelegte Regel. Der [isolierte CLI-Test](../tests/Ruleset.Tests.ps1) nutzt ausschließlich synthetische Antworten.

### Alternative im Web und Abnahme

1. Unter **Settings → Rules → Rulesets** den vorhandenen Schutz für `main` prüfen. Wenn die Regel fehlt, als Administrator die [JSON-Datei importieren](https://docs.github.com/en/repositories/configuring-branches-and-merges-in-your-repository/managing-rulesets/creating-rulesets-for-a-repository#importing-prebuilt-rulesets) und die Zielvorschau kontrollieren. Für die REST-API ist die Datei als [Regelsatz für ein Repository](https://docs.github.com/en/rest/repos/rules#create-a-repository-ruleset) ausgelegt.
2. Geltungsbereich ist nur `refs/heads/main`. Er verlangt einen PR, einen aktuellen Stand gegenüber `main` und **HPC CI** von der GitHub-Actions-App auf github.com (Integrations-ID 15368). Die Liste der Ausnahmen ist leer. Die Vorlage verlangt für ein persönliches Repository keine zusätzliche Genehmigung durch ein zweites Konto. Direkte Pushes nach `main` sind nach Aktivierung auch für den Eigentümer eingeschränkt. `workgroup` und `artifacts` bleiben unberührt.
3. Aktivierung und [wirksame Regeln](https://docs.github.com/en/rest/repos/rules#get-rules-for-a-branch) am Server kontrollieren. In einem Test-PR eine abweichende Action-SHA im inaktiven Beispiel erzeugen. Das Merge-Feld muss den fehlgeschlagenen Check als Sperre ausweisen. Nach Rücknahme der Änderung und vollständigem CI-Lauf erneut prüfen. Eine Änderung des Check-Namens muss mit der Repository-Regel abgestimmt werden.

Die App-Bindung kontrolliert den Ursprung des Ergebnisses. Personen mit Änderungsrechten können in einem PR auch den Workflow und Tests selbst verändern. Deshalb Änderungen an `.github/` und den Freigabeprüfungen besonders kontrollieren. Die eigentliche Azure-Anmeldung bleibt an ein eigenständiges, privates Repository mit geschütztem Environment gebunden.

## Ergebnis des ersten echten Updatevorschlags

Am 19. Dezember 2026 öffnete Dependabot [PR 1](https://github.com/slawak/hpc-azure/pull/1) für `hashicorp/random` 3.9.1. Die [CI für den PR](https://github.com/slawak/hpc-azure/actions/runs/50458318221) erkannte die geänderte `infra/versions.tf` vor dem Installieren des Providers. Der Sammelcheck schlug fehl. In einer temporären Kopie mit beiden Originaldateien aus dem PR meldete die Prüfung nach isolierter Anpassung des ersten Hashes zusätzlich die abweichende Lockdatei. Erst nach Anpassung beider Hashes liefen die Prüfungen für Pins, Quellen, Format und Arbeitskopie erfolgreich. Das war eine Gegenprobe ohne Ausführung des vorgeschlagenen Providers. Die Freigaben auf `main` blieben bei Random 3.7.2.
