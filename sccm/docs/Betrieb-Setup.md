# Betriebshandbuch · Setup

**Microsoft HPC Pack 2019 Update 3 · Build 6.3.8364.0 · Windows Server 2025**

Dieses Handbuch begleitet die Neuinstallation mit einem Head und zwei bis acht Compute-Knoten über Microsoft Configuration Manager (MCM). Es richtet sich an die Verantwortlichen für Windows, SQL Server, Netz, MCM und HPC. Die frühere Bezeichnung SCCM findet sich noch im Verzeichnisnamen `sccm`.

**Eine Installation ist abgenommen, wenn jeder Knoten nach dem Neustart seine Rolle und Zertifikatsbindung nachweist, der Head alle sieben SQL-Datenbanken erreicht und die Testjobs unter dem vorgesehenen Benutzer erfolgreich rechnen.** Für eine Produktionsfreigabe kommen die standortspezifischen Nachweise für Netz, Sicherheit, Sicherung und Wiederherstellung hinzu.

Für einen reinen HPC-Client gilt das [gesonderte Betriebshandbuch](Betrieb-Client.md). Der Client gehört in eine eigene Sammlung und erhält keines der drei Clusterpakete.

## 1. Auftrag und Verantwortlichkeiten

Das Paket **Setup** installiert die HPC-Rolle auf einem vorhandenen Domänenserver. Das Paket **Operations** stellt das Zertifikat bereit, konfiguriert den Cluster und prüft das Ergebnis. **Management** erzeugt die Aufträge und koordiniert ihre Verteilung. Für die spätere Zertifikatsrotation wird das Installationsmedium nicht mehr benötigt.

| Verantwortlich | Vor der Installation zu übergeben |
|---|---|
| Windows und AD | Frische Mitgliedsserver, Domänenkonten, DNS und Gruppenrichtlinien, dokumentierte lokale Rechte |
| Datenbankadministration | Dedizierte Instanz, sieben leere Kataloge, geprüfte Rechte, TLS und Sicherungskonzept |
| Netz und PKI | Erlaubte Verbindungen je Richtung, Sperrlisten und Vertrauensketten, freigegebene Zertifikatsgeneration |
| MCM-Administration | Zugeordnete Clients, freigegebene Einzelsammlungen, Verteilungspunkt, signierte Pakete und Zeitfenster |
| HPC-Betrieb | Bestätigtes Inventar, freigegebener Installationsplan, Protokollierung und fachliche Abnahme |

Der hier beschriebene Weg setzt eine neue Umgebung voraus. Er erstellt weder eine Domäne noch SQL Server, eine Zertifizierungsstelle oder eine MCM-Site. Für ein bestehendes HPC-System, eine Migration, mehrere Heads oder ein In-place-Upgrade ist ein eigener Änderungsplan erforderlich.

### Ablauf in einem Wartungsfenster

1. Alle Mitglieder und den SQL-Endpunkt prüfen. Den leeren Datenbankbestand vom DBA bestätigen lassen.
2. Die drei Pakete aus derselben Freigabe veröffentlichen. Das erste HPC-Zertifikat und die Aufträge über Management bereitstellen.
3. Auf allen Knoten Operations einrichten und die Zertifikatsgeneration mit `Stage` einspielen. Bei einem Fehler vor dem ersten Installer anhalten.
4. Den Head installieren, durch die Tasksequenz neu starten und prüfen. Anschließend die Enterprise-Topologie und die HPC-Berechtigungen konfigurieren.
5. Die Computes einzeln installieren, neu starten und prüfen. Auf allen Mitgliedern `Check` sowie auf dem Head `SqlMachine` ausführen lassen.
6. Erst danach die Computes aufnehmen und freigeben. Die vier Jobprüfungen und alle Belege auswerten.

Der [Entwurf](Design.md) erläutert die Vertrauensgrenzen. Das [Handbuch Management](Betrieb-Management.md) beschreibt Paketfreigabe, Zertifikatserzeugung und Koordination. Das [Handbuch Operations](Betrieb-Operations.md) behandelt die Betriebsschritte auf den Knoten, den Zertifikatswechsel und den Rückfall.

## 2. Server, Konten und Identitäten vorbereiten

### 2.1 Inventar und Systemzustand

Die folgenden Beispiele verwenden [Cluster.json](../examples/Cluster.json). Für die Zielgröße mit acht Computes stehen [Cluster-8.json](../examples/Cluster-8.json) und [Site-8.json](../examples/Site-8.json) bereit. Alle Adressen, Fingerabdrücke und MCM-IDs sind Musterwerte. Ersetzen Sie diese durch die unabhängig bestätigten Werte des Standorts.

| Funktion | Beispiel | Sollzustand |
|---|---|---|
| Head | `HN01`, `10.77.0.10` | Eine eindeutig über die Profiladresse zuordenbare aktive Netzwerkkarte, SQL-Zugriff |
| Compute | `CN01` und `CN02`, `10.77.0.11` und `.12` | Eigene Domänencomputer, kein direkter SQL-Zugriff |
| SQL | `SQL01.hpc.test`, `10.77.0.7` | Dedizierte Standardinstanz, fester TCP-Port 1433 |
| Verwaltung | `OPS01` | MCM-Konsole und geschützte Werkzeuge, keine HPC-Knotenrolle |
| Site und Austausch | `CM01.hpc.test` | Im Beispiel auch Verteilungspunkt und SMB-Server. Rechte für Quellen, Aufträge und Belege getrennt vergeben. |

