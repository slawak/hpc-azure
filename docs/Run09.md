# Lauf 09 mit eigenem HPC-Client

**Ziel** ist eine nachvollziehbare Jobübermittlung von einem gewöhnlichen Domänenkonto auf CL01. CL01 erhält ausschließlich die Client Utilities von HPC Pack 2019 Update 3, Build 6.3.8364.0. Der Cluster besteht weiterhin aus HN01, CN01 und CN02. Ein zweites Konto prüft, ob der Scheduler einen Benutzer ohne HPC-Rechte abweist.

Der Ablauf erweitert [Lauf 07B](experiment-logs/20261220-07/README.md) mit CA01, lokaler Sperrliste und zwei Zertifikatsgenerationen. Beginne mit einem neuen Labor. Die bisherigen Profile bleiben ohne `-Client09` beziehungsweise `client_enabled = true` unverändert. Lauf 09 verwendet die direkte PowerShell-Installation. Er benötigt keinen Configuration Manager. Der [Bericht zu Lauf 08](experiment-logs/20261221-08/README.md) nennt eine Wiederholung der MCM-Installation ebenfalls „Lauf 09“. Hier bezeichnet Lauf 09 den Test mit sechs VMs und dem dedizierten Client CL01. Die [Auswertung von Lauf 08](../research/client09.md#was-lauf-08-für-den-clienttest-ändert) erklärt die übernommenen Prüfungen.

**Prüfstand** Im [dokumentierten Versuch](experiment-logs/20261222-09/README.md) gelangen die Clientinstallation und drei von CL01 eingereichte Jobs. Der Negativtest blieb mehrdeutig. Der Zertifikatswechsel und die vollständige Jobserie auf CL01 stehen aus. Die folgenden Sollwerte beschreiben die vollständige Abnahme. Für die Übertragung auf MCM gibt es ein [eigenständiges Clientpaket](../sccm/docs/Betrieb-Client.md) und einen [Prüfplan](../sccm/docs/Run10.md). Die [Quellen](../research/client09.md) trennen Medienprüfung und Laufzeittests.

Verwende auf HN01, CN01, CN02 und CL01 das geprüfte [8364-Vollmedium](https://www.microsoft.com/en-us/download/details.aspx?id=108895). Die MSI-Version `6.3.8328.0` ist für die regulären Server- und Clientpakete auch bei Build 8364 normal. Installiere auf diesen Maschinen kein zusätzliches Update. Der [Vergleich der Vollmedien und Patches](../research/versions-8363-8364.md) erklärt, warum für einen späteren In-place-Test andere Kriterien gelten.

## 1. Kapazität und Zugang vorbereiten

Verwende das [lokale WSL-Profil](../agent/LocalCodex.md) aus Lauf 07. Betreiber und Agent benötigen zwei saubere Arbeitskopien desselben geprüften Commits. Prüfe für das vorige Labor den Ressourcenbestand und separat den Entzug des alten Agentenzugangs. Lauf 08 dokumentiert den Abbau und lässt die Bestätigung des Rechteentzugs offen. Verwende für Lauf 09 eine eigene, leere Laborgruppe, einen frisch eingerichteten Zugang und ein eigenes Journal. Der Agent hat über Run Command administrative Kontrolle über alle sechs Labor-VMs.

| Maschine | Adresse | Aufgabe | Größe im Beispiel |
|---|---|---|---|
| DC01 | 10.77.0.4 | AD DS und DNS für `hpc.test` | Standard_D4s_v5 |
| CA01 | 10.77.0.5 | Eigenständige AD CS, außerhalb der Domäne | Standard_D4s_v5 |
| HN01 | 10.77.0.10 | Scheduler, Azure SQL und Kontrollabfragen | Standard_D4s_v5 |
| CN01 und CN02 | 10.77.0.11 und .12 | Aufträge ausführen | Je Standard_D4s_v5 |
| CL01 | 10.77.0.20 | Client Utilities und Jobübermittlung | Standard_D2as_v7 |

In Sweden Central braucht dieses Beispiel **22 freie regionale vCPUs**, davon 20 in der DSv5-Familie und zwei in der Dasv7-Familie. Ein regionales Limit von 50 reicht bei ausreichender Restkapazität beider Familien. Kläre vorab Angebot, Einschränkungen, Windows-Image, Trusted Launch und die sieben Azure-SQL-Datenbanken. Für `Standard_D2s_v5` oder `Standard_D4s_v5` auf CL01 müssen insgesamt 22 beziehungsweise 24 DSv5-vCPUs frei sein. Die Größe wird vor `Prepare` festgelegt.

1. Führe [Werkzeuge und Sandbox vorbereiten](../agent/LocalCodex.md#1-werkzeuge-und-sandbox-vorbereiten) einschließlich `Probe` und `TestProviders` durch.
2. Erstelle in der Betreiberkopie die Variablen `$azure` und `$settings` aus [Azure vorbereiten](../agent/LocalCodex.md#2-azure-vorbereiten-und-die-rechte-prüfen). Prüfe Abonnement, Budget, HPC-Lizenz, Grenzgruppe und Quoten. Verwende den Abschnitt [Optionaler Client für Lauf 09](../agent/LocalCodex.md#optionaler-client-für-lauf-09) vor der Freigabe.
3. Überprüfe die Policy-Aliase im Zielabonnement und folge der [gemeinsamen Prüfung und Freigabe](../agent/LocalCodex.md#gemeinsame-prüfung-und-freigabe) bis einschließlich `Prepare` und `Audit`. Die [zusätzliche Policy](../agent/access/Client09.Guard.ps1) bindet unter anderem VM-Namen, Größen, Datenträger und Netzwerkkarten. Die Agentenrolle bekommt keine weiteren Azure-Aktionen.
4. Richte bei Bedarf vor dem Agentenstart den [unabhängigen Abbautimer](../agent/Client09Expiry.md) ein und prüfe einen erfolgreichen Durchlauf. Er darf nach der Frist **die gesamte markierte Laborgruppe löschen**. Ohne Timer bleibt der Abbau manuell. Ein abgelaufenes Agentenzertifikat stoppt keine Ressourcen.

Diese Einstellungen ergänzen die Werte aus Schritt 2 in der PowerShell des Betreibers.

```powershell
$settings.Prefix = 'hpcwsl09'
$settings.ResourceGroupName = 'rg-hpc-test-09'
$settings.Client09 = $true
$settings.ClientVmSize = 'Standard_D2as_v7'
$settings.LifetimeMinutes = 480
./agent/tests/Client09Guard.Tests.ps1 -CheckAliasesInSubscription $account.id
az vm list-usage --subscription $account.id --location $settings.Location -o table
az vm list-skus --subscription $account.id --location $settings.Location --size $settings.ClientVmSize --all -o table
```

480 Minuten sind die maximale Laufzeit dieses Zugangs. Die Frist im Manifest gilt auch bei Wiederaufnahme. Der Agent kann sie nicht verlängern. Reserviere darin Zeit für Installation, Nachweise und Abbau. Das ist keine Kostengarantie für ein Visual-Studio-Guthaben. Die Rolle des Betreibers bleibt für die endgültige Bereinigung erforderlich.

## 2. Den Test als Agent ausführen

Arbeite im Profil `hpc-lab`. Der generierte Starter prüft das Manifest und den Anmeldekontext. Die erste Prüfung muss für die fremde Prüfgruppe eine Zugriffsverweigerung und für die Laborgruppe null Ressourcen ergeben. `Initialize` ist nur für eine neue Übergabe gedacht.

```bash
run="$HOME/.local/state/hpc-azure-lab/tools/run-hpc-lab"
"$run" -Action Check &&
"$run" -Action Initialize &&
"$run" -Action Plan
```

Prüfe den Plan auf die sechs erwarteten VMs, die sieben Datenbanken, den privaten SQL-Endpunkt und die fehlenden öffentlichen VM-Adressen. `Apply` verwendet den gespeicherten Plan. Im Clientprofil muss der Plan bei der Prüfung vor `Apply` jünger als 15 Minuten sein. Maßgeblich ist der Zeitstempel im gespeicherten Terraform-Plan. Bei Ablauf `Plan` wiederholen und die Änderungen neu prüfen. Nach einem teilweise ausgeführten `Apply` zuerst Ressourcenbestand und State abgleichen.

Nutze anschließend die Einzelaktionen in dieser Reihenfolge. Jede Zeile mit `&&` stoppt die Kette beim ersten Fehler. Der Abbau steht separat in Abschnitt 4.

```bash
"$run" -Action Apply &&
"$run" -Action Domain &&
"$run" -Action CaTestFirst &&
"$run" -Action Install &&
"$run" -Action Test &&
"$run" -Action Workloads &&
"$run" -Action ClientInstall &&
"$run" -Action ClientTest &&
"$run" -Action SqlSessions &&
"$run" -Action Rotate &&
"$run" -Action Test &&
"$run" -Action Workloads &&
"$run" -Action ClientTest &&
"$run" -Action SqlSessions &&
"$run" -Action ClientExport
```

| Schritt | Erwartetes Ergebnis |
|---|---|
| Domain | Serverdomäne aufgebaut. CL01 ist einziger Computer der OU HPCClients. Temporäre Beitrittsrechte sind entzogen. DC und Client melden dieselben Benutzer-SIDs. |
| CaTestFirst | Die ursprüngliche 07B-Probe wird auf den drei Clusterrechnern geprüft und gesperrt. CL01 hat noch kein Vertrauen in die Labor-CA. |
| Install, Test, Workloads | Die Installation und die zweite Kontrolle liefern je zwei fest zugewiesene Jobs. Drei weitere Jobs testen die automatische Auswahl, acht Tasks und die Parameterreihe. |
| ClientInstall | CL01 installiert die Client Utilities. HN01 vergibt die HPC-Rolle User. Die Abfrage auf CL01 scheitert zuerst an der fehlenden Stamm-CA. Nach Verteilung von Stammzertifikat und Sperrliste funktioniert dieselbe Abfrage. Eine eigene Wegwerfprobe wird geprüft und gesperrt. |
| ClientTest | Der unberechtigte Benutzer erhält einen eindeutigen Autorisierungsfehler. Der berechtigte Benutzer sendet fünf Jobs. Client und Head prüfen die Ergebnisse getrennt. |
| SqlSessions | Nach jedem ClientTest fragt HN01 die sieben SQL-Kataloge ab. Insgesamt muss mindestens eine aktive Sitzung vorhanden sein. Jede beobachtete Sitzung muss anhand der SID zur verwalteten Identität von HN01 gehören. |
| Rotate | Erst nach vollständigem v1-Durchgang, erfolgreicher SQL-Prüfung und geprüftem Scheduler wechselt das Serverzertifikat. Die Compute-Knoten und der Head starten neu. CL01 bleibt installiert. Die Rotation enthält das erste Kontrolljobpaar für v2. |
| Test, Workloads, ClientTest | Der Head ergänzt die zweite Kontrollserie. CL01 prüft denselben Installationsbeleg, das neue aktive Blatt und die aktuelle Sperrliste. Fünf Jobs aus neuen Benutzerprozessen folgen. |
| SqlSessions, ClientExport | Die SQL-Prüfung für v2 abschließen. Der Export gleicht beide SQL-Prüfungen, die Neustarts und die Jobbelege offline mit dem Journal ab. |

### Restzeit vor jedem Schritt

Der [Starter](../agent/access/LocalHpc.Common.ps1) prüft vor jeder folgenden Aktion die geschätzte Dauer **dieser Aktion plus 20 Minuten für den Abbau**. Für `Install` müssen also noch 85 Minuten verbleiben. Der Starter prüft jeweils den nächsten Schritt. Plane zusätzlich Zeit für alle verbleibenden Schritte ein.

| Aktion | Schätzwert je Aufruf in Minuten |
|---|---:|
| Apply, Domain, CaTestFirst | 15, 55, 45 |
| Install, Test, Workloads | 65, 25, 10 |
| ClientInstall, ClientTest | 50, 45 |
| Rotate, SqlSessions | 45, 5 |

Die Werte sind Planungsannahmen. Mit beiden Testserien ergeben sich 445 Minuten plus einmalig 20 Minuten Reserve. Bei 480 Minuten bleiben rechnerisch 15 Minuten für Vorbereitung nach der Freigabe und Verzögerungen. Bereite Werkzeuge und Quoten vor der Freigabe vor. Prüfe nach jeder Etappe die Restzeit. Wenn sie nicht reicht, sichere die Belege und beginne den Abbau. `Check`, `ClientCleanup`, `ClientExport` und `Destroy` haben keine zusätzliche Zeitreserve. Für Azure-Aktionen muss der Zugang weiter gültig sein.

Der Controller setzt vor einem neuen Neustart mehr als 18 Minuten Restzeit voraus. In den letzten drei Minuten startet er keine regulären Gastbefehle mehr. Er kann bereits gestartete Befehle weiter beobachten und Berechtigungen entziehen, solange der Zugang gültig ist. Das beendet weder laufende Befehle noch die Abrechnung. Der optionale Abbautimer arbeitet unabhängig vom Controller.

### Direkter Betrieb ohne WSL-Starter

Für eine gesondert autorisierte manuelle Bereitstellung verwende die [Terraform-Anleitung](../infra/README.md) mit einem neuen State. Setze `workgroup_ca = true`, `client_enabled = true` und `client_vm_size = "Standard_D2as_v7"`. Die Betreiber-Policy und der Timer des Agentenprofils gehören zu dessen separatem Aufbau.

Rufe [Invoke-Lab.ps1](../Invoke-Lab.ps1) in derselben Reihenfolge mit `-LabId $lab.lab_id -UseLocalCrlProfile` auf. Anstelle des Starter-Namens `CaTestFirst` verwende `-Action CaTest -CertificateMode Adcs`. `Install` und `ClientInstall` benötigen nach Lizenzprüfung `-AcceptHpcLicense`. `ClientExport` benötigt ausschließlich `-LabId` und das lokale Journal. Das Profil schließt parallele CA-Vorbereitung, Selbstsignierung, `Full` und `All` aus. Der Abbau erfolgt hier mit Terraform. Ohne Starter liegen die Prüfung des Planalters und die Zeitplanung beim Betreiber. Mit `-ClientExpiresUnix` kann er dem Controller das absolute Zugangsende als Unix-Zeit in Sekunden mitgeben.

## 3. Ergebnisse auswerten

| Quelle | Jobs je Generation | Ausführungen je Generation | Beide Generationen |
|---|---:|---:|---:|
| Kontrollen auf HN01 | 7 | 45 | 14 Jobs, 90 Ausführungen |
| Einreichung auf CL01 | 5 | 43 | 10 Jobs, 86 Ausführungen |
| **Gesamt** | **12** | **88** | **24 Jobs, 176 Ausführungen** |

Auf CL01 umfassen die fünf Fälle `Pin1` auf CN01, `Pin2` auf CN02, `Automatic` auf einem der Computes, `Multi` mit acht Einzeltasks und `Sweep` für die Zahlen 1 bis 32. Die beiden großen Jobs müssen beide Knoten nutzen. Jede Eingabe hat genau ein korrektes Quadrat. Die abgewiesenen Aufträge und der Sammeldatensatz des Sweeps zählen nicht mit.

Für jeden Clientjob müssen Jobname und ID, Eigentümer, ausführender Benutzer, Zeit, Zuordnung und Ergebnis zusammenpassen. Die Compute-Aufgabe liefert Rechnername, Identität, Eingabe, Quadrat und Testkennung. HN01 liest über eine eigene Sitzung zurück. CL01 korreliert den sendenden PowerShell-Prozess und das Zeitfenster mit [Security-Ereignis 5156](https://learn.microsoft.com/en-us/previous-versions/windows/it-pro/windows-10/security/threat-protection/auditing/event-5156). Das Ereignis belegt die Freigabe einer Verbindung durch Windows. Die erfolgreiche Jobausführung wird separat nachgewiesen.

Der [Export](../src/ClientExport.ps1) liegt im privaten Laufzeitverzeichnis unter `.lab/<LabId>/export/`.

| Datei | Inhalt |
|---|---|
| `client-install.json` | Version, Setupcode, Prüfmodus, Firewall, SQL-Abgrenzung, Zahl der SID-geprüften Sitzungen je Generation und Summen |
| `versions.csv` | 32 Zeilen mit Generation, Rechner, Rolle, Dateiname, geprüfter Dateiversion und Ergebnis des SHA-256-Abgleichs |
| `reboots.csv` | Knoten, Generation, Anlass, Code und belegter Wechsel der Startzeit ohne rohe Zeitstempel |
| `submissions.csv` | Clientaufträge und korrelierte Scheduler-Daten |
| `jobs.csv` | 176 geprüfte Aufgabenergebnisse beider Quellen |
| `network.csv` | Verbindungsbelege der zehn Clientaufträge |
| `trust.json` | Negativtests, Sperrung der Probe und beide Generationen |

Erwarte genau drei Neustarts für den Zertifikatswechsel in der Reihenfolge CN01, CN02, HN01. Hinzu kommt für jedes Setup mit Rückgabecode `3010` genau ein Neustart. Code `0` löst beim direkten Setup keinen Neustart aus. Neustarts beim Domänenbeitritt zählen separat. Eine fehlgeschlagene Wiederholung von `SqlSessions` entwertet den vorherigen Nachweis dieser Generation. Wiederhole die Prüfung vor dem nächsten Schritt.

Prüfe die bereinigten Ausgaben vor einer Veröffentlichung. Behalte `state.json`, `evidence.jsonl`, vollständige Pläne, Terraform-State und PFX im geschützten Arbeitsbereich. Der State enthält im Sechs-VM-Profil 14 Kennwörter.

### Build vor und nach dem Zertifikatswechsel prüfen

`Test` prüft die drei Clusterrechner. `ClientCheck` läuft automatisch während `ClientInstall` und vor jeder Clientserie. Auf jedem Rechner prüft [der Gast](../src/guest/Main.ps1) Dateiversion `6.3.8364.0`, SHA-256 und Microsoft-Signatur aller folgenden Dateien unter `CCP_HOME\Bin`.

| Rechner | DLLs, die auch KB5134825 enthält | Zusätzliche Dateien des Vollmediums |
|---|---|---|
| HN01 | `HpcSchedulerCore.dll`, `HpcSessionCore.dll` | `HpcScheduler.exe` |
| CN01 und CN02 | `HpcServerVersion.dll`, `HpcManagementCore.dll` | `HpcNodeManager.exe` |
| CL01 | `HpcClientVersion.dll`, `HpcCommon.dll`, `Microsoft.Hpc.Scheduler.Session.dll` | `job.exe`, `ccppsh.dll`, `Microsoft.Hpc.Scheduler.dll`, `HpcJobManager.exe` |

Prüfe in `versions.csv` für **v1 und v2 jeweils 16 Zeilen**. Jede Generation umfasst drei Dateien pro Clusterrechner und sieben für CL01. Die Generation bezeichnet das aktive Zertifikat. Der Softwarestand bleibt gleich. Der Export fasst wiederholte erfolgreiche Prüfungen zusammen und verweigert fehlende oder widersprüchliche Belege. Ein älteres Journal ohne Dateinachweise reicht für diese Abnahme nicht aus.

Sichere die bereinigten Ergebnisse zusammen mit dem getesteten Git-Commit. Sie bilden die Vergleichsbasis für Lauf 10. Das tatsächliche Dateibild nach einem Patch, dessen Registrierung bei Windows Installer und die Kompatibilität gemischter Builds sind dort gesondert zu prüfen.

## 4. Aufräumen und Fehler behandeln

Nach der Auswertung entzieht `ClientCleanup` die HPC-Rolle und deaktiviert die drei Testkonten. Der Schritt beendet die Client-Testphase. Ein zweiter Export bestätigt die Bereinigung. Der lokale Export funktioniert auch nach dem Abbau, solange das Laufzeitverzeichnis erhalten ist.

```bash
"$run" -Action ClientCleanup
"$run" -Action ClientExport
"$run" -Action Destroy
"$run" -Action Check
```

Prüfe jeden Rückgabecode. Auch bei einer fehlgeschlagenen Abnahme bleiben Kontosperrung und Abbau erforderlich. Ein unvollständiger Lauf kann keinen vollständigen Export erzeugen. Prüfe nach `Destroy` den leeren Ressourcenbestand. Stoppe den Agenten. Führe als Betreiber [Revoke und Cleanup](../agent/LocalCodex.md) sowie bei aktivem Timer [Remove](../agent/Client09Expiry.md) aus. Kontrolliere Gruppen, verbleibende Zugänge und Kosten.

| Störung | Sichere Fortsetzung |
|---|---|
| Ungeklärter VM-Befehl | Prüfe `pending.json`, `pending-seal.json` und gegebenenfalls `ca/pending.json` nach der [Anleitung zur Wiederaufnahme](../README.md#fehler-und-wiederaufnahme). Während einer offenen CL01-Beitrittsanfrage ist nur die getrennte Versiegelung auf DC01 zulässig. Keine laufenden Befehle überschreiben. |
| Beitritt abgebrochen | Prüfe die OU, die Delegation und den Zustand von `hpcjoin09`. Der Beitrittszugang läuft nach 30 Minuten ab. Bei unklarem Zustand nach der Klärung `ClientCleanup` ausführen und neu aufbauen. |
| Azure meldet Updating | Der Controller prüft VM-ID und Computername bei jeder Leseabfrage. Er wartet mit höchstens 30 Pausen zu je acht Sekunden. Bei Austausch oder unbekanntem Zustand abbrechen und das Inventar abgleichen. |
| Neustartantwort fehlt | Prüfe `client.pendingRestart` und den tatsächlichen Start der VM. Die Wiederaufnahme derselben Aktion liest die Startzeit erneut. Sie sendet keinen zweiten Neustart. Bei unveränderter oder älterer Startzeit den Vorgang in Azure klären. |
| `readiness=seclogon` | CL01 wartet vor der Benutzerprüfung mit höchstens 30 Pausen zu je zehn Sekunden auf den automatisch startenden Dienst „Sekundäre Anmeldung“. Prüfe Dienstzustand, Richtlinien und Ereignisse auf CL01. Starte Setup nicht manuell erneut. |
| Versionsprüfung schlägt fehl | Prüfe Rolle, Installationsquelle, Dateiversion, Prüfsumme und Signatur auf der betroffenen VM. Kläre einen möglichen Patchstand separat. Bei bestätigter CL01-Installation wiederholt `ClientInstall` die Prüfung anhand des Belegs. Keine MSI-Reparatur erzwingen und keine Prüfsumme an die vorgefundene Datei anpassen. |
| Setup meldet 3010 | Der Controller prüft einen tatsächlichen Neustart gegen den gespeicherten Startzeitpunkt. Einen unklaren Installationsbeleg anhand der geschützten Gastprotokolle klären. |
| Antwort auf ClientSubmit fehlt | Nach Klärung offener VM-Befehle `ClientTest` wiederholen. Der Controller liest den schon vor dem Senden gespeicherten Namen. Fehlt der Auftrag, ist er mehrdeutig oder fehlt der Prozessbeleg, stoppt die Abnahme. |
| Unklarer Kontrolljob oder Negativtest | Eintrag `controlPending` oder offener Negativtest sperrt eine automatische Wiederholung. Schedulerzustand prüfen. Im Zweifel abbrechen, Zugänge entziehen und neu aufbauen. |
| Kein eindeutiger Zertifikats-, Berechtigungs- oder Verbindungsbeleg | Prüfe Benutzerprofil, Vertrauenskette, Scheduler, Firewall, Uhrzeit und Ereignisprotokoll. Weder Prüfmodus absenken noch Administratorrechte erteilen. `ClientCleanup` versucht auch die ursprüngliche WFP-Überwachung wiederherzustellen. |

## 5. Technische Details und lokale Tests

- [Controller](../src/Client.ps1), [Transport](../src/ClientRemote.ps1) und [Gastprozesse](../src/guest/ClientRuntime.ps1) trennen SYSTEM, `HPCLAB\hpcsetup` auf HN01, `HPCLAB\hpcsubmit09` und `HPCLAB\hpcdeny09`. Das Testkonto hat keine Azure-Rolle. Der [Domänenbeitritt](../src/guest/ClientDomain.ps1) verwendet eine separate OU und eine kurzlebige Delegation.
- [Client-Setup](../src/guest/ClientSetup.ps1) verwendet `setup.exe -Unattend -Client -CertificateValidation:CheckCACN`. Die Gastprüfung kontrolliert unter anderem sieben Binärdateien und den Prüfmodus im Benutzerkontext.
- [Client-PKI](../src/ClientPki.ps1) verteilt nur öffentliche Daten der HPC-PKI an CL01. Temporäre Schlüssel zum Schutz des Kennworttransports sind davon getrennt. Die Sperrprüfung nutzt lokal verteilte CRLs. Ein online erreichbarer Sperrlistenserver und Kerberos als tatsächlich ausgehandeltes Verfahren gehören zu einer weiteren Standortprüfung.
- [Netzwerkregeln](../infra/security.tf) erlauben dem Client die Domänenkommunikation und zu HN01 initial TCP 443, 5800, 5801, 5802, 5969 und 5999. Die Liste ist ein Testumfang. Es gibt keine direkte CL01-Freigabe zu CN01, CN02, CA01 oder SQL. Der gemeinsame Web-Ausgang für die Laborinstallation bleibt aktiv.
- [Jobprüfung](../src/guest/ClientJobs.ps1) und [Windows-Überwachung](../src/guest/ClientNetwork.ps1) liefern die Belege. Ein von 5156 beobachteter Port ist kein vollständiger Mitschnitt aller benötigten Dienste.

```powershell
./tests/Run.ps1
./agent/tests/Run.ps1
./tests/Run.ps1 -LoopbackProviders -WithOpenTofu
```

[ClientRecovery.Tests.ps1](../tests/ClientRecovery.Tests.ps1) simuliert unter anderem den Verlust der Neustartantwort und prüft die Fortsetzung anhand des gespeicherten Journals. Die dritte Prüfung benötigt die Werkzeuge aus der [Loopback-Anleitung](../research/loopback.md). Für die statische Prüfung der entpackten Clientdateien siehe [Prüfschritte](../research/client09.md). [BuildEvidence.Tests.ps1](../tests/BuildEvidence.Tests.ps1) vergleicht optional beide Vollmedien mit dem [extrahierten Patch](../research/versions-8363-8364.md#vergleich-offline-wiederholen). Keine dieser lokalen Prüfungen legt ein Labor in Azure an.
