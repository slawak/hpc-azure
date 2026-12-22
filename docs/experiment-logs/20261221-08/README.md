# Lauf 08 am 21. Dezember 2026

Alle Zeiten in UTC.

## Ergebnis

**Alle 39 Schritte und der Export wurden erfolgreich geprüft.** Die 64 bestätigten Gerätezuweisungen im Abschlussbericht zählen nur die abgenommenen Ergebnisse. Fehlversuche und ersetzte Zuweisungen stehen im Verlauf. Nach dem Export entfernte der Betreiber die Infrastruktur und behielt die leere Laborgruppe.

| Zertifikat | Jobs | Tasks auf CN01 | Tasks auf CN02 | Summe |
| --- | ---: | ---: | ---: | ---: |
| v1 | 7 | 27 | 18 | 45 |
| v2 | 7 | 25 | 20 | 45 |
| Gesamt | 14 | 52 | 38 | 90 |

Alle Tasks endeten mit Exitcode 0. Beide Compute-Knoten waren an jedem Mehrfachjob und Parameterlauf beteiligt. Die sechs geprüften Neustarts umfassen je drei für Installation und Zertifikatswechsel. Die Rollenbinärdateien meldeten Version 6.3.8364.0. Der Standardlauf enthält weder einen Rückwechsel noch das Entfernen von v1.

[Zusammenfassung](summary.json) · [Taskergebnisse](jobs.csv) · [Neustarts](reboots.csv) · [Kontrollpunkte](checkpoints.md)

## Vorschlag für die nächsten Schritte

**Lauf 09 sollte zeigen, ob sich das Ergebnis aus einer leeren Laborgruppe ohne manuelle Reparaturen reproduzieren lässt.** In Lauf 08 blieb der veröffentlichte Starter unverändert. Für Reparaturen nutzte der Agent zusätzlich den zugehörigen Dienstprinzipal in der zugewiesenen Gruppe. Die Clusterfunktion ist im Labor belegt. Eine Produktionsfreigabe steht noch aus.

### Vor Lauf 09

1. **Lauf 08 abschließen.** Der Abbau ist dokumentiert. Der Entzug des Zugangs ist separat zu prüfen. Die bereinigten Berichte bleiben als Vergleichsbasis erhalten.
2. **Eine Paketrevision freigeben.** Das SQL-ISO und die Herausgeber unabhängig prüfen, die Korrekturen für Medienbezug, SQL und Neustarts zusammenführen und den Starter neu veröffentlichen. Alle 17 isolierten Testsuiten erneut ausführen und den in Lauf 08 übersprungenen Paketbau mit dem geprüften v8364-ZIP nachholen.
3. **Die Wiederaufnahme testen.** In einer Testsequenz die Paketabhängigkeit verspätet zustellen und den Start von `CcmExec` verzögern. Der Client soll `WaitingRetry` ohne manuellen Anstoß verlassen. Nach dem Neustart muss die Gastprüfung auf den Dienst warten und bei Zeitüberschreitung mit einer eindeutigen Diagnose abbrechen. Ein bereits abgeschlossenes Setup darf dabei kein zweites Mal starten.
4. **Das Zugangsfenster planen.** Lauf 08 dauerte einschließlich Fehlerbehebung rund 11½ Stunden und benötigte eine Verlängerung. Bei erneut acht Stunden Zugang vorab festlegen, wann der Betreiber verlängert oder der Controller am letzten bestätigten Kontrollpunkt pausiert. Zeit für Export und Abbau einplanen.

### Abnahmekriterien für Lauf 09

| Prüfung | Erfolgskriterium |
| --- | --- |
| Neuaufbau | Der veröffentlichte Starter plant bei unverändertem Profil 38 Neuanlagen. Terraform erstellt die NSG ohne manuellen ARM-Aufruf oder Import. `Verify` bestätigt sieben VMs und 17 NSG-Regeln. |
| Ausführung | Alle 39 Schritte und 64 Gerätezuweisungen bestehen mit derselben freigegebenen Paketrevision. Weder manuelle Zeitplanstarts noch nachträgliche Journaländerungen oder separate Verifikationszuweisungen sind nötig. |
| Sicherheit und Funktion | Der Entzug der temporären SQL-Rolle ist bestätigt. Beide Compute-Knoten führen unter v1 und v2 Jobs aus. Alle 90 Tasks aus 14 Jobs enden mit Exitcode 0 und sechs Neustarts sind belegt. |
| Abschluss | Die drei Ergebnisdateien sind geprüft und gesichert. Das Protokoll enthält Laufzeit, Wartezeiten und etwaige Eingriffe. Der Betreiber bestätigt den Abbau. |

Falls ein manueller Eingriff nötig wird, die Ursache mit dem letzten bestätigten Kontrollpunkt festhalten und den Neuaufbau nach der Korrektur wiederholen. Nach erfolgreicher Abnahme in einem separaten Lauf den Rückwechsel auf v1 und anschließend die kontrollierte Entfernung von v1 nach erneutem Wechsel auf v2 testen.

## Bereinigte Konsolenausgaben

Das [Betriebsprotokoll](logs/operations.txt) enthält ausgewählte Ausgaben aus der Sitzung. Die [Offline-Tests](logs/offline.txt) sind separat aufgeführt. Die Auswahl ist lückenhaft, da frühere Konsolenausgaben nur teilweise erhalten sind. Die Zeilen mit `H08` zeigen den Start eines Schritts. Sein Abschluss steht im Kontrollpunktprotokoll. Die internen Bereitstellungskennungen wurden entfernt.

