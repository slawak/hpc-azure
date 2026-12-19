# Eingeschränkter Agentenzugriff für das HPC-Labor

Stand 19. Dezember 2026 · HPC Pack 2019, Build 6.3.8364.0 · Windows Server 2025 · Azure Public Cloud

**AzureRM 5.16.0.** [Migration und Nachweise](docs/HPC8364-AzureRM-5.16.0.md) · [Azure Policy und API-Versionen](research/v5-policy.md) · [Dependabot und CI](research/dependabot.md). Nur eine neue Agentenfreigabe in einer neuen Laborgruppe verwenden. Einen alten Versuch mit dem freigegebenen alten Controller und dessen Journal beenden. Keine Vermischung der Rollen, Richtlinien, Arbeitskopien oder States.

**Persönlicher Visual-Studio-Test mit 50 USD.** Die [Anleitung für VisualStudio50](VisualStudio50.md) beschreibt die eingeschränkte Variante von `Infra` mit verbindlicher Frist, eigenem Azure-Workflow, engeren Ressourcenregeln und geprüftem Terraform-Erstplan. Bei diesem Profil gilt der [eigene Ablauf zum Entzug](research/vs50-expiry.md). Die beiden allgemeinen Profile weiter unten haben keinen unabhängigen Azure-Timer. [Bericht als Markdown](docs/HPC8364-VisualStudio50.md) · [PDF](docs/HPC8364-VisualStudio50.pdf).

**Empfehlung für die erste Agentensitzung.** Wenn ein Administrator das Labor vorher installieren kann, `Operate` verwenden. Für eigenständige Entwicklung an Terraform, AD-Aufbau, CA-Installation oder SQL-Setup das Profil `Infra` in einer separaten, entbehrlichen Testsubscription wählen. Der einmalige Bootstrap nutzt eine **verwaltete Identität mit eigenem Entra-Dienstprinzipal**. Die Vertrauensstellung verbindet ihn per GitHub-OIDC mit einem geschützten Environment. Das erfordert kein langlebiges Client-Secret.

> **Beide Profile erlauben die vollständige Kontrolle der Windows-Gäste.** Run Command auf DC01 bedeutet faktisch Kontrolle von `hpc.test` und einer dort installierten CA. HN01 kann seine SQL-Identität nutzen. Weder ein zusätzlicher AD-Benutzer noch der PowerShell-Wrapper würden einen böswilligen Agenten daran hindern. Keine Vertrauensbeziehung, kein erreichbares Produktionsnetz, keine gemeinsam genutzten Schlüssel. Ist diese Kontrolle unzulässig, **kein Profil freigeben**. Dann braucht es einen getrennten Dienst mit festem, geprüftem Funktionsumfang und ohne beliebige Agentenbefehle auf den Gästen.

[Prüfbericht als Markdown](docs/HPC8364-ADCS-Agentenbericht.md) · [PDF](docs/HPC8364-ADCS-Agentenbericht.pdf) · [Abnahmeprotokoll](docs/Abnahme.md) · [Rollen und Quellcode](research/infra-actions.md)

| Entscheidung | Operate | Infra |
|---|---|---|
| Ausgangspunkt | Fertiges, exklusives, vom Admin installiertes Labor | Neue Laborgruppe mit fester ID und Richtlinie, leer bis zur Freigabe |
| Azure-Zuweisung | [Sechs Aktionen](access/Operate.actions.json) an jeder der vier VM-Ressourcen einzeln | [67 Infrastrukturaktionen](access/Infra.actions.json) plus die Betriebsaktionen, 71 eindeutige Rechte an genau einer Gruppe |
| Arbeitsumfang | Jobs, Zertifikatsrotation, Rückfall und Stilllegung | Terraform-Lebenszyklus, neuer Forest, optionale AD CS, Silent Setup und Betrieb |
| SQL | Keine direkte Agenten-Adminzuweisung. Über HN01 dennoch Zugriff auf die Labordaten möglich | Agent ist Entra-Administrator des logischen SQL-Testservers. Separate Befugnis auf Datenebene |
| Betriebsmaterial | Reduzierte geheime Übergabe, verschlüsselte PFX und Journal | Eigener State mit allen Kennwörtern sowie PFX und Journal |
| Ausgeschlossen | Erstellen, Ändern und Löschen der Azure-VM-Ressourcen | Löschen der Laborgruppe, Ändern der Kontrollgruppe und der Schutzrichtlinie |
| Für beide | Keine Azure-Rollenzuweisungen, keine Identitätsverwaltung, kein Abonnement-Reader | Kein Owner, Contributor, Directory Readers oder globales Graph-Anwendungsrecht |

