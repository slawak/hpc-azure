# Lauf 10 · Abnahme der verteilten HPC-Pakete

Der spätere Laborlauf soll genau die aus diesem Verzeichnis gebauten Releases über eine reale Microsoft-Configuration-Manager-Site (MCM) verwenden. Der Nachweis muss das veröffentlichte Paket, die heruntergeladenen Dateien, den MCM-Status und den tatsächlich erreichten Zustand der Rechner verbinden. Diese Anleitung ist ein Prüfplan. Die Ergebnisse der lokalen Simulation stehen getrennt am Ende.

Der [gemeinsame Lauf 10A bis 10E](../../run10/README.md) umfasst die 13 Pläne für einen Head und zwei Computes, alle vier Clientprüfungen und die abschließenden Fehlerfälle. Diese Datei beschreibt die Sollzustände. Für den autonomen Start müssen die Vorbedingungen der Standortanbindung erfüllt sein. Das eigenständige SCCM-Archiv enthält die Paketquellen. Für den Azure-Controller das vollständige Quellarchiv verwenden.

### Vergleich mit dem abgeschlossenen MCM-Versuch

Die [Laborreferenz](https://github.com/slawak/hpc-azure/blob/2717840293c8cf4de9f604dc09ad84215ee70a24/docs/experiment-logs/20261221-08/README.md) bestätigt die Installation und den Wechsel **CA zu CA** mit einem Head und zwei Computes. Die 39 Schritte und 64 abgenommenen Gerätezuweisungen beziehen sich auf das damalige gemeinsame Paket. Bei zwei Runden gezielter Jobs je Generation ergaben sich insgesamt 14 Jobs und 90 Tasks. Hier gelten die eigenen Summen aus Abschnitt 4. In diesem Versuch startet der Cluster mit einem selbstsignierten A. Die eigenständige Labor-CA auf CA01 stellt vier verschiedene Zertifikate B bis E aus. Die Umstellung von B auf C prüft den Wechsel zwischen zwei von derselben Stelle signierten Zertifikaten.

**Abnahmekriterium für die Automatisierung.** Freigaben erfolgen vor dem Start. Während des Laufs prüft der Controller die Übergänge ohne Bedienereingriff. Ein manueller Zeitplanstart, eine zweite Zuweisung für `Verify`, ein Austausch von Paketdateien, eine Journaländerung oder ein nachträglich reparierter Datenbankbestand entwerten die Abnahme. Betroffenen Stand sichern und Fehlerproben separat durchführen. Die Laufzeitreserve muss Site, Aufträge, Prüfungen und Abbau abdecken. Im Vergleichsversuch waren einschließlich Aufbau und Fehlerbehebung rund 11½ Stunden nötig. Die Gültigkeit jedes Paketplans separat bemessen.

## 1. Vor dem Wartungsfenster

1. Einen festen Git-Commit wählen und ihn mit den Prüfsummen der freigegebenen Quelldateien protokollieren. Nur den Inhalt von `sccm/` auf die Buildstation übernehmen. Laborwerkzeuge dürfen Infrastruktur vorbereiten und Beobachtungen einsammeln. **MCM übernimmt Installation, Deinstallation und Updates.** Betriebsbefehle für Schlüsselverteilung, Rotation, Rückwechsel, Stilllegung und Jobs laufen über die lokal installierten Werkzeuge. Der zusätzliche Client erhält eine eigene Tasksequenz. Seine Testjobs werden unter einem normalen Benutzerkonto eingereicht.
2. Mit einem frischen Head und zwei Computes beginnen. Die [Voraussetzungen aus Setup](Betrieb-Setup.md) durch die zuständigen Betreiber bestätigen lassen. Die Vorlagen [Cluster.json](../examples/Cluster.json) und [Site.json](../examples/Site.json) außerhalb des Quellbaums mit den tatsächlichen Namen, Adressen, Maschinenzertifikatspins, Signaturpins, Aussteller- und Root-Pins und MCM-IDs befüllen.
3. AD, DNS, GPO, Zeit, Firewall, feste SQL-Instanz mit sieben leeren Datenbanken, Zugriffe beider SQL-Identitäten sowie Sperrlisten und Ketten prüfen. Von beiden Computes muss der SQL-Port unerreichbar sein. Vom Head die Verbindung kontrollieren. Die [isolierte Labor-CA](../../run10/PrepareStation.md) akzeptiert nur die festgelegten sechs SANs, die beiden TLS-Zwecke und das freigegebene Schlüsselprofil.
4. Eine isolierte Verwaltungsstation und ein festes Journalverzeichnis vorsehen. Nach [Transport](Transport.md) die Identitäten und die verschlüsselte Freigabe mit individuellen Geräte-ACLs einrichten. Die geräteübergreifenden Lese- und Schreibverbote mit Testdateien nachweisen. Den Auftragssignierer nicht als Codesignierer oder Empfänger verwenden.
5. [Alle Offline-Tests](../tests/Run.ps1) aus der Einzelkopie ausführen. Das [Originalmedium](https://www.microsoft.com/en-us/download/details.aspx?id=108895) zusätzlich nach Abschnitt 9 des Setup-Handbuchs überprüfen. Build mit der produktionsnahen Signaturkette in einem neuen Verzeichnis erzeugen und die Freigabe von `Release.json` unabhängig bestätigen.
6. Das unveränderte Build-Ergebnis auf die genehmigte, schreibgeschützte UNC-Quelle übernehmen. [Publish-HpcRelease](../ConfigMgr/Publish.ps1) ausführen. MCM-IDs, Deployment der Verwaltungswerkzeuge, DP-Status, Quellversionen und Inhalt von OPS01 prüfen. Abschnitt 3 und 4 im [Management-Handbuch](Betrieb-Management.md) beschreiben den Ablauf.
7. Keine selbst angelegten Alternativ-Tasksequenzen, manuelle Registry-Änderungen, unsignierte Ausweichpfade oder Direktaufrufe der Installer zulassen. Jede Korrektur mit Ausgangsstand und Eingriff dokumentieren. Geänderte Skripte und Pakete separat versionieren und signieren. Alle betroffenen Schritte einschließlich ihrer Abhängigkeiten erneut abnehmen.

## 2. Teststrecke

Jede Tabellenzeile ist **ein eigener, zeitlich begrenzter Plan**. Zuerst die in Spalte Ziel angegebene Generation vorbereiten oder den öffentlichen Datensatz aus einer bereits akzeptierten Aktion verwenden. Dann die Aufträge erzeugen, die Prüfsumme über den Freigabeweg übernehmen und den Installationsplan über [Invoke-HpcRollout](../ConfigMgr/Rollout.ps1) abarbeiten. Die Pläne 02 bis 13 verwenden ausschließlich `Invoke-HpcOperations` ohne Site und Paket-IDs. Die Beispiele stehen in [Management, Abschnitte 5 bis 7](Betrieb-Management.md). Nicht sämtliche Pläne im Voraus erzeugen. Ihre Gültigkeit läuft ab Ausgabe.

| Nr. | Modus | Ziel | Previous | Nachweis |
|---|---|---|---|---|
| 01 | Install | A | leer | Selbstsigniertes Clusterzertifikat, neue lokale Werkzeuge, drei Installationen und Neustarts bei 1+2, Jobabnahme |
| 02 | Stage | B | leer | Erste Ausstellung durch die Labor-CA (`LabCA`), aktives A bleibt unverändert |
| 03 | Rotate | B | A | Wechsel zur CA, alle Computes zuerst, danach Head, SQL und Jobs |
| 04 | Rollback | A | B | Rückkehr zum **gleichen** noch gültigen A ohne Neuimport |
| 05 | Rotate | B | A | Erneuter Wechsel zum bereits bereitgestellten B |
| 06 | Stage | C | leer | Laborinternes PFX mit privatem Schlüssel und geprüftem SHA-256-Blattwert (`LabPfx`) |
| 07 | Rotate | C | B | Importiertes Laborzertifikat auf allen Knoten aktiv |
| 08 | Validate | C | leer | Dienste, SQL aus beiden Kontexten, Bindungen und alle Jobtypen ohne Wechsel |

**Erweiterte Prüfung** mit unverändertem Release, denselben Rechnern und anschließend fünf weiteren Plänen.

| Nr. | Modus | Ziel | Previous | Nachweis |
|---|---|---|---|---|
| 09 | Stage | D | leer | Auf OPS01 erzeugter PKCS#10-Antrag und separat freigegebene Antwort von CA01 über `Complete-HpcCertificateRequest` (`LabCSR`) |
| 10 | Rotate | D | C | Wechsel auf das zum Antrag passende Zertifikat |
| 11 | Stage | E | leer | OPS01 hat das Blatt der Labor-CA mit dem zugehörigen Schlüssel auf jedem Knoten vorinstalliert. `ExistingStore` überträgt keinen privaten Schlüssel. |
| 12 | Rotate | E | D | Wechsel auf vorinstallierte Identität und Nachweis der Schlüsselberechtigungen |
| 13 | Retire | E | A | Nach Vorabfreigabe und erfolgreicher E-Prüfung mit `-ApproveRetire` das ursprünglich selbst erzeugte A entfernen. E bleibt aktiv. B, C und D müssen unberührt sein. |

A bis E sind Kurzbezeichnungen für fünf verschiedene Generations-IDs, Zertifikate und Schlüssel. Zu jeder Generation die ID, den SHA-256-Wert des Blatts und den Windows-Thumbprint außerhalb des Journals festhalten. Die Trust-Option für B bis E lautet `CA`. Für alle vier Blätter müssen Aussteller und Wurzel der einzigen Labor-CA entsprechen. Unternehmens-CA und externe CA sind von der Abnahme ausgeschlossen.

### Prüfpunkte für Installation und Zertifikatswechsel

- Der Controller prüft jeden Schritt einzeln mit `-Through`. Nach Schritt 3 bei 1+2 sind die drei Stage-Aufträge abgeschlossen. Auf jedem Rechner Operations-Revision, Maschinenspeicher und ACL prüfen. Es darf noch keine vom Paket gestartete HPC-Installation geben. Den nächsten Schritt mit demselben Journal bestätigen.
- Nach dem Head-Setup den Bootnachweis, die drei Dateien der Rolle und die Zuordnung aller sieben Datenbanken kontrollieren. Der Installer erhält den FQDN mit festem Port ohne den Präfix `tcp:`. Bei geändertem Schema oder abweichendem Dienstkonto anhalten.
- Die eigenständige Prüfung als Computerkonto am Head muss sieben Datenbanken und eine aktive HPC-Dienstverbindung bestätigen. Das Setup-Konto allein genügt nicht.
- Vor der ersten Rotation sicherstellen, dass der neue Operations-Auftrag bei leerem Clientcache mit der installierten Kopie funktioniert. Dafür nur die unterstützte Cacheverwaltung an einer unbenutzten Paketversion verwenden. Die installierte Kopie unter Programme und alle Zustandsbelege bleiben erhalten. Die Rotation darf keine erneute Verteilung des HPC-ZIP anfordern.
- Während des Wechsels eine unterstützte Wartungssperre für Nutzeraufträge vorsehen. Die Zustände der Computes während Drain, der Reihenfolge der Neustarts und Resume protokollieren. Prüfen, dass ein einzelner noch nicht bestätigter Knoten den nächsten Wechsel verhindert.
- Für Plan 04 [Operations, Abschnitt 6.2](Betrieb-Operations.md#62-rückwechsel-von-b-nach-a) verwenden. Die automatisch geprüften Belege vor `Drain` und vor `Resume` dokumentieren. Bei 1+2 müssen zuerst 6, danach 14, am Ende 19 Schritte bestätigt sein. Bei 1+8 sind es 18, 38 und 43. Zwischen den Haltepunkten immer denselben Rollback-Plan mit demselben Journal fortsetzen.
- Vor Plan 05 die aktive Generation, die Bindungen auf dem Head und allen Computes und die Jobbelege aus Plan 04 mit Plan 01 vergleichen. Generations-ID und Zertifikatswerte müssen dem ursprünglichen A entsprechen. Die Testjobs müssen neu ausgeführt worden sein. Das noch vorhandene B für den erneuten Wechsel aufbewahren.
- Nach jeder vollständigen Annahme mit Jobs die tatsächlichen Knoten und Identitäten im Scheduler vergleichen. Je ein gezielter Auftrag pro Compute, ein automatisch zugeordneter Job, acht parallele Aufgaben und ein Parameterlauf mit 32 Aufgaben müssen belegt sein.

### Eigenständige Abnahme des Clientpakets

Diese zusätzliche Teststrecke prüft die [Client Utilities](Betrieb-Client.md) auf CL01. Sie setzt einen frischen Domänenrechner mit MCM-Client, eigener Sammlung und zwei normalen Testkonten voraus. Die Profile [Client](../examples/Client.json) und [Site-Client](../examples/Site-Client.json) anpassen. Für B, C, D und E CA-Zertifikate mit vertrauenswürdigen Wurzeln und passenden Head-Namen vorsehen. Vor der Installation alle öffentlichen Ketten einschließlich Sperrprüfung bereitstellen.

1. **Nach Plan 05** B auf allen Knoten bestätigen. Den separaten Client-Build aus demselben Commit signieren und mit `Publish-HpcClient` bereitstellen. Auf CL01 nur die Client Utilities zulassen. Sequenz-ID, Zuweisung, Installercode, Bootzeiten, `accepted.json` und Site-Erfolg gemeinsam abgleichen. Eine zweite Bereitstellung zur Verifikation ist unzulässig.
2. **Vor Plan 06** die vom Head präsentierte Kette für B, die Sperrprüfung, SQL-Isolation, Konten und Netzwerkereignisse belegen. Als berechtigter Benutzer jeden Compute gezielt anfordern, danach Automatic, Multi und Sweep ausführen. Die Ergebnisse unabhängig am Head lesen. Mit dem zweiten Konto eine eindeutige Berechtigungsverweigerung und das Fehlen eines Jobs unter allen Besitzern und Zuständen belegen. Bei unklarem Fehler anhalten.
3. **Nach Plan 07** die C-Bindung und den neuen TLS-Partner prüfen. Ohne Client-Neuinstallation die vollständige positive und negative Serie mit neuen Kennungen wiederholen. Die Freigabe für C erfordert beide Prüfungen. Nach Plan 10 für D und nach Plan 12 für E dieselbe vollständige Serie prüfen.
4. **Eigene Auswertung** je Generation fünf Jobs mit 43 Tasks bei 1+2 oder elf mit 49 bei 1+8 vorlegen. Für B bis E ergibt das bei 1+2 insgesamt 20 Jobs mit 172 Tasks und zusammen mit dem Cluster 65 Jobs mit 559 Tasks. Der Negativtest darf keinen Job hinterlassen. Die Clientdaten getrennt von den Serverjournalen archivieren. [Confirm-Run10.ps1](../tests/Confirm-Run10.ps1) bewertet nur die Clusterpläne. Ein grünes Ergebnis dort lässt die Clientfreigabe offen.

Im Hauptlabor auf gesicherten Ständen oder vor dem Lauf im Offline-Test die Pfade für 0 und 3010, Ausfall vor `Verify`, falsches Ziel, verändertes Medium, fehlendes CA-Vertrauen, erreichbares SQL und eine mehrdeutige Scheduler-Antwort prüfen. Simulierte und real beobachtete Rückgabecodes getrennt ausweisen. Keine Produktivmarker verändern, um Neustarts oder Wiederholungen zu erzwingen.

### 10E · Paketupdate, Deinstallation und Wiederherstellung

Erst nach unabhängiger Sicherung von 10D und erfolgreichem Plan 13 beginnen. In 10A hat OPS01 zwei signierte Revisionen der vier Pakete mit demselben Originalmedium 6.3.8364.0 erzeugt. Die [zweite Revision](../Build.ps1) ergänzt die signierten Prüf- und Deinstallationsskripte, den Hash der Vorgängerrevision, die Laufbindung, die Frist und den Fingerabdruck von E. Die Authenticode-Signatur von `ReleaseApproval.ps1` bestätigt den SHA-256-Wert der jeweiligen `Release.json` und damit die vier Paketmanifeste über die beiden Veröffentlichungen. Diese Datei wird nur gelesen. Die beiden Revisionen bleiben in getrennten, schreibgeschützten Verzeichnissen.

Der [Stationsablauf](../ConfigMgr/Lifecycle.ps1) fordert pro Aufruf höchstens eine neue MCM-Zuweisung an. Nach einem verlorenen Ergebnis prüft er die bereits gespeicherte Zuweisung. Jede der vier Aktionen erfordert acht erfolgreiche Zuweisungen. Management betrifft OPS01, Operations und Setup jeweils HN01, CN01 und CN02 und Client ausschließlich CL01.

| Aktion | Durchführung und Abnahmekriterium |
|---|---|
| `Update` | [Set-CMPackage](https://learn.microsoft.com/powershell/module/configurationmanager/set-cmpackage) aktualisiert die freigegebene Quelle der vier ursprünglichen Paket-IDs. [Update-CMDistributionPoint](https://learn.microsoft.com/powershell/module/configurationmanager/update-cmdistributionpoint) muss pro Paket eine höhere, übereinstimmende Quellversion am Verteilungspunkt liefern. Die Werkzeuge wechseln auf Revision 2. Die Server- und Clientpakete installieren die signierte Validierungslogik. Konfiguration, aktive Bindung E, Binärstände, Client-Isolation und zwei gezielte Rechenjobs prüfen. Danach Datenbanken und Konfigurationen vor dem Eingriff erneut sichern. |
| `Uninstall` | Erst per signiertem Betriebsauftrag die Computes leeren. MCM entfernt Client, Setup auf den Computes und dem Head, anschließend Operations und Management. Die [Deinstallation](../Lifecycle.ps1) liest die Produkt- und Paketkennungen ausschließlich aus dem geprüften Vollmedium. Nur zugeordnete MSI-Produkte entfernen, bei abweichender Paketkennung anhalten. Nach vier MCM-Neustarts prüfen, dass Produkte, Dienste und wesentliche Binärdateien entfernt sind. Werkzeugverzeichnisse und die Operations-Aufgabe separat prüfen. Die Freigaben, der Zertifikatsbestand, SQL und die geschützten Belege bleiben für die Wiederherstellung erhalten. |
| `Restore` | Geprüfte Datenbanken vor dem Setup wiederherstellen. MCM installiert Management, Operations, Head, Computes und Client aus Revision 2. Der Head verlangt einen eigenen verschlüsselten Wiederherstellungsauftrag, den Deinstallationsbeleg, das vorhandene E und alle sieben befüllten Datenbanken. [Setup mit `-KeepData`](https://learn.microsoft.com/powershell/high-performance-computing/reinstall-microsoft-hpc-pack-preserving-the-data-in-the-hpc-databases?view=hpc19-ps) erhält die Daten auf demselben Head. Bei Problemen kein automatischer Wechsel auf eine leere Installation. Die separat signierten Kommandos konfigurieren und aktivieren den Cluster. |
| `VerifyRestore` | Die Geräte prüfen Revision 2 und die tatsächliche Installation erneut. Zwei neue Jobs prüfen beide Computes. Vor weiteren Fehlerproben gleicht der Betreiberprozess den Zustand mit der gesicherten Konfiguration ab. |

Die 32 zusätzlichen Zuweisungen, vier gezielten Jobs, sieben festen Neustarts und gegebenenfalls ein weiterer Client-Neustart nach Code 3010 gehören zu 10E. Sie werden getrennt von den Zahlen für 10A bis 10D erfasst. Der Export enthält für jede Aktion die Geräte-, Sequenz-, Deployment- und Paketkennungen, Quellversionen, Revisions- und Auftragsbelege sowie die Job-IDs. Die [Offline-Prüfung](../ConfigMgr/LifecycleEvidence.ps1) rekonstruiert den Journalhash. Diese privaten Kennungen vor Veröffentlichung entfernen. [Die lokale Simulation](../tests/Lifecycle.Tests.ps1) prüft Ablauf und Wiederanlauf. Sie ersetzt die echte Deinstallation und Wiederherstellung unter Windows nicht.

## 3. Abbruchproben

Die zwölf [Fehlerproben](../../run10/Schedule.ps1) laufen im wiederherstellbaren Hauptlabor. Weitere Negativfälle dieser Tabelle ergänzen die Offline-Tests. Kein Zugriff auf produktive Konten oder Schlüssel. Die Tabelle beschreibt erwartetes Verhalten und keinen bereits erbrachten Windows-Nachweis.

| Probe | Erwartete Entscheidung |
|---|---|
| Fremdes Gerät zusätzlich in der Zielsammlung oder geänderte ResourceID | Keine Zuweisung an diese Sammlung |
| Zusätzliche Datei, falsche Manifestrevision, anderes ZIP oder falsche DP-Version | Keine Veröffentlichung beziehungsweise keine Ausführung |
| Falsche Empfängerkennung, manipulierte CMS-Daten, abgelaufener Auftrag | Kein Import und keine Änderung der Bindung |
| Unpassender SAN, falsches PFX-Kennwort, fehlender Schlüssel, fremde CA, widerrufenes Blatt | Ablehnung bei Import oder Prüfung. Keine Freigabe des Wechsels. |
| Falscher SQL-Login, zu hohe Rechte oder befüllter Katalog | Abbruch vor dem ersten Installerstart. SQL-Zustand eigenständig prüfen. |
| Richtlinie des Pakets trifft nach der Tasksequenz ein | Reihenfolge mit Clientlogs belegen. `WaitingRetry` muss ohne manuellen Zeitplanstart unter derselben Zuweisung enden. Bei `InProgress` keine Benachrichtigung durch die Steuerung. |
| `CcmExec` startet verzögert, aber innerhalb von fünf Minuten | Nach Neustart im selben `Verify` weiterlaufen. Je ein Installerstart und Bootwechsel, identische Sequenz und Zuweisung. |
| `CcmExec` bleibt aus oder der Domänenkanal kommt nicht zurück | `CcmExecTimeout` bzw. `DomainChannelTimeout` protokolliert. Keine Wiederholung von Setup und kein separater Verifikationsauftrag. |
| Bereits abgenommene Bereitstellung verliert ihren Erfolgsstatus oder die DP-Version wechselt | Wiederanlauf sperrt die nächste Zuweisung. Keine erneute Benachrichtigung für eine bereits bestätigte Aktion. |
| Betreiberprozess nach Zuweisung beenden | Mit demselben Journal fortsetzen, genau eine Zuweisung für diesen Schritt |
| Gerät meldet Erfolg, Beleg fehlt oder ist falsch | Keine Freigabe des Folgeschritts |
| Kein neuer Bootzeitpunkt oder eine andere Bereitstellung bei Verify | Kein gültiger Neustartbeleg. Keine automatische Neuinstallation. |
| Privater Schlüssel auf einem Compute fehlt | Vor Drain spätestens in Test stoppen. Die aktuelle Generation bleibt aktiv. |
| Vorinstalliertes E als zu entfernender Vorgänger | Retire verweigert bereits die Planerzeugung |
| Falsche oder wiederverwendete Job-ID, geändertes Rechenergebnis | Freigabe oder unabhängige Gesamtauswertung scheitert |

Nach einem Teilwechsel die Gegenrichtung nicht blind auf alle Rechner anwenden. Das [Operations-Handbuch](Betrieb-Operations.md) behandelt die Grenzen der Wiederaufnahme. Fehlgeschlagene Sequenzen, Zuweisungen und Belege bis zur Diagnose sichern.

## 4. Abnahme außerhalb der Site prüfen

Für jede Zeile Planpfad und den **damals unabhängig bestätigten** SHA-256-Wert in einer separaten Freigabeliste erfassen. Die Spalten einer CSV-Datei heißen `PlanPath` und `PlanSha256`. Die Werte der zweiten Spalte bestehen aus 64 hexadezimalen Kleinbuchstaben beziehungsweise Ziffern. In der ersten Spalte stehen die absoluten lokalen Pfade zu den archivierten Plänen. Reihenfolge wie in Abschnitt 2. Journal und Freigabe separat vor Änderungen schützen.

Auf einem Prüfplatz die genehmigten Profildaten und Release-Datei, die acht oder dreizehn Pläne und die vollständigen Unterverzeichnisse aus `D:\HpcState` lokal unterbringen. Es werden keine Kennwörter, PFX-Dateien, privaten Schlüssel oder CMS-Aufträge benötigt. Das folgende Beispiel läuft mit PowerShell 7.4 oder neuer aus dem eigenständigen Verzeichnis.

```powershell
$ErrorActionPreference = 'Stop'
$freigaben = @(Import-Csv -LiteralPath 'D:\Abnahme\Freigaben.csv')
$pruefung = @{
    ClusterPath = 'D:\Abnahme\Cluster.json'
    ReleasePath = 'D:\Abnahme\Release.json'
    JournalRoot = 'D:\Abnahme\HpcState'
    PlanPaths   = [string[]]$freigaben.PlanPath
    PlanSha256  = [string[]]$freigaben.PlanSha256
}
# Bei genau 13 genehmigten Plaenen zusaetzlich die Erweiterung aktivieren.
if ($freigaben.Count -eq 13) { $pruefung.Extended = $true }
$bericht = .\tests\Confirm-Run10.ps1 @pruefung
$bericht | Select-Object Profile,Nodes,Plans,Receipts,Reboots,SqlChecks,Jobs,Tasks
$bericht.Evidence | Format-Table Mode,Target,Receipts,Jobs,Tasks
```

[Confirm-Run10.ps1](../tests/Confirm-Run10.ps1) rekonstruiert jeden Plan und verknüpft Auftrag, Bereitstellung, Abschluss, aktive Generation, Zeitfenster und Jobresultate. Es liest das archivierte Journal. Die Prüfung stellt **keine Live-Verbindung zur Site** her. Sie ersetzt daher weder den unabhängigen MCM-Statusauszug noch die Kontrolle von Rechten, Sperrprüfung, SQL und Netz. Die Prüfsumme im selben Archiv schützt nicht gegen einen vollständigen Austausch aller Dateien samt Prüfsumme.

| Profil | Pläne | Gerätebelege | Neustarts | SQL-Maschinenproben | Jobs | Tasks |
|---|---:|---:|---:|---:|---:|---:|
| 1+2 Standard | 8 | 106 | 15 | 6 | 30 | 258 |
| 1+2 erweitert | 13 | 164 | 21 | 9 | 45 | 387 |
| 1+8 Standard | 8 | 238 | 45 | 6 | 66 | 294 |
| 1+8 erweitert | 13 | 374 | 63 | 9 | 99 | 441 |

Im erweiterten Lauf 1+2 stehen sechs MCM-Zuweisungen (Operations-Installation und Setup) und 161 direkte Kommandos für 164 Belege. Die drei Stage-Schritte bei der Erstinstallation haben sowohl eine Werkzeugzuweisung als auch einen direkten Befehl. Die Erstverteilung auf OPS01 und CL01 zählt separat. Alle Werte sind kumuliert. Für acht Computes einen **neuen Lauf** mit [Cluster-8.json](../examples/Cluster-8.json), [Site-8.json](../examples/Site-8.json), eigenem Release und Zertifikaten für alle 18 DNS-Namen aufsetzen.

## 5. Nachweisgrenze

[Rollout.Tests.ps1](../tests/Rollout.Tests.ps1) simuliert beide Strecken mit den echten Plan-, Journal- und Quittungsfunktionen für zwei Computes. [Run10.Tests.ps1](../tests/Run10.Tests.ps1) überprüft zusätzlich synthetische Archive für acht Computes und manipulierte Eingaben. [Orders.Tests.ps1](../tests/Orders.Tests.ps1) testet getrennt echte signierte und verschlüsselte Aufträge mit kurzlebigen Zertifikaten. Diese Tests bestätigen das Verhalten der Software unter den beschriebenen Bedingungen.

Der reale Lauf ist erst freigabefähig, wenn Site- und Gerätezustand, UTC-Zeitfenster, freigegebene Hashwerte, Rollen, Netzisolation, Zertifikatsprüfung, SQL-Verbindungen und echte Jobbelege zusammenpassen. Für den Abschluss eine bereinigte Ergebnisübersicht mit Abweichungen und einer Entscheidung je Probe archivieren. Erst anschließend die kurzlebigen Aufträge und freigegebenen Testobjekte im geregelten Verfahren entfernen. Die Rückfallfrist und die Zuständigkeit für vorinstallierte Schlüssel bleiben bestehen.