## Ablauf

Ein bestätigter Kontrollpunkt markiert den letzten erfolgreich geprüften Schritt, nach dem der Lauf fortgesetzt werden kann.

Die Kennung nennt den Rechner und die Aktion. Beispielsweise bedeutet `CN01/Client`, dass CN01 den Configuration-Manager-Client eingerichtet hat. Bei `H08 Schritt N` hat CM01 für alle betroffenen Rechner sowohl den erfolgreichen Bereitstellungsstatus als auch den passenden Beleg geprüft.

<details>
<summary>Was prüfen die nummerierten H08-Schritte?</summary>

| Schritt | Bedeutung |
| --- | --- |
| 01 | Die vier Clients erfüllen die Voraussetzungen. |
| 02–04 | Die HPC-Knoten prüfen das Testzertifikat, erkennen seine Sperrung und bereiten das erste Betriebszertifikat vor. |
| 05 | Die sieben SQL-Datenbanken sind leer und die temporäre Administratorrolle ist entzogen. |
| 06–08 | HN01 startet nach der Installation neu, prüft die gespeicherten SQL-Verbindungen und konfiguriert den Cluster. |
| 09–10 | CN01 und CN02 werden nacheinander installiert und nach dem Neustart geprüft. |
| 11–13 | Die Zertifikatsbindungen stimmen, beide Compute-Knoten treten bei und führen je einen gezielten Job aus. |
| 14–16 und 32–34 | Dienste, Zertifikatsbindungen und Datenbanken werden unter v1 bzw. v2 geprüft. |
| 17–21 und 35–39 | Auf gezielte Jobs folgen automatische Zuteilung, acht Tasks, ein Parameterlauf und der SQL-Test als Computerkonto. |
| 22–26 | Die Knoten erhalten v2, der Cluster nimmt keine neuen Jobs an und CN01, CN02 und HN01 wechseln nacheinander das Zertifikat. |
| 27–31 | Nach den Funktionsprüfungen wird die Jobannahme wieder freigegeben und auf beiden Compute-Knoten getestet. |

</details>

- 10:12 · Probe erfolgreich. PowerShell 7.7.1, Terraform 1.17.3, Azure CLI 2.85.0 und privater Unix-Socket.
- 10:13 · Check erfolgreich. Zugriff auf die Laborgruppe und beide erwarteten Ablehnungen außerhalb der Gruppe bestätigt. Die Übergabe sieht VM-Downloads, Signatur auf CM01, temporäre SQL-Administration und zwei CA-Generationen vor. Kein Rollback und keine Entfernung von v1.
- 10:13 · Plan über den veröffentlichten Starter angefordert.

## Abnahmeziele zu Beginn

Nach Planprüfung und Betreiberfreigabe folgen Apply, Verify, Domain, Site, Preflight, Install, Rotate, Workloads und Export. Erwartet werden 39 Schritte, 64 Gerätezuweisungen, 14 Jobs mit 90 Tasks und sechs HPC-Neustarts. Beide Compute-Knoten müssen unter beiden Zertifikatsgenerationen arbeiten. Die Abnahme erfordert geprüfte Berichte und die Bestätigung des Abbaus durch den Betreiber.
- 10:14 · Plan erfolgreich. Der Starter prüfte die leere Gruppe, den Zielbereich, alle 17 NSG-Regeln und ausschließlich Neuanlagen. SHA-256 der gespeicherten Datei separat bestätigt, `95622CAAE153289398F0748E3EBCB4202B2D623629D497B53BECD1844A1126C5`. Betreiberfreigabe angefragt.

## Planprüfung

| Einträge | Inhalt |
| ---: | --- |
| 7 | DC01 und CA01 mit je 2 sowie CM01 und SQL01 mit je 4 DSv5-vCPUs. HN01, CN01 und CN02 mit je 4 Dasv7-vCPUs |
| 7 | Netzwerkkarten mit festen privaten IP-Adressen |
| 2 | AD-Datenträger mit 32 GiB und Zuordnung |
| 8 | VNet, Subnetz, NSG, NAT-Gateway, öffentliche Ausgangsadresse und drei Zuordnungen |
| 14 | Lokal generierte Kennwörter |

Keine Bastion, keine öffentlichen VM-Adressen, keine Änderungen oder Löschungen. Das Limit von 15 Minuten gilt ab Planzeitpunkt. Bei Ablauf vor Apply den Plan erneuern und erneut prüfen.

## Entscheidung

Einzelne Etappen mit Prüfung der Belege und Restlaufzeit. Die Verfügbarkeit von 12 DSv5- und 12 Dasv7-vCPUs in Sweden Central und die Annahme der Schreibvorgänge durch Azure Policy bleiben offen. Bei Teilbereitstellung Zustand erhalten und kein zweites Apply starten. Die Site kann an den Downloads, abweichenden Hashes, Zertifikatsvertrauen oder der SQL-Evaluierungsedition scheitern. Bei unklarer Signatur anhalten. Vor der temporären SQL-Freigabe die Zeitreserve prüfen und bei Abbruch den Entzug kontrollieren.

## Ergänzende Prüfungen

- 10:15 · TestProviders über den Starter erfolgreich. Alle fünf Terraform-Tests mit simulierten Providern bestanden.