Die letzte Zeile beschreibt die hier erteilten Rechte. Zusätzliche Gruppen-, Daten- und Drittzugriffe des Tenants immer unabhängig prüfen. `Operate` ist ein eigenständiges Ausgangsszenario. Wer bereits `Infra` besaß, kann Kennwörter, fremde Konten oder andere Zugänge behalten. Ein Rollenwechsel bereinigt dies nicht.

## 1. Dateien und Voraussetzungen

Das vollständige Git-Repository enthält das [Labor](../README.md) und die Erweiterung im Verzeichnis `agent/`. Die [Git-Historie und die geprüften Quellen](research/integration.md) sind enthalten. Das vorherige ZIP ist für den Betrieb entbehrlich. Die Befehlsfolge im Stamm des ausgepackten Repositorys starten. Für alle weiteren Aufrufe in `agent/` bleiben.

```powershell
Set-Location ./agent
./tests/Run.ps1
```

Zum lokalen Testen Linux, PowerShell ab 7.4 und Terraform 1.11.4 verwenden. Für den eigentlichen Zugang zusätzlich die aktuelle Azure CLI. Auf den isolierten Agenten gehört ausschließlich die freigegebene Arbeitskopie. Der Administrator arbeitet aus einem anderen, unveränderlichen Checkout. Niemals Agentenänderungen, Terraform-State eines Agenten oder seine Provider unter Admin-Anmeldung ausführen.

Vor dem ersten Start eine dedizierte, leere Testsubscription oder eine gleichwertig abgetrennte Umgebung vorbereiten. Kostenalarm, regionale Quoten, Laufzeit, Egress, Entzug und Löschverantwortung festlegen. Ein Budget warnt, es verhindert keine weiteren Kosten. `Infra` kann beispielsweise mehrere Datenträger anlegen, Gäste neu erstellen und erlaubte Ressourcen wiederholt verwenden. Der Schutz der Netzwerkgrenze muss außerhalb der Agentengruppe liegen.

### Vertrauensstellung für den Agenten

