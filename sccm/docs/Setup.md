# HPC Pack 2019 installieren und prüfen

Das Paket installiert Build **6.3.8364.0** auf einem vorbereiteten Head und zwei bis acht Compute-Knoten. Die Installation erfolgt über das signierte ConfigMgr-Paket **Setup** zusammen mit der passenden Version von **Operations**. Der Head braucht eine dedizierte, bereits vorbereitete SQL-Server-Instanz. Die Compute-Knoten dürfen diese Instanz nicht erreichen.

## Reihenfolge

1. AD, DNS, Server, Zertifikatsvertrauen und SQL vom jeweiligen Betreiber vorbereiten lassen. Microsoft nennt mindestens 4 GB RAM und 50 GB Speicherplatz für das Setup. Zusätzlich Kapazität für Clientcache, zweite lokale ZIP-Kopie und entpackte Dateien einplanen.
2. Das [8364-Vollmedium](https://www.microsoft.com/en-us/download/details.aspx?id=108895) als `HPCPack2019Update3-Full-v8364.zip` beziehen. [Build.ps1](../Build.ps1) übernimmt es als `v8364.zip`. Die eigenständige Update-EXE eignet sich nicht für diesen Installationsweg.
3. Die Betriebsskripte ausrollen und die geprüfte erste Zertifikatsgeneration auf allen vorgesehenen Knoten bereitstellen. Auf jedem Rechner muss dasselbe HPC-Blattzertifikat einschließlich seines privaten Schlüssels in `LocalMachine\My` liegen. Für die Schlüsselübergabe und die Prüfung vor Installation ist das [Zertifikatsmodul](../Operations/Certificate.ps1) zuständig.
4. Nur den Head installieren. Anschließend den Neustart durch die Tasksequenz ausführen und die Prüfung abwarten. Erst nach Erfolg den Head [konfigurieren](Cluster.md).
5. Die Computes mit der gleichen Zertifikatsgeneration installieren, neu starten und einzeln prüfen. Danach am Head die Knoten aufnehmen, online schalten und per Testjobs abnehmen. Der [Ablaufplan](../ConfigMgr/Plan.ps1) sieht vor den Testjobs eine eigene Abnahme `SqlMachine` als LocalSystem vor. Nach einem späteren Zertifikatswechsel erneut Bindungen, Dienste, Datenbanken und Jobs prüfen. Für eine Rotation ausschließlich die Betriebsskripte aufrufen.

## Was vor der ersten Freigabe vorhanden sein muss

| Bereich | Erwarteter Zustand |
|---|---|
| Knoten | Frische Windows Server 2025 x64 als Domänenmitglieder mit gesundem sicheren Kanal. Windows PowerShell 5.1 in 64 Bit. Kein vorhandener HPC-Dienst, keine lokale Instanz `MSSQL$COMPUTECLUSTER`. |
| Inventar | Der lokale Computername steht als Head oder Compute im freigegebenen Profil. Jeder Knotenname löst kurz und vollqualifiziert genau auf die hinterlegte IPv4-Adresse auf. Auch der SQL-FQDN hat genau eine hinterlegte IPv4-Adresse. |
| Netz | Alle drei Windows-Firewallprofile aktiv, keine ausgenommenen Schnittstellen. DNS, AD, Zeit, Zertifikatsprüfung, ConfigMgr, Übergabe und HPC-Verkehr müssen gemäß Netzplan funktionieren. Den festen TCP-Port der SQL-Instanz unter den HPC-Knoten nur für den Head öffnen. |
| Setup | Eigenes erhöhtes Domänenkonto `SetupUser` mit lokalen Administratorrechten auf den Zielknoten. Das separate `JobUser`-Konto erhält keine Installationsrechte. Das Setup akzeptiert weder das Jobkonto noch LocalSystem. |
| SQL | Dedizierte Standardinstanz `MSSQLSERVER` im Windows-Authentifizierungsmodus, im Labor SQL Server 2022. `SqlServer` bezeichnet den tatsächlichen DNS-Namen des Servers. `SqlAddress` und `SqlPort` müssen stimmen. Keine Aliase, SQL-Anmeldenamen, Azure-SQL-Endpunkte oder dynamischen Ports. |
| Vertrauen | Das SQL-Serverzertifikat muss zum FQDN passen. Auf dem Head muss die Kette auch für LocalSystem vertrauenswürdig sein. Bei lokaler Vorbereitung per Kurzname auch diesen Namen im SQL-Zertifikat berücksichtigen. Das HPC-Zertifikat und das SQL-Serverzertifikat erfüllen unterschiedliche Aufgaben. |

Der [lokale Systemcheck](../Operations/Health.ps1) prüft unter anderem die Firewallprofile und lehnt einen Listener auf TCP 9093 ab. Er erzeugt keine Firewallregeln und ersetzt keine Prüfung der tatsächlich erlaubten Quellnetze. Ein Timeout am Compute ist nur aussagekräftig zusammen mit dem erfolgreichen Zugriff des Heads auf denselben SQL-Endpunkt.

## Übergabe durch die Datenbankadministration

Der DBA bereitet die Instanz einmalig außerhalb dieser Pakete vor. Microsoft beschreibt das Vorgehen unter [Remotedatenbankserver vorbereiten](https://learn.microsoft.com/en-us/powershell/high-performance-computing/step-1-prepare-the-remote-database-servers?view=hpc19-ps). Im geprüften Vollmedium übernimmt `setup\SetupHpcDatabase.ps1` diesen Teil. Dieses Skript benötigt DBA-Rechte und `Invoke-Sqlcmd` auf der Administrationsseite. Die HPC-Knoten benötigen dafür kein PowerShell-Modul `SqlServer`.

Für die Vorbereitung sind `-HpcSetupUser` mit dem Domänenkonto, `-HeadNodeList` mit dem Head-Computerkonto einschließlich abschließendem `$` und `-ServerInstance` mit der dedizierten Zielinstanz zu belegen. `-LegacyHaMode` weglassen. Der DBA prüft **vor** der Ausführung, ob die neue Instanz frei von kollidierenden Datenbanken, Benutzern und Meldungen ist. Bei Bestandsdaten abbrechen. Das Skript kann Datenbanken, Benutzer und serverweite Fehlermeldungen verändern. Auf `-WhatIf` allein ist kein Verlass.

Zur Übergabe gehören sieben leere, online geschaltete Kataloge, ein vom Setup und Dienst unabhängiger Eigentümer sowie die HPC-Fehlermeldungen des Mediums. Im isolierten Labor waren es 23 englische Meldungen. Der DBA entzieht vor der Übergabe alle temporären Administratorrechte und dokumentiert die effektiven Berechtigungen. Die folgenden Rechte gelten jeweils **pro HPC-Datenbank**.

| Identität | Rollen | Weitere Rechte |
|---|---|---|
| `DOMÄNE\SetupUser` | `db_datareader`, `db_datawriter`, `db_ddladmin` | `EXECUTE`, `VIEW DEFINITION`, für das Setup auch `ALTER` auf Datenbankebene |
| `DOMÄNE\HEAD$` | `db_datareader`, `db_datawriter`, `db_ddladmin` | `EXECUTE`, `VIEW DEFINITION`, kein `ALTER` auf Datenbankebene |
| Computes und Jobkonto | Keine Zuweisung für dieses Paket | Kein direkter SQL-Zugriff |

Weder Setup noch Head erhalten `sysadmin` oder `db_owner`. Auch `db_ddladmin` erlaubt weitreichende Schemaänderungen. Die isolierte Instanz, der Schutz des Head-Kontos und die Beschränkung der lokalen Administratoren bleiben wichtig. Nach der Abnahme die Dauer der Setup-Berechtigungen mit dem DBA festlegen. Vor einem Entzug spätere Wartung und den im Cluster hinterlegten Installationszugang berücksichtigen.

## Was das Setup ausführt

[Install.ps1](../Setup/Install.ps1) kopiert das lokale Medium in einen geschützten Arbeitsordner. Es prüft Größe und SHA-256 des ZIP sowie Hashwerte und Microsoft-Authenticode-Signaturen von `setup.exe`, Chainer und drei x64-MSI-Dateien. Die [Referenzwerte](https://github.com/slawak/hpc-azure/blob/4a2803e5d56b68637cb98c2aa9d1be0e1fcc36d8/research/medium.md) stammen aus der Prüfung des Originalmediums. Bei abweichendem Hash keine automatische Aktualisierung zulassen. Einen geänderten Download unabhängig untersuchen.

Die Kommandozeile enthält `-Unattend -Quiet`, die lokale Rolle und `-SSLThumbprint` mit dem Fingerabdruck der bereitgestellten Generation. Die Compute-Variante verwendet `-ComputeNode:"HEAD"` mit dem konfigurierten Kurznamen und erhält keine Datenbankargumente. Der Head erhält `-HeadNode` und alle sieben folgenden Schalter.

| Setup-Schalter | Datenbank | Kontrolltabelle im Schema `dbo` |
|---|---|---|
| `-MgmtDbConStr` | HPCManagement | UserAuthorization |
| `-SchdDbConStr` | HPCScheduler | NodeCounter |
| `-RptDbConStr` | HPCReporting | AggJob |
| `-DiagDbConStr` | HPCDiagnostics | DiagnosticTests |
| `-MonDbConStr` | HPCMonitoring | tbhpcmon_MetricDefinitions |
| `-HAStorageDbConStr` | HPCHAStorage | DataTable |
| `-HAWitnessDbConStr` | HPCHAWitness | HeartBeatTable |

Beispiel für **ein** vollständiges Argument des Heads mit fiktivem Hostnamen

```text
-MgmtDbConStr:"Data Source=db.farm.example.org,1433;Initial Catalog=HPCManagement;Integrated Security=True;Encrypt=True;TrustServerCertificate=False;"
```

**Kein `tcp:` vor dem SQL-Namen.** In diesem Build zerlegt der Modellimport im Server-MSI `-hasql:` an jedem Doppelpunkt. Ein weiterer Doppelpunkt verkürzt den Zielnamen und kann erst nach teilweiser Installation auffallen. Die [Laboranalyse](https://github.com/slawak/hpc-azure/blob/4a2803e5d56b68637cb98c2aa9d1be0e1fcc36d8/mcm/Sql.md) dokumentiert die Ursache. Die Verschlüsselungs- und Zertifikatsprüfung bleibt eingeschaltet. Die Prüfabfragen kontrollieren zusätzlich den [tatsächlichen TCP-Transport und Port](https://learn.microsoft.com/en-us/sql/t-sql/functions/connectionproperty-transact-sql).

Vor dem Prozessstart muss das Setupkonto in allen sieben Katalogen den richtigen Server, Login, Datenbankbenutzer, die benötigten Rechte und einen leeren Objektbestand nachweisen. Der Compute prüft stattdessen, dass er keine TCP-Verbindung zum SQL-Ziel herstellen kann. Die Installation der HPC-Schemata erfolgt durch das Head-Setup. Bis zur Abnahme dürfen keine konkurrierenden Veränderungen am SQL-Server stattfinden.

## Neustart und technische Abnahme

Das Setup akzeptiert nur die Exitcodes `0` und `3010`. Es setzt anschließend `CertificateValidationType` als DWORD auf `2` in beiden Registry-Ansichten. Diese Stufe prüft Ausstellervertrauen und Namen. Eine Umgebungsvariable `CCP_CONFIG_CertificateValidationType` im Maschinen-, Benutzer- oder Prozesskontext des ausführenden Kontos führt zum Abbruch. Die Tasksequenz startet den Knoten bei einer Erstinstallation auch nach Code `0` neu. Keinen weiteren Setup-Aufruf als Neustartprüfung einplanen.

Für die lokale Diagnose kann ein Administrator den lesenden Teil im bereits freigegebenen, signierten Operations-Verzeichnis ausführen. Für die vollständige Head-Abnahme muss die Tasksequenz die Prüfung im Kontext LocalSystem ausführen. Die manuelle Variante als Setupkonto prüft nur dessen eigenen SQL-Zugriff.

```powershell
. .\Common.ps1
. .\Operations\Health.ps1
$cluster = Read-HpcJson (Join-Path $PWD 'Cluster.json')
Assert-HpcProfile $cluster
$isHead = $env:COMPUTERNAME -eq $cluster.Head
Invoke-HpcHealth -Cluster $cluster -VerifySql:$isHead
```

- **Jeder Knoten** muss die richtige Domänenrolle, HPC-Rolle, aktive Bindung, Validierungsstufe 2 und Firewallprofile besitzen. `HpcScheduler.exe` auf dem Head bzw. `HpcNodeManager.exe` auf dem Compute muss die Dateiversion `6.3.8364.0` melden. Die MSI-Produktversion kann dabei `6.3.8328.0` lauten. Die Rollen-Dienste und auf dem Head zusätzlich `HpcManagement` müssen laufen. Die gesonderte Zertifikatsprüfung vergleicht die Bindung mit der beauftragten Generation.
- **Head unter SYSTEM** muss `Machine=True`, `Databases=7` und `Persisted=True` liefern. Die Prüfung liest die Verbindung zu `HPCHAStorage` aus `HKLM\SOFTWARE\Microsoft\HPC\Security\HAStorageDbConnectionString` und sechs weitere Einstellungen aus `HPCHAStorage.dbo.DataTable`. Sie prüft jeden Zielkatalog samt charakteristischer Tabelle. Eine Stichprobe ordnet mindestens eine aktive SQL-Verbindung einem laufenden HPC-Dienst zu. Für die Identität jeder einzelnen Dienstsitzung ist eine zusätzliche DBA-Prüfung nötig.
- **Compute** muss den richtigen Head melden und den negativen SQL-Test bestehen. `Databases=0` und `Persisted=False` sind hier beabsichtigt.

## Fehlerbehandlung und Wiederholung

`installation.json` liegt im geschützten lokalen Statusordner. Das Paket reserviert die Datei exklusiv vor dem Start des Installers. Sie enthält Knoten, Rolle, Generation, Zertifikatskennung, Bootzeit und Ergebnis. Sie enthält keine Schlüssel oder Anmeldedaten.

| Befund | Sichere Fortsetzung |
|---|---|
| Vorprüfung fehlgeschlagen, kein Setup begonnen | DNS, Kette, Rechte, Medienhash und SQL-Bestand prüfen. Bei endgültigem Fehler den offenen Plan und die tatsächlich erreichten Schritte abgleichen. Ein korrigierter Vorabtest entsperrt die Bereitstellung nicht. |
| `Code=-1`, beschädigte Datei oder unklares Setup-Ergebnis | Anhalten. ConfigMgr- und Setup-Protokolle sichern. Dienste und alle sieben Kataloge mit dem DBA untersuchen. Keine Datei löschen, um eine Wiederholung zu erzwingen. Im Labor aus frischem Zustand neu aufbauen. |
| `0` oder `3010`, identische Bootzeit | Die native Fortsetzung der ursprünglichen Tasksequenz abwarten. Ist sie bereits fehlgeschlagen, zuerst den Zustand abgleichen. Keinen weiteren Neustart auf Verdacht auslösen. |
| Neustart erfolgt, Verify fehlgeschlagen | Dienste, Bindung, Bootzeit und SQL mit den lesenden Diagnosen aus [Setup, Kapitel 8](Betrieb-Setup.md) prüfen. Die ursprüngliche Sequenz- und Bereitstellungs-ID bleibt verbindlich. Ein vorhandener Phasenmarker sperrt eine Wiederholung. Weder eine neue Verify-Sequenz zuweisen noch Setup wiederholen. |
| Andere Generation oder abweichende Installation | Auftrag stoppen, Inventar und Bereitstellungsstand abgleichen. Für einen Zertifikatswechsel den [Rotationsablauf](NodeCert.md) verwenden. |

## Offline-Test

Vom Stamm des Paketverzeichnisses aus `pwsh -NoProfile -File ./tests/Setup.Tests.ps1` starten. Der [Test](../tests/Setup.Tests.ps1) erzeugt und liest echte Verbindungszeichenfolgen und lokale Statusdateien. Er simuliert die Windows-Dienste, die SQL-Antworten, den Zertifikatsspeicher und den Installer. Ein gekürztes Archiv muss bereits vor dem Entpacken scheitern.

Unter Windows lassen sich zusätzlich das fertige Paketmedium, fünf Komponenten-Hashes und deren Microsoft-Signaturen ohne Installerstart prüfen. Ein temporäres Verzeichnis nimmt die ZIP-Kopie und entpackten Dateien auf.

```powershell
powershell.exe -NoProfile -File .\tests\Setup.Tests.ps1 -MediaPath C:\Release\Setup\v8364.zip
```

Windows-Authentifizierung, tatsächliche SQL-Abfragen, Neustarts und Dienstverbindungen müssen im nächsten ConfigMgr-Lauf mit der gebauten Paketrevision nachgewiesen werden.
