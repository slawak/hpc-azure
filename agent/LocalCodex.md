# HPC-Labor mit Codex in WSL

Führe den vollständigen Azure-Test in einer lokalen Codex-Sitzung mit dem Profil `hpc-lab` aus. Die Arbeitskopie bleibt für Änderungen und kurze Wiederholungen verfügbar. Den geprüften Ablauf kannst du später in einem geschützten GitHub-Workflow reproduzieren. [GitHub-Zugang](README.md#1-arbeitsplätze-und-github-vorbereiten)

Der Betreiber meldet sich im regulären WSL-Terminal mit seinem Azure-Konto an. Codex verwendet einen separaten Entra-Dienstprinzipal mit einem kurzlebigen Zertifikat. Seine benutzerdefinierte `Infra`-Rolle gilt an genau einer neuen Laborgruppe. Azure Policy begrenzt die Infrastruktur, und der Dienstprinzipal kann alle fünf Labormaschinen einschließlich Domänencontroller und CA verwalten. Verwende ein isoliertes Testabonnement oder eine dafür freigegebene Testumgebung und verbinde das Labor ausschließlich mit seinen eigenen Ressourcen. [Rolle und Policy](research/guard.md)

Die drei lokalen Bereiche sind getrennt. Das Betreiberjournal liegt unter `~/.local/state/hpc-azure-lab-operator`. Unter `~/.local/state/hpc-azure-lab` sieht der Agent die Werkzeuge, den Provider-Mirror und das Labormanifest lesend sowie `auth`, `work` und `tmp` schreibend. Der Azure-CLI-Cache des Lesetests und der Betreiber-Cache bleiben außerhalb des Profils. Unix-Sockets für Terraform sind in der isolierten Netzwerkumgebung erlaubt. Die Sandbox blendet die gemeinsamen temporären Verzeichnisse aus und behält die beiden Netzwerkziele `management.azure.com` und `login.microsoftonline.com` bei. In der Azure-Gruppe und in den Gästen gelten die eigenen Azure- und Netzwerkregeln. [Codex Linux Sandbox](https://github.com/openai/codex/blob/rust-v0.179.0/codex-rs/linux-sandbox/README.md)

Nach dem einmaligen `Prepare` führt der Agent Plan, Apply, Installation, Rotation, Sperrprüfung und den Abbau der Laborressourcen selbständig aus. Die Azure-Policy und die Rolle gelten auch für direkte Azure-Aufrufe. Der Agent kann die Laborgruppe und seine Entra-Identität weder löschen noch verändern. Die Gruppe, der Dienstprinzipal mit seiner Anwendungsregistrierung sowie die zugehörigen Zugriffs- und Policy-Objekte bilden die Ausgangsumgebung für weitere Läufe.

## 1. Werkzeuge und Sandbox vorbereiten

Verwende PowerShell ab 7.4, Codex in WSL, die Linux-Paketinstallation der Azure CLI unter `/opt/az` und die installierte Terraform-Version im Bereich ab 1.11.4 bis unter 2.0.0. Der Initialisierer findet Terraform über `PATH` und löst bei Snap den Pfad zur nativen Binärdatei der installierten Revision auf. Mit `-TerraformPath` kannst du eine andere Installation auswählen. Für PowerShell als Snap braucht der Initialisierer `readelf` aus `binutils`. Halte eine geprüfte Betreiberkopie und eine separate, entbehrliche Codex-Kopie auf dem privaten WSL-Dateisystem bereit. Im Beispiel liegt die Betreiberkopie unter `~/CodeWSL/platforms/hpc-azure`. Passe die Pfade an deine Arbeitsumgebung an. Vermeide zusätzliche `--add-dir`-Freigaben in der Codex-Sitzung. [Terraform-Versionsanforderung](../infra/versions.tf)

Führe die Einrichtung und Azure-Vorbereitung in derselben regulären WSL-PowerShell-Sitzung aus. Erstelle beim ersten Mal den Agenten-Checkout aus dem geprüften Stand der Betreiberkopie.

```powershell
Set-Location ~/CodeWSL/platforms/hpc-azure
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
$agentRepo = "$HOME/CodeWSL/hpc-azure-agent"
if (!(Test-Path -LiteralPath $agentRepo)) {
    $revision = git rev-parse --verify HEAD
    git worktree add --detach $agentRepo $revision
}
git -C $agentRepo log -1 --oneline
$sandbox = ./agent/examples/Initialize-LocalCodexSandbox.ps1 -Workspace $agentRepo -EnableLocalLab
$launcher = $sandbox.LocalLabLauncher
& $sandbox.TerraformExecutable "-chdir=$PWD/infra" providers mirror -platform=linux_amd64 $sandbox.ProviderMirror
```

Lege die Programme und den Mirror aus der Betreiberkopie an. Terraform verwendet im Agentenprofil ausschließlich den Dateisystem-Mirror. Das Initialisieren des Moduls prüft die Pakete anhand der eingecheckten Lockdatei. Prüfe beim Herunterladen die Signaturen der offiziellen Provider in der Ausgabe. [HashiCorp Provider-Mirror und Lockdatei](https://developer.hashicorp.com/terraform/cli/commands/providers/lock)

Prüfe die Sandbox vor der Azure-Freigabe. Der erste Aufruf prüft PowerShell, Terraform und einen Unix-Socket im privaten temporären Verzeichnis. Er liest die Azure-CLI-Version direkt aus dem installierten Paket, damit die CLI keine Updateprüfung startet. Der zweite Aufruf startet die offiziellen Provider und führt die fünf Terraform-Tests mit simulierten Ressourcen und einem temporären Azure-CLI-Cache aus. Der Cache für die Laboranmeldung bleibt bis zur Einrichtung leer.

```powershell
codex sandbox -C $agentRepo -P hpc-lab -- $launcher -Action Probe
codex sandbox -C $agentRepo -P hpc-lab -- $launcher -Action TestProviders
codex sandbox -C $agentRepo -P hpc-lab -- /usr/bin/test '!' -r "$HOME/.azure/azureProfile.json"
```

Erwarte fünf bestandene Terraform-Tests und einen erfolgreichen letzten Aufruf ohne Ausgabe. `-EnableLocalLab` erzeugt den Starter unter `~/.local/state/hpc-azure-lab/tools/run-hpc-lab`. Der Starter deaktiviert die Telemetrie von PowerShell und Azure CLI vor dem Start. Er startet die PowerShell-Datei aus dem Agenten-Checkout mit dem privaten Azure-CLI-Cache und temporären Verzeichnis. Wiederhole den Initialisierer und die Prüfungen nach einem Wechsel von Codex, Node, PowerShell oder Terraform. Die erzeugte `.codex/config.toml` bleibt lokal.

**Beim Wechsel von Versuch 04 auf 05** zuerst den Agenten stoppen und die Phase `Cleaned` prüfen. Beide privaten Laborverzeichnisse gemeinsam unter einem nur für den Betreiber zugänglichen Verzeichnis (Modus 0700) archivieren. Beide Checkouts auf denselben geprüften Commit bringen und Abschnitt 1 wiederholen. Der Sandbox-Initialisierer ersetzt den Starter und erhält vorhandene Daten. Das neue Manifest für fünf VMs entsteht erst bei `Prepare`. [Übergabe für Versuch 05](../docs/experiment-logs/20261219-04/README.md#operator-handoff-for-run-05)

## 2. Azure vorbereiten und die Rechte prüfen

Neue Labore verwenden standardmäßig `swedencentral`. Ein vorhandenes Labor behält die Region aus dem Betreiberjournal und dem Agentenmanifest. Schließe beim Regionswechsel die [bisherige Umgebung](#5-ausgangsumgebung-endgültig-stilllegen) ab und bereite eine neue Laborgruppe vor. Prüfe vor `Full`, dass `$lab.Location` den Wert `swedencentral` für das neue Labor anzeigt.

Bleibe für die Azure-Vorbereitung in der regulären PowerShell-Sitzung im Stamm der Betreiberkopie. Wähle das Azure-Public-Testabonnement. Prüfe verfügbare vCPUs der VM-Familie und Region sowie Bereitstellbarkeit von Windows Server und Azure SQL. Das lokale Labor erstellt fünf VMs, sieben Datenbanken und ein NAT-Gateway. Bei Standard_D4s_v5 müssen regional und in der DSv5-Familie jeweils 20 vCPUs frei sein. CA01 (10.77.0.5) bleibt in einer Arbeitsgruppe mit Azure-DNS. Nur die drei HPC-Mitglieder verwenden DC01 als DNS-Server. Plane die Kosten und genügend Zeit für Aufbau, Test und Abbau innerhalb der Zertifikatslaufzeit ein. Das Zertifikatsende begrenzt neue Anmeldungen. Laufende Azure-Ressourcen verursachen bis zur Löschung Kosten. [Azure-Voraussetzungen](../infra/README.md#vor-dem-ersten-plan)

Das Betreiberkonto braucht Rechte für die Ressourcengruppe, benutzerdefinierte Rolle, Rollenzuweisung und Policy sowie für die Entra-Anwendung und ihren Dienstprinzipal. `BoundaryResourceGroup` bezeichnet eine bestehende Gruppe im selben Abonnement für den negativen Lesetest. Im Beispiel ist das `rg-hpc-test-probe`. Der Initialisierer legt die separate Laborgruppe `rg-hpc-test-05` aus `ResourceGroupName` an. Lass den Namen vor der ersten Einrichtung frei. Bei einem Wiederholungsversuch muss die vorhandene Gruppe zum Betreiberjournal passen. Ohne `ResourceGroupName` erzeugt der Initialisierer den Gruppennamen aus der Laborkennung wie bisher. Registriere erforderliche Ressourcenanbieter vorab auf Abonnementsebene. Lies vor `Prepare` die HPC-Pack-Lizenzbedingungen und gib `-AcceptHpcLicense` bei Zustimmung einmal für den unbeaufsichtigten Test an. [Entra-Zertifikate](https://learn.microsoft.com/en-us/graph/applications-how-to-add-certificate) · [HPC-Pack-Lizenzbedingungen](https://www.microsoft.com/en-us/download/details.aspx?id=108895)

```powershell
az account set --subscription '<ID des Testabonnements>'
$account = az account show -o json | ConvertFrom-Json
$account | Select-Object name, id, tenantId
$azure = @{
    SubscriptionId = $account.id
    TenantId = $account.tenantId
}
$settings = @{
    Prefix = 'hpcwsl05'
    Location = 'swedencentral'
    VmSize = 'Standard_D4s_v5'
    LifetimeMinutes = 360
    ResourceGroupName = 'rg-hpc-test-05'
    BoundaryResourceGroup = 'rg-hpc-test-probe'
    AcceptHpcLicense = $true
}
az vm list-usage --subscription $account.id --location $settings.Location -o table
$sqlUrl = "https://management.azure.com/subscriptions/$($account.id)/providers/Microsoft.Sql/locations/$($settings.Location)/capabilities?api-version=2025-01-01"
$sqlQuery = "{region:name,status:status,reason:reason,versions:supportedServerVersions[].{version:name,status:status,standard:supportedEditions[?name=='Standard'].supportedServiceLevelObjectives[] | [?name=='S0'||name=='S1'||name=='S3'].[name,status]}}"
az rest --method get --url $sqlUrl --query $sqlQuery -o json
```

Prüfe vor `Prepare` die [SQL-Verfügbarkeit für dieses Abonnement](https://learn.microsoft.com/en-us/rest/api/sql/capabilities/list-by-location?view=rest-sql-2025-01-01). Die Region, Serverversion `12.0` und alle drei Standard-Tarife `S0`, `S1` und `S3` sollten jeweils `Available` oder `Default` melden. Bei fehlenden Angaben oder `Visible` mit regionaler Sperre kläre den Zugriff zuerst mit dem Abonnementinhaber. Die Registrierung von `Microsoft.Sql` allein reichte bei [Versuch 03](../docs/experiment-logs/20261219-03/README.md#azure-sql-access-check) nicht aus.

```powershell
./agent/tests/Infra.Tests.ps1 -CheckOperationsInSubscription $account.id -IncludeLocalLab
./agent/tests/Guard.Tests.ps1 -CheckAliasesInSubscription $account.id
if ((az group exists --subscription $account.id --name $settings.BoundaryResourceGroup -o tsv) -eq 'false') {
    az group create --subscription $account.id --name $settings.BoundaryResourceGroup --location $settings.Location -o none
}
./agent/examples/Initialize-LocalAzureLab.ps1 @azure @settings -Action Prepare -WhatIf
```

Führe `Prepare` erst nach Prüfung des Abonnements und der Kosten aus. Der Initialisierer weist die Rolle erst zu, wenn die Laborgruppe leer ist und ihre Policy die reservierte, unverbundene Test-NSG ausdrücklich ablehnt. In der Phase `Granting` beginnt die Zertifikatslaufzeit. `Prepare` meldet `Active`, sobald das Zertifikat in Entra geprüft und das Agentenmanifest geschrieben wurde.

```powershell
$lab = ./agent/examples/Initialize-LocalAzureLab.ps1 @azure @settings -Action Prepare
$lab
if ($lab.Phase -cne 'Active' -or $lab.Group -cne $settings.ResourceGroupName) {
    throw 'Prüfe die Phase und den Namen der Laborgruppe.'
}
$target = @{ ConfirmLab = $lab.LabId }
./agent/examples/Initialize-LocalAzureLab.ps1 @azure @target -Action Audit
codex sandbox -C $agentRepo -P hpc-lab -- $launcher -Action Check
```

`Check` meldet die Zertifikatsidentität an, prüft den Lesezugriff auf die Laborgruppe und meldet die Anzahl der dortigen Ressourcen. Für die Prüfgruppe erwartet es HTTP 403 `AuthorizationFailed`. Vor dem ersten `Full` muss die ausgegebene Ressourcenzahl 0 sein. [Verifikation in Versuch 02](../docs/experiment-logs/20261219-02/README.md)

### Unterbrochenes Prepare fortsetzen

Wenn `Prepare` abbricht, prüfe dessen erste Fehlermeldung. Solange `Prepare` kein aktives Labor zurückgegeben hat, kann `$lab.LabId` leer sein und `Check` kann das Agentenmanifest vermissen. Wiederhole `Prepare` nach der Korrektur aus der Betreiberkopie mit denselben Parametern. Das private Betreiberjournal ordnet den Aufruf dem begonnenen Labor zu und erhält die bereits gesetzte Frist. Danach folgen `Audit` und `Check`.

Bei fehlgeschlagener Deny-Probe prüfe die konkrete Policy-Zuweisung und ihre Propagierung. Hat Azure die Test-NSG angelegt, prüfe die Laborkennung und entferne diese reservierte NSG aus der Laborgruppe vor der Wiederholung. Bei einer Verzögerung von Entra oder Azure RBAC prüfe die vorhandenen Objekte und wiederhole den betroffenen Schritt nach der Propagierung.

## 3. Gesamten Test im Agenten ausführen

Starte Codex aus dem Betreiberterminal mit dem Agenten-Checkout als Arbeitsverzeichnis:

```powershell
codex -C $agentRepo
```

Plane für Versuch 05 **vier Stunden ab `Apply` oder dem Start von `Full`** ein. Beginne den Abbau möglichst nach 220 Minuten. Die Zeitplanung liegt beim Betreiber. Die 360 Minuten Zertifikatslaufzeit im Beispiel schließen die vorherige Übergabe ein. Für eine Entscheidung vor jedem Schritt nutze die Einzelaktionen in Abschnitt 4.

Wähle in Codex `hpc-lab` über `/permissions`. Gib dem Agenten den von der Einrichtung ausgegebenen Pfad zu `run-hpc-lab`. Der Aufruf von `Full` startet die kostenpflichtige Bereitstellung. Du kannst diesen Auftrag verwenden.

> Führe `Full` für das zugewiesene Labor aus. Prüfe Active Directory, AD CS und HPC einschließlich Jobs, Rotation, Rollback und Sperrung. Behebe Fehler innerhalb der Laborgruppe und wiederhole erforderliche Schritte selbständig. Entferne alle bereitgestellten Laborressourcen, verifiziere das leere Azure-Inventar und dokumentiere den Versuch mit bereinigter Konsolenausgabe. Bewahre die Laborgruppe und den Dienstprinzipal für weitere Läufe auf.

```bash
run="$HOME/.local/state/hpc-azure-lab/tools/run-hpc-lab"
set -o pipefail
log="$HOME/.local/state/hpc-azure-lab/work/full-$(date -u +%Y%m%dT%H%M%SZ).log"
"$run" -Action Full 2>&1 | tee "$log"
```

`Full` beginnt mit einer leeren Laborgruppe, richtet bei Bedarf den geprüften Ausgangsstand in `work/runtime` ein, plant und wendet den Aufbau an. Danach folgen `Domain`, `CaTest`, `Install`, `Test`, `Rotate`, `Test`, `Rollback`, `Test`, `Rotate`, `Test`, `Retire`, `Test` und `All`. Der lokale Runner erlaubt `All` nur als Wiederholungsprüfung in Phase `done`. An jedem Prüfpunkt müssen Jobs auf CN01 und CN02 unter `HPCLAB\hpcjob` erfolgreich sein.

`CaTest` liest zuerst die [SQL-Servereinstellungen](https://learn.microsoft.com/en-us/rest/api/sql/servers/get?view=rest-sql-2023-08-01), die [Verbindungsrichtlinie](https://learn.microsoft.com/en-us/rest/api/sql/server-connection-policies/get?view=rest-sql-2023-08-01) und den privaten Endpunkt aus Azure. Erwartet werden ausschließlich Entra-Anmeldung mit der zugewiesenen Objekt-ID als Administrator, TLS 1.2, Proxy, deaktivierter öffentlicher Zugriff und eine genehmigte Verbindung zu diesem Server. Anschließend prüft der Runner die [effektiven NSG-Regeln](https://learn.microsoft.com/en-us/rest/api/virtualnetwork/network-interfaces/list-effective-network-security-groups) aller fünf VM-Netzwerkkarten. Bei fehlenden Rechten oder Abweichungen stoppt der Lauf vor der CA-Einrichtung.

Danach prüft `CaTest` die SQL-Isolation der Compute-Knoten und den lesenden Zugriff des Head Nodes auf sieben leere Datenbanken. Anschließend prüft es die eigenständige CA auf CA01, das AD-Veröffentlichungsverbot auf DC01 und die Sperrung eines Probezertifikats. `Retire` sperrt anschließend das alte HPC-Zertifikat und prüft die aktuelle Generation. [Abnahmekriterien für AD, CA und HPC](../docs/Abnahme.md)

Der Runner versucht den Abbau im selben Lauf auch nach einem Testfehler. `Destroy` erzeugt einen eigenen Terraform-Löschplan für die in der Laborgruppe verwalteten Ressourcen. Danach prüft er das Azure-Ressourceninventar. Erfolg erfordert eine leere Laborgruppe mit den ursprünglichen Zugriffskontrollen. Die Ressourcengruppe selbst sowie der Dienstprinzipal bleiben für einen weiteren Durchlauf erhalten. [Terraform-Löschplan](https://developer.hashicorp.com/terraform/cli/commands/destroy) · [Azure-Ressourceninventar](https://learn.microsoft.com/en-us/azure/azure-resource-manager/management/manage-resources-rest)

## 4. Fehler beheben und den Test dokumentieren

Für gezielte Wiederholungen kann der Agent die Aktionen einzeln ausführen. `Plan` und `Apply` verwenden den gespeicherten und per SHA-256 geprüften Plan. Der private Terraform-Log enthält die Detailausgabe. Nach einem unterbrochenen Apply prüfe den Azure-Bestand und den privaten Terraform-State und erstelle einen neuen Plan. Wenn ein abgebrochener Aufbau Ressourcen außerhalb von Terraform-State hinterlässt, prüfe ihre Azure-IDs und Zuordnung im Inventar der Laborgruppe. Übernimm sie in den Lab-State oder entferne eindeutig zum Versuch gehörende Reste innerhalb der Laborgruppe. Wiederhole `Destroy` und `Check`, bis das Inventar leer ist.

```bash
"$run" -Action Check
"$run" -Action Initialize  # Nur einmal für eine neue Übergabe ohne work/runtime
"$run" -Action Plan
"$run" -Action Apply
"$run" -Action Domain
"$run" -Action CaTest
"$run" -Action Install
"$run" -Action Test
"$run" -Action Rotate
"$run" -Action Test
"$run" -Action Rollback
"$run" -Action Test
"$run" -Action Rotate
"$run" -Action Test
"$run" -Action Retire
"$run" -Action Test
"$run" -Action All
"$run" -Action Destroy
"$run" -Action Check
```

Führe die Schritte einzeln aus. Bei einem Fehler keine weiteren Teststufen starten. Vorhandene Laufzeiten bei der Wiederaufnahme weiterverwenden. Bei Abbruch immer `Destroy` und `Check` ausführen. Bewahre State und Controller-Journal zusammen auf. Korrigiere Laborskripte im privaten Runtime-Verzeichnis und übernimm geprüfte Änderungen in den Agenten-Checkout. Aktualisiere die [Dateiprüfsummen](access/Lab.files.json) nach Review für einen neuen Ausgangsstand.

Lege pro Versuch `docs/experiment-logs/YYYYMMDD-NN/README.md` und `console.txt` an. Erfasse UTC-Zeitpunkte, geprüften Commit, Werkzeugversionen, aufgerufene Schritte, Rückgabecodes, bereinigte Konsolenauszüge, Fehlerursachen, Wiederholungen und Ergebnis pro Abnahmepunkt einschließlich des abschließenden Azure-Inventars. Vergleiche die Konsolenausgabe mit `work/runtime/.lab/<LAB-ID>/evidence.jsonl`. Beim nächsten `Full` wird das bisherige Journal nach `work/previous-evidence-*` verschoben. Übernimm ausgewählte Nachweise für Domänenbeitritt, CA und CRL, Zertifikatsgeneration und erfolgreiche Jobs. Entferne vor dem Commit Kennwörter, Token, private Schlüssel, PFX, vollständige Pläne, Terraform-State, Azure-Kontokennungen und sonstige vertrauliche Werte. Bewahre Rohdaten im privaten Laufzeitverzeichnis auf. [Reader-Versuch](../docs/experiment-logs/20261219-01/README.md) · [Verifikation des Bereitstellungszugangs](../docs/experiment-logs/20261219-02/README.md)

## 5. Ausgangsumgebung endgültig stilllegen

Für weitere Versuche bleiben Gruppe und Dienstprinzipal bestehen. Die folgenden Betreiberbefehle dienen der endgültigen Stilllegung oder dem Abbau nach einem abgelaufenen Zugang mit verbliebenen Ressourcen. Beende Codex, wähle die Laborkennung aus dem Betreiberjournal und entziehe den Zugang. Danach löscht `Cleanup` die markierte Laborgruppe und ihre verbleibenden Zugriffskontrollen. Wiederhole einen unterbrochenen Schritt mit derselben Laborkennung.

```powershell
./agent/examples/Initialize-LocalAzureLab.ps1 @azure @target -Action Revoke
./agent/examples/Initialize-LocalAzureLab.ps1 @azure @target -Action Cleanup -WhatIf
./agent/examples/Initialize-LocalAzureLab.ps1 @azure @target -Action Cleanup
az group exists --subscription $account.id --name $lab.Group
```

Erwarte `Cleaned` vom Skript und `false` von der Gruppenabfrage. Prüfe verbleibende Kosten und Azure-Vorgänge sowie den bereinigten Abbaunachweis im Versuchsprotokoll. Archiviere das Betreiberjournal geschützt. Entferne die lokal verbliebenen Agenten-Caches, Pläne, Kennwörter und Schlüssel aus dem abgeschlossenen Lauf und verschiebe die beiden lokalen Laborverzeichnisse aus ihren aktiven Pfaden, bevor du eine neue Umgebung erzeugst. Die getrennte Reader-Einrichtung besitzt einen eigenen Cache und wird separat verwaltet.