- 10:20 · Der Betreiber hat alle Aktionen innerhalb der zugewiesenen Gruppe freigegeben. Apply mit dem geprüften Plan um 10:19:52 UTC gestartet. Der Abbau bleibt manuell.

- 10:23 · Apply abgebrochen. HTTP 403 RequestDisallowedByPolicy für die NSG durch HPC MCM guard. Terraform meldet 14 Azure-Einträge einschließlich sieben NICs, keine VMs. Diagnose beim Betreiber angefordert. Keine Wiederholung von Apply.

- 10:26 · Verify scheiterte am fehlenden Terraform-Output lab. Mit dem freigegebenen Dienstprinzipal im Labor ergab ARM für die 17 Sollregeln ohne ungenutzte Listen HTTP 403 und 17 Regelverstöße. Mit explizit leeren Listen für ungenutzte Ports, Adressen und Anwendungsgruppen akzeptierte ARM dieselben Regeln mit HTTP 201. NSG-Import und Wiederaufnahme aus dem vorhandenen Zustand begonnen.

- 10:28 · Alle 17 Regeln per ARM zurückgelesen und geprüft. Import der NSG in den bestehenden State. Der Wiederanlaufplan enthielt 29 unveränderte Einträge und neun Neuanlagen (NSG-Bindung, sieben VMs und AD-Plattenbindung). SHA-256 874F4213F9796C6DB5CDAD3B42D5358C940AB00F6EF9947DEB49EDE842A78500. Die lokale Guard-Änderung bestand 160 Modellprüfungen. Der veröffentlichte Guard blieb unverändert.

- 10:28 · Wiederanlauf erfolgreich. Terraform führt sieben VMs und sämtliche 38 Einträge. Verify über den veröffentlichten Starter gestartet. Lokale Terraform-Tests einschließlich fehlender Outputs bestanden.

- 10:30 · Verify über den Starter erfolgreich. VM-Identitäten, NICs, Datenträger, Subnetz, NAT und 17 NSG-Regeln bestätigt. Domain gestartet.

- 10:37 · Alle 17 isolierten Testsuiten bestanden mit eigenem Test-HOME außerhalb des Checkouts. Der lokale Paketbau mit dem Original-ZIP wurde übersprungen. Die produktive Prüfung des VM-Downloads und der CM01-Signatur steht aus. ARM meldet DC01 Promote als laufend.

- 10:43 · DC01 Promote, Boot und Directory erfolgreich. HN01 Bootstrap begonnen.

## Automatisch erfasste Fortschritte

Zeitpunkt der ersten Beobachtung im Journal ab Start des Monitors, jeweils UTC.

- 10:44 · Bestätigter Kontrollpunkt `DC01/Promote/ad`.

- 10:44 · Bestätigter Kontrollpunkt `DC01/Directory/ad`.

- 10:44 · Bestätigter Kontrollpunkt `HN01/Bootstrap/ad`.

- 10:45 · Bestätigter Kontrollpunkt `HN01/DomainJoin/ad`.

- 10:49 · Bestätigter Kontrollpunkt `HN01/Member/ad`.

- 10:50 · Bestätigter Kontrollpunkt `CN01/Bootstrap/ad`.

- 10:52 · Bestätigter Kontrollpunkt `CN01/DomainJoin/ad`.

- 10:55 · Bestätigter Kontrollpunkt `CN01/Member/ad`.

- 10:56 · Bestätigter Kontrollpunkt `CN02/Bootstrap/ad`.

- 10:58 · Bestätigter Kontrollpunkt `CN02/DomainJoin/ad`.

- 11:01 · Bestätigter Kontrollpunkt `CN02/Member/ad`.

- 11:21 · Bestätigter Kontrollpunkt `Domain`.

- 11:21 · Domain erfolgreich abgeschlossen. CM01 und SQL01 beigetreten, Verzeichnis sowie alle drei HPC-Mitglieder geprüft, drei CMS-Dateien für die Übergabe erzeugt. Site gestartet.

- 11:22 · Bestätigter Kontrollpunkt `Support/CM01`.

- 11:23 · CM01 meldete nach Bootstrap vor dem Signieren vorübergehend Updating. VM-ID und Computername unverändert, später Succeeded. Remote.ps1 wartet begrenzt auf Succeeded und prüft bei jedem GET die Identität und Restlaufzeit. Workflow-Test einschließlich Austausch und Zeitgrenze bestanden. Fortsetzung mit dem Dienstprinzipal und geprüftem lokalen Controller ab Support/CM01. Der veröffentlichte Starter bleibt unverändert.

- 11:25 · Bestätigter Kontrollpunkt `CM01/Bootstrap`.

- 11:26 · Bestätigter Kontrollpunkt `Support/SQL01`.

- 11:27 · Bestätigter Kontrollpunkt `SQL01/Bootstrap`.

- 11:27 · Bestätigter Kontrollpunkt `Support/HN01`.

- 11:28 · Bestätigter Kontrollpunkt `HN01/Bootstrap`.

- 11:28 · Bestätigter Kontrollpunkt `Support/CN01`.

- 11:29 · Bestätigter Kontrollpunkt `CN01/Bootstrap`.

- 11:29 · Bestätigter Kontrollpunkt `Support/CN02`.

- 11:30 · Bestätigter Kontrollpunkt `CN02/Bootstrap`.

