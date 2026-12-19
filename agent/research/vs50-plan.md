# VisualStudio50 im Agentenlauf

[Invoke-VS50Terraform.ps1](../access/Invoke-VS50Terraform.ps1) erstellt und prüft einen gespeicherten **Erstplan** für genau ein neues Labor. Der Dienstprinzipal hat das Profil `Infra`. Die Ressourcengruppe muss bereits vom Administrator eingerichtet und für diesen Lauf reserviert sein. Plan und Apply laufen ausschließlich mit der Agentenidentität. Auf dem Administratorrechner weder Terraform im Agentenverzeichnis starten noch dort erzeugte Pläne, Skripte oder Provider ausführen.

Der Planprüfer kontrolliert beim [privaten DNS-Link](../../infra/sql.tf) die für AzureRM 5.16.0 benötigte `private_dns_zone_id` und die VNet-ID. Bekannte IDs müssen zum Labor gehören. Bei erst während Apply bekannten IDs muss der Erstplan die Werte als unbekannt kennzeichnen und die passenden Terraform-Referenzen in der Konfiguration enthalten. `registration_enabled` muss ausdrücklich falsch sein. Die unabhängige [Policy](v5-policy.md) kontrolliert den ARM-Aufruf. Die lokale Prüfung von Ausdrücken ist kein Nachweis ihres späteren Werts.

## Vorbereitung

