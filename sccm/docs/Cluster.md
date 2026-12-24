# HPC-Knoten aufnehmen, für die Wartung sperren und mit Jobs prüfen

[Cluster.ps1](../Operations/Cluster.ps1) steuert den HPC-Scheduler auf dem Head. Es setzt einen Head und **zwei bis acht vorinstallierte Compute-Knoten** in derselben AD-Domäne voraus. Für die Abnahme zählt die Ausführung unter dem vorgesehenen Windows-Konto auf den richtigen Computern. Ein erfolgreicher Installer oder ein laufender Dienst reicht dafür allein nicht aus.

## Reihenfolge

1. Head mit dem freigegebenen HPC-Zertifikat installieren, neu starten und lokal prüfen. Die lokalen Prüfungen schließen Domäne, DNS, SQL und Dienste ein. Dann `Configure` einmal für diesen Cluster ausführen.
2. Compute-Knoten mit demselben HPC-Zertifikat installieren, neu starten und lokal prüfen. Der Scheduler muss alle Maschinen erkennen. Mit `Join` aufnehmen und freigeben. Die Abnahmejobs ausführen und ihre Ergebnisse sichern.
3. Vor einem Zertifikatswechsel die neue Generation auf **allen** Zielmaschinen vorbereiten und prüfen. Neue Produktivaufträge organisatorisch sperren. `Drain` auf dem Head anfordern. Erst wenn alle Computes `Offline` sind, die Bindungen ändern.
4. Compute-Knoten einzeln und zuletzt den Head umstellen. Jeden Knoten nach dem Wechsel neu starten und lokal prüfen. Alle Bindungen und den SQL-Zugriff des Heads kontrollieren. Solange ein Knoten fehlt oder die Generation uneinheitlich ist, keine Freigabe erteilen.
5. Mit `Resume` die Computes wieder zulassen. Jobs erneut ausführen und Belege vergleichen. Bei Fehlern vor der Freigabe den Wartungszustand beibehalten. Nach einem Fehler bei oder nach `Resume` die Benutzerannahme geschlossen halten, die online geschalteten Geräte und laufenden Jobs erfassen und den Zustand mit dem HPC-Team absichern. Die alte Generation bis zur abgeschlossenen Abnahme zur Wiederherstellung aufbewahren.

**Wichtig** `Drain` ändert den Scheduler-Zustand der Computes. Er hält die Dienste und die Auftragsannahme am Head aufrecht. Bereits wartende Benutzerjobs können beim Freigeben unmittelbar starten. Warteschlange und Benutzerzugriff vor der Wartung prüfen. Die HPC-Aktionen allein führen weder einen Zertifikatswechsel noch eine Rückkehr zur vorherigen Generation aus.

## Konten und Voraussetzungen

| Element im [Profil](../Common.ps1) | Vorgabe |
|---|---|
| `Head`, `Computes`, `Addresses` | Eindeutige Kurznamen und feste IPv4-Adressen je Ziel. Kurznamen und vollständige DNS-Namen müssen im Firmennetz eindeutig sein. |
| `Domain`, `NetBios` | Vollständiger DNS-Name der AD-Domäne und deren Kurzname. Der Server muss Domänenmitglied sein. |
| `SetupUser` | Separates Domänenkonto im Format `DOMÄNE\Benutzer`. Auf den HPC-Servern lokal administrativ, am Scheduler zur Konfiguration berechtigt. Erhöhte Windows PowerShell 5.1 x64 auf dem Head. Für eine geplante Aufgabe zusätzlich Stapelanmeldung erlauben und wirksame Verweigerungsrechte prüfen. |
| `JobUser` | Separates, nicht administratives Domänenkonto. Direkte HPC-Rolle `User`. Keine Rechte zur Clusterverwaltung, auf den SQL-Katalogen oder auf privaten Schlüsseln zuweisen. Lokale Gruppen und indirekte Berechtigungen über AD-Gruppen gesondert prüfen. |