- 11:44 · Der SQL-Evaluierungsstarter zeigte auf beiden VMs einen blockierenden Dialog zur nicht mehr unterstützten Version. Der Sprachparameter war nicht ursächlich. Beide Dialoge kontrolliert geschlossen. Direkter HTTPS-Abruf von https://download.microsoft.com/download/3/8/d/38de7036-2433-4207-8eae-06e247e17b25/SQLServer2022-x64-ENU.iso ohne Umleitung auf beiden VMs. Identische 1163051008 Bytes, SHA-256 342fc9f4b89eaa50a0d1ef0d30470ea7b6af91b425c26023461198cb4e925b4f. Microsoft-Signatur von setup.exe 16.0.1000.6 gültig. Der Hash wurde im Versuch ermittelt und bedarf vor einem Folgeeinsatz unabhängiger Freigabe. Die Originalübergabe blieb unverändert.

- 11:45 · Die getrennt entpackten SQL-Bäume wurden mit Get-SiteMediaHash und Assert-SiteMedia geprüft. Beide SHA-256-Werte lauten 5E453E6B0320C3C14B36F47A768F036BA902D3AA0617B4800E793D4926900B29. Der Controller prüft die Belege beim Wiederanlauf erneut.

- 11:46 · Bestätigter Kontrollpunkt `CM01/Media/Sql`.

- 11:47 · Bestätigter Kontrollpunkt `SQL01/Media/Sql`.

- 11:48 · Bestätigter Kontrollpunkt `SQL01/Media/SqlModule`.

- 11:54 · Bestätigter Kontrollpunkt `CM01/Media/Prerequisites`.

- 12:03 · Setup Downloader 2509 meldete trotz /NOUI fehlendes ODBC 18. ConfigMgrSetup.log bestätigte fehlenden Registrierungsschlüssel. Nach Abschluss des fehlgeschlagenen Befehls wird die unvollständige Quelle separat aufbewahrt. Neue Reihenfolge in Workflow.ps1 installiert vor dem Site-Download die Voraussetzungen. Der Test McmOnline bestand.

- 12:07 · Bestätigter Kontrollpunkt `SQL01/Sql`.

- 12:11 · Bestätigter Kontrollpunkt `CM01/Sql`.

- 12:11 · Bestätigter Kontrollpunkt `SQL01/SqlTls`.

- 12:12 · Bestätigter Kontrollpunkt `HN01/PinSqlTls`.

- 12:13 · Beide SQL-Installationen und die TLS-Prüfung auf SQL01 und HN01 erfolgreich. CM01 Prerequisites meldet Fehler in Zeile 8. Prüfung der Betriebssystem- und Speicherbedingungen läuft.

- 12:15 · CM01 hatte trotz 256 GiB OS-Disk nur 136243523584 Bytes auf C: und weniger als 100 GiB frei. Boot-Disk, NTFS, HealthStatus und SizeMax geprüft. Resize-Partition auf unterstützte Maximalgröße. C: danach gesund mit 242983809024 freien Bytes. Keine zusätzliche Azure-Platte.

- 12:25 · Bestätigter Kontrollpunkt `CM01/Prerequisites`.

- 12:29 · Der Wiederanlauf blockierte einen offenen starting-Eintrag wie vorgesehen. Bindung, freien Speicher, fehlende IIS-Installation und Inaktivität der Installer geprüft. Eintrag unter exklusiver Gastsperre archiviert. CM01 Prerequisites danach erfolgreich. Setup Downloader erneut gestartet.

- 12:32 · Bestätigter Kontrollpunkt `CM01/Media/Site`.

- 12:46 · CM01 Media/Site einschließlich Setup Downloader bestanden. Setup protokollierte fehlendes .NET Framework 3.5, Windows meldete NET-Framework-Core als Removed. Den inaktiven Starter nach Prüfung von Pfad, Startzeit, unverändertem Protokoll, fehlenden Kindern, Dienst und Site-Registrierung beendet. Fehlversuch unter Sperre archiviert. Windows Update stellt das Feature bereit. Install-SitePrerequisites fordert es in künftigen Durchläufen an.

- 13:02 · NET-Framework-Core erfolgreich über Windows Update installiert. Windows bestätigt Installed und RestartNeeded No. Site wieder aufgenommen.

- 13:09 · Der Prereq-Check stoppte Setup. SQL Server auf CM01 lief mit virtuellem Konto NT Service\MSSQLSERVER. H08 verlangt Domänenkonto, NETWORK SERVICE oder LOCAL SYSTEM. Weitere Warnungen betrafen AD-Schema, AD-Publikation, WSUS, Native Client und SQL-Authentifizierung. Registry LoginMode 1 und der bestehende SQL-Test bestätigen Windows-Authentifizierung. Fehlversuch nach beendeter Prüfung archiviert. Lokale Argumenttests für getrennte SQL-Identitäten bestanden.

- 13:10 · SQL-WMI auf CM01 bestätigte die Umstellung auf NT AUTHORITY\NetworkService mit Rückgabecode 0. SQL-Dienst läuft. Erneute Site-Prüfung gestartet.

- 13:16 · Setup bestand die SQL-Kontoprüfung und installierte SQL Native Client. OLE DB 19.3.5.0 meldete MSI 1603 wegen Visual C++ 14.29 statt mindestens 14.34 für x86 und x64. Der signierte Site-Bestand enthält beide Installer in Version 14.42.34433.0. Der separate Download von 14.44 diente nur zum Vergleich.