Alle HPC-Server benötigen ein vollständig installiertes Windows Server 2025 x64 mit aktuellen freigegebenen Patches und Windows PowerShell 5.1 in 64 Bit. Microsoft nennt für [Build 8364](https://www.microsoft.com/en-us/download/details.aspx?id=108895) mindestens 4 GB RAM und 50 GB Speicherplatz für das Setup. Berücksichtigen Sie zusätzlich den MCM-Clientcache, eine zweite lokale ZIP-Kopie, die entpackten Dateien und die Protokolle. Dimensionieren Sie Head und Computes entsprechend der späteren Last.

Schließen Sie ausstehende Windows-Neustarts vor der Freigabe ab. Prüfen Sie die Uhrzeit, die Erreichbarkeit der Domäne und das Fehlen früherer HPC-Rollen. Das Profil erwartet für jeden Knoten genau eine freigegebene IPv4-Adresse, sowohl bei Abfrage des Kurznamens als auch des vollqualifizierten Namens. Für SQL gilt diese Vorgabe für den vollqualifizierten Namen. Mehrere DNS-Antworten, Aliase für die SQL-Instanz und dynamische Ports passen nicht zu diesem Profil. Ändern Sie bei Abweichungen die Planung und prüfen Sie die Umgebung erneut. Eine pauschale Deaktivierung von IPv6 ist dafür nicht erforderlich.

### 2.2 Wer darf was?

| Identität | Aufgabe und erforderliche Rechte |
|---|---|
| `HPCLAB\hpcsetup` | Konto `SetupUser` mit lokalen Administratorrechten auf den HPC-Knoten, Recht zur Anmeldung als Stapelverarbeitungsauftrag und den SQL-Rechten aus Abschnitt 4. Keine entgegenstehende Verweigerungsrichtlinie. Auch nach der Einrichtung für die vorgesehenen Verwaltungs- und Prüfschritte erforderlich. |
| `NT AUTHORITY\SYSTEM` | Führt die MCM-Tasksequenz aus, liest den gerätebezogenen Auftrag, prüft Zertifikate und startet befristete Aufgaben. Auf dem Head verwendet es gegenüber SQL das Domänencomputerkonto. |
| `HPCLAB\HN01$` | Zugriff der Head-Dienste auf genau die HPC-Kataloge. Das abschließende Dollarzeichen gehört zum Kontonamen. |
| `HPCLAB\CN01$` und weitere Computes | Jeweils Zugriff auf das eigene Auftrags- und Belegverzeichnis. Keine SQL-Anmeldung für diesen Zweck. |
| `HPCLAB\hpcjob` | Eigenes `JobUser`-Konto. Es erhält die direkte HPC-Rolle `User`. Keine lokalen Administrationsrechte und keine SQL-Rechte. |
| Betreiber und Herausgeber | Freigabe und Veröffentlichung trennen. Nur die genehmigten MCM-Sammlungen, Quellen, Werkzeuge und Journale zugänglich machen. |

Halten Sie die Zahl lokaler Administratoren klein. Administratoren auf einem Zielknoten können auf sensible Vorgänge und lokal verwendete Schlüssel einwirken. Das Setupkonto und das Head-Computerkonto dürfen weder `sysadmin` noch `db_owner` sein. Für den Jobbenutzer zusätzlich indirekte Rechte über AD-Gruppen prüfen. Das Paket kontrolliert die direkte HPC-Mitgliedschaft.

### 2.3 Zertifikate und Vertrauen

Unterscheiden Sie die technischen Identitäten schon im Änderungsauftrag.

- **Codesignatur** sichert die PowerShell-Dateien. Die Herausgeber und ihre Ketten müssen für die ausführenden Konten und die Maschinen vertrauenswürdig sein. Richtlinien und Anwendungskontrolle vor der Verteilung mit `AllSigned` prüfen.
- **Auftragssignatur und Transport** schützen die Aufträge. Pro Knoten wird ein eigener Empfängerschlüssel benötigt. Die öffentlichen SHA-256-Werte binden Aussteller des Auftrags und Empfänger an das freigegebene Profil.
- **HPC-Kommunikation** verwendet auf allen Mitgliedern dieselbe Zertifikatsgeneration mit privatem Schlüssel in `LocalMachine\My`. Zulässig sind der vorbereitete selbstsignierte Laborweg, die Unternehmens-CA und die im Management-Handbuch beschriebenen externen Zertifikate. Bei einer CA müssen Vertrauenskette, Aussteller, Namen und Sperrprüfung passen. Bei einem selbstsignierten Zertifikat wird genau das freigegebene Blatt lokal als Vertrauensanker benötigt.
- **SQL-TLS** schützt die Datenbankverbindung. Das Serverzertifikat muss zum konfigurierten FQDN passen. Auf dem Head muss die Kette auch unter LocalSystem vertrauenswürdig sein. Bei lokaler Vorbereitung per Kurzname diesen Namen ebenfalls berücksichtigen.

Es gehören keine Kennwörter, PFX-Dateien oder privaten Schlüssel in die Paketquelle, in Tasksequenzvariablen oder in das Betriebsprotokoll. Prüfen Sie vor der ersten Freigabe die geplante Restlaufzeit `MinDays` und die Erreichbarkeit der benötigten Zertifikatsdienste.

## 3. Netzwerk und Firewall abnehmen

Die Tabellen nennen **Zielports**. Beschränken Sie Quellen auf die benötigten Geräte oder Rollen. Die Angaben sind eine Arbeitsgrundlage für das Enterprise-Netz. Welche Regeln tatsächlich nötig sind, hängt von den aktivierten Diensten, MCM-Einstellungen und Anwendungen ab. Gleichen Sie externe Filter, Gruppenrichtlinien und die lokal wirksamen Windows-Regeln ab.

### 3.1 Infrastruktur

| Quelle und Ziel | Protokoll und Zielport | Zweck |
|---|---|---|
| Domänenmitglieder zu DNS und Domänencontrollern | TCP und UDP 53, 88, 389, 464. UDP 123. TCP 135, 445, je nach Standort 3268 sowie dynamisches RPC typischerweise TCP 49152–65535 | DNS, Kerberos, LDAP, Kennwortwechsel, Zeit, RPC, Gruppenrichtlinien und globaler Katalog. Nur zu den zuständigen AD-Diensten. |
| Separater HPC-Client zum Head | Im Labor TCP 5999 für drei Jobübermittlungen beobachtet | [Client, Abschnitt 2](Betrieb-Client.md) beschreibt weitere Prüfkandidaten, PKI und Sperren. Kein direkter Zugriff auf Computes oder SQL. |
| Head zu SQL | TCP `SqlPort`, im Beispiel 1433 | Verschlüsselte Windows-Anmeldung. Für die feste Adresse ist keine dynamische Instanzauflösung vorgesehen. |
| Computes zu SQL | TCP `SqlPort` gesperrt | Die negative Verbindungsprüfung ist Teil der Abnahme. Eine zusätzliche erlaubende Netzwerkregel kann diese Trennung aufheben. |
| MCM-Clients zu Management- und Verteilungspunkt | TCP 443 bei HTTPS oder standortspezifisch TCP 80. Clientbenachrichtigung zum Management Point standardmäßig TCP 10123 | Richtlinien und Paketinhalt. Nur die wirksamen Site-Ports verwenden. |
| HPC-Knoten und Verwaltung zum Austauschserver | TCP 445 | Verschlüsseltes SMB für Aufträge und Belege. Site-Server und Betreiber benötigen getrennten Zugriff auf die Paketquelle. |
| Verwaltung zum entfernten SMS Provider | WSMan nach Standortvorgabe, typischerweise TCP 5985 oder 5986, zusätzlich Konsolenverbindungen gemäß MCM-Matrix | Die Verwaltung greift auf den Provider zu. Für die HPC-Installation ist kein allgemeiner WinRM-Zugriff auf alle Knoten vorgesehen. |
| Prüfende Systeme zu PKI-Endpunkten | Gemäß Zertifikatskette, häufig HTTP 80 oder HTTPS 443, gegebenenfalls LDAP | Zertifikatspfade und Sperrinformationen. Eine direkte CA-Anforderung vom Verwaltungsrechner kann weitere RPC-Verbindungen benötigen. |

Quellen für die Standortprüfung sind die Microsoft-Matrizen für [Active Directory](https://learn.microsoft.com/en-us/troubleshoot/windows-server/active-directory/config-firewall-for-ad-domains-and-trusts) und [MCM](https://learn.microsoft.com/en-us/intune/configmgr/core/plan-design/hierarchy/ports). Berücksichtigen Sie bei AD auch die vorgesehenen ICMP-Regeln und die tatsächlichen RPC-Bereiche.

### 3.2 HPC-Dienste

| Eingehend bei | Ports laut Microsoft | Dienst und Einordnung |
|---|---|---|
| Knoten mit Node Manager | TCP 1856 | `HpcNodeManager.exe`, insbesondere für die Steuerung der Computes durch den Head |
| Head | TCP 5800, 5801, 5802, 5969, 5970, 5999 | Scheduler. Nur die erforderlichen Knoten und berechtigten Einreichungsclients freigeben. |
| Verwaltete Knoten | TCP 6729, 6730 | `HpcManagement.exe` für die Verwaltung |
| Head | TCP 9892, 9893, TCP und UDP 9894 | SDM und Überwachung |
| Head nach Funktion | TCP 5974, 9794 | Diagnose und Bereitstellung |
| Head und Computes nach Funktion | TCP 7997 am Head und 7998 am Worker, TCP 8677 für MPI | Dateiübertragung und MPI benötigen eine gesonderte fachliche Prüfung. |
| Broker und Sitzungsdienste | Nur bei Einsatz gemäß Rollenmatrix | SOA, Webzugriffe und Anwendungsports gehören nicht zur Abnahme der hier verwendeten Rechenjobs. |

Die [HPC-Portmatrix](https://learn.microsoft.com/en-us/powershell/high-performance-computing/appendix-1-hpc-cluster-networking?view=hpc19-ps) umfasst verschiedene Versionen und optionale Rollen. Sie ist keine empirisch ermittelte Minimalfreigabe für diese Installation. Insbesondere **TCP 9093 darf bei Build 8364 keinen Listener haben**. Microsoft hat die frühere Brokerverwaltung auf lokale Named Pipes umgestellt. Der [Systemcheck](../Operations/Health.ps1) stoppt bei einem solchen Listener sowie bei deaktivierten Firewallprofilen oder ausgenommenen Schnittstellen. Die Enterprise-Konfiguration lässt die Windows-Firewall aktiv.

### 3.3 Prüfungen vor und nach der Installation

Auf jedem HPC-Server in einer erhöhten Windows PowerShell ausführen. Die Datei enthält ausschließlich das genehmigte öffentliche Profil. Der kurze Porttest prüft die TCP-Erreichbarkeit. Er ersetzt weder die SQL-Anmeldung noch die Kontrolle der wirksamen Regeln.

```powershell
$ErrorActionPreference = 'Stop'
$c = Get-Content 'C:\Freigabe\Cluster.json' -Raw | ConvertFrom-Json
Get-CimInstance Win32_ComputerSystem |
    Select-Object Name, Domain, DomainRole, PartOfDomain
Test-ComputerSecureChannel
w32tm.exe /query /status
Get-NetFirewallProfile -PolicyStore ActiveStore |
    Select-Object Name, Enabled, DisabledInterfaceAliases
foreach ($node in @($c.Head) + $c.Computes) {
    foreach ($name in $node, "$node.$($c.Domain)") {
        $ips = @([Net.Dns]::GetHostAddresses($name) |
            ForEach-Object IPAddressToString)
        if ($ips.Count -ne 1 -or $ips[0] -ne $c.Addresses.$node) {
            throw "DNS mismatch for $name"
        }
    }
}
Test-NetConnection -ComputerName $c.SqlServer -Port $c.SqlPort |
    Select-Object ComputerName, RemoteAddress, RemotePort, TcpTestSucceeded
```

Erwartet werden Domänenrolle 3, ein funktionierender Domänenkanal, drei aktive Profile und die richtige SQL-Adresse. `TcpTestSucceeded` muss auf dem Head wahr und auf jedem Compute falsch sein. Ein Timeout allein kann auch auf eine Störung am Ziel hinweisen. Deshalb immer zeitnah mit dem positiven Ergebnis des Heads vergleichen.

Nach der Installation die aktiven Listener und zugelassenen Programme inventarisieren. Bei einer ungewöhnlichen Freigabe die zugehörigen Quelladressen und die Herkunft der Regel prüfen.

```powershell
Get-NetTCPConnection -State Listen |
    Sort-Object LocalPort | Select-Object LocalAddress, LocalPort, OwningProcess
Get-NetUDPEndpoint | Sort-Object LocalPort |
    Select-Object LocalAddress, LocalPort, OwningProcess
$rules = Get-NetFirewallRule -PolicyStore ActiveStore -Enabled True |
    Where-Object { $_.Direction -eq 'Inbound' -and $_.Action -eq 'Allow' }
$rules | Get-NetFirewallApplicationFilter |
    Where-Object { $_.Program -match 'HPC' } | Select-Object Program
```

Der Programmfilter zeigt nur einen Ausschnitt. Prüfen Sie zusätzlich allgemeine Portregeln und vorgeschaltete Firewalls. Dokumentieren Sie jede Ausnahme mit Quelle, Ziel, Dienst und Verantwortlichem.

## 4. SQL Server vorbereiten und übernehmen

### 4.1 Einmalige DBA-Arbeiten

Das Profil verwendet eine dedizierte SQL-Server-Standardinstanz `MSSQLSERVER` im Windows-Authentifizierungsmodus. Im Labor kam SQL Server 2022 zum Einsatz. Die Site-Datenbank von MCM bleibt getrennt. Der tatsächliche Maschinenname muss zur ersten Komponente von `SqlServer` passen. Der hier implementierte Weg sieht keine benannte Instanz, keine SQL-Kennwörter und keinen Azure-SQL-Endpunkt vor.

Der DBA bereitet die Instanz einmalig außerhalb der drei Pakete vor. Microsoft beschreibt das Vorgehen unter [Remotedatenbankserver vorbereiten](https://learn.microsoft.com/en-us/powershell/high-performance-computing/step-1-prepare-the-remote-database-servers?view=hpc19-ps). Verwenden Sie `setup\SetupHpcDatabase.ps1` und die zugehörigen SQL-Dateien des verifizierten Vollmediums. Die Administrationsseite benötigt DBA-Rechte und `Invoke-Sqlcmd`. Auf den HPC-Knoten reicht der mitgelieferte .NET-Datenbankclient.

**Vorbedingung für die einmalige Ausführung** ist eine bestätigte leere Instanz. Prüfen Sie an der vorgesehenen SQL-Konsole mit einem DBA-Konto zunächst die vorhandenen Objekte. Das folgende Beispiel liest ausschließlich Metadaten.

```sql
SELECT SERVERPROPERTY('MachineName') AS Hostname,
       @@SERVICENAME AS InstanceName,
       SERVERPROPERTY('IsIntegratedSecurityOnly') AS WindowsOnly
SELECT name, state_desc, SUSER_SNAME(owner_sid) AS DbOwner
FROM sys.databases WHERE database_id > 4
SELECT name FROM sys.server_principals
WHERE name IN (N'HPCLAB\hpcsetup', N'HPCLAB\HN01$')
SELECT message_id, language_id FROM sys.messages WHERE message_id >= 50001
```

Erwartet werden der freigegebene Rechner, `MSSQLSERVER` und `WindowsOnly=1`. Auf einer frischen dedizierten Instanz dürfen die drei Bestandsabfragen keinen Konflikt zeigen. Bei vorhandenen Benutzerdatenbanken, passenden Logins oder benutzerdefinierten Meldungen die Arbeit stoppen und den Bestand mit dem DBA klären. Der Medienaufruf kann Benutzer und serverweite Meldungen verändern. Verlassen Sie sich dabei nicht auf `-WhatIf`.

Das folgende **getrennt freizugebende DBA-Beispiel** setzt den lokalen SQL-Server, Shared Memory, ein geprüftes Modul `SqlServer` der Reihe 22 und das vollständig entpackte Medium voraus. Der Name `SQL01` und die Konten sind an den Standort anzupassen. Führen Sie den Block einmal nach der dokumentierten Leerprüfung aus.

```powershell
$ErrorActionPreference = 'Stop'
if ($env:COMPUTERNAME -ne 'SQL01') { throw 'Wrong SQL server' }
Import-Module SqlServer -MinimumVersion '22.0' -MaximumVersion '22.999.999.999'
$PSDefaultParameterValues['Invoke-Sqlcmd:Encrypt'] = 'Mandatory'
$PSDefaultParameterValues['Invoke-Sqlcmd:AbortOnError'] = $true
$params = @{
    ServerInstance = 'lpc:SQL01'
    HpcSetupUser   = 'HPCLAB\hpcsetup'
    HeadNodeList   = @('HPCLAB\HN01$')
}
& 'D:\Freigabe\8364\setup\SetupHpcDatabase.ps1' @params
```

`lpc:` bezeichnet hier ausschließlich die lokale DBA-Sitzung. Der Head verwendet später den FQDN mit festem Port. Der Schalter `-LegacyHaMode` würde zwei Kataloge auslassen und ist für diesen Aufbau unzulässig. Vor Ausführung Speicherort, Größen und Wachstum der Daten- und Logdateien festlegen. Das Beispiel übernimmt den Standardpfad des Mediums.

### 4.2 Rechte und Kataloge

Der DBA übergibt sieben online geschaltete, leere Kataloge, einen von Setup und Diensten unabhängigen Datenbankeigentümer und die HPC-Fehlermeldungen des Mediums. Auf der frischen Laborinstanz waren es 23 englische Meldungen. Entziehen Sie alle nur zur Vorbereitung gewährten Administratorrechte. Dokumentieren Sie die wirksamen Rechte beider Identitäten in **jedem** der sieben Kataloge.

| Identität | Datenbankrollen | Weitere Rechte |
|---|---|---|
| `HPCLAB\hpcsetup` | `db_datareader`, `db_datawriter`, `db_ddladmin` | `EXECUTE`, `VIEW DEFINITION`, für die Installation zusätzlich `ALTER` auf Datenbankebene |
| `HPCLAB\HN01$` | `db_datareader`, `db_datawriter`, `db_ddladmin` | `EXECUTE` und `VIEW DEFINITION`, kein `ALTER` auf Datenbankebene |
| Compute-Konten und Jobkonto | Keine Zuweisung aus diesem Verfahren | Kein direkter SQL-Zugriff |

Die Rolle `db_ddladmin` erlaubt weitreichende Schemaänderungen. Schützen Sie deshalb die Instanz und die lokalen Administratorrechte auf dem Head. Nach Abnahme kann der DBA zeitlich begrenzte Rechte überprüfen. Die weiteren Prüfungen und Verwaltungsaufträge benötigen weiterhin den Zugang des Setupkontos. Änderungen daran zuerst außerhalb der Produktion testen.

| Setup-Schalter | Datenbank | Spätere Kontrolltabelle unter `dbo` |
|---|---|---|
| `-MgmtDbConStr` | HPCManagement | UserAuthorization |
| `-SchdDbConStr` | HPCScheduler | NodeCounter |
| `-RptDbConStr` | HPCReporting | AggJob |
| `-DiagDbConStr` | HPCDiagnostics | DiagnosticTests |
| `-MonDbConStr` | HPCMonitoring | tbhpcmon_MetricDefinitions |
| `-HAStorageDbConStr` | HPCHAStorage | DataTable |
| `-HAWitnessDbConStr` | HPCHAWitness | HeartBeatTable |

Die Kontrolltabellen dürfen vor der Installation noch nicht existieren. Erst das Setup des Heads erzeugt die HPC-Schemata. Halten Sie das SQL-Änderungsfenster während der Installation exklusiv. Eine einzelne gefundene Tabelle pro Katalog bestätigt die erwartete Zuordnung. Sie ersetzt keine umfassende Integritätsprüfung oder Wiederherstellungsprobe.

### 4.3 Verbindung des Heads

Ein vollständiges Argument für den Managementkatalog sieht folgendermaßen aus.

```text
-MgmtDbConStr:"Data Source=SQL01.hpc.test,1433;Initial Catalog=HPCManagement;Integrated Security=True;Encrypt=True;TrustServerCertificate=False;"
```

**Kein `tcp:` vor dem SQL-Namen.** In diesem Build zerlegt der Modellimport im Server-MSI `-hasql:` an jedem Doppelpunkt. Ein weiterer Doppelpunkt verkürzt den Zielnamen und kann erst nach teilweiser Installation auffallen. Die [Laboranalyse](https://github.com/slawak/hpc-azure/blob/2717840293c8cf4de9f604dc09ad84215ee70a24/mcm/Sql.md) dokumentiert die Ursache.

[Health.ps1](../Operations/Health.ps1) kontrolliert den [tatsächlichen TCP-Transport und Port](https://learn.microsoft.com/en-us/sql/t-sql/functions/connectionproperty-transact-sql), den Server, Katalog, ursprünglichen und effektiven Login sowie den Datenbankbenutzer. Die verschlüsselte Verbindung prüft das SQL-Zertifikat. Setzen Sie keinesfalls `TrustServerCertificate=True`, um einen Namens- oder Kettenfehler zu übergehen.

## 5. Paket und Ausführungsplan freigeben

### 5.1 Installationsmedium und Paketbau

Beziehen Sie [HPCPack2019Update3-Full-v8364.zip](https://www.microsoft.com/en-us/download/details.aspx?id=108895) aus dem Microsoft Download Center. Die eigenständige Update-EXE ist für diesen Installationsweg ungeeignet. Das Repository enthält keine Microsoft-Installationsdateien.

Im Stamm des Paketverzeichnisses auf der Buildstation den freigegebenen Profilpfad und das Originalmedium prüfen. Die anschließende Signierung erzeugt drei zusammengehörige Pakete in einem neuen Verzeichnis. Verwenden Sie für `$signer` den freigegebenen Thumbprint des Codesignaturzertifikats mit privatem Schlüssel im persönlichen Speicher des ausführenden Benutzers.

```powershell
$ErrorActionPreference = 'Stop'
$zip = 'D:\Media\HPCPack2019Update3-Full-v8364.zip'
$profilePath = 'D:\Freigabe\Cluster.json'
(Get-Item -LiteralPath $zip).Length
Get-FileHash -LiteralPath $zip -Algorithm SHA256
.\Build.ps1 -ClusterPath $profilePath -MediaPath $zip -CheckOnly
```

Die erwartete Größe beträgt 1.302.621.666 Byte. Der [am Originalmedium ermittelte SHA-256-Wert](https://github.com/slawak/hpc-azure/blob/4a2803e5d56b68637cb98c2aa9d1be0e1fcc36d8/research/medium.md) ist eine Referenz des Projekts. Stoppen Sie bei einer Abweichung und lassen Sie die geänderte Quelle unabhängig prüfen.

```text
30d5949c3994812d93aeff7dd518f5fb421e9baf1a375f0cdd901831b32fe04f
```

```powershell
$signer = Read-Host 'Freigegebener Codesignatur-Thumbprint'
$build = @{
    ClusterPath = $profilePath
    MediaPath = $zip
    OutputDirectory = 'D:\Release\8364-A'
    SigningThumbprint = $signer
}
$built = .\Build.ps1 @build
$built | Format-List Id, Path, ReleaseSha256
```

[Build.ps1](../Build.ps1) legt das Originalarchiv unverändert als `Setup\v8364.zip` ab. Der Ordner enthält zusätzlich das öffentliche Profil, Manifest, gemeinsame Routinen, [Invoke-Step.ps1](../Invoke-Step.ps1) und [Setup\Install.ps1](../Setup/Install.ps1). Der SHA-256-Wert der freigegebenen `Release.json` muss die Administration auf einem unabhängigen Weg erreichen. Ändern Sie nach dem Signieren weder Dateien noch Unterverzeichnisse.

### 5.2 Verteilung kontrollieren

Veröffentlichen Sie gemäß [Management-Handbuch](Betrieb-Management.md) alle drei Pakete derselben Release-ID. Prüfen Sie in MCM vor der Installation die folgenden Punkte.

- Pro Ziel existiert eine genehmigte Gerätesammlung mit genau einer direkten Regel. Zielname, Domäne, ResourceID, CollectionID und ausgewertete Mitgliedschaft stimmen überein. Änderungsrechte während des Fensters begrenzen.
- Der richtige Verteilungspunkt meldet die freigegebene Quellversion für alle drei Paket-IDs als verteilt. Der MCM-Client kann die Inhalte lokal herunterladen. Die MCM-Site und der Verteilungspunkt erhalten keine privaten Auftragsdaten.
- Das Management-Paket läuft auf der vorgesehenen Verwaltungsstation. Für die Aufträge ist die geschützte SMB-Freigabe eingerichtet. Die Rechnerkonten können ihre eigenen Aufträge lesen und Belege schreiben.
- Es liegt ein freigegebener Plan im Modus `Install` vor. Die Uhrzeit stimmt auf allen Geräten. Das Gültigkeitsfenster umfasst Download, Ausführung, Neustarts und Prüfungen aller Knoten. Der Plan ist grundsätzlich auf höchstens 24 Stunden begrenzt.

Die Verwaltung erstellt den Plan per [Orders.ps1](../Management/Orders.ps1) unter PowerShell 7.4 oder neuer. Der nachfolgende MCM-Aufruf läuft in einer eigenen erhöhten **Windows PowerShell 5.1 x64** auf der zugelassenen Verwaltungsstation. Laden Sie dort die genehmigten Eingaben erneut. Verwenden Sie die bestätigte Release-Datei, das fertige Veröffentlichungsjournal mit den drei Paketobjekten und das freigegebene Site-Profil. Der Initialisierungsblock im Management-Handbuch prüft die Eingaben und stellt `$site`, `$c`, `$release` und `$packages` bereit.

### 5.3 Welche Tasksequenzen der Installationsplan erzeugt

**Jeder Planschritt erhält eine eigene MCM-Tasksequenz für genau einen Rechner.** Der Koordinator legt sie einzeln an. Erst wenn der Provider den Erfolg der Bereitstellung für dieses Gerät meldet und der zugehörige Ergebnisbeleg die Prüfung bestanden hat, gibt der Koordinator den nächsten Schritt frei. Die 16 Schritte des folgenden Beispiels sind deshalb auch 16 Tasksequenzen. In der Konsole erscheinen sie nach und nach unter **Softwarebibliothek → Betriebssysteme → Tasksequenzen**.

Die separate Tasksequenz `HPC-MGMT-<Release-ID>` hat vorher die Verwaltungswerkzeuge auf OPS01 mit `Install tools` installiert. Sie gehört zur Veröffentlichung und zählt im Installationsplan nicht mit. Die folgenden Tasksequenzen heißen `HPC-<Operations-ID>`. Die Nummer links beschreibt die Position im Plan. Die Operations-ID steht im Feld `Id` des jeweiligen Schritts. Die Paket-ID der Tasksequenz und die ID ihrer Bereitstellung vergibt MCM zusätzlich.

| Nr. | Aktion und Gerät | Was vor dem nächsten Schritt feststehen muss |
|---|---|---|
| 1–3 | `Stage` auf HN01, CN01, CN02 | Jeweils die passende Operations-Revision, dieselbe Zertifikatsgeneration, der private Maschinenschlüssel und das vorgesehene Vertrauen sind vorhanden. |
| 4 | `Setup` auf HN01 | Der Head ist neu gestartet. Dienste und aktive Bindung stimmen. Das Setupkonto erreicht alle sieben Kataloge und die gespeicherten Zuordnungen passen. |
| 5 | `Configure` auf HN01 | Enterprise-Netz, Installationskonto und Jobrolle sind eingerichtet. Die Wiederverwendung von Anmeldedaten ist gesperrt. Der Head ist für Benutzerjobs offline und hat keine Nebenrolle. |
| 6–7 | `Setup` auf CN01, dann CN02 | Jeder Compute verweist auf HN01, startet neu und besteht die Rollen-, Dienst- und Bindungsprüfung. Der SQL-Port bleibt gesperrt. |
| 8–10 | `Check` auf HN01, CN01, CN02 | Jeder Rechner meldet die erwartete aktive Zertifikatsbindung. Die lokalen Rollen und Dienste stimmen. |
| 11 | `SqlMachine` auf HN01 | Der Head erreicht als Computerkonto die sieben Kataloge. Mindestens eine SQL-Verbindung eines HPC-Dienstes wurde beobachtet. |
| 12 | `Join` auf HN01 | Beide Computes sind im erwarteten Inventar, als Compute registriert, online und gesund. Die Benutzerfreigabe bleibt bis zur Gesamtprüfung gesperrt. |
| 13 | `Job` auf HN01 | Der Scheduler hat je einen Job auf CN01 und CN02 ausgeführt. Geräte und Jobidentität stimmen. |
| 14 | `Automatic` auf HN01 | Ein Job mit einer Rechenaufgabe nutzt einen automatisch gewählten Compute. |
| 15 | `Multi` auf HN01 | Acht Aufgaben liefern die erwarteten Ergebnisse und nutzen beide Computes. |
| 16 | `Sweep` auf HN01 | Alle 32 Parameterwerte wurden auf den beiden Computes verarbeitet. Die Quadrate stimmen und der Plan kann abgeschlossen werden. |

Die [Planerstellung](../ConfigMgr/Plan.ps1) verwendet die Reihenfolge aus dem Clusterprofil. Die [Jobsteuerung](../Operations/Cluster.ps1) läuft auf dem Head. Deshalb ist bei den Schritten 13 bis 16 HN01 das Ziel der Tasksequenz, während die Rechenaufgaben auf den Computes laufen. Für andere Clustergrößen die Nummern aus der Vorschau in Abschnitt 5.4 übernehmen.

**Aufbau in der MCM-Konsole.** [Get-HpcSequenceSteps](../ConfigMgr/Rollout.ps1) erzeugt die folgenden Schrittnamen. Der [Provider](../ConfigMgr/Provider.ps1) setzt sie in native Schritte der Typen *Run PowerShell Script* und *Restart Computer* um.

| Aktion im Installationsplan | Paket | Native Schritte in Ausführungsreihenfolge |
|---|---|---|
| `Stage` | Operations | `Install tools` startet [Install-Tools.ps1](../Install-Tools.ps1) mit der Operations-Revision. `Execute` startet [Invoke-Step.ps1](../Invoke-Step.ps1) für die Zertifikatsbereitstellung. |
| `Setup` | Setup | `Execute` startet [Invoke-Step.ps1](../Invoke-Step.ps1) für das lokale Setup. `Restart Windows` startet das installierte Windows von der Festplatte. `Verify` ruft dasselbe Skript mit identischer Revision und Operations-ID in der Prüfphase auf. |
| Alle übrigen Aktionen | Operations | Nur `Execute` mit [Invoke-Step.ps1](../Invoke-Step.ps1). Die jeweilige Aktion steht im signierten, gerätebezogenen Auftrag. Es gibt keinen gesonderten Neustart. |

Der Client lädt den Inhalt vorab lokal. MCM startet die Pflichtbereitstellung sobald zulässig und wiederholt sie nicht automatisch. Die Skriptschritte verwenden `AllSigned`, akzeptieren ausschließlich den Rückgabecode 0 und haben je 45 Minuten Zeit. Die lokale Domänenaufgabe hat eine eigene kürzere Grenze gemäß Abschnitt 6.1. Die standardmäßig 90 Minuten Beobachtungszeit des Koordinators pro Zuweisung und die Gültigkeitsdauer des Gesamtplans sind davon unabhängig.

### 5.4 Kontrolliert starten und fortsetzen

Wechseln Sie in das installierte Management-Verzeichnis der freigegebenen Revision. Erst den Plan einlesen, den unabhängigen Prüfwert bestätigen und die Reihenfolge mit der Freigabe vergleichen. Die Plan-Datei enthält keine privaten Schlüssel.

```powershell
$ErrorActionPreference = 'Stop'
Set-Location (Join-Path $env:ProgramFiles (
    'HPC-Certificate-Management\' + $release.Management.Revision))
. .\ConfigMgr\Rollout.ps1
$path = Read-Host 'Absoluter Pfad zur genehmigten Plandatei'
$hash = (Read-Host 'Freigegebener SHA-256 des Plans').ToLowerInvariant()
$plan = Read-HpcApprovedPlan $c $release $path $hash
if ($plan.Mode -cne 'Install') { throw 'Expected an install plan' }
for ($i = 0; $i -lt $plan.Steps.Count; $i++) {
    $step = $plan.Steps[$i]
    $native = @(Get-HpcSequenceSteps -Step $step -Packages $packages)
    [pscustomobject]@{
        Nr = $i + 1
        Ziel = $step.Node
        Aktion = $step.Action
        Paket = $step.Kind
        Name = "HPC-$($step.Id)"
        Schritte = $native.Name -join ' > '
    }
}
```

Diese Vorschau liest den freigegebenen Plan und die Paketzuordnung. Sie schreibt nichts in die Site. Vergleichen Sie später die Namen und die Schritte mit den tatsächlich erzeugten Tasksequenzen. Bei einer Abweichung die Bereitstellung anhalten und die Revision prüfen.

Der folgende Aufruf **startet reale Pflichtbereitstellungen** bis einschließlich der letzten Zertifikatsbereitstellung. Bei einem Head und zwei Computes entspricht dies `-Through 3`. Mit acht Computes sind es neun Schritte. `-RequestPolicy` ist optional und setzt das passende MCM-Recht voraus.

```powershell
$run = @{
    Site = $site
    Cluster = $c
    Release = $release
    Packages = $packages
    PlanPath = $path
    PlanSha256 = $hash
    JournalRoot = 'D:\HpcState'
}
$stageEnd = 1 + $c.Computes.Count
Invoke-HpcRollout @run -Through $stageEnd -RequestPolicy
```

Nach erfolgreichem `Stage` müssen die Belege aller Mitglieder dieselbe Zertifikatsgeneration und die richtige Rechneridentität ausweisen. Ein Teilergebnis hat noch `Complete=False`. Nach der Freigabe des DBA können Sie mit denselben Variablen bis zum abgeschlossenen Head-Setup fortfahren.

```powershell
Invoke-HpcRollout @run -Through ($stageEnd + 1)
```

Prüfen Sie die in Abschnitt 7 beschriebenen Head-Nachweise. Erst danach den verbleibenden Plan mit demselben Journal fortsetzen.

```powershell
$summary = Invoke-HpcRollout @run
$summary | Format-List Plan, Mode, Confirmed, Complete, JobIds, Checked
```

Der [Installationsplan](../ConfigMgr/Plan.ps1) umfasst bei zwei Computes insgesamt **16 Schritte**, bei acht Computes **34 Schritte**. Die Zwischenhalte sind optional. Ein Aufruf ohne `-Through` bearbeitet den vollständigen genehmigten Plan. [Rollout.ps1](../ConfigMgr/Rollout.ps1) liest bei einer Fortsetzung bereits erfolgte Zuweisungen und Belege erneut. Solange der Plan offen ist, müssen auch die zuvor verwendeten Aufträge, MCM-Objekte und Dateien unverändert verfügbar bleiben.

## 6. Was auf dem Zielserver geschieht

### 6.1 Ausführung und Schutz vor Wiederholung

1. `Stage` installiert über [Install-Tools.ps1](../Install-Tools.ps1) die geprüfte Operations-Revision in `%ProgramFiles%\HPC-Operations\<Revision>`. Der Knoten verarbeitet seinen verschlüsselten Auftrag und prüft das bereitgestellte Zertifikat.
2. Die Setup-Tasksequenz läuft im vollständigen Betriebssystem als LocalSystem. Sie gleicht Sequenz, Zuweisung, Revision, Profil, Ziel und Gültigkeit ab. Die lokale Sperre schützt vor paralleler Bearbeitung.
3. [Runtime.ps1](../Operations/Runtime.ps1) startet eine temporäre geplante Aufgabe mit erhöhtem Setupkonto. Der Auftrag für den lokalen [Worker](../Operations/Worker.ps1) liegt kurzzeitig unter Maschinen-DPAPI in einem Verzeichnis für SYSTEM und lokale Administratoren. Die Aufgabe hat eine Ausführungsgrenze von 35 Minuten.
4. Der Worker prüft die installierte Operations-Revision, das Setup-Manifest und die Zertifikatsgeneration. Er kopiert das lokale Archiv in einen geschützten Arbeitsordner, prüft Größe und SHA-256 und entpackt erst danach. Er verifiziert Hash und Microsoft-Authenticode-Signatur von `setup.exe`, `HpcSetupChainer.exe` und den drei x64-MSI-Dateien für Server, Compute und Client.
5. Der Head prüft alle sieben Datenbanken unter dem Setupkonto auf Zugriff, erwartete Rechte und fehlende Benutzerobjekte. Der Compute prüft stattdessen die SQL-Sperre. Das Setupskript reserviert vor dem Installerstart exklusiv die lokale Datei `installation.json` mit `Code=-1`. Damit bleibt eine unklare oder teilweise ausgeführte Installation für automatische Wiederholungen gesperrt.

Der stille Head-Aufruf verwendet `-Unattend -Quiet -HeadNode`, die sieben SQL-Argumente aus Abschnitt 4 und `-SSLThumbprint`. Die Compute-Variante verwendet `-Unattend -Quiet -ComputeNode:"HN01"` und den Thumbprint. Sie enthält keine SQL-Argumente. Der Kurzname stammt immer aus dem Profil.

### 6.2 Neustart und Verifikation

Nur die Installer-Codes `0` und `3010` werden akzeptiert. Danach setzt der Worker `CertificateValidationType` in beiden Registry-Ansichten als DWORD auf `2`. Diese Stufe prüft Ausstellervertrauen und Namen. Ein abweichender Wert oder die Umgebungsvariable `CCP_CONFIG_CertificateValidationType` im Maschinen-, Benutzer- oder Prozesskontext des ausführenden Kontos verhindert die Abnahme.

Die Tasksequenz speichert das Ergebnis von `Execute` und die bisherige Bootzeit. Der MCM-Skriptschritt meldet bei erfolgreicher Verarbeitung den Status 0. Den tatsächlichen Installer-Code finden Sie im Beleg. Für **beide** akzeptierten Codes erfolgt der native Neustart der installierten Windows-Instanz.

`Verify` wartet auf den gegebenenfalls verzögerten Dienst `CcmExec` bis zu fünf Minuten und prüft danach den Domänenkanal wiederholt. Eine spätere Bootzeit, dieselbe Operation, Sequenz und Zuweisung sind zwingend. Anschließend prüft das Setupkonto die aktive Generation, die Rollen, Dienste und auf dem Head die sieben SQL-Zuordnungen. Erst dann entsteht der abschließende Setup-Beleg.

## 7. Ergebnis nachweisen und übergeben

### 7.1 Lokale Diagnose ohne Änderungen

Auf einem HPC-Knoten mit dem erhöhten Setupkonto die Operations-Revision aus der genehmigten `Release.json` verwenden. Der folgende Block prüft die lokale Installation und bei einem Head den SQL-Zugang dieses Benutzers.

```powershell
$ErrorActionPreference = 'Stop'
$rev = Read-Host 'Freigegebene Operations-Revision'
if ($rev -cnotmatch '^[a-f0-9]{64}$') { throw 'Invalid revision' }
$base = Join-Path $env:ProgramFiles "HPC-Operations\$rev"
. "$base\Common.ps1"
$null = Confirm-HpcContent $base $rev
. "$base\Operations\Health.ps1"
$c = Read-HpcJson "$base\Cluster.json"
Assert-HpcProfile $c
$isHead = $env:COMPUTERNAME -eq $c.Head
Invoke-HpcHealth -Cluster $c -VerifySql:$isHead
```

- **Jeder Knoten** muss `Version=6.3.8364.0`, `Validation=2`, `Firewall=True` und den beauftragten Thumbprint melden. Die MSI-Produktversion kann noch `6.3.8328.0` lauten. [Health.ps1](../Operations/Health.ps1) vergleicht Dateiversion, SHA-256 und Microsoft-Signatur auf dem Head für `HpcSchedulerCore.dll`, `HpcSessionCore.dll` und `HpcScheduler.exe`. Auf jedem Compute prüft es `HpcServerVersion.dll`, `HpcManagementCore.dll` und `HpcNodeManager.exe`. Die Freigabe gilt für die Neuinstallation vom Vollmedium. Für einen [nachträglichen Patch](https://github.com/slawak/hpc-azure/blob/fdf0097f2dd1716642852295bc6e8ed489f76986/research/versions-8363-8364.md) ist eine eigene Referenz erforderlich.
- **Head** muss `Role=HN` melden. Scheduler und `HpcManagement` müssen laufen. Die Abfrage liest `HAStorageDbConnectionString` unter `HKLM\SOFTWARE\Microsoft\HPC\Security` sowie genau sechs weitere Einstellungen aus `HPCHAStorage.dbo.DataTable`. Erwartet werden `Databases=7` und `Persisted=True`.
- **Compute** muss `Role=CN` melden. Der Node Manager muss laufen, der konfigurierte Head muss stimmen und die SQL-Verbindung muss gesperrt sein. `Databases=0` und `Persisted=False` sind hier korrekt.

Die spätere eigene Aktion `SqlMachine` wiederholt die Head-Prüfung unter LocalSystem und kontrolliert zusätzlich die Rechte des Computerkontos sowie mindestens eine aktive SQL-Verbindung eines laufenden HPC-Dienstes. Diese Stichprobe belegt keine individuelle Zuordnung sämtlicher Dienstsitzungen zu ihren SQL-Logins. Dafür benötigt der DBA eine zusätzliche Sitzungsprüfung.

### 7.2 Belege der Gesamtinstallation

Der [Prüfer für Ergebnisbelege](../ConfigMgr/Receipt.ps1) gleicht Operation, Gerät, Revision, Generation, Sequenz und Bereitstellung ab. Im geschützten Journal unter `D:\HpcState\<Plan-ID>` stehen je Schritt die Zuweisung und der akzeptierte Beleg. Die Datei `accepted.json` entsteht erst nach Abschluss des gesamten Plans.

```powershell
$journal = Join-Path $run.JournalRoot $plan.Id
Get-ChildItem -LiteralPath $journal -Filter '*.done' |
    ForEach-Object { (Read-HpcJson $_.FullName).Receipt } |
    Select-Object Node, Action, Code, Machine, Databases, Version, Id
Read-HpcJson (Join-Path $journal 'accepted.json')
```

| Nachweis | Abnahmekriterium |
|---|---|
| MCM | Pro Ziel und Schritt genau eine passende Zuweisung und ein Erfolgsstatus. Die veröffentlichte Paketrevision bleibt unverändert. |
| Setup | `Code` ist 0 oder 3010, `Boot` ist größer als `BeforeBoot`, Version stimmt, keine unerklärten Rollen oder lokalen SQL-Instanzen. |
| SQL | Der separate Beleg `SqlMachine` enthält `Machine=True` und `Databases=7`. Im Setup-Beleg steht auch beim Head `Databases=0`, weil dieses Feld ausschließlich die gesonderte Maschinenprüfung zählt. |
| Cluster | Der Head ist für Benutzerjobs offline und hat keine Nebenrolle. Genau die genehmigten Computes sind online und die Zertifikatsbindungen stimmen. |
| Testjobs | `Job` bestätigt die Ausführung auf jedem Compute unter dem Jobkonto. `Automatic` prüft freie Platzierung. `Multi` und `Sweep` prüfen acht bzw. 32 Rechenergebnisse auf mindestens zwei Computes. |
| Abschluss | `Complete=True`, passende Plan-ID und Prüfsumme, alle bestätigten Schritte und Job-IDs archiviert. |

Sichern Sie zusätzlich die DBA-Übergabe, die freigegebene Firewallmatrix, den Versionsstand und das Wiederherstellungskonzept. Speichern Sie keine entschlüsselten Aufträge oder Kennwörter in der Abnahmedokumentation. Die vertraulichen Auftragsdateien nach Abschluss gemäß Aufbewahrungsregel behandeln.

## 8. Fehlerfälle und Wiederherstellung

**Bei einem unbekannten Ausführungsstand die nächste Freigabe stoppen.** Ein abgelaufenes Beobachtungsfenster beendet keine bereits laufende Tasksequenz. Prüfen Sie immer zuerst den aktiven Client, die ursprüngliche Zuweisung und das Journal. Eine neue Plan-ID oder das Löschen von Markern ist keine Reparatur.

### 8.1 Den letzten sicheren Punkt feststellen

Auf der Verwaltungsstation die geprüften Eingaben und den Plan wie in Abschnitt 5.4 laden. Für die Diagnose nur den Block zum Einlesen ausführen. Den mit dem ursprünglichen Auftrag vereinbarten Journalpfad verwenden. Diese Abfrage zeigt, welche Dateien zu welchem Planschritt vorliegen. Sie verändert weder die Site noch das Journal.

```powershell
$journal = Join-Path 'D:\HpcState' $plan.Id
if (!(Test-Path -LiteralPath $journal -PathType Container)) {
    throw 'Journalpfad und Plan-ID pruefen'
}
for ($i = 0; $i -lt $plan.Steps.Count; $i++) {
    $step = $plan.Steps[$i]
    $stem = Join-Path $journal $step.Id
    $phases = @('reserved','intent','assignment','done' |
        Where-Object { Test-Path -LiteralPath "$stem.$_" })
    [pscustomobject]@{
        Nr = $i + 1
        Ziel = $step.Node
        Aktion = $step.Action
        Id = $step.Id
        Vorhanden = $phases -join ', '
    }
}
```

Wählen Sie die erste offene Nummer aus. Stimmen Sie die Werte aus `<ID>.intent` für `Sequence` sowie `<ID>.assignment` für `Deployment` mit **Überwachung → Bereitstellungen** in MCM ab. Auf dem Zielgerät dieselben IDs, Uhrzeit und Schrittnamen in `smsts.log` prüfen. Bei einem abweichenden Gerät, einem fehlenden Zwischeneintrag vor späteren Erfolgen oder mehreren Zuweisungen anhalten und die MCM-Administration hinzuziehen.

| Letzter Stand | Zulässige Fortsetzung |
|---|---|
| Nach einem geplanten Halt liegen alle bisherigen `.done` vor. Die nächste Nummer hat keine Dateien. | Unveränderten Plan innerhalb seines Zeitfensters gemäß Abschnitt 5.4 fortsetzen. Die vorigen Zuweisungen und Belege werden erneut überprüft. |
| Nur `.reserved` vorhanden | Die Sequenz kann bereits angelegt worden sein. In MCM anhand von `HPC-<ID>` prüfen. Der Koordinator erstellt für diese Reservierung keine zweite Sequenz. Fall zur Klärung übergeben. |
| `.intent` vorhanden, `.assignment` fehlt | Die Zuweisung kann schon wirksam sein. Nur bei genau einer passenden Bereitstellung den vorhandenen Vorgang erneut beobachten. Bei fehlender oder mehrdeutiger Zuweisung anhalten. |
| `.assignment` vorhanden, `.done` fehlt | Bei laufendem oder noch nicht gemeldetem Client warten. Bei Erfolg den unveränderten Gerätebeleg und SMB-Zugriff prüfen. Bei gemeldetem Fehler die betroffene Phase untersuchen. |
| Alle `.done` vorhanden | Bei fehlender `accepted.json` den gültigen Plan nach Kontrolle aller Originalbelege nochmals auswerten. Bei vorhandener `accepted.json` den Abschluss aus Abschnitt 7.2 prüfen. Keine Wiederholung starten. |

**Beispiel für einen abgebrochenen Beobachter.** Für das Beispiel 1+2 ist das Head-Setup Nummer 4. Die ursprüngliche Zuweisung ist eindeutig, die Site meldet keinen Fehler und alle Eingaben aus `$run` in Abschnitt 5.4 sind unverändert. Begrenzen Sie den Wiederanlauf auf die bereits beauftragte Nummer. So wird `Configure` noch nicht freigegeben.

```powershell
$nr = 4
if ((Join-Path $run.JournalRoot $plan.Id) -ine $journal -or
    $run.PlanPath -ine $path -or $run.PlanSha256 -cne $hash) {
    throw 'Journal oder Plan weicht von der Diagnose ab'
}
$step = $plan.Steps[$nr - 1]
if ($step.Node -ne $c.Head -or $step.Action -ne 'Setup') {
    throw 'Position des Head-Setups pruefen'
}
for ($i = 0; $i -lt $nr; $i++) {
    $intent = Join-Path $journal "$($plan.Steps[$i].Id).intent"
    if (!(Test-Path -LiteralPath $intent -PathType Leaf)) {
        throw 'Keine gesicherte Startabsicht. Zuerst MCM pruefen.'
    }
}
Assert-HpcPlanTime $plan
Invoke-HpcRollout @run -Through $nr -Verbose
```

Der letzte Befehl nutzt den echten Koordinator. **`-Through` begrenzt nur die Schrittzahl.** Bei einem noch nicht beauftragten Schritt kann der Koordinator eine neue Pflichtbereitstellung erzeugen. Deshalb müssen alle Startabsichten bis zum gewählten Schritt vorliegen und die Journalpfade übereinstimmen. Ein separates `-Resume` gibt es für `Invoke-HpcRollout` nicht.

### 8.2 Störungen am Zielgerät

| Befund | Prüfung und Entscheidung |
|---|---|
| Client wartet auf Inhalt oder Richtlinie | In `PolicyAgent.log`, `CAS.log` und `ContentTransferManager.log` die Richtlinien für Sequenz und Paket vergleichen. Verteilungspunkt, Boundary Group und Quellversion kontrollieren. Auf die bestehende Zuweisung warten. |
| Hash, Herausgeber oder Release stimmen nicht | Quelle, Manifest, Zertifikatskette und Paketversion abgleichen. Veränderte Pakete sperren. Keine Signaturprüfung abschalten. |
| Fehler in `Install tools` oder `Stage` | Im ersten Fall die lokale Operations-Revision und Zugriffsrechte kontrollieren. Im zweiten Fall den Empfänger, das Zeitfenster, den Zertifikatsbestand und `certificate-<Generations-ID>.json` prüfen. Bei einem teilweise erfolgten Import keinen Schlüssel auf Verdacht entfernen. |
| Geplante Aufgabe startet nicht | Stapelanmeldung, lokale Rechte, Gruppenrichtlinien, Aufgabenplanung und Zeitfenster prüfen. Bei unklarem Ausgang nach einer noch laufenden Aufgabe `Hpc-<ID>-<Phase>` suchen. |
| SQL-Vorprüfung scheitert | FQDN, Zieladresse, TLS-Kette, Domänenlogin, Datenbankbenutzer, Rechte und Bestand in allen sieben Katalogen prüfen. Keine Tabellen löschen. |
| Fehler im Modellimport oder `Code=-1` | `smsts.log` und Installerprotokolle sichern. Mit dem DBA die sieben Schemata auf Teiländerungen prüfen. Den Installer nicht erneut starten. Im Labor aus frischem Zustand neu bereitstellen. |
| Installer erfolgreich, Neustart nicht bestätigt | Lokale Bootzeit, `<ID>.restart` und Tasksequenz prüfen. Den vorgesehenen MCM-Neustart und den verzögerten Clientstart abwarten. |
| Fehler bei `Verify` oder fehlender Beleg | Dienste, lokale Diagnose, Zertifikatsbindung, SQL und SMB-Rechte vergleichen. Ein neuer Aufruf des Koordinators beobachtet die vorhandene Zuweisung. Er repariert keinen fehlgeschlagenen Client-Schritt. Einen festgefahrenen Vorgang manuell abgleichen. |
| Andere Generation oder vorhandene Installation | Bestehende Rolle und Historie prüfen. Für einen Zertifikatswechsel den Operations-Ablauf verwenden. |

Die lokalen Statusdateien finden Sie unter `%ProgramData%\HPC-Operations`. Der bei einer Störung vorhandene Worker-Fehlerbeleg nennt Datei, Zeile und Fehlertyp. Der Schutz des Verzeichnisses muss erhalten bleiben.

```powershell
$ErrorActionPreference = 'Stop'
$state = Join-Path $env:ProgramData 'HPC-Operations'
$id = Read-Host 'Operations-ID aus dem freigegebenen Plan'
if ($id -cnotmatch '\A[0-9a-f]{32}\z') { throw 'Operations-ID pruefen' }
Get-ChildItem -LiteralPath $state -Force |
    Where-Object { $_.Name -like "*$id*" -or $_.Name -eq 'installation.json' } |
    Select-Object Name, LastWriteTime, Length
$boot = (Get-CimInstance Win32_OperatingSystem).LastBootUpTime
$boot.ToUniversalTime().Ticks
foreach ($file in 'installation.json', "$id.restart", "$id.json") {
    $pathLocal = Join-Path $state $file
    if (Test-Path -LiteralPath $pathLocal -PathType Leaf) {
        Get-Content -LiteralPath $pathLocal -Raw -Encoding UTF8 |
            ConvertFrom-Json | Select-Object Node, Action, Role, Build, Code,
                BeforeBoot, Boot, Thumbprint, SequenceId, DeploymentId
    }
}
Get-Service CcmExec, Netlogon
```

Die drei Dateien haben unterschiedliche Felder. Ein leeres Anzeigefeld kann deshalb normal sein. `installation.json` beschreibt die Installation des Rechners. `<ID>.restart` enthält `BeforeBoot` erst nach erfolgreicher Ausführungsphase. `<ID>.json` enthält nach abgeschlossener Verifikation beide Zeitpunkte. Die Dateien `<ID>.Execute` und `<ID>.Verify` markieren bereits den **Beginn** einer Phase. Sie belegen keinen Erfolg. Temporäre `.request`-Dateien nicht öffnen oder in Supporttickets übernehmen.

### 8.3 Nach abgebrochenem Setup oder Teiländerungen an SQL

1. **Systeme sichern.** Die MCM-Administration prüft, welche Zuweisungen aktiv oder bereits beim Client angekommen sind. Laufende Setup-, MSI- und Worker-Prozesse auf dem betroffenen Gerät feststellen. Vor einer Wiederherstellung ausschließen, dass eine noch aktive Zuweisung den wiederhergestellten Zustand erneut verändert.
2. **Umfang klären.** Fehlt `installation.json` auf einem unberührten Server, kann die Vorprüfung bereits vor dem Installerstart abgebrochen sein. Mit dem Protokoll und dem tatsächlichen Dienst- und Rollenbestand abgleichen. `Code=-1` bedeutet, dass der Installerstart reserviert wurde und kein bestätigter Abschluss gespeichert ist. Das ist kein MSI-Rückgabecode. Auch ein Abbruch nach erfolgreicher Installation, aber vor Abschluss der Registry-Prüfung, kann diesen Zustand hinterlassen.
3. **SQL und Head gemeinsam bewerten.** Bei einem Head-Fehler prüft der DBA alle sieben Kataloge, einschließlich der beiden HA-Kataloge, auf Benutzerobjekte und die Kontrolltabellen aus Abschnitt 4.2. Fehlende oder nur teilweise angelegte Schemata dokumentieren. Keinesfalls einzelne Tabellen löschen, das Vorbereitungsprogramm erneut auf die Instanz anwenden oder `Code` manuell ändern.
4. **Konsistent wiederherstellen.** Für eine reine Neuinstallation im Labor den Head und den vollständigen vorbereiteten Datenbankbestand gemeinsam auf einen nachweislich zusammengehörigen Stand vor der Installation zurückführen oder isoliert neu bereitstellen. Konten, leere Kataloge, Rechte und TLS gemäß Abschnitt 4 erneut abnehmen. Bei bestehenden Nutzdaten entscheidet der Wiederherstellungsverantwortliche mit dem DBA über ein getestetes Verfahren für den Gesamtbestand. Ein defekter Compute allein rechtfertigt kein Zurücksetzen der Head-Datenbanken.
5. **Neuen Versuch freigeben.** Den fehlerhaften Vorgang mit Protokollen und Journal archivieren. Die Pakete besitzen keinen automatischen Befehl zum Verwerfen eines offenen Rollouts und keine Funktion zum beliebigen Überspringen fehlerhafter Schritte. Vor einem neuen freigegebenen Versuch müssen alle offenen Zuweisungen, die Sperre des alten Plans, der Maschinenbestand und die Zertifikatsgeneration im Wiederherstellungsverfahren geklärt sein.

Ein späterer, gesondert genehmigter Setup-Auftrag kann einen vorhandenen Erfolg nur bei gleicher Rolle, gleichem Build und derselben Generation nach späterer Bootzeit und erneuter positiver Prüfung übernehmen. Verbrauchte Operations-IDs bleiben gesperrt. In `installation.json` muss `Code` die Ganzzahl 0 oder 3010 sein. Ein Wahrheitswert wie `false`, eine Zeichenkette oder ein leeres Feld sperrt die Übernahme. `Boot` steht als Dezimaltext in der Datei. Der lokale Beleg ersetzt weder den MCM-Status noch den Betriebsnachweis.

### 8.4 Neustart oder Rückmeldung fehlt

**Der Installer hat 0 oder 3010 geliefert.** Prüfen Sie zuerst, ob `<ID>.restart` zu genau dieser Tasksequenz und Bereitstellung gehört. Fehlt der Marker, können Ausführung und lokale Ergebnissicherung auseinandergefallen sein. Keine manuelle Neustartfolge als Ersatz erzeugen. Bei vorhandenem Marker und gleicher Bootzeit ist noch kein Neustart nachgewiesen. Über `smsts.log` den Stand von `Restart Windows` prüfen und MCM die laufende Sequenz fortsetzen lassen.

**Die Bootzeit ist gestiegen.** Vor dem Abschluss des Auftrags wartet `Verify` auf `CcmExec` und versucht bis zu 24-mal im Abstand von fünf Sekunden den sicheren Domänenkanal zu bestätigen. Zeit, DNS, Netlogon und Zugang zur Auftragsfreigabe prüfen. Bei einer fehlgeschlagenen Verifikation Abschnitt 7.1 verwenden. Eine getrennte Tasksequenz mit neuer ID kann den ursprünglichen Neustartmarker nicht verwenden. Ein bereits beanspruchtes `Verify` lässt sich mit derselben Operations-ID ebenfalls nicht erneut starten.

**Fehlercode der Tasksequenz lesen.** [Invoke-Step.ps1](../Invoke-Step.ps1) meldet die Phase und eine feste Ursache ohne Auftragsinhalt. Für `Verify` müssen sowohl `<ID>.Execute` als auch `<ID>.restart` zu Operation, Generation, Sequenz und Zuweisung passen.

| Ausgabe nach `reason=` | Nächste Kontrolle |
|---|---|
| `CcmExecTimeout` | Die Wartezeit von fünf Minuten ist abgelaufen. Dienststart und Ereigniszeiten mit der Bootzeit abgleichen. |
| `CcmExecUnavailable` | Dienst fehlt, ist nicht lesbar oder läuft nicht. Auch nach erfolgreicher Domänenprüfung wird sein Zustand erneut gelesen. |
| `DomainChannelTimeout` | 24 Prüfungen ohne Erfolg. DNS, Uhrzeit, Netlogon und Vertrauensstellung zum Computerkonto prüfen. |
| `StepFailed` | Übrige Fehler. Phase, Skriptzeile, lokale Marker, Worker- und Installerprotokolle abgleichen. |

**Das Gerät meldet Erfolg, der Koordinator aber keinen Abschluss.** Lokale Datei `<ID>.json` und den ursprünglichen Beleg unter `<Exchange>\Evidence\<Gerät>\<ID>.json` vergleichen. Der Knoten schreibt die lokale Kopie zuerst. Der Betreiber kann den SHA-256-Wert beider Dateien an den jeweiligen Speicherorten getrennt mit `Get-FileHash` prüfen. Bei vorübergehendem Leseproblem den Zugriff auf das Original wiederherstellen und nach Abschnitt 8.1 fortsetzen. Fehlt das Original, weichen die Dateien ab oder meldet MCM einen Fehler, keine Kopie als Ersatz einstellen. Belege sichern und den Vorgang als ungeklärt behandeln.

### 8.5 Head eingerichtet, Cluster oder Jobs fehlerhaft

Auf HN01 in derselben erhöhten Sitzung wie in Abschnitt 7.1 das tatsächliche Inventar lesen. Der folgende Block verändert keine Knoten. Bei fehlender Topologie kann die letzte Abfrage einen Fehler melden.

```powershell
if ($env:COMPUTERNAME -ne $c.Head) { throw 'Nur auf dem Head ausfuehren' }
. "$base\Operations\Cluster.ps1"
Import-HpcHeadCommands $c
Get-HpcNode -Scheduler $c.Head |
    Select-Object NetBiosName, DomainName, ManagementIpAddress,
        NodeRole, NodeState, HealthState, Template
Get-HpcClusterProperty -Scheduler $c.Head -Parameter -Name DisableCredentialReuse
Get-HpcNetworkTopology -Scheduler $c.Head
```

| Fehlerphase | Diagnose und Freigabegrenze |
|---|---|
| `Configure` | Bei fehlender Enterprise-Topologie die eindeutige Netzwerkkarte zur Profiladresse prüfen. Bei abweichender Topologie oder fremdem Installationskonto mit dem Clusterverantwortlichen klären. Keine bestehende Konfiguration überschreiben. Der Scheduler muss laufen, obwohl HN01 für Rechenaufträge offline ist. |
| `Check` oder `SqlMachine` | Die Bindungsprüfung aus dem [Operations-Handbuch](Betrieb-Operations.md) am betroffenen Gerät verwenden. Bei erfolgreichem Benutzertest und gescheiterter Maschinenprobe gezielt `HN01$`, dessen SQL-Rechte sowie die aktive Dienstverbindung prüfen. |
| `Join` | Namen, AD-Domäne, Adressen und Vorlagen beider Computes abgleichen. Bei fehlender Management-IP muss der FQDN eindeutig zur Profiladresse auflösen. Eine bereits laufende Vorlagenzuweisung prüfen. Keine doppelte Zuweisung und kein erzwungenes Online-Schalten unbekannter Knoten. |
| `Job` bis `Sweep` | Die im Scheduler vorhandenen Testjobs nach ID, Zeitpunkt und Ziel abgleichen. Bei Schritt 13 kann der erste Job bereits erfolgreich sein, obwohl der zweite scheitert. `RunAsUser`, Prozessidentität, Platzierung, Exitcodes und Rechenergebnisse kontrollieren. Nur den betroffenen Testauftrag untersuchen, keine fremden Jobs beenden. |

Ein bereits funktionsfähiger Cluster mit unvollständiger Abnahme bleibt für Benutzer gesperrt. Nach dokumentierter Klärung und Abschluss des alten Vorgangs kann bei vollständig eingerichteten, gesunden Knoten ein **neuer** `Validate`-Plan die Betriebsfähigkeit nachweisen. Er richtet keine Topologie ein, nimmt keine fehlenden Computes auf und ergänzt keine historischen Installationsbelege. Für eine durchgängige Erstabnahme gemäß [Lauf 10](Run10.md) ist bei manueller Reparatur ein neuer sauberer Versuch erforderlich.

## 9. Prüfumfang vor der nächsten Freigabe

Die [Setup-Tests](../tests/Setup.Tests.ps1) prüfen Argumente, sieben SQL-Zuordnungen, beschädigte Belege und den Wiederholungsschutz nach MSI-Fehler 1603. Auch ein frischer Head muss einen teilweise gefüllten Katalog vor dem Installerstart ablehnen. SQL-Antworten, Windows-Dienste, Zertifikatsspeicher und Installationsprozess sind dabei simuliert. Ein gekürztes Archiv muss bereits vor dem Entpacken scheitern.

```powershell
pwsh -NoProfile -File .\tests\Setup.Tests.ps1
pwsh -NoProfile -File .\tests\Run.ps1
```

Unter Windows lässt sich das vollständige Paketmedium mit den fünf Komponenten-Hashes und Microsoft-Signaturen prüfen, ohne den Installer zu starten.

```powershell
powershell.exe -NoProfile -File .\tests\Setup.Tests.ps1 `
    -MediaPath D:\Release\8364-A\Setup\v8364.zip
```

Die [Neustartbelege](https://github.com/slawak/hpc-azure/blob/2717840293c8cf4de9f604dc09ad84215ee70a24/docs/experiment-logs/20261221-08/reboots.csv) dokumentieren drei erfolgreiche Installationen und drei Zertifikatswechsel auf Build 6.3.8364.0. Im [Labor](https://github.com/slawak/hpc-azure/blob/2717840293c8cf4de9f604dc09ad84215ee70a24/docs/experiment-logs/20261221-08/README.md) startete die erste Prüfung des Heads bereits 35 Sekunden nach dem Boot. `CcmExec` lief erst nach 129 Sekunden. Deshalb wartet die Paketprüfung auf den Dienst. Die damalige separate Verifikation ist kein Betriebsverfahren. Für die drei Pakete gilt der [Prüfplan für Lauf 10](Run10.md).
