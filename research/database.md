# Azure SQL Database für das HPC-Labor

Der Versuch verwendet einen eigenen logischen Server mit sieben Azure-SQL-Einzeldatenbanken. Die Abgrenzung zu SQL Managed Instance ist wichtig. Die Konfiguration in [sql.tf](../infra/sql.tf) prüft den Datenbankdienst ohne eigene Instanzverwaltung. Sie testet weder Windows-Logins eines klassischen SQL Servers noch ein selbst ausgestelltes SQL-Serverzertifikat. Die Zertifikatsrotation dieses Labors betrifft die HPC-Knoten. Die TLS-Identität am Datenbankendpunkt verwaltet Azure.

## Kataloge und Last

Der [HPC-Leitfaden zur Kapazitätsplanung](https://learn.microsoft.com/en-us/powershell/high-performance-computing/database-capacity-planning-and-tuning-for-microsoft-hpc-pack?view=hpc19-ps) sieht beide HA-Kataloge ausdrücklich auch für einen einzelnen Head vor. Der [Vorbereitungsleitfaden für Remote-Datenbanken](https://learn.microsoft.com/en-us/powershell/high-performance-computing/step-1-prepare-the-remote-database-servers?view=hpc19-ps) gibt für die ersten fünf Kataloge DTU-Untergrenzen an. Das Labor setzt diese mit den entsprechenden [Azure-DTU-Stufen](https://learn.microsoft.com/en-us/azure/azure-sql/database/resource-limits-dtu-single-databases) um. Für die beiden HA-Kataloge fehlt eine Angabe in der DTU-Tabelle. Das Labor verwendet deshalb versuchsweise jeweils S0.

| Katalog | Setup-Argument | DTU | Tabellenprobe laut 8364 |
|---|---|---:|---|
| HPCManagement | `-MgmtDbConStr` | 20 | UserAuthorization |
| HPCScheduler | `-SchdDbConStr` | 100 | NodeCounter |
| HPCReporting | `-RptDbConStr` | 20 | AggJob |
| HPCDiagnostics | `-DiagDbConStr` | 10 | DiagnosticTests |
| HPCMonitoring | `-MonDbConStr` | 20 | tbhpcmon_MetricDefinitions |
| HPCHAStorage | `-HAStorageDbConStr` | 10 | DataTable |
| HPCHAWitness | `-HAWitnessDbConStr` | 10 | HeartBeatTable |

Die sieben Preispositionen bleiben bei ausgeschalteten VMs bestehen. Selbst für zwei Compute Nodes ist das keine kostenlose Konfiguration. Die Tabellenprobe deckt einen fehlenden oder vertauschten Katalog ab. Sie ersetzt weder eine vollständige Schema- noch eine Versionsprüfung.

## Anmeldung und Rechte

1. Der über Terraform eingetragene [Microsoft-Entra-Administrator](https://learn.microsoft.com/en-us/azure/azure-sql/database/authentication-aad-configure) ist die Identität des ausführenden Operators. Dieser Principal muss beim Aufbau und beim Bezug des Azure-SQL-Tokens übereinstimmen. Das Token für `https://database.windows.net/` wird auf dem Head nur in der Phase `Prepare` verwendet. Bei zeitlich verschobenem Start ein frisches Token beziehen. Zugriff auf den Head, auf privilegierte Run Commands und den Controller entsprechend beschränken.
2. [Database.ps1](../src/guest/Database.ps1) fordert die systemseitig zugewiesene Identität von HN01 per [IMDS](https://learn.microsoft.com/en-us/entra/identity/managed-identities-azure-resources/how-to-use-vm-token) unter ihrer **Objekt-ID** an. Für die SID eines externen SQL-Benutzers vom Typ E braucht ein Dienstprinzipal die **Client-ID**. Sie stammt aus den IMDS-Metadaten oder der vom Controller aufgelösten Identität. Sind beide bekannt, müssen sie übereinstimmen. Lesbare Tokenfelder werden nur auf Widersprüche geprüft. Der SQL-Dienst authentifiziert die Tokens. Ohne belegte Client-ID stoppt der Ablauf.
3. Der Operator prüft alle sieben Kataloge auf vorhandene Schemaobjekte und Namenskonflikte. Anschließend wird der enthaltene Benutzer `hpc_head` über [CREATE USER mit expliziter SID](https://learn.microsoft.com/en-us/sql/t-sql/statements/create-user-transact-sql?view=azuresqldb-current) in jeder Datenbank eingerichtet. Die GUID wird in der Bytefolge von SQL Server als 16-Byte-Wert kodiert. Das vermeidet einen namensbasierten Graph-Lookup durch den SQL-Server. Jede Datenbank hat eine eigene Transaktion. Eine fehlgeschlagene Serie kann also einzelne bereits eingerichtete Benutzer hinterlassen. Die Wiederholung ist nur bei unverändert leeren Katalogen und identischem Mapping vorgesehen.
4. Rechte folgen dem [HPC-Leitfaden für die SQL-Authentifizierung](https://learn.microsoft.com/en-us/powershell/high-performance-computing/modify-hpcpack-sqlauth-usermanaged-identity?view=hpc19-ps) und dem Rollenabschnitt in `setup/AddDbUserForHpcSetupUser.sql`. Vergeben werden db_datareader, db_datawriter, db_ddladmin, ALTER, EXECUTE und VIEW DEFINITION. Der Benutzer erhält keine Mitgliedschaft in db_owner. Die Berechtigungen bleiben weitreichend. Auf HN01 kann vom Gast aus auf die VM-Identität zugegriffen werden. Darum keine fremden Jobs auf dem Head ausführen. Die vom Hersteller ausgelieferten Skripte für klassische Windows-Logins werden hier nicht ausgeführt.
5. Die SQL-Probe öffnet alle sieben Verbindungen separat mit dem Token von HN01. Sie prüft Benutzer, Katalog, Rollen und Berechtigungen. Unmittelbar vor dem Start von setup.exe auf HN01 wiederholt `Test-LabEmptyDatabases` die DNS- und Identitätsprüfung sowie die lesenden Zugriffs- und Leerheitsprüfungen. So stoppt die Installation auch dann, wenn nach `Prepare` bereits Schemaobjekte angelegt wurden. Diese Prüfung sperrt die Datenbanken nicht gegen gleichzeitige Änderungen. Nach dem HPC-Setup prüft `Verify` zusätzlich eine Tabelle pro Katalog und alle sieben gespeicherten Verbindungen entsprechend der [HPC-Migrationsanleitung](https://learn.microsoft.com/en-us/powershell/high-performance-computing/migrate-database-server-step-by-step-guide?view=hpc19-ps). Der erste Wert steht auf dem Head unter `HKLM:\SOFTWARE\Microsoft\HPC\Security`. Die sechs weiteren stehen in `HPCHAStorage.dbo.DataTable`. Niemals diese Werte unbereinigt in CI-Logs ausgeben.

## Spezielle Annahme der Version 8364

Microsoft Learn dokumentiert die *Umstellung* auf eine benutzerseitig zugewiesene Managed Identity. Im 8364-Installationsmedium enthält `setup/HpcSetupChainer.exe` eine Verbindungsvorlage mit `UID=AnyString` und `Authentication=Active Directory Interactive`. Die zugehörige Datei `HpcSetupChainer.exe.config` registriert hierfür in den Zeilen 6 bis 10 den Anbieter `Microsoft.Azure.Services.AppAuthentication.SqlAppAuthenticationProvider`. Dieses Labor verbindet diese Befunde mit einer systemseitig zugewiesenen Identität. **Dass die Neuinstallation und sämtliche Dienste diese Konfiguration ohne Dialog akzeptieren, ist erst auf Windows in Azure nachweisbar.**

Die Verbindungsvorlagen sind ausschließlich für HPC vorgesehen. Sie enthalten keine Kennwörter oder Zugriffstokens. Der separate Prüftreiber verwendet die AccessToken-Eigenschaft von System.Data.SqlClient. Eine erfolgreiche Probe allein belegt deshalb noch keine funktionsfähige Authentifizierung durch die HPC-Dienste. Die Funktionsabnahme erfordert zusätzlich den Dienststart und die Jobausführung.

Für [Private Link](https://learn.microsoft.com/en-us/azure/azure-sql/database/private-endpoint-overview) bleibt der öffentliche logische Servername im Verbindungsstring. Die DNS-Auflösung muss genau die private IP aus Terraform liefern. Die Erkennung im HPC-Setup erwartet einen Namen mit passendem DNS-Suffix. Die Setup-Argumente enthalten darum keinen angehängten Port. Die gesonderte SQL-Probe verbindet explizit mit TCP 1433. Die Proxy-Richtlinie begrenzt die benötigten Ports und kann Leistung kosten. Beide Pfade verlangen Verschlüsselung und Zertifikatsprüfung. Die Kontrolle der gespeicherten Optionen ist absichtlich streng. Zusätzliche Optionen oder Umformatierungen im Installer können eine manuelle Prüfung erforderlich machen.

## Diagnose im isolierten Labor

| Ergebnis | Bedeutung und nächster Schritt |
|---|---|
| 51000 oder 51001 | Falscher Dienst oder bestehende Schemaobjekte. Ziel prüfen und niemals auf Bestandsdaten erneut installieren. |
| 51002 oder 51003 | SID-Konflikt oder db_owner. Zuordnung, Objekt-ID und Client-ID klären. |
| 51004 oder 51005 | Unerwarteter Principal, Katalog oder Berechtigung. Rollen pro Katalog mit dem Operator prüfen. |
| 51006 | Erwartete Tabelle fehlt. Setup-Log, tatsächliche Tabellen und Build untersuchen. |
| 18456 | Anmeldeproblem. Tenant, Entra-Administrator, Tokenziel, Gültigkeit und Zuordnung kontrollieren. |
| Keine Verbindung oder kein Wert | Private DNS, NSG, TLS, Endpoint-Bereitschaft und die lokal gespeicherten Schlüssel prüfen. Keine automatische Rechteerweiterung. |

## Offline-Test

[Database.Tests.ps1](../tests/Database.Tests.ps1) ersetzt IMDS, SQL und Registry durch lokale Testfunktionen. Der Test deckt die Zuordnung aller sieben Argumente, SID-Bytefolge, DNS-Abbruch, Trennung der Tokens, Vorabprüfung vor jeder Änderung, falsche Kataloge und unerwünschte TLS-Optionen ab.

```powershell
pwsh -NoProfile -File ./tests/Database.Tests.ps1
```

Der optionale Syntaxlauf verwendet die DLL `lib/net8.0/Microsoft.SqlServer.TransactSql.ScriptDom.dll` aus [Microsoft ScriptDom 180.154.0](https://www.nuget.org/packages/Microsoft.SqlServer.TransactSql.ScriptDom/180.154.0). Das Skript kontrolliert vor dem Laden ihren SHA-256-Wert. Beim lokalen Test akzeptierte der TSql170Parser im Modus SqlAzure alle 22 unterschiedlichen Batches. Der Parser kontrolliert die Grammatik. Berechtigungen und Semantik muss der reale Dienst prüfen.

```powershell
pwsh -NoProfile -File ./tests/Database.Tests.ps1 -ScriptDomDll ./lib/net8.0/Microsoft.SqlServer.TransactSql.ScriptDom.dll
```