- 13:26 · Die geprüften VC++-Installer aus dem ConfigMgr-Medium wurden installiert. CM01 nach Neustartanforderung neu gestartet. Bootzeit gestiegen und beide Runtimes in Version 14.42 erkannt. Der lokale Test für Neustarts vor eigentlichem Site-Setup bestand.

- 13:55 · H08 ist registriert. SMS_SITE_COMPONENT_MANAGER läuft. Setup meldete eine fehlende x86-Bootquelle und setzte mit x64 fort. Der Versuch verwendet bestehende Windows-Installationen. Ein PXE- oder Betriebssystem-Rollout wird hier nicht validiert.

- 14:09 · Bestätigter Kontrollpunkt `CM01/Site`.

- 14:10 · H08 Site bestanden. Datenbank-Kompatibilität 150, Site-Code und SMS_EXECUTIVE vom Controller geprüft. Die Konsole wurde nach MSI-Wiederholungen installiert. Boundary meldet fehlende mobileclient.tcf beim Export des öffentlichen Client-Schlüssels.

- 14:13 · Der Site-Server erzeugte MobileClient.tcf unter bin/i386. Unterstützung beider Plattformpfade mit Ablehnung widersprüchlicher Schlüssel ergänzt. Zwei aktualisierte Hilfsskripte unter Gastsperre mit SHA-256 vor und nach dem Austausch geprüft. Signiertes HPC-Paket unverändert.

- 14:18 · Bestätigter Kontrollpunkt `CM01/Boundary`.

- 14:25 · Boundary und Enhanced HTTP bestätigt. SQL01 Client-Setup meldete Rückgabecode 7 bei laufendem CcmExec, korrekter Zuordnung H08 und passendem Vertrauensschlüssel. Ein PowerShell-switch hatte im catch den Fehlerkontext überschrieben. Nach Prüfung des Medienhashs, des Journals und der Bootzeit wurde der Neustart nachgetragen und vom Controller angefordert. Korrigierter und getesteter Adapter auf allen drei HPC-Mitgliedern bereitgestellt.

- 14:37 · Bestätigter Kontrollpunkt `CN01/Client`.

- 14:37 · Bestätigter Kontrollpunkt `CN02/Client`.

- 14:39 · Der 2509-Client lieferte bei GetAssignedSite und RequestMachinePolicy null als ReturnValue. Kontrolle durch den Standort aus WMI und Registry, laufenden Dienst, passenden Vertrauensschlüssel und einen neuen Eintrag für SMS:H08 im PolicyAgent.log ergänzt. Explizite Fehler bleiben gesperrt. CN01 und CN02 parallel erfolgreich. SQL01 nach Neustart und HN01 nach verzögertem Registry-Eintrag ohne erneute Installation verifiziert. Laufende Standortprüfung durch CM01.

- 14:40 · Bestätigter Kontrollpunkt `SQL01/Client`.

- 14:41 · Bestätigter Kontrollpunkt `HN01/Client`.

- 14:42 · Bestätigter Kontrollpunkt `CM01/Validate`.

- 14:43 · Bestätigter Kontrollpunkt `CM01/Shares`.

- 14:44 · Bestätigter Kontrollpunkt `CM01/Package`.

- 14:44 · Site bestanden. Vier eindeutige freigegebene Clients, geschützte Freigaben und geprüftes signiertes Paket für HPC Pack 2019 Update 3. Preflight mit erneuter Azure-Verifikation gestartet.

- 14:47 · Bestätigter Kontrollpunkt `Stage/Access`.

- 14:48 · Bestätigter Kontrollpunkt `Import/Access`.

- 14:53 · Inventarprüfung nach kurzem unerwartetem Ressourceneintrag erneut erfolgreich. Zugangsdaten verschlüsselt übergeben. Erster Preflight verteilte Paket H0800006 und legte vier Sammlungen mit je einem Mitglied an. New-CMTaskSequence lehnte den 54 Zeichen langen Namen vor erster Zuweisung ab. Auf CM01 per WhatIf reproduziert. Volle Run-ID, Planposition und Zielname ergeben 64 eindeutige Namen unter 51 Zeichen. Offline-Test bestanden.

- 15:03 · Vier reguläre Preflight-Zuweisungen um 14:55 UTC. HN01 und CN01 meldeten WaitingRetry, weil die Richtlinie für das referenzierte Paket nach der Tasksequenz eintraf. Bestehenden Pflichtzeitplan auf HN01 nach Abgleich beider Richtlinien und inaktivem TS-Prozess erneut angestoßen. WaitingContent mit bestätigtem Abruf vom lokalen DP. Dieselbe bedingte Prüfung auf den übrigen Clients gestartet.

- 15:06 · Bestätigter Kontrollpunkt `H08 Schritt 1`.

- 15:06 · Schritt 01 Preflight auf allen vier realen Clients mit zugehörigen MCM-Erfolgsmeldungen und Belegen bestätigt. Install gestartet. Bei Zeitablauf laut Betreiber Infrastruktur und Zustand für Zertifikatserneuerung erhalten. Kein Abbau.

- 15:21 · Bestätigter Kontrollpunkt `CA/Probe`.

- 15:21 · Bestätigter Kontrollpunkt `Stage/Probe`.

