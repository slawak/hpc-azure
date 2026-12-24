# Prüfbericht für Lauf 08

[Zum Ablauf](README.md) · [Referenzstand 07B](https://github.com/slawak/hpc-azure/tree/c7855baff1f7520eedcc756150d1f3a45716c516) · [CI für diesen Branch](https://github.com/slawak/hpc-azure/actions/workflows/validate.yml?query=branch%3Acodex%2Flocal-lab-run-08-mcm)

**Installation und Rotation sind im Labor nachgewiesen.** Auf der Site H08 schloss der Betreiber am 21. Dezember 2026 alle 39 Schritte einschließlich der zweiten Jobprüfung ab. Der Export folgte danach. Die 64 bestätigten Gerätezuweisungen zählen die abgenommenen Ergebnisse. Fehlgeschlagene oder ersetzte Zuweisungen sind im [Versuchsprotokoll](../docs/experiment-logs/20261221-08/README.md) gesondert dokumentiert.

| Messwert | CA-Zertifikat v1 | CA-Zertifikat v2 |
|---|---:|---:|
| Jobs mit vollständigem Ergebnis | 7 | 7 |
| Tasks auf CN01 / CN02 | 27 / 18 | 25 / 20 |
| Tasks mit Exitcode 0 | 45 | 45 |
| Neustarts | 3 nach Setup | 3 nach Wechsel |

Die [Jobdaten](../docs/experiment-logs/20261221-08/jobs.csv) belegen pro Generation zwei Runden gezielter Jobs, eine automatische Zuteilung, acht parallele Tasks und einen Parameterlauf mit 32 Tasks. Die [Neustarts](../docs/experiment-logs/20261221-08/reboots.csv) zeigen den Wechsel zuerst auf CN01 und CN02 und zuletzt auf HN01. Die [Kontrollpunkte](../docs/experiment-logs/20261221-08/checkpoints.md) belegen anschließend die Zertifikatsbindungen, die SQL-Prüfungen einschließlich des Head-Computerkontos und die Wiederaufnahme des Betriebs.

Im vollständigen Checkout prüft `pwsh -NoProfile -File ./tests/Sccm.Run08.Tests.ps1` die öffentlichen Daten gegen die [Task- und Jobprüfungen der Pakete](../tests/Sccm.Run08.Tests.ps1). Der Test vergleicht auch die Neustartreihenfolge mit den Plänen für `Install` und `Rotate`. Die Identität im Export ist anonymisiert. Aus den veröffentlichten Daten allein lassen sich weder das Windows-Token noch der private MCM-Beleg oder eine neue Paketfreigabe ableiten.

### Welche Nachweise noch fehlen

Der Lauf erforderte Eingriffe. Die NSG wurde nach einer Policy-Ablehnung importiert, Paketrichtlinien kamen verspätet an, für SQL waren signierte Korrekturen und ein konsistenter Neuaufbau nötig. Die erste Prüfung des Heads lief vor dem Start von `CcmExec`. Eine separate Verifikation diente der Laborreparatur. Diese Eingriffe sind keine freigegebenen Schritte für den Regelbetrieb.

- Für die Wiederholung eine freigegebene Revision durchgängig einsetzen. Keine manuellen Zeitplanstarts, Journaländerungen oder separaten Verifikationsaufträge. Die [Kriterien für den Neuaufbau](../docs/experiment-logs/20261221-08/README.md#abnahmekriterien-für-lauf-09) getrennt prüfen.
- Der Betreiber entfernte die Infrastruktur manuell. Der Entzug der temporären SQL-Rechte wurde kontrolliert. Der Entzug des Azure-Zugangs und die automatische Löschung bleiben getrennte Prüfungen.
- Die [Zusammenfassung](../docs/experiment-logs/20261221-08/summary.json) weist weder Rückwechsel noch Stilllegung aus. Die [drei eigenständigen Pakete](../sccm/README.md) haben einen eigenen [Abnahmeplan](../sccm/docs/Run10.md). Die Prüfung der veröffentlichten Ergebnisdaten ersetzt keine Abnahme dieser Pakete.

## Abnahme des WSL-Agenten

[Der Ablauf mit hpc-mcm](agent/README.md) erweitert den Prüfstand um sieben Testsuiten. Die folgenden Ergebnisse stammen aus lokalen Prüfungen. Die rechte Spalte nennt die je Versuch erforderlichen Kontrollen. Die oben beschriebenen Messwerte beziehen sich auf den abgeschlossenen Versuch.

| Bereich | Offline geprüft | Im Labor nachweisen |
|---|---|---|
| [Sandbox](tests/McmSandbox.Tests.ps1) | Getrennte Verzeichnisse, 70 freigegebene Laufzeitdateien, Manipulation, verbotene Überschneidungen und Starter | Effektive Rechte von Codex unter WSL, Proxy und Provider-Mirror |
| [Zugang](tests/McmAccess.Tests.ps1) | Kurzlebiges Testzertifikat, simulierte Entra- und ARM-Antworten, Teilausfall beim Entzug | Anmeldung, Sperre von Steuergruppe und Zeitgeber, vollständige Entfernung der Rechte |
| [Rolle und Policy](tests/McmGuard.Tests.ps1) | 154 Prüfungen mit 98 Aliasen und 36 erlaubten Aktionen, Ablehnung abweichender Objekte und falscher Policy-Nachweise | Aliase und Richtlinie im Abonnement prüfen, Ablehnung genau dieser Zuweisung belegen, echte Provider-Anfragen und unabhängigen Abbau prüfen |
| [Terraform](tests/McmTerraform.Tests.ps1) | 38 geplante Neuanlagen, simulierte Azure-Rückgaben, abweichende VMs und Netze, Ablehnung von Ersatzoperationen | Plan, Apply, Verify und Destroy mit der eingeschränkten Identität auf leerer Gruppe |
| [Site](tests/McmSite.Tests.ps1) | Medienbindung, SQL-TLS, Clientfreigabe, Neustartjournal und lokaler SQL-Rechteentzug | Erhöhter RunAs-Kontext, Windows-Signaturketten, SQL-Modul, Site-Rollen, Geräteanmeldung und realer SQL-Entzug nach Ausfall |
| [Verteilung](tests/McmRollout.Tests.ps1) | Reihenfolge, Ablehnung fehlender Schritte, Zertifikatsprobe, gekürzte oder veränderte Berichte | Zuordnung tatsächlich abgeschlossener Tasksequenzen zu Belegen und Jobs |
| [Gesamtablauf](tests/McmWorkflow.Tests.ps1) | Vier ZIP-Rundläufe, synthetische Signaturblöcke, echte CMS-Verschlüsselung, verlorene ARM-Antwort, SQL-Abbruch und Wiederaufnahme bis zum Export | Freigegebene Installationsmedien und echte Authenticode-Signaturen, Laufzeit, Kosten und unveränderte Ergebnisse auf den sieben Servern |

Die Terraform-Profiltests liefen lokal mit den optionalen Loopback-Providern. Die [CI](../.github/workflows/validate.yml) prüft den Plan zusätzlich mit den in der Lockdatei gebundenen Providern und simulierten Ressourcen. Keines dieser Verfahren weist die Durchsetzung der Richtlinie in Azure nach.

## Übernahme aus Lauf 07

| Teil | Wiederverwendet | Änderung und Begründung |
|---|---|---|
| AD und Transport | [Azure.ps1](../src/Azure.ps1), [Workflow.ps1](../src/Workflow.ps1), [Forest.ps1](../src/guest/Forest.ps1) und [Member.ps1](../src/guest/Member.ps1) | Zusätzliche OU für CM01 und SQL01, eigenes Beitrittskonto und eigene Site-Administration. Nur die drei HPC-Mitglieder bekommen das Setupkonto als lokalen Administrator. |
| CA und Zertifikate | [Pki.ps1](../src/Pki.ps1), [Antragsregeln](../src/guest/RequestPolicy.ps1), [Vertrauen](../src/guest/Trust.ps1) und [Schlüssel](../src/guest/Certificates.ps1) | CA01 behält den Signierschlüssel. Die [MCM-Clients](guest/Cert.ps1) prüfen die Probe, importieren die neue Sperrliste und installieren die beiden Zertifikate. Die Übergabe erfolgt gerätegebunden außerhalb des Pakets. |
| SQL | [Katalogzuordnung und gespeicherte Verbindungen](../src/guest/Database.ps1) | Für die lokale Zielarchitektur nutzt [SQL01](guest/Sql.ps1) eine separate SQL-Server-Instanz mit Windows-Authentifizierung und das DBA-Skript aus dem Vollmedium. Das Maschinenkonto von HN01 ersetzt die verwaltete Azure-Identität. |
| Installation | [Setup.ps1](../src/guest/Setup.ps1) und [Main.ps1](../src/guest/Main.ps1) | Das [Paket](New-McmPackage.ps1) liefert das ZIP. Der Download ist im [Adapter](guest/Hpc.ps1) gesperrt. MCM steuert den Neustart und prüft danach mit einem eigenen Schritt den Bootzeitpunkt. |
| Cluster und Jobs | [Cluster.ps1](../src/guest/Cluster.ps1) | Der MCM-Client startet den [lokalen Worker](Invoke-Worker.ps1) unter dem Setupkonto. Jobs laufen unter einer getrennten Identität. Die [Auswertung](Results.md) korreliert Gerätemeldungen, Site-IDs und Jobdaten. |

Der [Abschluss von 07B](../docs/experiment-logs/20261220-07/B/events.csv) belegt sieben Jobs mit 45 Tasks je Zertifikatsgeneration. Die [Referenzprüfung](../docs/experiment-logs/20261220-07/verify.py) für beide 07-Läufe bestand. Der [Vergleichstest](tests/Evidence.Tests.ps1) prüft die Reihenfolge der HPC-Aktionen und vergleicht die 90 simulierten Aufgaben zeilenweise mit [07B](../docs/experiment-logs/20261220-07/B/jobs.csv). Zeitstempel und die freie Rechnerwahl des Schedulers dürfen abweichen. Im Standardplan werden sechs Neustarts erwartet, einschließlich der drei zusätzlichen, bewusst erzwungenen Neustarts nach dem Setup.

## Separate Offline-Prüfungen

| Bereich | Umfang und Ergebnis |
|---|---|
| [Terraform](infra/tests/profile.tftest.hcl) | Format, Providerbindung, Validierung und fünf erfolgreiche Tests mit simulierten Providern. Enthalten sind beide Bastion-Varianten und die Ablehnung von fremden, unmarkierten oder abgelaufenen Gruppen. |
| [Kontingente und Löschung](infra/tests/Lease.Tests.ps1) | Simulierte Kontingente beider VM-Familien und der Region, Budget, SKU-Einschränkungen, Zielgruppe, Timer, Rollen, Abweichungen sowie Abbau bestanden. |
| [PowerShell](tests/Run.ps1) | 16 isolierte Testgruppen bestanden unter Linux. Die [CI](../.github/workflows/validate.yml) führt sie auf Windows und Linux aus und prüft die Windows-Skripte zusätzlich mit dem PowerShell-5.1-Parser. |
| [Inhalt](tests/Package.Tests.ps1) | Lokaler Test mit dem echten 8364-ZIP. SHA-256, 372 Archiveinträge und sieben Komponenten in der Basissuite geprüft. Das Laborpaket ließ sich bauen und in der Vorschau lesen. Veränderte Skripte und Pläne sowie zusätzliche Dateien wurden abgewiesen. |
| [SQL](tests/Sql.Tests.ps1) | Hashes des DBA-Skripts und von vier SQL-Dateien stimmen mit dem Vollmedium überein. ScriptDom hat die vier Dateien und 38 unterschiedliche SQL-Batches mit der SQL-Server-2022-Grammatik akzeptiert. Rechte, Zielbindung und Fehlerfälle wurden simuliert. |
| [Zertifikate](tests/Cert.Tests.ps1) | Lokale Schlüssel, Anträge, ausgestellte Testzertifikate, CMS, Sperrlisten und Zuordnung der Belege geprüft. CA-Dienst und Windows-Speicher wurden für diesen Ablauf simuliert. |
| [Site](site/Site.Tests.ps1) und [Tasksequenzen](orchestration/Test-Orchestration.ps1) | Aufbau der Befehle, Gerätefilter, Firewall, Statuskorrelation, vier Haltepunkte, Wiederaufnahme und Ablehnung veränderter Belege geprüft. Der Standardplan erzeugte 64 simulierte Zuweisungen für 39 Schritte. |
| [Auswertung](orchestration/Export-McmResults.ps1) | Vier Varianten mit synthetischen Ergebnissen geprüft. Der Standard verlangt 14 Jobs mit 90 Tasks und 6 Neustarts. Mit Rückwechsel und Stilllegung sind es 20 Jobs mit 96 Tasks und 12 Neustarts. |
| Bestehender Pfad | [Basistests](../tests/Run.ps1), [Agententests](../agent/tests/Run.ps1) und Prüfung des bisherigen Provider-Moduls bestanden. Die gesonderten Linux-Läufe überspringen Windows-Authenticode, CryptoAPI und den Windows-CSP-PFX-Test. |

Beim Review wurden die Paketdateien auf [Unicode vor der Signatur](https://learn.microsoft.com/en-us/intune/configmgr/osd/understand/task-sequence-steps#run-powershell-script) umgestellt. Die Site prüft bei ihren eigenen Firewallregeln jetzt auch aktives Profil, Richtung, Aktion, Protokoll, Ports und Quelladressen. Die Betreiberwerkzeuge prüfen private Pfade, bevor sie das Domänen- oder CA-Journal schreiben. Diese Prüfungen ersetzen keine Auswertung sämtlicher wirksamer Firewallregeln und Gruppenrichtlinien.

## Tests wiederholen

Im Repository-Stamm mit PowerShell 7.4 oder neuer ausführen. Die Tests brauchen keine Azure-Anmeldung. Terraform lädt bei der Initialisierung die festgelegten Provider. Ausschließlich das angegebene Mock-Testszenario ausführen.

```powershell
pwsh -NoProfile -File ./mcm/tests/Run.ps1
pwsh -NoProfile -File ./tests/Run.ps1
pwsh -NoProfile -File ./agent/tests/Run.ps1
terraform -chdir=mcm/infra fmt -check -recursive
terraform -chdir=mcm/infra init -backend=false -input=false -lockfile=readonly
terraform -chdir=mcm/infra validate
terraform -chdir=mcm/infra test -filter=tests/profile.tftest.hcl
```

Mit lokal geprüftem [Vollmedium](https://www.microsoft.com/en-us/download/details.aspx?id=108895) und [ScriptDom](https://www.nuget.org/packages/Microsoft.SqlServer.TransactSql.ScriptDom/) die Zusatzprüfungen aktivieren. Der Pakettest erzeugt eine temporäre unsignierte Laborquelle und startet keinen Installer. Auf Windows das Vollmedium in der Basissuite zusätzlich mit `-CheckAuthenticode` prüfen.

```powershell
$media = Read-Host 'Pfad zum vollständigen 8364-ZIP'
$parser = Read-Host 'Pfad zu Microsoft.SqlServer.TransactSql.ScriptDom.dll'
pwsh -NoProfile -File ./mcm/tests/Run.ps1 -MediaPath $media -ScriptDomDll $parser
pwsh -NoProfile -File ./tests/Run.ps1 -MediaPath $media -ScriptDomDll $parser
```

Bei eingeschränkter lokaler Kommunikation kann der MCM-Test mit `-LoopbackProviders` das [bestehende Testverfahren](../tests/Loopback.ps1) verwenden. Ein bereits bezogenes Archiv mit `-LoopbackArchive` übergeben. So liefen Terraform-Validierung und Tests in der lokalen Sandbox. Die CI verwendet die gesperrten offiziellen Provider. Die Loopback-Builds ausschließlich in der temporären Testkopie verwenden.

## Prüfliste für die Wiederholung im Labor

1. **Vor der Bereitstellung** die aktuellen Preise, die SKU-Freigaben, das Windows-Image mit MANA-Netzwerk- und NVMe-Speichertreibern sowie die erste erfolgreiche Timer-Ausführung prüfen. Zeitbedarf für die Site und die Verteilung mit der neuen Revision erneut messen. Die Laufzeitreserve muss auch für Sicherung der Ergebnisse und Abbau reichen.
2. **Nach dem Domänenaufbau** die beiden OUs, deaktivierte Beitrittskonten, lokale Administratoren, DNS und geschützte Übergabepfade prüfen. Kontrollieren, dass weder DC01 noch CA01 zu den Zielsammlungen der Site gehören.
3. **Vor den HPC-Schritten** die konkrete MCM-Baseline, ADK, SQL-Updates und die Lizenzbedingungen freigeben. Die Site, Enhanced HTTP, vier genehmigte Clients, SMB-Verschlüsselung und effektiven NTFS-Zugriff prüfen. SQL01 muss ein gültiges TLS-Zertifikat liefern. Aus dem Netz darf nur HN01 die HPC-Instanz erreichen.
4. **Bei `01-preflight` anhalten.** Im echten Cache die Paketstruktur, Authenticode, `AllSigned`, x64-SYSTEM, Taskplaner, das erhöhte Setupkonto und den Zugriff auf die jeweiligen Übergaben prüfen. Den Rückgabestatus des [SMS Providers](https://learn.microsoft.com/en-us/intune/configmgr/develop/reference/core/servers/configure/sms_classicdeploymentassetdetails-server-wmi-class) mit Konsole, `smsts.log` und den vier Belegen auf CM01 abgleichen. Erst nach Übereinstimmung die Probe ausstellen.
5. **Vor dem Head-Setup** für alle drei HPC-Mitglieder die gültige und danach ausdrücklich gesperrte Probe bestätigen. Auf SQL01 die sieben leeren Kataloge, Rollen und den Rechteentzug nachweisen. Der zeitweilige SQL-Administratorzugriff von SYSTEM bleibt bei ausgefallenem Client bis zum lokalen Entzug möglich. Auch im Fehlerfall sofort `RevokeSqlInit` ausführen.
6. **Mit dem ersten Setup** Rückgabecode, MCM-Neustart, Token nach dem Neustart und tatsächliche Dienste prüfen. Bei jeder Generation SQL-Zugriffe als Computerkonto, Zertifikatsbindungen und erfolgreiche Jobs je Compute nachweisen. Rückwechsel und Stilllegung getrennt freigeben.
7. **Vor Fristende** Ergebnisexport und Logprüfung auf vertrauliche Inhalte abschließen. Gruppenlöschung, Löschung der Steuergruppe und der Rolle sowie die realen Kosten nachprüfen.

## Unterschiede zur SQL-Prüfung in 07B

Das Labor erteilt dem HPC-Konto keine zusätzlichen serverweiten Rechte zum Lesen fremder SQL-Sitzungen. Es prüft die Verbindungen und Rollen in allen sieben Katalogen als Head-Computer sowie aktive SQL-Verbindungen von HPC-Diensten auf HN01. Das ist kein serverseitiger SID-Abgleich der in 07B erfassten Fremdsitzungen. Bei der Abnahme sollte der DBA die aktiven Sitzungen auf SQL01 unabhängig mit dem erwarteten Konto abgleichen.

## Grenzen für den Unternehmenseinsatz

Die Labor-CA verwendet die lokal verteilte, signierte Sperrliste aus 07B. Der Test zeigt keine automatische Aktualisierung über CDP oder OCSP. Die Site nutzt Enhanced HTTP. Das Labornetz gestattet ausgehenden Webzugriff. Für eine produktive Installation sind die eigene PKI, die Richtlinien für Dienstkonten, ein vom DBA freigegebener Initialisierungsweg, die Härtung der MCM-Site und das Unternehmensnetz separat abzunehmen. Die [Azure-Identitätsprüfung im Client](guest/Runtime.ps1) muss vor einer lokalen Installation durch eine freigegebene Geräteprüfung ersetzt werden.

Für **8363 auf 8364** ist ein separater Lauf erforderlich. Dafür fehlen in dieser Variante ein unabhängig geprüftes 8363-Vollmedium, ein verifizierter unbeaufsichtigter Patchaufruf sowie Tests für Sicherung, Wiederherstellung und Erhalt der Jobhistorie. Die 8364-Prüfsummen und die Sperre gegen eine zweite Initialisierung der Datenbanken bleiben deshalb aktiv.