- Der Administrator prüft das [Guthaben und Budget](vs50-budget.md), die [Kapazität und Kalkulation](vs50-preflight.md), den [Ablauf und Abbau](vs50-expiry.md) und die Rollenzuweisung. Der Agent braucht das unveränderte Manifest. Keine private Administratorkonfiguration übergeben.
- Einen exklusiven Linux-Runner mit PowerShell ab 7.4, Azure CLI und verifiziertem Terraform **1.11.4** verwenden. Das gelieferte Lockfile muss zum Linux-Runner passen. Für beide Schritte denselben freigegebenen Commit und ein ausschließlich diesem Lauf zugeordnetes, verschlüsseltes Dateisystem verwenden. `/private` ist im Beispiel ein bereits bestehender privater Mount außerhalb von Git, Modus `0700`, Eigentümer ist der Runner. `/private/runtime` darf anfangs nicht existieren. Keine Parallelläufe.
- [GitHub-OIDC und geschütztes Environment](login.md) einrichten. Die Beispiele sind zwei getrennte PowerShell-Schritte mit Arbeitsverzeichnis `agent` in vertrauenswürdigen, geschützten Jobs. Für Apply eine unabhängige Freigabe und eine frische OIDC-Anmeldung verlangen. Kein Job aus einem Pull Request darf Code oder Eingaben für diese Schritte liefern.
- Ohne Debug, Transkripte, Terraform-Overrides, gemeinsame Cache-Verzeichnisse oder Upload des Arbeitsverzeichnisses arbeiten. Der Runner braucht den direkten Download der im Lockfile festgelegten Provider. Die [CLI-Konfiguration](https://developer.hashicorp.com/terraform/cli/config/config-file) und `TF_DATA_DIR` erzeugt das Skript für jeden Aufruf neu.

## 1. Planen

```powershell
$ErrorActionPreference = 'Stop'
& ./access/Connect-Agent.ps1 -Manifest /private/agent.json -Run {
    & ./access/Test-AgentBoundary.ps1 -Manifest /private/agent.json
    $null = & ./access/Initialize-AgentWorkspace.ps1 `
        -Manifest /private/agent.json -Destination /private/runtime
    $review = & ./access/Invoke-VS50Terraform.ps1 -Action Plan `
        -Manifest /private/agent.json -Directory /private/runtime
    $review | ConvertTo-Json -Depth 4
}
```

Die Ausgabe enthält die SHA-256-Prüfsumme `sha256`, die Zielgruppe, Subscription, Labor-ID, Region, VM- und SQL-Größen, die Anzahl der Ressourcen und Passwörter, die Kostenschätzung, den Grenzwert und die Frist. Die Kennungen nur im befugten Personenkreis teilen. Der Prüfer gleicht die Angaben mit der eigenen Freigabe, dem aktuellen Guthaben und der tatsächlich verbleibenden Zeit ab. Bei zu wenig Zeit für Installation, Tests und Löschung abbrechen und den Abbau auslösen. Den genehmigten Hash über einen separat geschützten Freigabekanal als `APPROVED_PLAN_SHA256` bereitstellen. Den Job-Output nie automatisch als Freigabe einsetzen.

## 2. Den freigegebenen Plan einmal anwenden

```powershell
$ErrorActionPreference = 'Stop'
& ./access/Connect-Agent.ps1 -Manifest /private/agent.json -Run {
    & ./access/Test-AgentBoundary.ps1 -Manifest /private/agent.json
    & ./access/Invoke-VS50Terraform.ps1 -Action Apply `
        -Manifest /private/agent.json -Directory /private/runtime `
        -ConfirmPlanSha256 $env:APPROVED_PLAN_SHA256
}
```

Die beiden Jobs müssen denselben exklusiven Mount wiederfinden. Auf separaten flüchtigen Runnern fehlen die Dateien. Eine Übertragung per GitHub-Artefakt würde vertrauliche Plan- und Zustandsdaten außerhalb dieses Mounts ablegen. Nach Erfolg folgen die [Gastphasen ab Domain](../../README.md) mit dem Controller im bereitgestellten Arbeitsverzeichnis. Die Infrastruktur ist dann bereits vorhanden.

## Prüfumfang und Grenzen

1. Der Einstieg prüft Arbeitsidentität, Tenant, Subscription, Azure-Cloud, Rollenprofil und Zeitfenster. Er berechnet die [Schätzung](../access/VS50.Preflight.ps1) erneut. Die freigegebene Obergrenze muss zwischen 1 und 12 USD liegen und die Schätzung abdecken. Der Agent liest keinen Kontostand. Die Berechnung ist keine Echtzeitpreisabfrage oder garantierte Kostenbegrenzung.
2. [Initialize-AgentWorkspace.ps1](../access/Initialize-AgentWorkspace.ps1) generiert eine frische Referenz. Alle Dateien in `infra` einschließlich Variablen und Lockfile müssen bytegleich sein. Fremde Dateien und vorhandener Terraform-State führen zum Abbruch. Beide Schritte rufen [init mit schreibgeschütztem Lockfile](https://developer.hashicorp.com/terraform/cli/commands/init) und `validate` auf.
3. Der [gespeicherte Plan](https://developer.hashicorp.com/terraform/cli/commands/plan) liegt unter `.vs50/initial.tfplan`. [show -json](https://developer.hashicorp.com/terraform/cli/commands/show) kann Geheimnisse im Klartext liefern. Das Skript verarbeitet die [JSON-Struktur](https://developer.hashicorp.com/terraform/internals/json-format) intern und verwirft die Terraform-Diagnoseausgabe. Keine Rohdaten in ein Ticket, Protokoll oder Chat kopieren.
4. Zugelassen sind genau zwei Datenabfragen für Identität und Ressourcengruppe sowie **41 Neuanlagen**. Davon sind 32 Azure-Ressourcen im Terraform-Plan einschließlich Zuordnungen und sieben SQL-Datenbanken. Hinzu kommen neun `random_password`-Instanzen. Automatisch erzeugte OS-Datenträger und die Netzwerkschnittstelle des privaten Endpunkts zählen im Plan zu ihren übergeordneten Ressourcen. Geprüft werden unter anderem deren Namen, Größen der vier VMs, feste private IPs, Trusted Launch, Head-Identität, SQL-Administrator, TLS, deaktivierter öffentlicher SQL-Zugriff und Datenbanktarife. Änderungen, Ersetzungen, Löschungen und Imports sind ausgeschlossen. Später vergebene IDs hängen vom geprüften Modul und von Azure ab.
5. Die im Plan gespeicherten Azure-Tags der Zielgruppe müssen die Labor-ID, die Frist und die Zuordnung zur Kontrollgruppe bestätigen. Dieser Datenstand stammt vom Planungszeitpunkt. Für die erneute Kontrolle der aktiven Rechte vor Apply dient der separate Aufruf von `Test-AgentBoundary.ps1`.
6. Die lokale Quittung `.vs50/review.json` bindet den Plan an die unveränderten Manifestbytes. Vor dem [Apply des gespeicherten Plans](https://developer.hashicorp.com/terraform/cli/commands/apply) prüft das Skript den freigegebenen Hash, die Topologie und Frist erneut und benennt die Quittung in `apply-started.json` um. Nach Erfolg löscht es den Plan. Der lokale Terraform-State bleibt vertraulich. Ein unterbrochener Lauf kann Kosten verursachen und bereits Ressourcen hinterlassen. Weder Sperre noch Quittung zurücksetzen. Der Administrator prüft den realen Bestand in Azure und veranlasst den Abbau unabhängig vom Agenten.

Diese Prüfungen schützen vor Verwechslungen und unbeabsichtigter Ausführung. Ein Agent mit Schreibzugriff auf Runner oder Arbeitsverzeichnis kann den Wrapper umgehen und seine Azure-Rechte direkt nutzen. Der Hash beweist keine Vertrauenswürdigkeit des Erstellers. Die wirksamen Grenzen setzen Azure-Berechtigungen, Richtlinien, getrennte Administratorzugänge und der externe Abbau. Der Fristablauf bricht bereits laufende Azure-Vorgänge nicht zuverlässig ab.

[VS50Plan.Tests.ps1](../tests/VS50Plan.Tests.ps1) prüft lokal mit dem echten Workspace-Generator, Terraform-Version und Formatierung sowie simulierten Konto-, Plan- und Apply-Antworten. Die reale AzureRM-Planausgabe und Azure-Bereitstellung benötigen einen gesonderten Testlauf. Bei Abweichungen zwischen Provider und erwartetem Schema stoppt die Prüfung.