- 15:23 · Bestätigter Kontrollpunkt `Import/Probe`.

- 15:30 · Bestätigter Kontrollpunkt `H08 Schritt 2`.

- 15:31 · Schritt 02 Probe bestanden. HN01, CN01 und CN02 mit übereinstimmendem Aussteller, Testzertifikat und CRL bestätigt. Gleiche Verzögerung durch nachgelieferte Paketrichtlinie. Nur den jeweils zugeordneten bestehenden Zeitplan nach Kontrolle von WaitingRetry und beider Richtlinien angestoßen. Kein neuer Auftrag. Alle 17 Offline-Suiten erneut erfolgreich.

- 15:39 · Bestätigter Kontrollpunkt `CA/Issue`.

- 15:40 · Bestätigter Kontrollpunkt `Stage/Issue`.

- 15:41 · Bestätigter Kontrollpunkt `Import/Issue`.

- 15:43 · CA01 hat die Probe gesperrt und eine andere CRL bereitgestellt. Beide Betriebszertifikate wurden ausgestellt und die verschlüsselten Übergaben auf CM01 geprüft. Schritt 03 wurde allen drei HPC-Knoten zugewiesen.

- 15:44 · Bestätigter Kontrollpunkt `H08 Schritt 3`.

- 15:51 · Bestätigter Kontrollpunkt `H08 Schritt 4`.

- 15:52 · Schritte 03 und 04 bestätigt. Alle drei HPC-Knoten erkannten die Sperre und bestätigten das Staging. Schritt 05 SQL läuft, temporäre Berechtigung als offen journalisiert.

- 16:00 · Schritt 05 (H082000E / H0800014) mit Status 5 und Exitcode 1 beendet. SQL-Helfer meldet Zeile 76. Controller hat die temporäre Rolle zurückgenommen, Fortschritt bleibt 4. Keine Wiederholung vor Bestandsprüfung.

- 16:02 · SQL01 direkt geprüft. SYSTEM hat sysadmin=0, keine Benutzer-DBs, HPC-Logins oder Fehlermeldungen ab 50001. Lokales lpc:SQL01 meldet HPCLAB\SQL01$ als ORIGINAL_LOGIN() und NT AUTHORITY\SYSTEM als SUSER_SNAME(). Damit scheitert die bisherige Gleichheitsprüfung auch beim Entzug.

- 16:07 · Lokale NTLM-Sitzung mit Shared Memory bestätigt, auch Invoke-Sqlcmd meldet denselben Identitätsunterschied. Korrektur nur für SQL01 mit wirksamem SYSTEM und lokalem Transport. Negativtests für HN01, SQL-Tests und echte Abfrage ConfirmRevoke (0) bestanden. CM01 hat nur guest/Sql.ps1 in einer separaten Paketkopie neu signiert, Schlüssel entfernt und Manifest 83ce9d86… geprüft. Basisrevision a693d75f… bleibt unverändert.

- 16:11 · H0800015 auf demselben DP (Status 0, Quellversion 1) bestätigt. Öffentlichen Signierer auf SQL01 per SHA-256 geprüft. H082000E vor Archivierung erneut auf Status 5, Geräte-ID, Sammlung, fehlenden Beleg und fehlenden Abschluss geprüft. Originale unter Failed-H082000E. Laufgebundene Anpassung auf CM01 prüft für Schritt 05 das zweite Manifest, identischen Plan und unveränderte Hashes aller übrigen Dateien. Export prüft die passende Revision je Beleg. Kein automatischer Retry. Nur der SQL-Fix ist für neue Läufe regulär enthalten.

- 16:12 · 17 isolierte Testsuiten nach dem SQL-Fix erfolgreich. Offline-Paketbau ohne lokalen v8364-Download übersprungen. Die echte Paketkopie wurde auf CM01 gegen das freigegebene ZIP geprüft. Die separate Wiederaufnahme auf CM01 wird live geprüft.

- 16:20 · H082000F scheiterte nach bestandener Identitätsprüfung bei Import-Module. 4100 und separater AllSigned-Test zeigen fehlendes Vertrauen in zwei unterschiedliche gültige Microsoft-Signierer des SqlServer-Moduls. Mit zeitlich begrenztem Vertrauen ausschließlich für SYSTEM funktionieren Import und SELECT 1. Keine Benutzer-DBs, sysadmin=0 und Controller geschlossen. Fehlversuch archiviert. Identitätsprüfung auch im unabhängigen Sicherheitstimer korrigiert.

- 16:22 · CM01 verteilt korrigiertes Paket H0800017 (2a2d12aa…). Bei AllSigned werden beide Microsoft-Zertifikate per SHA-256 verglichen und nur neu gesetzte Einträge in finally entfernt. Der angepasste Timerbefehl wurde als SYSTEM bei bereits entzogener Rolle mit Exitcode 0 getestet. Temporäre CM01-Regel jetzt ausschließlich für H0800017 in Schritt 05.

- 16:27 · H0820010 / H0800018 meldet lokal Exitcode 0. Unabhängige DBA-Abfrage auf SQL01 bestätigt alle sieben erwarteten Datenbanken ONLINE, Eigentümer sa, 23 Meldungen, beide Logins und SYSTEM ohne sysadmin. Site-Bestätigung und Abschalten des Sicherheitstimers stehen noch aus.

- 16:30 · Bestätigter Kontrollpunkt `H08 Schritt 5`.

