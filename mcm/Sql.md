# SQL für HPC über Configuration Manager

Der Task `SqlInit` führt das DBA-Skript des 8364-Vollmediums lokal auf SQL01 aus. Es richtet sieben leere Datenbanken und die Windows-Zugänge ein. Erst das HPC-Setup auf HN01 erstellt das Anwendungsschema. CM01 verwaltet die Verteilung und hat eine eigene SQL-Instanz für die Site.

## Vorbereitung und Ablauf

1. SQL01 gemäß [Site-Aufbau](site/) mit einer eigenen SQL-Server-2022-Standardinstanz `MSSQLSERVER` bereitstellen. Auf SQL01 Shared Memory und TCP 1433 aktivieren. Den DNS-Namen `SQL01.hpc.test` und die private Adresse `10.77.0.7` prüfen. Das TLS-Zertifikat braucht beide Namen `SQL01.hpc.test` und `SQL01`. SQL01 und HN01 müssen der Kette vertrauen. Vom Labornetz nur HN01 den Zugriff auf TCP 1433 erlauben.
2. Auf SQL01 das geprüfte [SqlServer-Modul der Reihe 22](https://learn.microsoft.com/en-us/powershell/module/sqlserver/invoke-sqlcmd?view=sqlserver-ps) für alle Benutzer in Windows PowerShell 5.1 installieren. Die Tasksequenz lädt weder Module noch Installationsmedien aus dem Internet. Das Modul muss auch für LocalSystem verfügbar sein. Das DBA-Skript nutzt `Invoke-Sqlcmd`.
3. Vor der Freigabe von `SqlInit` mit dem lokalen SQL-Administrator auf SQL01 die Site-Phase `EnableSqlInit` ausführen. Sie gewährt dem lokalen Systemkonto vorübergehend `sysadmin`. In diesem Zeitfenster können auch andere SYSTEM-Prozesse auf SQL01 die Instanz verwalten. Ausschließlich isolierte, frische Laborinstanzen verwenden. Den Zugriff des MCM-Administrators entsprechend schützen.
4. Über den Koordinator nur die vorgesehene Sequenz starten. Die [SQL-Funktionen](guest/Sql.ps1) prüfen die lokale Instanz und lehnen vorhandene Anwendungsdatenbanken, HPC-Logins und benutzerdefinierte SQL-Meldungen ab. Das [Microsoft-Skript](https://learn.microsoft.com/en-us/powershell/high-performance-computing/step-1-prepare-the-remote-database-servers?view=hpc19-ps) läuft einmal mit festem Ziel `lpc:SQL01`, Setupkonto `HPCLAB\hpcsetup` und Headkonto `HPCLAB\HN01$`. Keine freie Eingabe von SQL-Code, Konten oder Servernamen. Die sieben Datenbanken verwenden die Standardpfade des Mediums beim Speicherort von `master.mdf`.
5. Auf SQL01 den Beleg für sieben leere Kataloge und `dba_revoked=true` kontrollieren. Die Sequenz überträgt den Besitz der sieben Datenbanken an den standardmäßig deaktivierten Login `sa`, prüft beide Identitäten über `EXECUTE AS LOGIN` und entzieht LocalSystem die SQL-Administratorrolle in einem `finally`-Block. Eine neue Verbindung prüft das Ergebnis. Der Operator bestätigt den Entzug mit der Site-Phase `RevokeSqlInit`. Auch bei Abbruch, Timeout oder fehlendem Beleg sofort lokal ausführen.
6. Erst danach HN01 freigeben. Dessen Installationskonto testet Zugriffe und leeren Zustand aller sieben Kataloge unmittelbar vor Setup. Nach Setup und Rotation führt `Verify` auf dem Head die Tabellen- und Verbindungsprüfungen durch. `SqlMachine` wiederholt sie nach den Jobs unter LocalSystem, das sich über das Netzwerk mit dem tatsächlichen Computerkonto anmeldet.

**Bei Teilfehlern anhalten.** Das DBA-Skript umfasst mehrere Sitzungen und Änderungen auf Instanzebene. Bei einer Unterbrechung können Eigentümerrechte, einzelne Benutzer, Meldungen oder Datenbanken zurückbleiben. Als lokaler SQL-Administrator die Rechte und Eigentümer kontrollieren. Den Laboraufbau anschließend verwerfen und frisch bereitstellen. Die Variante enthält keine automatische Datenlöschung oder Reparatur. Bei Wiederaufnahme nach einem bestätigten Schritt überspringt der Koordinator den bereits abgeschlossenen Task. Ein direkter erneuter Aufruf auf vorhandenen Datenbanken wird blockiert.

## Besonderheiten des Vollmediums 8364

- Auf SQL01 muss die lokale Sitzung Shared Memory und die effektive Identität `NT AUTHORITY\SYSTEM` melden. Bei NTLM kann SQL Server als ursprüngliche Identität `HPCLAB\SQL01$` ausweisen. Nur diese beiden Werte sind für die lokale Sitzung zulässig. Der unabhängige Entzug prüft dieselben Bedingungen.
- Das geprüfte Modul 22.4.5.1 enthält Dateien mit zwei unterschiedlichen Microsoft-Signierern. Unter `AllSigned` prüft die Aufgabe die Signaturen und SHA-256-Fingerabdrücke und ergänzt fehlende Herausgeber nur im Benutzerprofil von SYSTEM. Sie entfernt ihre eigenen Einträge im Aufräumpfad. Nach einem Prozessabbruch den Herausgeberspeicher kontrollieren.
- Für das Setup `SQL01.hpc.test,1433` ohne Protokollpräfix verwenden. Der Modellimport im Server-MSI zerlegt `-hasql:` an jedem Doppelpunkt. Ein zusätzliches `tcp:` schneidet die Adresse ab. Die Prüfung kontrolliert den tatsächlichen Transport TCP und Port 1433 sowie weiterhin Verschlüsselung, Zertifikatsprüfung und Windows-Anmeldung.

## Prüfumfang

| Zeitpunkt | Geprüftes Ergebnis |
|---|---|
| Vor DBA-Ausführung | SHA-256 des ZIP, Signaturen, SHA-256 von `SetupHpcDatabase.ps1` und vier referenzierten SQL-Dateien, zulässige Instanz und frischer Bestand |
| Nach DBA-Ausführung | Alle sieben Kataloge online und leer, 23 englische HPC-Fehlermeldungen, richtige Benutzer und Rollen, temporäre Rechte entzogen |
| Vor und nach HPC-Setup | Windows-Authentifizierung und TLS für alle sieben Verbindungen, nur das Setupkonto hat die zusätzliche Berechtigung `ALTER` auf Datenbankebene |
| Nach Setup und Zertifikatswechsel | Je eine bekannte Tabelle pro Katalog sowie die gespeicherten Werte aus Registry und `HPCHAStorage.dbo.DataTable` |
| Nach dem Sweep je Generation | Alle sieben Zugriffe als Head-Computer, mindestens ein laufender HPC-Dienst mit aktiver TCP-Verbindung zu SQL01 |

Die [Katalogzuordnung aus Run 07](../src/guest/Database.ps1) bleibt unverändert. Nur der MCM-Gastprozess ersetzt die Übergabe der Verbindungszeichenfolgen und die Vorprüfung. Die SQL-Benutzer für Setup und Head erhalten entsprechend dem Medium `db_datareader`, `db_datawriter`, `db_ddladmin`, `EXECUTE` und `VIEW DEFINITION`. Beide bleiben außerhalb von `db_owner` und `sysadmin`. Der Test umfasst keine gesonderte Reporting-Gruppe.

Die Dienststichprobe korreliert lokale HPC-Prozess-IDs mit Verbindungen zu SQL01. Die genaue Login-SID jeder bestehenden SQL-Dienstsitzung ist damit offen. Für eine solche Abnahme eine gesonderte DBA-Stichprobe auf SQL01 durchführen. Die Variante gewährt dem HPC-Dienst keine zusätzlichen serverweiten DMV-Rechte. Die [gespeicherten Verbindungen](https://learn.microsoft.com/en-us/powershell/high-performance-computing/migrate-database-server-step-by-step-guide?view=hpc19-ps) bleiben aus dem Beleg ausgeschlossen.

## Offline-Test

Vom Repository-Stamm aus starten. Für den optionalen Syntaxlauf die [in den bisherigen Datenbanktests verwendete ScriptDom-DLL](../research/database.md#offline-test) und das [Originalmedium](../research/medium.md) lokal bereitstellen. Der Test liest die Dateien im Archiv und führt keinen Bestandteil daraus aus.

```powershell
pwsh -NoProfile -File ./mcm/tests/Sql.Tests.ps1

pwsh -NoProfile -File ./mcm/tests/Sql.Tests.ps1 `
    -MediaPath ./HPCPack2019Update3-Full-v8364.zip `
    -ScriptDomDll ./lib/net8.0/Microsoft.SqlServer.TransactSql.ScriptDom.dll
```

Der [Test](tests/Sql.Tests.ps1) simuliert Datenbank, Paketübergabe und Betriebssystem. Die tatsächliche TLS-Anmeldung, die SQL-Rollen, das Verhalten von `Invoke-Sqlcmd` im Clientkontext und der abschließende Entzug der DBA-Rechte erfordern den Windows-Lauf.