1. Ein privates, dediziertes GitHub-Repository und ein Environment `hpc-lab` einrichten. Nur geschütztes `main` zulassen. Einen unabhängigen Reviewer verlangen, Selbstfreigabe verhindern und Bypass einschränken. Schutz der Workflows und ihrer Abhängigkeiten über Rulesets und Reviews erzwingen. Falls der GitHub-Tarif diese Kontrollen nicht bietet, kein produktives Vertrauen einrichten.
2. [Beispielworkflow](examples/agent-check.yml) nach Prüfung in `.github/workflows/agent-check.yml` im Repository-Stamm übernehmen. Aus dem Ordner `agent/` geht das mit `Copy-Item ./examples/agent-check.yml ../.github/workflows/agent-check.yml`. Die Environment-Variable `HPC_AGENT_MANIFEST` beim ersten Lauf **leer lassen**. Manuell auf `main` auslösen. Der Workflow zeigt im ersten Schritt das genaue öffentliche `sub` an. Niemals das JWT kopieren. Der Workflow ist eine Anmelde- und Rechteprobe, kein Deployment.
3. Repository und IDs gegenprüfen. Bei neueren Repositories kann `repo:ORG@123/NAME@456:environment:hpc-lab` erforderlich sein. Ältere verwenden teilweise `repo:ORG/NAME:environment:hpc-lab`. Den tatsächlich geprüften Wert unverändert verwenden. [GitHub zum Subjekt](https://docs.github.com/en/actions/reference/security/oidc#immutable-subject-claims) und [OIDC-Laufzeit](research/login.md).
4. Für den Betrieb einen isolierten Linux-Runner ohne andere Anmeldungen, Cloud-Identitäten oder Geheimnisse einsetzen. Das OIDC-Subjekt autorisiert das Environment. Jeder zugelassene Job darin kann Tokens anfordern. Dem Agenten keine Schreibrechte an den Schutzregeln geben.

## 2. Administrator plant offline

Ein getrenntes Konto mit zeitweise aktivierten Rechten verwenden. Die [Berechtigungsmatrix](docs/Abnahme.md) nennt die benötigten Vorgänge. Vorab die Anbieter `Microsoft.Compute`, `Microsoft.ManagedIdentity` und bei `Infra` zusätzlich `Microsoft.Network` und `Microsoft.Sql` administrativ registrieren. Die Skripte registrieren sie nicht eigenmächtig. IDs und Region auf dem getrennten Admin-Rechner prüfen.

```powershell
$ErrorActionPreference = 'Stop'
az login --tenant '<Tenant-GUID>'
az account set --subscription '<Testsubscription-GUID>'
$acct = az account show -o json | ConvertFrom-Json
$acct | Select-Object id, tenantId, name, environmentName
```

Für die Planung die Zielwerte unabhängig mit der Freigabe abgleichen. Platzhalter im Beispiel ersetzen, besonders das tatsächlich angezeigte OIDC-Subjekt. Der neue Ordner muss außerhalb aller Git-Arbeitsverzeichnisse liegen. Die Planung selbst funktioniert offline mit bekannten IDs.

```powershell
$dir = Join-Path $HOME 'hpc-admin-01'
$settings = @{
    TenantId       = $acct.tenantId
    SubscriptionId = $acct.id
    Location       = 'westeurope'
    Subject        = 'repo:ORG@123/NAME@456:environment:hpc-lab'
    Directory      = $dir
    ReviewHours    = 8
}
```

**Genau eine Variante wählen.** Für `Operate` die reale Labor-ID einsetzen. Der vertrauenswürdige Betreiber muss das ursprüngliche Terraform-Labor, `Domain`, optional `CaTest` und `Install` bereits erfolgreich ausgeführt haben.

```powershell
$plan = ./access/New-AgentAccess.ps1 @settings -ExistingLabId 'hpcad8364-12345678'
```

**Alternativ für den Neuaufbau durch den Agenten** die erlaubten VM-Größen exakt an den geplanten Terraform-Lauf anpassen. Beispielwerte sind keine Pflichtgrößen. Eine neue Labor-ID wird erzeugt.

```powershell
$plan = ./access/New-AgentAccess.ps1 @settings -NewPrefix 'hpcad8364' `
    -VmSizes 'Standard_D4s_v5'
./tests/Infra.Tests.ps1 -CheckOperationsInSubscription $acct.id
./tests/Guard.Tests.ps1 -CheckAliasesInSubscription $acct.id
```

Die beiden Prüfbefehle lesen den Operationskatalog und die Policy-Aliase. Den Abgleich vor der ersten Infra-Freigabe abschließen. Das [Rollenmapping](research/infra-actions.md) erklärt die erforderlichen Aktionen. Die Liste enthält drei NAT-Lebenszyklusoperationen, deren genaue Namen im Abonnement zu bestätigen sind. Fehlende Berechtigungen ausschließlich anhand der konkreten ARM-Fehler prüfen. Keine Wildcards ergänzen.

## 3. Admin bereitet vor und erteilt Zugang

```powershell
$plan
Get-Content -Raw (Join-Path $dir 'role.preview.json')
$access = @{Directory=$dir; ConfirmLab=$plan.labId}
./access/Invoke-AgentAccess.ps1 @access -Action Prepare -WhatIf
./access/Invoke-AgentAccess.ps1 @access -Action Prepare
./access/Invoke-AgentAccess.ps1 @access -Action Audit
```

`Prepare` erstellt eine separate Kontrollgruppe und eine ungebundene benutzerseitig zugewiesene verwaltete Identität. Der Dienstprinzipal erhält zunächst weder die Laborrolle noch einen OIDC-Vertrauensanker. Für `Infra` entstehen zusätzlich eine neue Laborgruppe, eine Policy-Definition an der Subscription und eine Zuweisung an der Laborgruppe. `Operate` prüft die vorhandenen VM-IDs und die systemseitige Head-Identität. Es übernimmt keine fremde Ressourcengruppe.

- `control.json`, `access.lock` und die geprüfte Rollendefinition bleiben auf dem Admin-System. `control.json` ist für die Integrität des Entzugs entscheidend. Gegen Änderungen und Verlust schützen.
- Nur den unveränderten Inhalt von `agent.json` als geschützte GitHub-Environment-**Variable** `HPC_AGENT_MANIFEST` eintragen. Das Manifest enthält Kennungen und keine Zugangsdaten.
- Bei `Operate` **zusätzlich** die [reduzierte Übergabe](research/operate.md) erzeugen. Das folgende Beispiel setzt den vertrauenswürdigen Originalcontroller mit State, gültigem Laborjournal und PFX voraus.

```powershell
./access/Export-OperatorHandoff.ps1 -Manifest (Join-Path $dir 'agent.json') `
    -Repository '/privat/admin/hpc-azure-ad' -Handoff '/privat/admin/transfer'
```

Die Übergabe enthält drei Kennwörter, PFX und das für die Fortsetzung notwendige Journal. Nur per geschütztem Geheimnistransfer auf dem exklusiven Runner bereitstellen. Sie gehört weder ins Manifest noch in Git, CI-Artefakte oder gewöhnliche Job-Logs. Ab Übergabe nur einen aktiven Controller verwenden.

**Zeitfenster öffnen.** Die folgende Variante erteilt Zugriff und läuft auf dem Admin-Rechner weiter. Nur für `Infra` kommt die zweite ausdrückliche Bestätigung hinzu. Den genehmigten GitHub-Job während dieses Fensters separat starten.

```powershell
$approval = @{AcknowledgeGuestControl=$true}
if ($plan.profile -eq 'Infra') { $approval.AcknowledgeInfrastructureControl=$true }
./access/Open-AgentWindow.ps1 @access @approval -Minutes 120
```

Die Laufzeit ist ein lokaler Timer. Bei Netzverlust, beendetem Rechner, verlorener MFA-Sitzung oder hartem Prozessabbruch kann der Entzug ausbleiben. `ReviewHours` markiert nur den Kontrolltermin. Für unabhängigen Entzug aus einer zweiten vertrauenswürdigen Sitzung sorgen. Alternativ `./access/Invoke-AgentAccess.ps1 @access @approval -Action Grant` aufrufen. Dann ist der Entzug manuell erforderlich. Die beiden Varianten nicht nacheinander starten.

Bei `Infra` versucht der Admin vor der Freigabe, eine leere, nicht verbundene NSG mit dem reservierten Namen `deny-probe-<labId>` anzulegen. Nur das ausdrückliche Verbot der erwarteten Richtlinienzuweisung gilt als Erfolg. Bei fehlender Durchsetzung kann diese leere NSG entstehen. Dann bleibt das Labor gesperrt. Ursache und Zugehörigkeit prüfen, eine versehentlich angelegte Probe administrativ entfernen und die Prüfung nach der Richtlinienverteilung wiederholen. [Schutzregeln und Lücken](research/guard.md).

## 4. Agent prüft und arbeitet

Den Beispielworkflow erneut auslösen. Mit gesetztem `HPC_AGENT_MANIFEST` prüft er die Anmeldung, erlaubte Lesezugriffe und ein erwartetes HTTP 403 auf der Kontrollgruppe. Bei `Operate` muss die Instanzansicht jeder VM vor dem ersten Neustart abrufbar sein. Bei Fehlern keine weitere Arbeit starten. Für den eigentlichen Betrieb den freigegebenen Workflow um einen überprüften Schritt mit geschütztem Arbeitsverzeichnis ergänzen. Die Beispiele setzen dieselben OIDC- und Branch-Regeln voraus. `$manifestPath` bezeichnet die lokale Kopie von `agent.json`.

**Operate** benötigt auf dem Agenten eine frische Original-Arbeitskopie ohne State oder installierte Provider. Die private Übergabe und die Arbeitskopie liegen auf demselben lokalen Datenträger. Die erste Benutzung verschiebt den Journalordner. Danach gemeinsam gesichert weiterverwenden.

```powershell
& ./access/Connect-Agent.ps1 -Manifest $manifestPath -Run {
    & ./access/Test-AgentBoundary.ps1 -Manifest $manifestPath
    & ./access/Invoke-OperatorLab.ps1 -Manifest $manifestPath `
        -Repository '/privat/runner/hpc-azure-ad' -Handoff '/privat/runner/transfer' -Action Test
}
```

Für den Wechsel anschließend `Rotate`, `Test`, optional `Rollback` und erneut `Rotate` verwenden. Erst nach geprüften Ergebnissen `Retire` freigeben. Diese Auswahl ist eine Bedienhilfe. Der Agent kann mit seinem VM-Recht eigene Skripte ausführen.

**Infra** erzeugt genau einmal eine getrennte Arbeitskopie. Das Skript liest 26 geprüfte Dateien aus dem Repository und setzt die Ressourcengruppe in Terraform als Datenquelle. Das Ziel muss neu sein und außerhalb von Git in einem bereits geschützten Ordner liegen. Die Standardgröße ist `Standard_D4s_v5`, soweit freigegeben. Bei abweichender Freigabe wird die erste zugelassene Größe aus dem Manifest eingesetzt. Über `-VmSize` kann eine bestimmte zugelassene Größe gewählt werden. Siehe [Terraform-Anpassung](research/terraform.md).

```powershell
$runtime = '/privat/runner/hpc-build'
./access/Initialize-AgentWorkspace.ps1 -Manifest $manifestPath -Destination $runtime
& ./access/Connect-Agent.ps1 -Manifest $manifestPath -Run {
    & ./access/Test-AgentBoundary.ps1 -Manifest $manifestPath
    terraform "-chdir=$runtime/infra" init -input=false -lockfile=readonly
    if ($LASTEXITCODE) { throw 'init fehlgeschlagen' }
    terraform "-chdir=$runtime/infra" validate
    if ($LASTEXITCODE) { throw 'validate fehlgeschlagen' }
    terraform "-chdir=$runtime/infra" plan -input=false -out=lab.tfplan
    if ($LASTEXITCODE) { throw 'plan fehlgeschlagen' }
}
```

Nur den unabhängig geprüften Plan im selben privaten Arbeitsbereich anwenden. Das Anmeldeskript gibt dem AzureRM-Provider direktes OIDC. Das bestehende PowerShell-Labor verwendet parallel die kurzlebige Azure-CLI-Anmeldung. Erst nach Prüfung der Microsoft-Lizenzbedingungen die Option `-AcceptHpcLicense` verwenden.

```powershell
& ./access/Connect-Agent.ps1 -Manifest $manifestPath -Run {
    & ./access/Test-AgentBoundary.ps1 -Manifest $manifestPath
    terraform "-chdir=$runtime/infra" apply -input=false lab.tfplan
    if ($LASTEXITCODE) { throw 'apply fehlgeschlagen' }
    Remove-Item -LiteralPath "$runtime/infra/lab.tfplan"
    $id = (Get-Content -Raw $manifestPath | ConvertFrom-Json).labId
    & "$runtime/Invoke-Lab.ps1" -LabId $id -Action Domain
    # Optionale eigene CA im neuen Forest
    & "$runtime/Invoke-Lab.ps1" -LabId $id -Action CaTest
    & "$runtime/Invoke-Lab.ps1" -LabId $id -Action Install -AcceptHpcLicense
    & "$runtime/Invoke-Lab.ps1" -LabId $id -Action Test
}
```

Die folgenden Aktionen ermöglichen einen kontrollierten Rotationstest im bereits geprüften Labor. Ohne `Retire` bleibt der Rückfall möglich. Die alte Generation erst nach der [Abnahme](../docs/Abnahme.md) mit einem separaten, freigegebenen Aufruf stilllegen.

```powershell
& ./access/Connect-Agent.ps1 -Manifest $manifestPath -Run {
    & ./access/Test-AgentBoundary.ps1 -Manifest $manifestPath
    $id = (Get-Content -Raw $manifestPath | ConvertFrom-Json).labId
    foreach ($step in 'Rotate','Test','Rollback','Test','Rotate','Test') {
        & "$runtime/Invoke-Lab.ps1" -LabId $id -Action $step
    }
}
```

Weitere Aktionen einzeln mit demselben Runner-Zustand ausführen. Das Weglassen von `CaTest` wählt beim ersten `Install` den selbstsignierten Standard. Das ursprüngliche `All` umfasst auch den endgültigen Entzug der alten Zertifikatsgeneration.

## 5. Sperren, nachweisen und abbauen

**Notfallentzug** auf dem unabhängigen Admin-Rechner. Aktive Jobs stoppen, den Runner isolieren, Environment sperren, den Zugriff widerrufen und Audit wiederholen. Die folgenden Befehle sind auch bei abgestürztem Timer nutzbar.

```powershell
$dir = Join-Path $HOME 'hpc-admin-01'
$control = Get-Content -Raw (Join-Path $dir 'control.json') | ConvertFrom-Json
$access = @{Directory=$dir; ConfirmLab=$control.labId}
./access/Invoke-AgentAccess.ps1 @access -Action Revoke
./access/Invoke-AgentAccess.ps1 @access -Action Audit
```

`Revoke` entfernt zuerst die Föderation, die bekannten Rollenzuweisungen und die dedizierte Agentenidentität. Die lokale Freigabe ist damit geschlossen. Die Wirkung in Azure kann sich verzögern. Bei noch sichtbaren Zuweisungen oder anderen Fehlern bleibt der Status `Revoking`. Den gemeldeten Punkt abgleichen, die Propagierung abwarten und `Revoke` wiederholen. Eingriffe im Gast, bereits ausgegebene Tokens, Taskprozesse, SQL-Administratorzuordnung, PFX und Kopien bleiben separat zu behandeln. Dem ehemaligen Agenten keine Folgeidentität im selben Labor erteilen.

`Infra` kann vor dem Entzug kontrolliert seine Terraform-Ressourcen abbauen. Bei Verdacht auf Manipulation stattdessen administrativ **nach dem Entzug** die gesamte markierte Laborgruppe löschen. Dafür das ARM-Inventar unabhängig prüfen. Das umfasst gegebenenfalls Domäne, CA, Datenbanken und Datenträger. Der folgende Aufruf verlangt eine zusätzliche explizite Rückfrage und funktioniert ausschließlich beim Profil `Infra`.

```powershell
./access/Invoke-AgentAccess.ps1 @access -Action DestroyLab
```

Bei laufender Löschung später erneut kontrollieren. `Operate` lässt die ursprüngliche Gruppe unangetastet. Der vertrauenswürdige Eigentümer baut das Wegwerflabor nach Abschluss über den ursprünglichen, unveränderten State oder administrativ ab. Sobald die Laborgruppe bei `Infra` gelöscht ist oder `Operate` widerrufen ist, die Rechteobjekte und die leere Kontrollgruppe bereinigen.

```powershell
./access/Invoke-AgentAccess.ps1 @access -Action Cleanup
./access/Invoke-AgentAccess.ps1 @access -Action Audit
```

Kontrollprotokoll, Azure Activity Log, Entra-Anmeldungen und Abrechnung getrennt aufbewahren. Einen neuen Lauf mit eigener Identität, Gruppe und neuer Labor-ID beginnen. Der Entzug setzt kein kompromittiertes Windows oder AD zurück.

## Prüfstand

Die acht Agententestsuiten arbeiten direkt mit den Laborquellen. Erfolgreich waren der zusätzliche Vergleich mit dem ursprünglichen ZIP, 69 lokale Richtlinienfälle sowie die Steuerung des realen Controllers mit simulierten Azure-Antworten. Die ursprünglichen Tests bleiben im [Labor](../tests/Run.ps1). Die [Prüfungen mit Terraform-Providern](research/terraform.md) benötigen eine Umgebung, die lokale Plugin-Sockets zulässt. Ein GitHub- oder Azure-Deployment steht aus. Der [Prüfbericht](docs/HPC8364-ADCS-Agentenbericht.md) und das [Abnahmeprotokoll](docs/Abnahme.md) trennen geprüfte Aussagen und offene Punkte.