- 16:31 · Schritt 05 bestätigt. Gerätestatus 1, korrekt gebundener Beleg für H0820010, leere Kataloge, Windows-Authentifizierung und Entzug bestätigt. CM01-Abschluss und Controller SqlOpen=False, Index 5. HN01-Installation angefordert. Keine erneute Initialisierung der Datenbanken.

- 16:38 · HN01 (H0820011 / H0800019) hat die Vorprüfung der sieben Datenbanken bestanden und startet das Setup um 16:33. SQL Compact MSI meldet Erfolg. Der Windows-Modulinstaller arbeitet noch. Controller bleibt bis zur Neustartprüfung bei 5.

- 16:44 · Setup auf HN01 hat die Remotedatenbanken konfiguriert und das Server-MSI gestartet. Der lokale Controller prüft künftig die Reserven vor neuer Zustellung (90/85/75 Minuten), unterbrochene Abfragen bleiben möglich. Grenztests für SQL und Rotation bestanden. Die aktive Instanz verwendet noch den ursprünglichen Zeitcheck auf CM01.

- 16:48 · HN01 InstallModels (SdmLoader) im Server-MSI scheitert mit 1603. Status 5 und private Fehlermarker bestätigt. MSI-Rollback ließ Client und MPI sowie bereits initialisierte SQL-Schemata zurück (112 Objekte in HPCManagement und 7 in HPCHAStorage). Keine blinde Neuinstallation. SQL-Rolle geschlossen, keine ausstehenden Steuerbefehle. Zeitreserve für neue Zuweisungen unterschritten.

- 16:53 · Pause auf Betreiberwunsch zur Zertifikatserneuerung. Keine laufenden Azure-Befehle, kein Abbau. Letzter bestätigter Schritt 05. Schritt 06 InstallModels meldet Named Pipes Fehler 40, während HN01 als Computerkonto per TLS über TCP 22 Zeilen aus HPCHAStorage lesen konnte. Ursache der abweichenden Verbindung offen. Signiertes Server-MSI für weitere Diagnose privat auf HN01 unter ModelProbe bereitgestellt. Nach Erneuerung zunächst Identität, Gruppe, VM-IDs, Zeitreserve und Checkpoints prüfen. Fehlgeschlagene Zuweisung H0820011 und teilweise befüllte Datenbanken vor Wiederanlauf abgleichen.

- 17:04 · Zugang verlängert und beide Zugriffsgrenzen erneut geprüft. Kontrollpunkt 5 blieb erhalten. Das temporäre SQL-Recht war geschlossen.

- 17:08 · Verify nach Verlängerung erfolgreich. Abgleich HN01 ohne Serverrolle, Dienste, Worker oder Installationsprozess. MPI 10.1.12498.52 und Client 6.3.8328.0 bleiben. CM01 Status 5, kein Erfolgsbeleg, keine Zuweisung 07. SQL01 alle sieben DBs befüllt (112/487/129/153/27/7/9 Objekte), SYSTEM sysadmin=0, HN01$ liest 22 Zeilen. Keine Installation wiederholt.

- 17:18 · Ursache bestätigt. SdmL zerlegt -hasql: an jedem Doppelpunkt und verwendet Element 1. tcp: führt so zu Data Source=tcp. SQL01.hpc.test,1433 ohne Präfix liefert nachweislich TCP 1433, TLS und HN01$. Korrektur samt Test und signiertem Paket H080001A (1b1d22ab…) für 05/06 und SQL-Prüfungen. MPI belassen, Client per MSI entfernt (0), Schlüssel vorhanden. 06-Fehler, 05-Belege und Workflow archiviert. Sieben COPY_ONLY-Backups mit CHECKSUM und VERIFYONLY sowie abgehängte MDF/LDF-Dateien auf SQL01 erhalten. Nur die beiden HPC-Logins und die 23 identifizierten Meldungen entfernt. Vor erneuter Freigabe 0 Benutzer-DBs, 0 benutzerdefinierte Meldungen, SYSTEM sysadmin=0. Kontrollpunkt auf 04 zurückgesetzt, neue SQL-Bereitstellung angefordert.

- 17:18 · Bestätigter Kontrollpunkt `H08 Schritt 4`.

- 17:28 · H0820012 bestätigt, alle sieben neuen DBs online mit Besitzer sa. Erneut 23 Meldungen und SYSTEM sysadmin=0, SqlOpen=False, Index 5. Alle 17 Offline-Suiten bestanden, Offline-Paketbau weiterhin übersprungen. Neue HN01-Zuweisung läuft.

- 17:45 · HN01-Setup H0820013 mit Exitcode 0, Neustart 17:32:04. Verify um 17:32:39 vor dem verzögerten Dienststart von CcmExec um 17:34:13 gescheitert. Domäne, Dienst, Installationsbeleg und Journal anschließend überprüft. Status 5 archiviert. CM01 soll nur Verify mit dem vorhandenen Neustartmarker ausführen. Für spätere Neustarts maximal fünf Minuten auf CcmExec warten.

- 17:51 · Bestätigter Kontrollpunkt `H08 Schritt 6`.

- 17:51 · Verifikation H0820014 mit echtem Neustartmarker erfolgreich. Keine Wiederholung von Setup und Neustart. Schritt 07 prüft die gespeicherten SQL-Verbindungen.

- 17:57 · Bestätigter Kontrollpunkt `H08 Schritt 7`.

