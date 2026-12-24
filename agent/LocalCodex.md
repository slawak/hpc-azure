# HPC-Labor mit Codex in WSL

Führe den vollständigen Azure-Test in einer lokalen Codex-Sitzung mit dem Profil `hpc-lab` aus. Die Arbeitskopie bleibt für Änderungen und kurze Wiederholungen verfügbar. Den geprüften Ablauf kannst du später in einem geschützten GitHub-Workflow reproduzieren. [GitHub-Zugang](README.md#1-arbeitsplätze-und-github-vorbereiten)

Der Betreiber meldet sich im regulären WSL-Terminal mit seinem Azure-Konto an. Codex verwendet einen separaten Entra-Dienstprinzipal mit einem kurzlebigen Zertifikat. Seine benutzerdefinierte `Infra`-Rolle gilt an genau einer neuen Laborgruppe. Azure Policy begrenzt die Infrastruktur, und der Dienstprinzipal kann alle Labormaschinen einschließlich Domänencontroller und CA verwalten. Verwende ein isoliertes Testabonnement oder eine dafür freigegebene Testumgebung und verbinde das Labor ausschließlich mit seinen eigenen Ressourcen. [Rolle und Policy](research/guard.md)

Die drei lokalen Bereiche sind getrennt. Das Betreiberjournal liegt unter `~/.local/state/hpc-azure-lab-operator`. Unter `~/.local/state/hpc-azure-lab` sieht der Agent die Werkzeuge, den Provider-Mirror und das Labormanifest lesend sowie `auth`, `work` und `tmp` schreibend. Der Azure-CLI-Cache des Lesetests und der Betreiber-Cache bleiben außerhalb des Profils. Unix-Sockets für Terraform sind in der isolierten Netzwerkumgebung erlaubt. Die Sandbox blendet die gemeinsamen temporären Verzeichnisse aus und behält die beiden Netzwerkziele `management.azure.com` und `login.microsoftonline.com` bei. In der Azure-Gruppe und in den Gästen gelten die eigenen Azure- und Netzwerkregeln. [Codex Linux Sandbox](https://github.com/openai/codex/blob/rust-v0.179.0/codex-rs/linux-sandbox/README.md)

Nach dem einmaligen `Prepare` führt der Agent Plan, Apply, Installation, Rotation, optional die Sperrprüfung und den Abbau der Laborressourcen selbständig aus. Die Azure-Policy und die Rolle gelten auch für direkte Azure-Aufrufe. Der Agent kann die Laborgruppe und seine Entra-Identität weder löschen noch verändern. Die Gruppe, der Dienstprinzipal mit seiner Anwendungsregistrierung sowie die zugehörigen Zugriffs- und Policy-Objekte bilden die Ausgangsumgebung für weitere Läufe.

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

Erwarte neun bestandene Terraform-Tests und einen erfolgreichen letzten Aufruf ohne Ausgabe. `-EnableLocalLab` erzeugt den Starter unter `~/.local/state/hpc-azure-lab/tools/run-hpc-lab`. Der Starter deaktiviert die Telemetrie von PowerShell und Azure CLI vor dem Start. Er startet die PowerShell-Datei aus dem Agenten-Checkout mit dem privaten Azure-CLI-Cache und temporären Verzeichnis. Wiederhole den Initialisierer und die Prüfungen nach einem Wechsel von Codex, Node, PowerShell oder Terraform. Die erzeugte `.codex/config.toml` bleibt lokal.

**Beim Wechsel von Versuch 05 auf 06** zuerst den Agenten stoppen und die Phase `Cleaned` prüfen. Beide privaten Laborverzeichnisse gemeinsam unter einem nur für den Betreiber zugänglichen Verzeichnis (Modus 0700) archivieren. Beide Checkouts auf denselben geprüften Commit bringen und Abschnitt 1 wiederholen. Der Sandbox-Initialisierer ersetzt den Starter und erhält vorhandene Daten. Das neue Manifest für fünf VMs entsteht erst bei `Prepare`. [Ablauf für Versuch 06](../docs/Run06.md)

## 2. Azure vorbereiten und die Rechte prüfen

Neue Labore verwenden standardmäßig `swedencentral`. Ein vorhandenes Labor behält die Region aus dem Betreiberjournal und dem Agentenmanifest. Schließe beim Regionswechsel die [bisherige Umgebung](#5-ausgangsumgebung-endgültig-stilllegen) ab und bereite eine neue Laborgruppe vor. Prüfe vor `Full`, dass `$lab.Location` den Wert `swedencentral` für das neue Labor anzeigt.

Bleibe für die Azure-Vorbereitung in der regulären PowerShell-Sitzung im Stamm der Betreiberkopie. Wähle das Azure-Public-Testabonnement. Prüfe verfügbare vCPUs der VM-Familie und Region sowie Bereitstellbarkeit von Windows Server und Azure SQL. Das lokale Labor erstellt im Standardfall fünf VMs, sieben Datenbanken und ein NAT-Gateway. Bei Standard_D4s_v5 müssen regional und in der DSv5-Familie jeweils 20 vCPUs frei sein. CA01 (10.77.0.5) bleibt in einer Arbeitsgruppe mit Azure-DNS. Nur die drei HPC-Mitglieder verwenden DC01 als DNS-Server. Plane die Kosten und genügend Zeit für Aufbau, Test und Abbau innerhalb der Zertifikatslaufzeit ein. Das Zertifikatsende begrenzt neue Anmeldungen. Laufende Azure-Ressourcen verursachen bis zur Löschung Kosten. [Azure-Voraussetzungen](../infra/README.md#vor-dem-ersten-plan)

Das Betreiberkonto braucht Rechte für die Ressourcengruppe, benutzerdefinierte Rolle, Rollenzuweisung und Policy sowie für die Entra-Anwendung und ihren Dienstprinzipal. `BoundaryResourceGroup` bezeichnet eine bestehende Gruppe im selben Abonnement für den negativen Lesetest. Im Beispiel ist das `rg-hpc-test-probe`. Der Initialisierer legt die separate Laborgruppe `rg-hpc-test-06` aus `ResourceGroupName` an. Lass den Namen vor der ersten Einrichtung frei. Bei einem Wiederholungsversuch muss die vorhandene Gruppe zum Betreiberjournal passen. Ohne `ResourceGroupName` erzeugt der Initialisierer den Gruppennamen aus der Laborkennung wie bisher. Registriere erforderliche Ressourcenanbieter vorab auf Abonnementsebene. Lies vor `Prepare` die HPC-Pack-Lizenzbedingungen und gib `-AcceptHpcLicense` bei Zustimmung einmal für den unbeaufsichtigten Test an. [Entra-Zertifikate](https://learn.microsoft.com/en-us/graph/applications-how-to-add-certificate) · [HPC-Pack-Lizenzbedingungen](https://www.microsoft.com/en-us/download/details.aspx?id=108895)

```powershell
az account set --subscription '<ID des Testabonnements>'
$account = az account show -o json | ConvertFrom-Json
$account | Select-Object name, id, tenantId
$azure = @{
    SubscriptionId = $account.id
    TenantId = $account.tenantId
}
$settings = @{
    Prefix = 'hpcwsl06'
    Location = 'swedencentral'
    VmSize = 'Standard_D4s_v5'
    LifetimeMinutes = 480
    ResourceGroupName = 'rg-hpc-test-06'
    BoundaryResourceGroup = 'rg-hpc-test-probe'
    AcceptHpcLicense = $true
}
az vm list-usage --subscription $account.id --location $settings.Location -o table
$sqlUrl = "https://management.azure.com/subscriptions/$($account.id)/providers/Microsoft.Sql/locations/$($settings.Location)/capabilities?api-version=2025-01-01"
$sqlQuery = "{region:name,status:status,reason:reason,versions:supportedServerVersions[].{version:name,status:status,standard:supportedEditions[?name=='Standard'].supportedServiceLevelObjectives[] | [?name=='S0'||name=='S1'||name=='S3'].[name,status]}}"
az rest --method get --url $sqlUrl --query $sqlQuery -o json
```

### Optionaler Client für Lauf 09

Verwende für [Lauf 09](../docs/Run09.md) das gleiche Sandbox-Profil und zwei Checkouts desselben geprüften Commits. Schließe das vorige Labor zuerst vollständig ab und archiviere die privaten Verzeichnisse. Ergänze die Einstellungen oben **vor** dem ersten `Prepare` für das neue Labor.

```powershell
$settings.Prefix = 'hpcwsl09'
$settings.ResourceGroupName = 'rg-hpc-test-09'
$settings.Client09 = $true
$settings.ClientVmSize = 'Standard_D2as_v7'
./agent/tests/Client09Guard.Tests.ps1 -CheckAliasesInSubscription $account.id
az vm list-skus --subscription $account.id --location $settings.Location --size $settings.ClientVmSize --all -o table
```

Prüfe die freie regionale Quote und beide Familien. Fünf Server benötigen 20 vCPUs der DSv5-Familie und CL01 zusätzlich zwei vCPUs der Dasv7-Familie. Als Alternative kann der Betreiber vorab `Standard_D2s_v5` oder `Standard_D4s_v5` für CL01 wählen. Dann müssen in der DSv5-Familie 22 oder 24 vCPUs frei sein. Die [Policy](access/Client09.Guard.ps1) bindet jede VM an Größe, Datenträger und Netzwerkkarte. Die bisherige Rolle bleibt auf die eine Laborgruppe begrenzt. Der Agent hat über VM-Befehle administrativen Zugriff auf alle sechs Systeme.

Nach `Prepare` und `Audit` kann der Betreiber den [unabhängigen Abbau](Client09Expiry.md) einrichten. Für den Test gelten die [Einzelschritte von Lauf 09](../docs/Run09.md). Der Launcher sperrt `Full` für dieses Profil. Prüfe den Plan innerhalb von 15 Minuten und beachte die [Restzeit je Schritt](../docs/Run09.md#restzeit-vor-jedem-schritt). Führe `SqlSessions` nach jedem `ClientTest` aus, zuerst vor `Rotate` und erneut vor dem Export. Er prüft CL01 und sechs effektive Netzregelsätze vor `ClientInstall` und jedem `ClientTest`. `ClientExport` arbeitet lokal und benötigt das Manifest. Führe `ClientCleanup` vor `Destroy` aus.

### Gemeinsame Prüfung und Freigabe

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

**[Versuch 06](../docs/Run06.md)** soll zuerst eine funktionierende HPC-Installation und einen Zertifikatswechsel auf demselben Cluster belegen. Nutze das Profil `hpc-lab` und die Einzelaktionen in Abschnitt 4. Plane etwa vier Stunden ab `Apply` ein und halte ungefähr 20 Minuten für den Abbau frei. Der Betreiber legt das Zeitfenster fest.

`Install` und `InstallWithCaPrep` prüfen im frischen Labor zuerst SQL, den privaten Endpunkt und alle fünf effektiven NSGs. Anschließend prüfen die Gäste die Isolation beider Computes und sieben leere Datenbanken vom Head aus. Ohne vorheriges `CaTestFirst` verwenden beide Aktionen selbstsignierte HPC-Zertifikate. `InstallWithCaPrep` bereitet parallel die CA und den Probeantrag vor. Der Hintergrundprozess darf nur DC01 lesend prüfen und CA01 einrichten oder abfragen. Die Journale liegen getrennt unter `.lab/<LAB-ID>/` und `.lab/<LAB-ID>/ca/`. Der Runner wartet vor Freigabe der Sperre auf beide Aufgaben.

`Install` und `Rotate` enthalten jeweils zwei Jobs als `HPCLAB\hpcjob`. Nach dem Wechsel von v1 auf v2 bestätigt `Test` das Ergebnis mit zwei neuen Jobs. Erst danach darf der optionale `CaTest` das öffentliche CA-Zertifikat und die Sperrliste auf die Mitglieder verteilen. Nach bestandener Sperrprüfung wechselt `RotateCa` auf v3 aus dieser CA. `RollbackCa` kann v2 wiederherstellen. [Abnahmekriterien](../docs/Abnahme.md)

`Full` führt im leeren Labor den kürzeren selbstsignierten Ablauf mit automatischem Abbau aus. Nach dem Aufbau folgen `Domain`, `Install`, `Rotate` und `Test`. Für die optionale CA und die Prüfung des Plans vor der Bereitstellung verwende die Einzelaktionen. `All` bleibt die Wiederholungsprüfung nach `Retire` in Phase `done`.

## 4. Fehler beheben und den Test dokumentieren

Für gezielte Wiederholungen kann der Agent die Aktionen einzeln ausführen. `Plan` und `Apply` verwenden den gespeicherten und per SHA-256 geprüften Plan. Der private Terraform-Log enthält die Detailausgabe. Nach einem unterbrochenen Apply prüfe den Azure-Bestand und den privaten Terraform-State und erstelle einen neuen Plan. Wenn ein abgebrochener Aufbau Ressourcen außerhalb von Terraform-State hinterlässt, prüfe ihre Azure-IDs und Zuordnung im Inventar der Laborgruppe. Übernimm sie in den Lab-State oder entferne eindeutig zum Versuch gehörende Reste innerhalb der Laborgruppe. Wiederhole `Destroy` und `Check`, bis das Inventar leer ist.

```bash
run="$HOME/.local/state/hpc-azure-lab/tools/run-hpc-lab"
"$run" -Action Check
"$run" -Action Initialize  # Nur einmal für eine neue Übergabe ohne work/runtime
"$run" -Action Plan
"$run" -Action Apply
"$run" -Action Domain
"$run" -Action InstallWithCaPrep  # Alternativ Install ohne parallele CA
"$run" -Action Rotate
"$run" -Action Test
"$run" -Action Workloads  # Automatische Auswahl, acht Tasks und 32 Sweep-Berechnungen
# Optional nach dem Nachweis für v2
"$run" -Action CaTest
# Nur bei erfolgreichem CaTest
"$run" -Action RotateCa
"$run" -Action Test
# Bei jedem Ausgang
"$run" -Action Destroy
"$run" -Action Check
```

Für die direkte CA-Installation aus [Run 07B](../docs/experiment-logs/20261220-07/README.md) nach `Domain` in einem frischen Labor die folgende Reihenfolge verwenden. `CaTestFirst` legt den AD-CS-Modus fest. Der lokale Launcher verwendet ein eigenes Profil ohne eingebetteten Verteilungspunkt. Der Controller verteilt die signierte Sperrliste. Die Gäste prüfen die Kette lokal. `Rotate` ersetzt das Blattzertifikat samt Schlüssel unter derselben CA.

```bash
"$run" -Action CaTestFirst
"$run" -Action Install
"$run" -Action Test
"$run" -Action Workloads
"$run" -Action Rotate
"$run" -Action Test
"$run" -Action Workloads
"$run" -Action SqlSessions  # Stichprobe der aktiven SQL-Sitzungen
"$run" -Action Destroy
"$run" -Action Check
```

Prüfe jede Aktion einzeln. Bei Fehlern der optionalen CA bleibt der HPC-Nachweis erhalten. Kläre ausstehende Befehle in beiden Journalen vor einer Wiederholung oder dem Abbau. Führe immer `Destroy` und `Check` aus. Bewahre State und Controller-Journal zusammen auf. Korrigiere Laborskripte im privaten Runtime-Verzeichnis und übernimm geprüfte Änderungen in den Agenten-Checkout. Aktualisiere die [Dateiprüfsummen](access/Lab.files.json) nach Review für einen neuen Ausgangsstand.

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