Der [Paketablauf](../README.md) schützt Aufträge und Anmeldedaten über den [Transport](Transport.md). Der Scheduler-Aufruf läuft als `SetupUser`. Das Betriebsskript erwartet für `Configure` ein `PSCredential` des Setup-Kontos und für die Jobaktionen eines des Jobkontos. Der Empfänger für diese Clusteraktionen ist ausschließlich der Head. Keine Kennwörter in der Paketquelle, in Tasksequenzvariablen oder in Befehlszeilen ablegen.

## Was Configure und Join ändern

`Configure` ermittelt die Netzwerkkarte über die im Profil hinterlegte IPv4-Adresse des Heads. Genau eine aktive IP-Konfiguration muss passen. Eine noch leere Topologie erhält [Enterprise mit aktivierter Firewall](https://learn.microsoft.com/en-us/powershell/module/hpcpack2019/set-hpcnetwork?view=hpc19-ps). Bei bereits ausgewählter Enterprise-Topologie bleibt die Einstellung erhalten. Vorhandene NIC-Zuordnung und effektive Firewallregeln zusätzlich prüfen. Eine andere Topologie blockiert die Konfiguration. Auf einem neuen Head mit 8364 wird auch die genaue Meldung `Network topology has not been set.` als leerer Zustand behandelt. Bei anderssprachiger oder unerwarteter Meldung zuerst den tatsächlichen Zustand ermitteln.

Der Head bleibt für Benutzerjobs `Offline` und erhält `NodeRole=None`. Die Verwaltungs- und Scheduler-Dienste laufen weiter. Das trennt die Datenbankberechtigungen des Heads von der Ausführung der Rechenjobs. Nur wenn die entsprechende [Clustereigenschaft](https://learn.microsoft.com/en-us/powershell/module/hpcpack2019/set-hpcclusterproperty?view=hpc19-ps) leer ist, hinterlegt das Skript das Setup-Konto als Installationskonto und ergänzt eine fehlende Namensserie mit `CN%03%`. Eine fremde Installationsidentität führt zum Abbruch. Ein Passwortwechsel desselben Kontos erfordert eine separate Aktualisierung der hinterlegten Zugangsdaten. Anschließend setzt das Skript `DisableCredentialReuse=True` und prüft die direkte HPC-Mitgliedschaft des Jobkontos. Fehlt der Eintrag, fügt es ihn mit der Rolle `User` hinzu.

`Join` kontrolliert das **vollständige** HPC-Inventar. Zusätzliche oder doppelte Einträge, fremde Domänen, abweichende Rollen und falsche IP-Adressen verhindern die Freigabe. Bei leerer `ManagementIpAddress` eines Compute-Knotens müssen der FQDN im Scheduler und genau ein DNS-A-Eintrag zur erwarteten Maschine passen. Bei fehlenden Einträgen wartet das Skript auf die Registrierung. Es erstellt keine AD-Konten und installiert kein Betriebssystem.

Für unzugewiesene Rechner in `Unknown` oder `Offline` erstellt das Skript eine neue [Compute-Vorlage ohne Image](https://learn.microsoft.com/en-us/powershell/module/hpcpack2019/new-hpcnodetemplate?view=hpc19-ps). Unmittelbar vor der [Zuweisung](https://learn.microsoft.com/en-us/powershell/module/hpcpack2019/assign-hpcnodetemplate?view=hpc19-ps) liest es das Inventar erneut. Bereits zugeordnete Knoten behalten ihre Vorlage. Zulässig sind `Default ComputeNode Template` oder die Paketnamensform `HPC8364-<Clustername>-<32 Hexzeichen>`. Der Name allein belegt keine unveränderte Vorlage. Änderungen an Vorlagen auf berechtigte HPC-Administratoren beschränken und überwachen. Die Aktion endet erst mit `Online` und `HealthState=OK` für jeden Compute.

## Wartung und Wiederanlauf

Für [Zustandswechsel](https://learn.microsoft.com/en-us/powershell/module/hpcpack2019/set-hpcnodestate?view=hpc19-ps) verwendet das Skript asynchrone Befehle ohne `-Force`. Es fragt den Zustand alle fünf Sekunden ab. Der Aufbau der Managementverbindung und die Erkennung beim Beitritt haben jeweils bis zu 180 Sekunden Wartezeit. Für die vollständige Registrierung und den anschließenden Zustandswechsel gelten getrennt jeweils zehn Minuten. Die Grenzen betreffen die Abfrageschleifen. Einzelne blockierte HPC-Aufrufe benötigen gegebenenfalls einen übergeordneten Abbruch durch die Betriebssteuerung.

| Vorgefundener Zustand | `Drain` | `Resume` |
|---|---|---|
| `Online` | `Offline` anfordern und laufende Aufgaben auslaufen lassen | Zustand behalten und Gesundheit prüfen |
| `Draining` | Auf `Offline` warten, keine Aufgabe erzwingen | Vor dem ersten Freigabebefehl abbrechen |
| `Offline` | Zustand behalten | `Online` anfordern und auf `OK` warten |

Nach einem Teilfehler den aktuellen Bestand prüfen. Das Skript setzt bereits erreichte Zielzustände voraus und ändert nur noch ausstehende Knoten. Es gibt keine automatische Rücknahme bereits erfolgreicher Einzelbefehle. `Drain` und `Resume` sind interne Aktionen eines Wechselplans. Die MCM-Steuerung bietet dafür keine einzelnen Reparaturaufträge an. Bei bloßem Beobachtungsverlust die ursprüngliche Zuweisung wie in [Operations, Abschnitt 8.4](Betrieb-Operations.md) abgleichen. Bei endgültigem Fehler sind eine gesonderte Wiederherstellung und die Klärung des Journals erforderlich. Nachweise und Sperren unverändert lassen.

## Abnahmejobs

| Aktion | Umfang | Zusätzlicher Nachweis |
|---|---|---|
| `Job` | Pro Compute ein eigener Job mit einer Aufgabe | Der Scheduler muss genau diesen Rechner zuteilen. `hostname.exe` und `whoami.exe` liefern den tatsächlichen Rechner und die Windows-Identität. |
| `Automatic` | Ein Job mit einer Aufgabe | Der Scheduler wählt einen Compute frei. Eingabe 1, Ergebnis 1. |
| `Multi` | Ein Job mit acht einzelnen Aufgaben | Quadrate der Zahlen 1 bis 8. Mindestens zwei Computes müssen Ergebnisse liefern. |
| `Sweep` | Ein parametrischer Job mit 32 Ausführungen | Vollständige Folge 1 bis 32 und korrekte Quadrate auf mindestens zwei Computes. Ein zusätzlicher übergeordneter Eintrag ohne Ausgabe zählt nicht als Ausführung. |

Vor jedem Job müssen Scheduler und Management laufen, sämtliche Computes gesund und online sein und der Head für Jobs gesperrt bleiben. Vor der jeweiligen Aktion werden die Benutzerrolle und die deaktivierte Wiederverwendung von Anmeldedaten geprüft. Die [Aufgaben](https://learn.microsoft.com/en-us/powershell/module/hpcpack2019/add-hpctask?view=hpc19-ps) laufen nach [Einreichung](https://learn.microsoft.com/en-us/powershell/module/hpcpack2019/submit-hpcjob?view=hpc19-ps) mit dem Jobkonto. Für den gezielten Test beträgt die Wartezeit je Job 180 Sekunden, für die übrigen Jobs 320 Sekunden. Bei Fehlern während der Statusabfrage versucht das Skript ausschließlich den soeben eingereichten Testjob zu stoppen. Im Fehlerfall den Jobstatus am Scheduler kontrollieren.

Das Ergebnis enthält `Action`, `Head` und `Jobs`. Jeder Job liefert eine positive numerische `Id` und `Tasks`. Pro Aufgabe werden `Node`, `Identity`, `ExitCode`, `Input` und `Result` ausgegeben. Beim gezielten Test bleiben die letzten beiden Werte leer. Job und Aufgabe müssen `Finished` erreicht haben, der Exitcode muss 0 sein. Die ausgegebene Prozessidentität und das vom Scheduler gemeldete Ausführungskonto müssen zum Profil passen. Die Rechenjobs prüfen jede Eingabe genau einmal. Doppelte Job-IDs sind innerhalb eines Aufrufs unzulässig. Für eine vollständige Abnahme auch über alle Schritte hinweg auf neue IDs achten.

Der [Paketplan](../Management/Orders.ps1) sieht je einmal `Job`, `Automatic`, `Multi` und `Sweep` vor. Bei zwei Computes sind das fünf Jobs mit 43 Ausführungen pro Abnahme. Eine Installation mit anschließendem Zertifikatswechsel ergibt zehn Jobs und 86 Ausführungen. Bei acht Computes ergeben sich je Abnahme elf Jobs und 49 Ausführungen. Die gezielten Tests decken jeden Knoten ab. Die beiden größeren Rechenjobs fordern jeweils zwei Knoten an. Sie belegen keine gleichzeitige Auslastung aller acht Maschinen.

Im [Labor mit einem gemeinsamen Paket](https://github.com/slawak/hpc-azure/blob/2717840293c8cf4de9f604dc09ad84215ee70a24/docs/experiment-logs/20261221-08/jobs.csv) gab es eine zusätzliche Runde gezielter Jobs pro Generation. Das erklärt den Unterschied von zwei Jobs und zwei Tasks pro Abnahme. CI prüft die veröffentlichten Ergebnisse mit den Funktionen zur Auswertung der Tasks und Jobbelege aus diesen Paketquellen. Die anonymisierte Identitätsangabe kann das echte Domänenkonto nicht bestätigen.

## Belege auf dem Controller prüfen

Für den Abschluss braucht der Controller den erfolgreichen [Gerätestatus aus Configuration Manager](Provider.md) und den zum freigegebenen Schritt passenden [fachlichen Beleg](../ConfigMgr/Receipt.ps1). Ein JSON-Dokument allein ist kein Herkunftsnachweis. Die Freigabe mit den Belegen nur für die berechtigten Geräte und den Controller zugänglich machen. Beim Auswerten den freigegebenen Plan und die vom Provider gelesenen IDs zum Vergleich verwenden.

| Prüfbereich | Akzeptierter Befund |
|---|---|
| Zuordnung | Exakte Schritt-ID, Aktion, Ziel, Paketrevision, Generation, Fingerabdruck, SHA-256 des Zertifikats sowie Tasksequenz- und Bereitstellungs-ID. |
| Rückgabecode und Neustart | Rückgabecode 0. Nur bei `Setup` ist auch 3010 zulässig. Sowohl `Setup` als auch `Switch` verlangen eine spätere Bootzeit. Für alle übrigen Aktionen müssen beide Bootzeiten gleich sein. |
| Ausführung | Nur `Stage`, `Test` und `SqlMachine` melden Maschinenkontext. Die ersten beiden Aktionen liefern keine HPC-Version. Für alle anderen ist `6.3.8364.0` erforderlich. Nur `SqlMachine` muss sieben geprüfte Datenbanken melden. |
| Jobs | Erneute Prüfung der Jobanzahl, Identitäten, Zielabdeckung, Exitcodes und der vollständigen Rechenergebnisse. Jede ID darf im geprüften Bestand nur einmal vorkommen. Andere Aktionen müssen ein leeres Job-Array liefern. |

`Assert-HpcReceipt` gibt bei Erfolg nichts aus und wirft bei Abweichungen eine Ausnahme. Die Funktion trägt neue Job-IDs erst nach Prüfung des gesamten Belegs in die übergebene Hashtable ein. Für alle Schritte dieselbe Tabelle verwenden. Beim Wiederaufnehmen den Bestand aus den schon akzeptierten Belegen rekonstruieren. Ein einzelner isolierter Aufruf mit leerer Tabelle erkennt keine Wiederverwendung einer ID aus einem anderen Schritt.

Die [Tests der Belegprüfung](../tests/Receipt.Tests.ps1) decken alle Aktionen für zwei und acht Computes sowie ungültige Zuordnungen, Neustarts und Aufgabenergebnisse ab. Die [Cluster-Tests](../tests/Cluster.Tests.ps1) übergeben die mit simulierten HPC-Cmdlets erzeugten Jobdaten über JSON direkt an die Belegprüfung.

## Diagnose am Head

Die folgenden Abfragen ändern keine HPC-Einstellungen. Sie setzen die erhöhte Sitzung des Setup-Kontos, die lokal installierten HPC-Binärdateien und den Namen des Heads aus dem geprüften Profil voraus.

```powershell
$ErrorActionPreference = 'Stop'
$root = [Environment]::GetEnvironmentVariable('CCP_HOME','Machine')
Import-Module (Join-Path $root 'Bin\ccppsh.dll')
$head = $env:COMPUTERNAME

Get-Service HpcManagement,HpcScheduler
Get-HpcNetworkTopology -Scheduler $head
Get-HpcNode -Scheduler $head |
    Select-Object NetBiosName,NodeRole,NodeState,HealthState,Template,
        DomainName,FullyQualifiedDnsName,ManagementIpAddress
Get-HpcClusterProperty -Scheduler $head -Parameter -Name DisableCredentialReuse
Get-HpcMember -Scheduler $head | Select-Object Name,Role
```

Für einen konkreten Testjob die ID aus dem Beleg eingeben. Die Ausgabe enthält Kontonamen und interne Hostnamen. Sie gehört ausschließlich ins zugriffsgeschützte Betriebsprotokoll.

```powershell
$id = [int](Read-Host 'HPC-Testjob-ID')
if ($id -le 0) { throw 'Positive Job-ID erforderlich' }
Get-HpcJob -Scheduler $head -Id $id | Select-Object Id,State,RunAsUser
Get-HpcTask -Scheduler $head -JobId $id |
    Select-Object State,AllocatedNodes,ExitCode,Output
```

## Testgrenzen und Quellen

Im Quellverzeichnis `sccm` startet `pwsh -NoLogo -NoProfile -File ./tests/Cluster.Tests.ps1` die [lokalen Tests](../tests/Cluster.Tests.ps1). Die Tests simulieren HPC, Dienste, DNS und Netzwerkkarten. Sie prüfen beide Randgrößen, Identitäten, unzulässige Vorlagen, konkurrierende Registrierung, wiederholte Zustandswechsel, fehlerhafte Ausgaben, ungültige IDs und den Abbruch eines Testjobs. Sie belegen keine reale Anmeldung, Geräteverwaltung, Dienstverfügbarkeit oder Jobausführung. Diese Nachweise erfordern den separaten Windows-Versuch mit dem freigegebenen Paket.

Die fachliche Grundlage bilden die [ursprünglichen HPC-Aufrufe](https://github.com/slawak/hpc-azure/blob/4a2803e5d56b68637cb98c2aa9d1be0e1fcc36d8/src/guest/Cluster.ps1) und der [Referenzplan für die Abnahme](https://github.com/slawak/hpc-azure/blob/4a2803e5d56b68637cb98c2aa9d1be0e1fcc36d8/mcm/Hpc.md). Die neue Paketimplementierung bezieht Namen und Adressen aus dem freigegebenen Profil. Für die Ausführung benötigt sie keine Dateien aus den Referenzverzeichnissen.