- 18:03 · Bestätigter Kontrollpunkt `H08 Schritt 8`.

- 18:12 · Bestätigter Kontrollpunkt `H08 Schritt 9`.

- 18:13 · Schritte 07 und 08 erfolgreich. CN01 installiert (0), um 18:07:09 neu gestartet und nach der Wartezeit erfolgreich verifiziert. HpcNodeManager läuft. Schritt 10 CN02 gestartet.

- 18:21 · Bestätigter Kontrollpunkt `H08 Schritt 10`.

- 18:25 · Bestätigter Kontrollpunkt `H08 Schritt 11`.

- 18:33 · Bestätigter Kontrollpunkt `H08 Schritt 12`.

- 18:39 · Bestätigter Kontrollpunkt `H08 Schritt 13`.

- 18:44 · Bestätigter Kontrollpunkt `H08 Schritt 14`.

- 18:51 · Bestätigter Kontrollpunkt `H08 Schritt 15`.

- 18:57 · Bestätigter Kontrollpunkt `H08 Schritt 16`.

- 19:03 · Bestätigter Kontrollpunkt `H08 Schritt 17`.

- 19:09 · Bestätigter Kontrollpunkt `H08 Schritt 18`.

- 19:15 · Bestätigter Kontrollpunkt `H08 Schritt 19`.

- 19:21 · Bestätigter Kontrollpunkt `H08 Schritt 20`.

- 19:25 · v1 hat gezielte Jobs auf beiden Knoten, automatische Zuteilung, acht parallele Tasks und den Parameterlauf bestanden. Die gezielten Jobs 1 und 2 liefen unter HPCLAB\hpcjob auf CN01 und CN02 mit Exitcode 0. Die letzte v1-Prüfung prüft das Computerkonto und aktive Dienstverbindungen.

- 19:30 · Bestätigter Kontrollpunkt `H08 Schritt 21`.

- 19:33 · Bestätigter Kontrollpunkt `H08 Schritt 22`.

- 19:39 · Bestätigter Kontrollpunkt `H08 Schritt 23`.

- 19:48 · Bestätigter Kontrollpunkt `H08 Schritt 24`.

- 19:52 · Der Betreiber übernimmt den Abbau der Laborinfrastruktur. CN01 hat v2 bestätigt, CN02 ist in Bearbeitung.

- 19:57 · Bestätigter Kontrollpunkt `H08 Schritt 25`.

- 20:01 · CN01 und CN02 nach Wechsel auf v2 bestätigt, HN01 in Bearbeitung.

- 20:09 · Bestätigter Kontrollpunkt `H08 Schritt 26`.

- 20:15 · Bestätigter Kontrollpunkt `H08 Schritt 27`.

- 20:21 · Bestätigter Kontrollpunkt `H08 Schritt 28`.

- 20:27 · Bestätigter Kontrollpunkt `H08 Schritt 29`.

- 20:39 · Bestätigter Kontrollpunkt `H08 Schritt 30`.

- 20:45 · Bestätigter Kontrollpunkt `H08 Schritt 31`.

- 20:45 · Rotation abgeschlossen. Knoten unter v2 neu gestartet, Gesundheit, Bindungen und SQL geprüft, Jobannahme wieder freigegeben und gezielte Jobs auf beiden Knoten erfolgreich. Schritt 31 erreicht. Zweite vollständige Prüfreihe gestartet.

- 20:49 · Bestätigter Kontrollpunkt `H08 Schritt 32`.

- 20:57 · Bestätigter Kontrollpunkt `H08 Schritt 33`.

- 21:03 · Bestätigter Kontrollpunkt `H08 Schritt 34`.

- 21:09 · Bestätigter Kontrollpunkt `H08 Schritt 35`.

- 21:15 · Bestätigter Kontrollpunkt `H08 Schritt 36`.

- 21:21 · Bestätigter Kontrollpunkt `H08 Schritt 37`.

- 21:27 · Bestätigter Kontrollpunkt `H08 Schritt 38`.

- 21:33 · Bestätigter Kontrollpunkt `H08 Schritt 39`.

- 21:37 · Bestätigter Kontrollpunkt `Export`.

- 21:39 · Abschlusskontrolle nach Export. 14 eindeutige Jobs, 90 Tasks und sechs Bootwechsel unabhängig nachgezählt. Alle Rechenergebnisse, Zielknoten und Rückgabecodes korrekt. Die lokalen Originalberichte stimmten bytegenau mit dem Export überein. In der veröffentlichten Zusammenfassung fehlt die interne SQL-Revisionskennung. Das erste Verify direkt nach dem Export meldete eine unerwartete Ressource. Die Nachprüfung fand keinen zusätzlichen Eintrag und das erneute Verify bestätigte die gesamte Infrastruktur. Keine ausstehenden Befehle, SQL-Recht geschlossen.

## Abbau nach dem Export

- 21:39 · Der Agent hat die Tests beendet und die Ergebnisse für alle 39 Schritte gesichert. Er hat keinen weiteren Gastbefehl gestartet.
- 21:43 · Der Betreiber hat die 26 Infrastrukturressourcen über Azure entfernt. Die Laborgruppe war anschließend leer, die Prüfgruppe blieb erhalten. Der lokale Terraform-Zustand beschreibt noch die frühere Bereitstellung. Die Zugriffsrechte wurden beim Abbau nicht geändert.
