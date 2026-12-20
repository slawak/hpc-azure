# HPC Pack 2019 im eigenen Rechenzentrum

**Installations- und Betriebshandbuch  ·  Windows Server 2025  ·  Update 3  ·  Build 6.3.8364.0  ·  20. Dezember 2026**

<a id="k01"></a>

## 01 · Executive Summary

**HPC Pack lässt sich direkt mit einem Zertifikat der eigenen Zertifizierungsstelle (CA) installieren und unter derselben CA mit einem neuen HPC-Schlüsselpaar weiterbetreiben.** Der Head und beide Rechenknoten nutzten beim Setup ein von Microsoft Active Directory Certificate Services (AD CS) ausgestelltes Zertifikat. Nach der Erneuerung liefen auf beiden Rechenknoten wieder Jobs unter dem vorgesehenen Konto.

| Betriebsfrage | Ergebnis der Funktionsprüfungen |
|---|---|
| Wie starten wir einen neuen Cluster? | Mit dem ausgestellten Zertifikat auf allen drei Servern. Die CA stellt bereits das erste Kommunikationszertifikat aus. |
| Was ist bei bestehenden Clustern möglich? | Sowohl die Erneuerung eines selbstsignierten Zertifikats als auch die Migration zur CA gelangen ohne Neuinstallation. |
| Blieb die Ausführung korrekt? | Drei Clusterinstallationen, vier Zertifikatswechsel und zwölf bestätigte Neustarts. Alle 229 Aufgaben in 39 Jobs endeten erfolgreich. 135 Aufgaben liefen mit CA-Zertifikaten. |
| Welche Kontrollen griffen? | Windows erkannte die Sperrung eines Testzertifikats auf allen Mitgliedern. Zwei SQL-Stichproben bestätigten die erwartete Identität in allen 27 Sitzungen aus sechs Datenbanken. |

### Empfehlung für den Standort

Für neue Cluster die Unternehmens-PKI von Anfang an einplanen. Dieses Handbuch beschreibt die Konten, die Reihenfolge der Befehle und die Freigabekriterien. Ein zweites Team kann damit den Aufbau und die Wartung im eigenen Rechenzentrum nachvollziehen.

Nehmen Sie zuerst zwei Rechenknoten mit der eigenen Zertifikatsvorlage und einem dedizierten SQL Server ab. Prüfen Sie Ausfälle, Rückwechsel und Wiederherstellung. Anschließend folgt die Fachanwendung auf allen acht Rechenknoten. Der einzelne Head bleibt ein Ausfallpunkt.

> **Einsatzdauer.** Microsoft bietet nur noch eingeschränkten Support und nennt den 27. August 2027 als Supportende. Vor der Investition einen Verantwortlichen für die Ablösung benennen und den Übergang terminieren.

**Grundlage vom 20. Dezember 2026.** [Kapitel 43](#k43)–47 beschreiben die Prüfumgebung, die Messwerte und die zugehörigen Belege im [Projektarchiv](https://github.com/slawak/hpc-azure/tree/c7855baff1f7520eedcc756150d1f3a45716c516).

**Quellen**  
[CA-Nachweise](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/docs/experiment-logs/20261220-07/README.md) · [CA-Direktaufbau](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/docs/experiment-logs/20261220-07/B/events.csv) · [Jobs · CA-Aufbau](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/docs/experiment-logs/20261220-07/B/jobs.csv) · [Jobs · Migration](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/docs/experiment-logs/20261220-07/A/jobs.csv) · [Jobs · Selbstsignierung](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/docs/experiment-logs/20261220-06/jobs.csv) · [Supportende](https://learn.microsoft.com/en-us/powershell/high-performance-computing/hpc-pack-2019-retirement-migration-guide?view=hpc19-ps)

<a id="k02"></a>

## 02 · Vom Entwurf zur Betriebsfreigabe

**So nutzen Sie dieses Handbuch.** Technische Leiter finden das Zielbild und die Freigabepunkte in den ersten vier Kapiteln. Administratoren bauen den Pilotcluster mit den folgenden Arbeitsschritten auf. Die Kapitelnummer entspricht der PDF-Seite. Die Verweise am Seitenende öffnen den jeweiligen Beleg.

| Kapitel | Arbeitsschritt | Erwartetes Ergebnis |
|---|---|---|
| [03–04](#k03) | Zielbild und Reihenfolge abstimmen | Rollen, Grenzen und Verantwortliche sind festgelegt. |
| [05–08](#k05) | Systeme, Konten und Netz vorbereiten | Freigaben ab [Kapitel 53](#k53) beachten. Nur der Head erreicht SQL. |
| [09–12](#k09) | SQL Server bereitstellen | Sieben leere Kataloge und geprüfte Rechte. Vorher das Medium nach [Kapitel 22](#k22) prüfen. |
| [13–21](#k13) | Vertrauen einrichten und Schlüssel verteilen | Eine geprüfte Generation auf allen HPC-Mitgliedern. Hilfsfunktionen in [Kapitel 49](#k49) und [Kapitel 50](#k50). |
| [22–27](#k22) | Head und Rechenknoten installieren | Nach jedem Setup sofort [Kapitel 48](#k48) und danach [Kapitel 28](#k28) anwenden. |
| [28–31](#k28) | Dienste, Datenbankidentität und Jobs prüfen | Eine belastbare Ausgangsmessung für die Wartung liegt vor. |
| [32–37](#k32) | Kommunikation auf einen neuen Schlüssel umstellen | Neue Bindungen und Aufträge nach Neustart belegt. |
| [38–42](#k38) | Betrieb, Störungen und Ausbau planen | Standortfreigabe und Übergabe an eine zweite Person. |
| [43–47](#k43) | Prüfnachweise nachvollziehen | Installation und Jobs vergleichen, Erneuerung nach [Kapitel 45](#k45) prüfen. |
| [48–52](#k48) | Befehle zum Nachschlagen | Prüfstufe, Maschinencontainer, AD-Delegation und SQL-Ziele prüfen. |
| [53–57](#k53) | Firewallregeln planen und prüfen | Vor dem Beitritt Freigaben festlegen. Nach dem Setup und jedem Wechsel mit den Diensten abgleichen. |

### Was „geprüft“ hier bedeutet

**Im Labor** liefen die verlinkten Programme auf Windows Server 2025 mit Azure SQL Database. Für Neuinstallationen empfehlen wir das CA-Verfahren. **Offline geprüft** sind die für dieses Handbuch herausgelösten Beispiele. Ihre Befehle wurden auf Syntax und ausgewählte Abläufe mit Testdaten geprüft. **Am Standort** sind die reale Windows-Ausführung, die eigene CA und die lokale SQL-Instanz abzunehmen. [Kapitel 46](#k46) grenzt die Ebenen ab.

Die Beispiele verwenden feste Namen und bewusst einzelne Haltepunkte. Sie lassen sich ohne Azure-Steuerung ausführen. Für einen unbeaufsichtigten Gesamtprozess muss der Standort Freigaben, Geheimnisabruf, Protokollierung und Wiederaufnahme nach einem Neustart in die eigene Verwaltung integrieren. Quelltext zum Kopieren steht in der Markdown-Ausgabe.

**Quellen**  
[CA-Nachweise](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/docs/experiment-logs/20261220-07/README.md) · [Projektarchiv](https://github.com/slawak/hpc-azure/tree/c7855baff1f7520eedcc756150d1f3a45716c516) · [Systemanforderungen](https://learn.microsoft.com/en-us/powershell/high-performance-computing/system-requirements-for-hpc-pack?view=hpc19-ps) · [Testprogramm](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/tests/Run.ps1)

<a id="k03"></a>

## 03 · Ein Head und acht Rechenknoten

Der Head nimmt Benutzeraufträge entgegen, plant sie und speichert den Clusterzustand. Die Rechenknoten führen ausschließlich die zugewiesenen Aufgaben aus. Ein eigener SQL Server hält die sieben HPC-Datenbanken. Bestehende Verzeichnis-, DNS- und Zertifikatsdienste bleiben in der Verantwortung der jeweiligen Betriebsteams.

```mermaid
flowchart TB
    client["Fachbereich mit HPC-Client"]
    ad["AD und DNS für Identitäten und Namen"]
    pki["Unternehmens-PKI für Vertrauenskette und Sperrlisten"]
    hn["HN01 für Verwaltung und Auftragsplanung"]
    cn["CN01 bis CN08 für Benutzeraufträge ohne SQL-Zugriff"]
    db["SQL01 mit sieben Datenbanken"]
    client -->|"Jobs"| hn
    hn -->|"TLS"| db
    hn -->|"Aufgaben"| cn
    ad -.- hn
    ad -.- cn
    pki -.- hn
    pki -.- cn
```

*Abb. 1. Zielarchitektur im Rechenzentrum. Die Pfeile zeigen den Weg der Aufträge und den SQL-Zugriff. Gestrichelte Linien kennzeichnen gemeinsam genutzte Dienste.*

### Rollen und Vertrauensgrenzen

| Komponente | Regel für den Standort | Prüfnachweis |
|---|---|---|
| HPC-Client | Benutzer reichen Jobs mit ihrer eigenen Identität ein. Sie benötigen keine lokalen Administratorrechte. | Job-ID, Benutzer und ausgeführter Rechner stimmen überein. |
| HN01 | Scheduler und Verwaltung laufen. Für Benutzerjobs bleibt der Head `Offline` mit Zusatzrolle `None`. | Dienste laufen. Kein Benutzerjob erhält HN01 als Ziel. |
| CN01 bis CN08 | Nur erwartete Domänenmitglieder zulassen. Der direkte SQL-Zugriff bleibt gesperrt. | Je Knoten `Online` und `OK`, erfolgreicher Job und negative SQL-Probe. |
| SQL01 | Innerhalb des HPC-Clusters darf nur HN01 die Instanz erreichen. Der DBA verwaltet sie getrennt. | SQL-Audit, TLS und sieben Tabellenproben nach Neustart. |
| AD, DNS und PKI | Gruppen, Namen und Zertifikatsprofile vorab genehmigen. Der CA-Schlüssel verbleibt bei der PKI. | Sichere Domänenverbindung, eindeutige Namen und geprüfter Sperrstatus. |

> **Verfügbarkeit.** Ein einzelner Head bleibt ein Ausfallpunkt. Bei einem Neustart können vorübergehend keine Jobs eingereicht werden. Falls der Standort diese Unterbrechung nicht zulässt, muss er Hochverfügbarkeit gesondert planen und testen. Die Azure-Testumgebung mit zwei Rechenknoten ist in [Kapitel 43](#k43) beschrieben.

**Quellen**  
[CA-Nachweise](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/docs/experiment-logs/20261220-07/README.md) · [Status · CA-Aufbau](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/docs/experiment-logs/20261220-07/B/cluster.json) · [Verzeichnis](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/guest/Forest.ps1#L123-L251) · [Cluster](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/guest/Cluster.ps1#L3-L215) · [SQL-Prüfungen](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/guest/Database.ps1) · [AD-Vorbereitung](https://learn.microsoft.com/en-us/powershell/high-performance-computing/step-1-prepare-for-your-deployment?view=hpc19-ps)

<a id="k04"></a>

## 04 · Reihenfolge und Freigabepunkte

Für einen neuen Cluster das von der CA ausgestellte Zertifikat sofort beim Setup verwenden. Das Computerkonto des Heads muss für die SQL-Rechte bereits existieren. Vor der Installation den privaten Schlüssel, die Vertrauenskette und die sieben Datenbanken prüfen.

```mermaid
flowchart TB
    inv["Inventar mit Servern, Rollen und DNS-Namen festlegen"]
    ad["Knoten in Active Directory aufnehmen und Konten prüfen"]
    db["Sieben Datenbanken auf SQL Server bereitstellen"]
    cert["HPC-Zertifikat und Schlüssel installieren und Vertrauen prüfen"]
    pre["Vor dem Setup die SQL-Rechte für das Setupkonto und HN01$ prüfen"]
    setup["HPC Pack zuerst auf HN01 und dann auf den Compute-Knoten installieren"]
    check["Dienste, Datenbanken und Jobs je Knoten prüfen"]
    halt["Bei jedem Fehler stoppen, Belege sichern und Ursache klären"]
    done["Abnahme dokumentieren und Betrieb übergeben"]
    inv --> ad
    inv --> db
    inv --> cert
    ad --> pre
    db --> pre
    cert --> pre
    pre --> setup
    pre -.-> halt
    setup --> check
    check -.-> halt
    check --> done
```

*Abb. 2. Empfohlener Ablauf im Rechenzentrum. Die SQL-Rechte können zugewiesen werden, sobald das AD-Objekt von HN01 besteht.*

### Vor jeder Freigabe

| Übergang | Freigabekriterium | Bei Abweichung |
|---|---|---|
| Vor Setup | Netz nach [Kapitel 08](#k08) vorbereitet. Identität und Zeit stimmen. SQL ist zugänglich, die Kataloge sind leer. Das Zertifikat ist geprüft. | Kein Setup starten. Abweichung am betroffenen System klären. |
| Vor Compute-Setup | Version, Dienste, Datenbankzuordnung, Zertifikatsbindung und Topologie sind bestätigt. | Die Compute-Knoten bleiben gesperrt. |
| Vor Jobfreigabe | Jeder Rechenknoten liefert einen eigenen erfolgreichen Job mit richtigem Host und Prozesskonto. | Keine Rotation oder Freigabe für Nutzer. |
| Vor Stilllegung | Neue Bindung und neue Jobs auch nach unabhängiger Kontrolle erfolgreich. | Alten Schlüssel erhalten und Ursache klären. |

**Ablaufsteuerung.** Nur ein Administrator oder ein Steuerprogramm darf den Cluster zur selben Zeit ändern. Vor jedem Schritt Ziel, Generation und erwarteten Ausgangszustand erfassen. Nach dem Schritt den tatsächlichen Zustand neu lesen. Ein fehlender Rückgabewert lässt offen, ob die Aktion bereits wirksam war.

**Quellen**  
[Einstieg](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/Invoke-Lab.ps1) · [Ablaufsteuerung](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/Workflow.ps1#L218-L410) · [CA-Direktaufbau](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/docs/experiment-logs/20261220-07/B/events.csv) · [Systemanforderungen](https://learn.microsoft.com/en-us/powershell/high-performance-computing/system-requirements-for-hpc-pack?view=hpc19-ps)

<a id="k05"></a>

## 05 · Server und Software vorbereiten

**Erprobt.** Auf den Windows-Servern lief HPC Pack 6.3.8364.0. Verwenden Sie für den Pilotbetrieb vorinstallierte Server und eine eigene SQL-Instanz. Die Beispielnamen aus dem Labor müssen Sie durch Ihr freigegebenes Inventar ersetzen.

### Mindestanforderungen und Zielwahl

| Komponente | Vorgabe für die Planung |
|---|---|
| Windows | Windows Server 2025 x64 ab HPC Pack 2019 Update 3. Verwenden Sie einen aktuell freigegebenen Patchstand. |
| Sprache | Serverbetriebssystem und HPC-Installation müssen dieselbe unterstützte Sprache verwenden. Für die Beispiele Englisch wählen. Microsoft nennt auch Japanisch und vereinfachtes Chinesisch. |
| Head | Microsoft nennt mindestens 4 Kerne, 8 GB RAM und 50 GB freien Speicher. Als Ausgangswert für die Planung 8 Kerne, 16 GB und 100 GB frei ansetzen. |
| Rechenknoten | Mindestens 4 Kerne. Für den Pilotbetrieb mindestens 4 GB RAM und 80 GB freien Speicher vorsehen. Speicherbedarf und Kernzahl müssen zur Fachanwendung passen. |
| Laufzeit | .NET Framework ab 4.7.2, im Paket ist 4.8 enthalten. Bei .NET-SOA-Diensten zusätzlich die Anforderungen an .NET und ASP.NET Core 8 auf den Compute-Knoten prüfen. |
| SQL | Dedizierte Standard- oder Enterprise-Instanz. SQL Server 2022 ist ein lokal zu qualifizierender Kandidat. Betriebssystem, SQL-Patchstand, TLS und Sicherung vorab prüfen. |

### Verbindliches Inventar anlegen

Erfassen Sie pro Host Name, vollqualifizierten DNS-Namen (FQDN), IP, Netzwerkkarte, Windows-Version, Rolle, Domänenobjekt und Verantwortlichen. Dokumentieren Sie SQL-Port, Serverzertifikat, sieben Katalognamen, Wartungsfenster und Wiederherstellungsziel. Beispiele für HN01, CN01 und CN02 nutzen feste Adressen. Auf Servern Windows PowerShell 5.1 x64 einsetzen, auf der Ausstellungsstation PowerShell 7.4. Für den DBA wird ein geprüftes Modul `SqlServer` mit `Invoke-Sqlcmd` benötigt. Das Vollmedium vor der ersten Nutzung nach [Kapitel 22](#k22) verifizieren.

> **Größenordnung.** Die fünf Azure-VMs waren jeweils `Standard_D4s_v5`. Aus den kleinen Funktionsjobs lässt sich keine Kapazität für Fachanwendungen ableiten. Hochverfügbarkeit, Broker, Service Fabric und GPU- oder MPI-Last gehören in eine eigene Abnahme.

**Quellen**  
[Systemanforderungen](https://learn.microsoft.com/en-us/powershell/high-performance-computing/system-requirements-for-hpc-pack?view=hpc19-ps) · [Vollmedium](https://www.microsoft.com/en-us/download/details.aspx?id=108895) · [SQL und Windows](https://learn.microsoft.com/en-us/troubleshoot/sql/database-engine/install/windows/use-sql-server-in-windows) · [CA-Nachweise](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/docs/experiment-logs/20261220-07/README.md)

<a id="k06"></a>

## 06 · AD-Konten und Berechtigungen

**Im Labor bestätigt.** Alle drei HPC-Server traten der Domäne bei. Der Domänencontroller protokollierte Kerberos-Anmeldungen des Setupkontos von allen drei Rechnern. Die Beitrittsrechte wurden anschließend entzogen. Benutzerjobs liefen mit dem separaten Jobkonto.

| Identität | Rechte und Verwendung | Kontrolle |
|---|---|---|
| `HPCLAB\hpcjoin` | Temporäres Domänenkonto. Nur Computerobjekte in `OU=HPC` erstellen. Im Labor auf einen Tag befristet. | Nach Beitritt Konto deaktivieren und die objektbezogene Delegation entfernen. |
| `HPCLAB\hpcsetup` | Domänenbenutzer und lokaler Administrator auf HN01 und allen Rechenknoten. Startet Setup erhöht und wird im Labor als HPC-Installationskonto hinterlegt. | Kein Domänenadministrator. Auf DC, CA und SQL-Betriebssystem keine lokale Adminrolle erteilen. |
| `HPCLAB\hpcjob` | Gewöhnlicher Benutzer, in HPC ausschließlich Rolle `User`. Erhält nur die für Jobs erforderlichen Dateirechte. | Kein lokaler Administrator. `whoami` im Job muss dieses Konto bestätigen. |
| `HPCLAB\HN01$` | Computerkonto des Heads. Bei Diensten unter LocalSystem die erwartete Netzwerkidentität für Windows-Authentifizierung an SQL. | Dienstkonto und tatsächliche SQL-Sitzungen separat nachweisen. |
| DBA und Berichtsgruppe | Temporär privilegierte SQL-Vorbereitung durch den DBA. Berichtszugriff separat über z. B. `HPCLAB\HpcReportsAdmin`. | Keine SQL-Administratorrolle an HPC- oder Jobkonto vererben. |

### Beitritt und Abschluss

1. Im Labor erstellt DC01 die Gesamtstruktur `hpc.test`. In einer bestehenden Domäne nur die freigegebene OU und die vorgesehenen Konten nutzen. Den domänenweiten Wert `ms-DS-MachineAccountQuota` nicht ungeprüft auf den Laborwert 0 setzen.
2. Jeden Server unter seinem endgültigen Namen aufnehmen. Vorhandene Computerobjekte erfordern ein getrenntes Verfahren für die Wiederverwendung. Neustart und sichere Verbindung zur Domäne bestätigen.
3. Das Setupkonto der lokalen Administratorgruppe mit SID `S-1-5-32-544` hinzufügen. Mit `Get-LocalGroupMember -SID S-1-5-32-544` kontrollieren. Join-Delegation entziehen und Kontostatus dokumentieren.

**Kontenpflege.** Die drei Laborkonten gehörten im AD nur der Gruppe „Domänen-Benutzer“ an. Kennwörter getrennt verwalten. Nach einem Kennwortwechsel des Setupkontos auch die in HPC hinterlegten Anmeldedaten prüfen und aktualisieren. Vergeben Sie keine AD-Beitrittsrechte an das Jobkonto.

**Quellen**  
[Verzeichnis](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/guest/Forest.ps1#L123-L251) · [Beitritt](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/guest/Member.ps1) · [Cluster](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/guest/Cluster.ps1#L3-L215) · [AD-Vorbereitung](https://learn.microsoft.com/en-us/powershell/high-performance-computing/step-1-prepare-for-your-deployment?view=hpc19-ps) · [Join-Rechte](https://learn.microsoft.com/en-us/windows-server/identity/ad-ds/manage/active-directory-domain-join-permissions) · [Kerberos](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/docs/experiment-logs/20261219-04/README.md#L14) · [CA-Nachweise](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/docs/experiment-logs/20261220-07/README.md)

<a id="k07"></a>

## 07 · Konten anlegen und Server aufnehmen

**Beispiel für einen leeren Pilotbereich.** Die Domäne `hpc.test` mit NetBIOS-Namen `HPCLAB`, die OU `HPC` sowie die AD-DNS-Zone sind bereits eingerichtet. In einer bestehenden Domäne die zuständigen Verzeichnisadministratoren einbeziehen. Netz nach [Kapitel 53](#k53) vorbereiten. Auf einer Verwaltungsstation mit AD-Modul ausführen. Vorhandene Konten zuerst prüfen, nie blind überschreiben.

```powershell
$ErrorActionPreference = 'Stop'
Import-Module ActiveDirectory
$Ou = 'OU=HPC,DC=hpc,DC=test'
Get-ADOrganizationalUnit -Identity $Ou
foreach ($Sam in 'hpcjoin','hpcsetup','hpcjob') {
    if (Get-ADUser -Filter "SamAccountName -eq '$Sam'") { throw "Bestand $Sam" }
    $Pw = Read-Host "Eigenes Kennwort für $Sam" -AsSecureString
    New-ADUser -Name $Sam -SamAccountName $Sam -UserPrincipalName "$Sam@hpc.test" `
        -Path $Ou -AccountPassword $Pw -Enabled $true
}
Set-ADAccountExpiration hpcjoin -DateTime (Get-Date).AddDays(1)
```

Delegieren Sie für `hpcjoin` an dieser OU das Erstellen von Computerobjekten. Die Befehle in [Kapitel 51](#k51) beschränken die Delegation auf diese Objektklasse. Überprüfen Sie die effektiven Rechte mit der AD-Verwaltung. Die neue Maschine muss ihren endgültigen Namen tragen, auf AD-DNS zeigen und darf noch kein AD-Objekt besitzen.

### Auf jedem der drei HPC-Server

```powershell
# Lokal erhöht, vor dem Beitritt
$ErrorActionPreference = 'Stop'
if ($env:COMPUTERNAME -notin 'HN01','CN01','CN02') { throw 'Ziel' }
Add-Computer -DomainName hpc.test -OUPath 'OU=HPC,DC=hpc,DC=test' `
    -Credential (Get-Credential 'HPCLAB\hpcjoin') -Restart
```

```powershell
# Nach Neustart mit lokaler Administration, Windows PowerShell x64
$ErrorActionPreference = 'Stop'
if (!(Test-ComputerSecureChannel)) { throw 'Domänenverbindung prüfen' }
Add-LocalGroupMember -SID S-1-5-32-544 -Member 'HPCLAB\hpcsetup'
Get-LocalGroupMember -SID S-1-5-32-544
```

**Abschluss in AD.** Alle drei Computerobjekte und sicheren Kanäle bestätigen. Auf der Verwaltungsstation `Disable-ADAccount -Identity hpcjoin -Server DC01.hpc.test` ausführen. Die einzelne erteilte OU-Berechtigung entfernen und kontrollieren. `Get-ADUser hpcjoin` muss `Enabled=False` ergeben. Vor dem Setup neu als `hpcsetup` anmelden und den erhöhten Prozess prüfen.

**Quellen**  
[Verzeichnis](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/guest/Forest.ps1#L123-L251) · [Beitritt](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/guest/Member.ps1) · [Domänenbeitritt](https://learn.microsoft.com/en-us/powershell/module/microsoft.powershell.management/add-computer?view=powershell-5.1) · [AD-Konto](https://learn.microsoft.com/en-us/powershell/module/activedirectory/new-aduser?view=windowsserver2025-ps) · [Join-Rechte](https://learn.microsoft.com/en-us/windows-server/identity/ad-ds/manage/active-directory-domain-join-permissions) · [AD-Kontrolle](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/docs/experiment-logs/20261219-03/README.md#L14)

<a id="k08"></a>

## 08 · DNS, Netzwerk und Firewall abnehmen

**Vor dem Beitritt** die Verbindungen aus [Kapitel 53](#k53) bis [Kapitel 55](#k55) mit dem Netzwerkteam festlegen. Danach mit [Kapitel 56](#k56) die tatsächlich wirksamen Regeln erfassen und mit [Kapitel 57](#k57) die Zugriffsgrenzen prüfen. Diese Kontrolle nach Setup und Rotation wiederholen.

### Verbindungen vorab planen

| Quelle und Ziel | Prüfgrundlage |
|---|---|
| Mitglieder → AD, DNS und Zeit | Die Domänenverbindungen und die Verwaltungszugriffe stehen in [Kapitel 53](#k53). Alle zuständigen Domänencontroller und den Ausweichpfad prüfen. |
| HN01 → SQL01 | Fester Instanzport, hier TCP 1433. DNS-Name und SQL-Zertifikat müssen übereinstimmen. Separate Regel für die DBA-Verwaltungsstation. |
| Head und Rechenknoten | [Kapitel 54](#k54) trennt die Richtungen. Auf beiden Seiten den benötigten Dienst ermitteln. `Enterprise` bezeichnet hier ein gemeinsames Netz für den Cluster. |
| PKI und Clients | [Kapitel 55](#k55) unterscheidet Zertifikatsantrag, Vertrauensprüfung und Jobeinreichung. Nur benannte Ziele zulassen. |

**Im Labor.** Der Netzwerkfilter sperrte RDP und WinRM eingehend und erlaubte sonst weitgehend den Verkehr zwischen den drei HPC-Servern. Die Windows-Firewall blieb aktiv. Die Azure-Freigaben für Internetzugriff über TCP 80/443 und Aktivierung über TCP 1688 gehören nicht zum lokalen HPC-Portbedarf.

### Windows-Prüfung auf jedem HPC-Mitglied

```powershell
Resolve-DnsName _ldap._tcp.dc._msdcs.hpc.test -Type SRV
Resolve-DnsName hn01.hpc.test -Type A
Test-ComputerSecureChannel
w32tm /query /status
Test-NetConnection sql01.hpc.test -Port 1433
Get-NetFirewallProfile -PolicyStore ActiveStore |
    Select-Object Name, Enabled, DisabledInterfaceAliases
```

Erwartet werden eine eindeutige Adresse pro Host, `True` für den Domänenkanal und SQL-Erreichbarkeit nur von HN01. Prüfen Sie die Ablehnung von jedem Rechenknoten aus gegen denselben funktionsfähigen Endpunkt. Ein Timeout allein identifiziert keine Firewallregel. Portlisten und aktive Regeln nach der Installation erneut vergleichen. Alle Windows-Firewallprofile bleiben aktiv.

**Quellen**  
[Netzfilter](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/infra/security.tf) · [Gastprüfung](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/guest/Main.ps1) · [HPC-Rollen und Ports](https://learn.microsoft.com/en-us/powershell/high-performance-computing/hpcpack-burst-to-azure-iaas-nodes?view=hpc19-ps#configure-network-security-group-for-azure-virtual-network) · [HPC-Firewall](https://learn.microsoft.com/en-us/powershell/high-performance-computing/understanding-firewall-configuration-for-hpc-networks?view=hpc19-ps) · [AD-Ports](https://learn.microsoft.com/en-us/troubleshoot/windows-server/active-directory/config-firewall-for-ad-domains-and-trusts) · [SQL-Ports](https://learn.microsoft.com/en-us/sql/database-engine/configure-windows/configure-a-windows-firewall-for-database-engine-access?view=sql-server-ver16) · [Wirksame Netzfilter](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/agent/access/LocalHpc.Verification.ps1#L111-L150)

<a id="k09"></a>

## 09 · Sieben Datenbanken und ihre Rechte

Der einzelne Head Node benötigt in dieser Betriebsart auch die beiden Kataloge mit „HA“ im Namen. Für jeden Katalog übergibt das Setup eine eigene Verbindung. Prüfen Sie nach dem Setup die Zuordnung und mindestens ein bekanntes Schemaobjekt pro Datenbank. Auf dem Head liegt `HAStorageDbConnectionString` unter `HKLM:\SOFTWARE\Microsoft\HPC\Security`. Die übrigen sechs Verweise stehen in `HPCHAStorage.dbo.DataTable`. Die Prüfung aus [Kapitel 52](#k52) zeigt die Zuordnungen ohne Ausgabe der Verbindungsdaten.

| Datenbank | Setup-Parameter | Beispiel einer Tabelle unter `dbo` |
|---|---|---|
| HPCManagement | `-MgmtDbConStr` | `UserAuthorization` |
| HPCScheduler | `-SchdDbConStr` | `NodeCounter` |
| HPCReporting | `-RptDbConStr` | `AggJob` |
| HPCDiagnostics | `-DiagDbConStr` | `DiagnosticTests` |
| HPCMonitoring | `-MonDbConStr` | `tbhpcmon_MetricDefinitions` |
| HPCHAStorage | `-HAStorageDbConStr` | `DataTable` |
| HPCHAWitness | `-HAWitnessDbConStr` | `HeartBeatTable` |

### Zielmodell auf dem eigenen SQL Server

Der DBA legt Windows-Anmeldungen für die Setup-Identität und die Head-Identität an. Die Microsoft-Skripte aus dem Vollmedium richten in jedem Katalog die Rollen `db_datareader`, `db_datawriter` und `db_ddladmin` sowie `EXECUTE` und `VIEW DEFINITION` ein. Das Setupkonto erhält zusätzlich `ALTER`. Die Berichtsgruppe ist optional und wird vom 8364-Skript für `HPCReporting` verarbeitet.

Die Rechte sind der Ausgangspunkt für die Qualifikation. Protokollieren Sie die effektiven Berechtigungen einschließlich geerbter Gruppenrechte. Lassen Sie den DBA nach der Installation vorübergehende Rechte prüfen und Änderungen mit Neustart, Job und Wartungstest abnehmen. Eine pauschale dauerhafte Mitgliedschaft der HPC-Konten in `sysadmin` ist dafür nicht erforderlich.

### Was Azure anders macht

Im Labor erhielt `hpc_head` als externer Benutzer pro Katalog die drei Rollen und die drei direkten Rechte einschließlich `ALTER`. Die Zuordnung verwendete die Client-ID der verwalteten Head-Identität. Der Build nutzt dafür einen HPC-spezifischen Anbieter mit `UID=AnyString` und `Authentication=Active Directory Interactive`. Diese Kombination gehört nicht in das lokale SQL-Beispiel. Die verwaltete Identität war in beiden Stichproben mit 27 SQL-Sitzungen nachweisbar. Die Aussagegrenzen und die lokale Prüfung beschreibt [Kapitel 29](#k29).

**Quellen**  
[SQL-Prüfungen](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/guest/Database.ps1) · [Medienanalyse](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/research/medium.md) · [Vollmedium](https://www.microsoft.com/en-us/download/details.aspx?id=108895) · [Externer SQL Server](https://learn.microsoft.com/en-us/powershell/high-performance-computing/step-1-prepare-the-remote-database-servers?view=hpc19-ps) · [DB-Planung](https://learn.microsoft.com/en-us/powershell/high-performance-computing/database-capacity-planning-and-tuning-for-microsoft-hpc-pack?view=hpc19-ps) · [SQL · Migration](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/docs/experiment-logs/20261220-07/A/sql-sessions.json) · [SQL · CA-Aufbau](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/docs/experiment-logs/20261220-07/B/sql-sessions.json)

<a id="k10"></a>

## 10 · Lokalen SQL Server vorbereiten

**Offline geprüft.** Die Aufrufe für die Windows-Konten wurden mit dem Originalskript geprüft ([Kapitel 46](#k46)). Der DBA muss die SQL-Anweisungen am Standort noch ausführen und prüfen. Verwenden Sie eine neue, dedizierte Instanz mit geprüftem Backup, aktiviertem TCP/IP und einem vertrauenswürdigen TLS-Serverzertifikat für den verwendeten DNS-Namen. Aktivieren Sie TLS vorab. Das SQL-Dienstkonto benötigt Lesezugriff auf den zugehörigen Schlüssel. Legen Sie die Berichtsgruppe an oder lassen Sie die Zeile `HpcReportsAdminGroup` weg. HN01 muss bereits ein Computerkonto besitzen.

### 1. Ausgangszustand erfassen

Prüfen Sie die Namen aus [Kapitel 09](#k09) gegen `sys.databases`, gleichnamige Anmeldungen gegen `sys.server_principals` und den Bestand an benutzerdefinierten SQL-Meldungen. Die Skripte können vorhandene Datenbankbenutzer neu anlegen und Instanzmeldungen verändern. Bei Namenskollisionen, produktiven Daten oder einem unvollständigen Erstversuch abbrechen. Die Option `-WhatIf` bietet hier keine verlässliche Vorschau.

### 2. Microsoft-Skript aus dem Vollmedium verwenden

Führen Sie das geprüfte Skript als DBA mit zeitlich begrenztem `sysadmin` aus. Belassen Sie die SQL-Dateien im selben Ordner. Lassen Sie `-LegacyHaMode` weg. Prüfen Sie vorher den Speicherort. Bei `default` leitet das Skript den Pfad aus `master.mdf` ab und legt Daten und Logs zusammen. Für getrennte Volumes muss der DBA die Dateikonfiguration planen.

```powershell
# Auf dem DBA-Rechner, nach Prüfung des vollständigen Mediums
$ErrorActionPreference = 'Stop'
Import-Module SqlServer
Set-Location C:\HPC8364\setup
Get-Command Invoke-Sqlcmd -ErrorAction Stop
Get-Command .\SetupHpcDatabase.ps1 -Syntax
$db = @{
    ServerInstance       = 'sql01.hpc.test,1433'
    HpcSetupUser         = 'HPCLAB\hpcsetup'
    HeadNodeList         = @('HPCLAB\HN01$')
    HpcReportsAdminGroup = 'HPCLAB\HpcReportsAdmin'
}
.\SetupHpcDatabase.ps1 @db
```

### 3. Ergebnis abnehmen

Prüfen Sie alle sieben Kataloge, Logins, Benutzer, Rechte und SQL-Meldungen. Mit der Setup-Identität müssen alle sieben Verbindungen vom Head aus über TLS funktionieren. Die Anwendungsobjekte entstehen erst beim HPC-Setup. Bei Teilfehlern den DB-Zustand einzeln abgleichen.

**Quellen**  
[SQL-Prüfungen](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/guest/Database.ps1) · [Medienanalyse](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/research/medium.md) · [Vollmedium](https://www.microsoft.com/en-us/download/details.aspx?id=108895) · [Externer SQL Server](https://learn.microsoft.com/en-us/powershell/high-performance-computing/step-1-prepare-the-remote-database-servers?view=hpc19-ps) · [SQL-TLS](https://learn.microsoft.com/en-us/sql/database-engine/configure-windows/configure-sql-server-encryption?view=sql-server-ver16) · [SQL-Test](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/tests/Database.Tests.ps1#L133-L198)

<a id="k11"></a>

## 11 · Leere Datenbanken sicher erkennen

**Für eine Neuinstallation auf SQL01.** Der DBA prüft nach dem Anlegen alle sieben Datenbanken mit seiner noch aktiven `sysadmin`-Berechtigung. So kann eine eingeschränkte Sicht des Setupkontos keine leere Datenbank vortäuschen. Als leer gilt hier ein Katalog ohne benutzerdefinierte Objekte in `sys.objects`. Benutzer und Rollen dürfen bereits bestehen.

### Die Prüfung für einen Katalog definieren

In Windows PowerShell 5.1 x64 diesen Block und die Funktion der nächsten Seite laden. Beide lesen ausschließlich Metadaten über eine TLS-Verbindung mit Zertifikatsprüfung. Die Variante für Windows-Anmeldung ist offline geprüft. Der Laborlauf verwendete Azure SQL.

```powershell
function Test-HpcCatalog($Name,$Table,[ValidateSet('DBA','Vor','Nach')]$Phase) {
    $ErrorActionPreference = 'Stop'
    foreach ($s in @($Name,$Table)) {
        if ($s -isnot [string] -or $s -cnotmatch '\A[A-Za-z0-9_]+\z') {
            throw 'SQL-Name ungültig'
        }
    }
    $dba = [int]($Phase -eq 'DBA')
    $after = [int]($Phase -eq 'Nach')
    $c = New-Object System.Data.SqlClient.SqlConnection
    try {
        $c.ConnectionString = "Server=tcp:sql01.hpc.test,1433;Database=$Name;" +
            'Integrated Security=True;Encrypt=True;TrustServerCertificate=False'
        $c.Open()
        $q = $c.CreateCommand()
        $q.CommandText = @"
SELECT CASE WHEN DB_NAME() = N'$Name'
AND DATABASEPROPERTYEX(DB_NAME(),'Updateability') = N'READ_WRITE'
AND HAS_PERMS_BY_NAME(DB_NAME(),'DATABASE','VIEW DEFINITION') = 1
AND IS_SRVROLEMEMBER('sysadmin') = $dba
AND (($dba = 1 AND USER_NAME() = N'dbo') OR ($dba = 0
 AND ORIGINAL_LOGIN() = N'HPCLAB\hpcsetup' AND USER_NAME() = ORIGINAL_LOGIN()
 AND IS_ROLEMEMBER('db_owner') = 0))
AND (($after = 0 AND NOT EXISTS (SELECT 1 FROM sys.objects WHERE is_ms_shipped=0))
 OR ($after = 1 AND OBJECT_ID(N'dbo.$Table','U') IS NOT NULL))
THEN 1 ELSE 0 END
"@
        if ($q.ExecuteScalar() -ne 1) { throw "$Phase fehlgeschlagen in $Name" }
    } finally { $c.Dispose() }
}
```

Ein unbekannter SQL-Prüfwert führt zum Abbruch. Auch bei fehlenden Rechten oder einem TLS-Fehler anhalten. Die Ursache mit dem DBA klären und die Prüfung vollständig wiederholen. Keine zusätzlichen Rechte vergeben.

**Quellen**  
[SQL-Prüfungen](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/guest/Database.ps1) · [Medienanalyse](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/research/medium.md) · [SQL-TLS](https://learn.microsoft.com/en-us/sql/database-engine/configure-windows/configure-sql-server-encryption?view=sql-server-ver16) · [CA-Nachweise](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/docs/experiment-logs/20261220-07/README.md)

<a id="k12"></a>

## 12 · Sieben Kataloge vor und nach dem Setup prüfen

Die Zuordnung entspricht `Get-LabDbPlan` aus `src/guest/Database.ps1`. Die erste Spalte enthält die Kürzel der sieben Setup-Schalter. Die Funktion gibt erst nach erfolgreicher Prüfung aller Kataloge Ergebnisse aus.

```powershell
function Test-HpcDatabases {
    param([Parameter(Mandatory)][ValidateSet('DBA','Vor','Nach')][string]$Phase)
    $ErrorActionPreference = 'Stop'
    if ($Phase -ne 'DBA' -and $env:COMPUTERNAME -ne 'HN01') {
        throw 'Setupkonto nur auf HN01 prüfen'
    }
    $plan = [ordered]@{
        Mgmt      = 'HPCManagement',  'UserAuthorization'
        Schd      = 'HPCScheduler',   'NodeCounter'
        Rpt       = 'HPCReporting',   'AggJob'
        Diag      = 'HPCDiagnostics', 'DiagnosticTests'
        Mon       = 'HPCMonitoring',  'tbhpcmon_MetricDefinitions'
        HAStorage = 'HPCHAStorage',   'DataTable'
        HAWitness = 'HPCHAWitness',   'HeartBeatTable'
    }
    if ($plan.Count -ne 7) { throw 'Prüfplan unvollständig' }
    $result = foreach ($item in $plan.GetEnumerator()) {
        $name,$table = $item.Value
        Test-HpcCatalog $name $table $Phase
        "$Phase OK  $name  -$($item.Key)DbConStr"
    }
    $result
}
```

### Vor der Installation

Bis zum Start des Head-Setups alle anderen Schemaänderungen ausschließen. Zuerst auf dem DBA-Rechner ausführen und sieben Erfolge dokumentieren. Danach die temporäre DBA-Berechtigung beenden.

```powershell
Test-HpcDatabases -Phase DBA
```

Unmittelbar vor dem Setup auf HN01 als `HPCLAB\hpcsetup` beide Funktionen laden. Erst mit sieben weiteren Erfolgen fortfahren.

```powershell
Test-HpcDatabases -Phase Vor
```

### Nach der Installation

Nach einem Neustart beide Funktionen erneut laden. Auf HN01 mit demselben Setupkonto vor dem Rechteentzug prüfen.

```powershell
Test-HpcDatabases -Phase Nach
```

Sieben Erfolge bestätigen jeweils eine erwartete Tabelle unter `dbo`. Die Vollständigkeit des Schemas und die Identität der laufenden Dienste sind damit noch offen. [Kapitel 52](#k52) prüft die gespeicherten Ziele, [Kapitel 29](#k29) die SQL-Sitzungen.

**Quellen**  
[SQL-Prüfungen](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/guest/Database.ps1) · [Medienanalyse](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/research/medium.md) · [SQL-TLS](https://learn.microsoft.com/en-us/sql/database-engine/configure-windows/configure-sql-server-encryption?view=sql-server-ver16) · [CA-Nachweise](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/docs/experiment-logs/20261220-07/README.md)

<a id="k13"></a>

## 13 · Entscheidung über das Vertrauensmodell

**Für Neuinstallationen empfehlen wir die Unternehmens-CA ab dem ersten Setup.** Die direkte Installation und der Wechsel auf ein neues Schlüsselpaar unter derselben CA gelangen im Labor. Die Unternehmens-PKI muss das erforderliche Profil ausstellen und aktuelle Sperrinformationen liefern. Bei einem bereits selbstsigniert betriebenen Cluster ist eine Migration ohne Neuinstallation möglich.

| Entscheidung | Selbstsigniertes Zertifikat | Von einer CA ausgestelltes Zertifikat |
|---|---|---|
| Wer schafft Vertrauen? | Der Betrieb verteilt das öffentliche Zertifikat einzeln an alle Teilnehmer. Jede neue Generation braucht einen neuen Vertrauenseintrag. | Die PKI verteilt den öffentlichen Stamm und bei Bedarf Zwischenzertifikate. Das neue Blatt wird bis zum freigegebenen Stamm geprüft. |
| Was liegt auf dem Knoten? | Das Blatt mit Schlüssel in `LocalMachine\My` und eine öffentliche Kopie in `Root`. | Das Blatt mit Schlüssel in `My`. In `Root` liegt der genehmigte Stamm. Das ausgestellte Blatt darf dort nicht liegen. |
| Wie wird gesperrt? | Kein unabhängiger Sperrdienst für diesen Vertrauensanker. Auf allen Verbrauchern Vertrauen und Schlüssel entziehen. | Die CA sperrt die Seriennummer. Listen oder Online-Dienst müssen erreichbar, aktuell und wirksam sein. |
| Was wurde getestet? | Zwei Neuinstallationen und zwei Erneuerungen mit neuem Schlüsselpaar. | Direktinstallation, Erneuerung unter gleicher CA, Migration und Sperrprüfung auf allen drei Rechnern. |

### Den gemeinsamen Schlüssel schützen

Das erprobte Verfahren verwendet **ein gemeinsames Schlüsselpaar** für Head und Rechenknoten. Ein kompromittierter Knoten gefährdet daher die ganze Generation. Auch mit CA bleibt dieses Risiko bestehen. Geben Sie jedem Server nur das HPC-Blatt mit dem zugehörigen Schlüssel. DC, CA und SQL benötigen diesen Schlüssel nicht. Der Signaturschlüssel der CA bleibt bei der PKI.

Beschränken Sie Zugriff auf Paket, Kennwort, Installationskonto und Transportweg. Vermeiden Sie Protokolle mit Geheimnissen, offene Freigaben und Klartext in Prozessargumenten. Schützen und überwachen Sie auch die Verwaltungsstation. Sperren Sie unberechtigte Vorlagenänderungen und begrenzen Sie die Ausstellung mit benutzerdefinierten DNS-Namen auf geprüfte Anträge.

> **Entscheidung vor dem Pilotversuch.** Falls die Sicherheitsrichtlinie einen eigenen Schlüssel je Knoten verlangt, muss die Technik diesen Entwurf gesondert klären. Der Laborversuch liefert dafür keinen Nachweis.

**Quellen**  
[HPC-Zertifikate](https://learn.microsoft.com/en-us/powershell/high-performance-computing/manage-hpc-pack-certificates?view=hpc19-ps) · [Versionshinweise](https://github.com/Azure/hpcpack/blob/25374c26eadcbc6a206c5db89bee4aa3271a596b/CHANGELOG.md#L15-L33) · [RFC 5280](https://www.rfc-editor.org/rfc/rfc5280.html#section-4.2.1.3) · [Erzeugung](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/Certificates.ps1) · [Bindungen](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/guest/Certificates.ps1) · [Selbstsignierung](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/docs/experiment-logs/20261220-06/README.md) · [CA-Nachweise](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/docs/experiment-logs/20261220-07/README.md)

<a id="k14"></a>

## 14 · Das zulässige Zertifikat vorab festlegen

**Sollprofil für die folgenden Beispiele.** Das HPC-Blatt ist ein Endzertifikat. Der Antrag umfasst den Head und alle Rechenknoten. Die CA darf einen Antrag gemäß ihrer Richtlinie verändern. Prüfen Sie deshalb immer das tatsächlich signierte Ergebnis.

| Merkmal | Erwartung im Beispiel für den Standort |
|---|---|
| Identität | `CN=HN01`. Die alternativen Namen (SAN) enthalten exakt alle kurzen und vollqualifizierten Rechnernamen, ohne Platzhalter. |
| Schlüssel und Laufzeit | Neuer RSA-Schlüssel mit 2.048 Bit, Signatur SHA-256 mit RSA. Höchstens 90 Tage, wie im Labor. Laufzeit, Erneuerungsfrist und Schlüssellänge mit der PKI abstimmen. |
| Schlüsselverwendung | Digital Signature und Key Encipherment. Erweiterte Verwendungen (EKU) Server Authentication und Client Authentication. Keine CA-Rechte. |
| Profil am Standort | Basic Constraints kritisch mit `CA=false`. Für CA-Blätter erreichbare, freigegebene Sperrlisten-Verteilpunkte (CDP). Aussteller, Zusatzfelder und Kette im PKI-Profil festhalten. |

### Maßgeblich ist das signierte Zertifikat

Ein geprüfter Antrag garantiert noch kein passendes Zertifikat. Das Richtlinienmodul der CA kann bei der Freigabe Erweiterungen weglassen. Vergleichen Sie deshalb das signierte Blatt mit dem freigegebenen Profil. Fehlen vorgeschriebene Felder, stoppen Sie den Import. Prüfen Sie Ausstellungsstatus und signierte Antwort bei der CA, bevor Sie einen weiteren Antrag freigeben.

**Eigenständige Labor-CA.** Das dort geprüfte Profil enthält genau fünf Erweiterungen. Es verlangt die kritische Schlüsselverwendung, die EKUs, sechs DNS-Namen sowie die Schlüsselkennungen von Blatt und Aussteller (SKI und AKI). Basic Constraints und CDP fehlen. Nach RFC 5280 berechtigt dieses Blatt nicht zum Signieren von Zertifikaten. Der Controller verteilt die signierte Sperrliste separat. Der Standort verwendet die strengere Vorgabe in der Tabelle und prüft den Abruf nach [Kapitel 21](#k21).

> **Herstellerabgleich.** Der allgemeine HPC-Leitfaden nennt zusätzlich Key Agreement und Certificate Signing. Das 8364-Beispiel und der Laborbetrieb verwenden die oben genannten Nutzungen. Keine CA-Berechtigung an den Cluster vergeben. Abweichungen zwischen Leitfaden, Vorlage und Medium vor Freigabe mit PKI und Support klären.

**Quellen**  
[HPC-Zertifikate](https://learn.microsoft.com/en-us/powershell/high-performance-computing/manage-hpc-pack-certificates?view=hpc19-ps) · [RFC 5280](https://www.rfc-editor.org/rfc/rfc5280.html#section-4.2.1.3) · [RFC 5280 Abs. 4.2.1.9](https://www.rfc-editor.org/rfc/rfc5280.html#section-4.2.1.9) · [Antragsregeln](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/guest/RequestPolicy.ps1) · [CA-Nachweise](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/docs/experiment-logs/20261220-07/README.md) · [CA-Richtlinie](https://learn.microsoft.com/en-us/windows/win32/api/certadm/nf-certadm-icertadmin-resubmitrequest)

<a id="k15"></a>

## 15 · Schlüssel und Namen für den Antrag erzeugen

**Auf der geschützten Ausstellungsstation mit PowerShell 7.4.** Für jede Generation mit einem neuen, leeren Arbeitsordner auf verschlüsseltem Speicher beginnen. Im Beispiel ist dies `C:\HPC-PKI\G01`. Nur der zuständige Bearbeiter erhält Zugriff. Den Ordner außerhalb synchronisierter Verzeichnisse bereitstellen. Keine Sitzungsmitschrift mit Schlüsseldaten erzeugen.

### Gemeinsamer Anfang für beide Verfahren

Die Blöcke in [Kapitel 15](#k15) bis 18 laufen nacheinander in derselben Sitzung. Die `using`-Zeilen stehen ganz am Anfang des Skripts. Die Alternativen aus [Kapitel 16](#k16) getrennt ausführen. `$Members` und `$Zone` bilden das genehmigte Inventar. Bei acht Rechenknoten vor der Erzeugung die Liste entsprechend erweitern.

```powershell
using namespace System.Security.Cryptography
using namespace System.Security.Cryptography.X509Certificates
using namespace System.Security.Cryptography.Pkcs
using namespace System.Formats.Asn1
$ErrorActionPreference = 'Stop'
$Dir = 'C:\HPC-PKI\G01'
if (!(Test-Path $Dir -PathType Container) -or (Get-ChildItem $Dir -Force)) {
    throw 'Neues privates Verzeichnis erforderlich'
}
$Members = @('HN01','CN01','CN02')
$Zone = 'hpc.test'
$Names = $Members + @($Members | ForEach-Object { "$_.$Zone".ToLowerInvariant() })
if (($Names | Sort-Object -Unique).Count -ne $Names.Count) { throw 'Doppelt' }
$Key = [RSA]::Create(2048)
$Hash = [HashAlgorithmName]::SHA256
$Req = [CertificateRequest]::new('CN=HN01',$Key,$Hash,[RSASignaturePadding]::Pkcs1)
$Ext = $Req.CertificateExtensions
$Ext.Add([X509BasicConstraintsExtension]::new($false,$false,0,$true))
$Ext.Add([X509KeyUsageExtension]::new('DigitalSignature, KeyEncipherment',$true))
$Eku = [OidCollection]::new()
foreach ($Id in '1.3.6.1.5.5.7.3.1','1.3.6.1.5.5.7.3.2') {
    $null = $Eku.Add([Oid]::new($Id))
}
$Ext.Add([X509EnhancedKeyUsageExtension]::new($Eku,$false))
$San = [SubjectAlternativeNameBuilder]::new()
foreach ($Name in $Names) { $San.AddDnsName($Name) }
$Ext.Add($San.Build())
$Names
```

**Kontrollpunkt.** Sechs eindeutige Namen bei 1+2, achtzehn bei 1+8. Mit dem Inventar vergleichen. Der private Schlüssel ist bisher nur im Prozess verfügbar. Bei Sitzungsverlust Antrag abgleichen, gegebenenfalls zurückziehen oder ausgestelltes Blatt sperren und mit neuem Schlüssel beginnen. Für lange Genehmigungswege einen freigegebenen persistenten Schlüsselprozess einsetzen.

**Quellen**  
[Erzeugung](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/Certificates.ps1) · [Bindungen](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/guest/Certificates.ps1) · [Zertifikatsantrag](https://learn.microsoft.com/en-us/dotnet/api/system.security.cryptography.x509certificates.certificaterequest.createsigningrequest) · [HPC-Zertifikate](https://learn.microsoft.com/en-us/powershell/high-performance-computing/manage-hpc-pack-certificates?view=hpc19-ps)

<a id="k16"></a>

## 16 · Ein Blatt ausstellen oder selbst signieren

**Bei der Erstinstallation und Erneuerung mit CA gilt Weg A.** Für ein selbstsigniertes Zertifikat im Testnetz gilt Weg B. Für die Registrierung an einer Unternehmens-CA die Freigaben aus [Kapitel 55](#k55) prüfen. Die eigenständige Labor-CA erhielt die Anträge über einen getrennten Controller. Namen, Vorlage und Genehmigungsverfahren des Standorts gehören in den Änderungsauftrag.

### A · Zertifizierung durch die Unternehmens-PKI

Die Vorlage muss den geprüften Antrag einschließlich der genehmigten Namen zulassen. Ein vom Antragsteller vorgegebener SAN ist sicherheitskritisch. Rechte zur Registrierung eng begrenzen und Antrag, Antragsteller und Namen vor Ausstellung unabhängig bestätigen.

```powershell
$Issued = $true
$Config = 'ca01.hpc.test\HPC Issuing CA'
$Template = 'HPCCommunication'
[IO.File]::WriteAllBytes("$Dir\hpc.req",$Req.CreateSigningRequest())
Get-FileHash "$Dir\hpc.req" -Algorithm SHA256
certreq.exe -submit -binary -config $Config -attrib "CertificateTemplate:$Template" `
    "$Dir\hpc.req" "$Dir\hpc.cer"
```

Bei direkter Ausstellung Rückgabecode 0 und die DER-Datei bestätigen. Bei ausstehender Genehmigung die von der CA vergebene Antragsnummer mit Antrag, Hashwert und Aussteller abgleichen. Nur nach Freigabe und nur bei fehlender Antwortdatei den folgenden Abruf verwenden. Bei Ablehnung oder unklarem Status stoppen.

```powershell
$RequestId = [int](Read-Host 'Von der CA bestätigte Antragsnummer')
if ($RequestId -le 0 -or (Test-Path "$Dir\hpc.cer")) { throw 'Status klären' }
certreq.exe -retrieve -binary -config $Config $RequestId "$Dir\hpc.cer"
if ($LASTEXITCODE -ne 0) { throw 'Abruf prüfen' }
```

Bei beiden CA-Abläufen nur das öffentliche Blatt einlesen. `certreq -accept` ist hier nicht erforderlich. Der private Schlüssel gehört zur laufenden PowerShell-Sitzung.

```powershell
$Leaf = [X509Certificate2]::new([IO.File]::ReadAllBytes("$Dir\hpc.cer"))
```

### B · Selbstsignierung für einen isolierten Funktionstest

```powershell
$Issued = $false
$Start = [DateTimeOffset]::UtcNow.AddMinutes(-5)
$Leaf = $Req.CreateSelfSigned($Start,$Start.AddDays(90))
[IO.File]::WriteAllBytes("$Dir\hpc.cer",$Leaf.RawData)
```

Keine der beiden Varianten erlaubt bereits die Verteilung. Prüfen Sie das Ergebnis nach [Kapitel 17](#k17). Ein neues Schlüsselpaar ist auch bei unverändertem Aussteller erforderlich.

**Quellen**  
[Erzeugung](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/Certificates.ps1) · [Ausstellung](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/guest/Issuance.ps1#L51-L264) · [PKI-Ablauf](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/Pki.ps1) · [Certreq](https://learn.microsoft.com/en-us/windows-server/administration/windows-commands/certreq_1) · [CA-Richtlinie](https://learn.microsoft.com/en-us/windows/win32/api/certadm/nf-certadm-icertadmin-resubmitrequest)

<a id="k17"></a>

## 17 · Die signierte Antwort gegen den Antrag prüfen

**Noch auf der Ausstellungsstation.** Das Beispiel verlangt für die vier beantragten Erweiterungen die genaue Kodierung und Reihenfolge der Werte innerhalb jeder Erweiterung. Das verhindert unter anderem zusätzliche DNS-Namen. Eine andere Reihenfolge kann auch bei fachlich gleicher Bedeutung zur Ablehnung führen. In diesem Fall die Vorlage überprüfen.

```powershell
function B64([byte[]]$Data) { [Convert]::ToBase64String($Data) }
$Now = Get-Date
if ($Leaf.Subject -cne 'CN=HN01' -or
    $Leaf.SignatureAlgorithm.Value -ne '1.2.840.113549.1.1.11' -or
    $Leaf.PublicKey.Oid.Value -ne '1.2.840.113549.1.1.1' -or
    (B64 $Leaf.GetPublicKey()) -cne (B64 $Key.ExportRSAPublicKey()) -or
    $Leaf.NotBefore -gt $Now -or $Leaf.NotAfter -le $Now -or
    ($Leaf.NotAfter.ToUniversalTime() -
     $Leaf.NotBefore.ToUniversalTime()).TotalDays -gt 90) {
    throw 'Identität, Schlüssel oder Gültigkeit'
}
$Seen = @{}
foreach ($Item in $Leaf.Extensions) {
    $Oid = $Item.Oid.Value
    if ($Seen.ContainsKey($Oid)) { throw "Doppelte Erweiterung $Oid" }
    $Seen[$Oid] = $Item
}
foreach ($Expected in $Ext) {
    $Got = $Seen[$Expected.Oid.Value]
    if (!$Got -or $Got.Critical -ne $Expected.Critical -or
        (B64 $Got.RawData) -cne (B64 $Expected.RawData)) {
        throw "Abweichung bei $($Expected.Oid.Value)"
    }
}
if ($Issued -and !$Seen['2.5.29.31']) { throw 'CDP fehlt' }
$Leaf | Select-Object Subject,Issuer,SerialNumber,Thumbprint,NotAfter
Get-FileHash "$Dir\hpc.cer" -Algorithm SHA256
```

### Zweite Prüfung durch die PKI

Prüfen Sie mit `certutil.exe -dump "$Dir\hpc.cer"` auch alle zusätzlichen Felder, Vorlagenkennung, Aussteller und Verteilpunkte gegen das genehmigte Profil. Unbekannte Erweiterungen oder URLs führen zum Stopp. Bei CA-Blättern die Kette und den Sperrstatus gemäß [Kapitel 19](#k19) im eigenen Prüfprozess gegen dieselbe Datei prüfen. Bei Selbstsignierung die Herkunft direkt aus der eigenen Sitzung bestätigen.

**Festhalten.** Der SHA-256-Dateihash sichert den Vergleich mit der freigegebenen DER-Datei. Der vierzigstellige Windows-Fingerabdruck dient später der Auswahl durch HPC. Er ersetzt keine Signaturprüfung. Dieses Standortbeispiel lehnt das besondere CA01-Profil aus [Kapitel 14](#k14) absichtlich ab.

**Quellen**  
[Erzeugung](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/Certificates.ps1) · [Antragsregeln](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/guest/RequestPolicy.ps1) · [Kettenprüfung](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/guest/Trust.ps1) · [Certutil](https://learn.microsoft.com/en-us/windows-server/administration/windows-commands/certutil) · [Zertifikatsantrag](https://learn.microsoft.com/en-us/dotnet/api/system.security.cryptography.x509certificates.certificaterequest.createsigningrequest)

<a id="k18"></a>

## 18 · Ein geschütztes PFX für die Verteilung erstellen

**Ausstellungsstation, gleiche PowerShell-7-Sitzung.** Erst nach Freigabe des Blatts fortfahren. Für das Kennwort ein eigenes, zufälliges Geheimnis aus dem Tresor verwenden. Es darf nicht in der Befehlszeile, in einer Datei neben dem Paket oder im Journal stehen. Das Beispiel verwendet die Verpackung des Laborcodes. Das Windows-Anbieterattribut hilft beim späteren Import in den klassischen RSA-Anbieter.

```powershell
Add-Type -AssemblyName System.Security.Cryptography.Pkcs
$Secret = Read-Host 'Einmaliges PFX-Kennwort aus dem Tresor' -AsSecureString
$Pass = [Net.NetworkCredential]::new('', $Secret).Password
try {
    if ($Pass.Length -lt 20 -or $Pass.Length -gt 128) { throw 'Länge' }
    $Pbe = [PbeParameters]::new([PbeEncryptionAlgorithm]::Aes256Cbc,$Hash,100000)
    $Bag = [Pkcs12SafeContents]::new()
    $K = $Bag.AddShroudedKey($Key,$Pass,$Pbe)
    $Writer = [AsnWriter]::new([AsnEncodingRules]::DER)
    $Writer.WriteCharacterString([UniversalTagNumber]::BMPString,
        'Microsoft Enhanced RSA and AES Cryptographic Provider')
    $null = $K.Attributes.Add(
        [AsnEncodedData]::new('1.3.6.1.4.1.311.17.1',$Writer.Encode()))
    $C = $Bag.AddCertificate($Leaf)
    $Link = [Pkcs9LocalKeyId]::new($Leaf.GetCertHash($Hash))
    $null = $K.Attributes.Add($Link)
    $null = $C.Attributes.Add($Link)
    $Out = [Pkcs12Builder]::new()
    $Out.AddSafeContentsUnencrypted($Bag)
    $Out.SealWithMac($Pass,$Hash,100000)
    $Data = $Out.Encode()
    $File = [IO.File]::Open("$Dir\hpc.pfx",'CreateNew','Write','None')
    try { $File.Write($Data,0,$Data.Length) } finally { $File.Dispose() }
    Get-FileHash "$Dir\hpc.pfx" -Algorithm SHA256
} finally {
    $Secret.Dispose()
    $Pass = $null
    $Key.Dispose()
    $Leaf.Dispose()
}
```

**Transport.** Die API benötigt das Kennwort kurzzeitig als Text im Speicher. Beenden Sie den isolierten Prozess anschließend. Die PFX enthält einen verschlüsselten Schlüssel und das öffentliche Blatt. Übertragen Sie PFX und DER-Datei nur an die HPC-Mitglieder, z. B. in `C:\HPC-In` mit restriktiven Rechten. Übermitteln Sie Hashwerte und Freigabe über einen unabhängigen Kanal. Temporäre Kopien nach erfolgreicher Kontrolle entfernen. Eine genehmigte Notfallkopie gehört getrennt in den Tresor.

**Quellen**  
[Erzeugung](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/Certificates.ps1) · [Bindungen](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/guest/Certificates.ps1) · [Transport](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/Azure.ps1)

<a id="k19"></a>

## 19 · Vertrauen auf jedem Server prüfen

**Vor dem Schlüsselimport, erhöht in Windows PowerShell 5.1 x64.** Aus dem Auftrag den SHA-256-Wert des öffentlichen DER-Blatts, den HPC-Fingerabdruck und das Verfahren übernehmen. Für das CA-Verfahren die öffentlichen Stamm- und Zwischenzertifikate über die PKI-Richtlinie verteilen. Den Stamm unabhängig anhand seines SHA-256-Werts prüfen. Keine privaten CA-Schlüssel verteilen.

```powershell
$ErrorActionPreference = 'Stop'
$Dir = 'C:\HPC-In'  # Zur Vorprüfung den Ausstellungsordner wählen
$Issued = $true   # Nur bei genehmigter Selbstsignierung auf $false setzen
$Thumb = (Read-Host 'HPC-Fingerabdruck').Trim()
$DerHash = (Read-Host 'SHA-256 des Blatts').Trim()
if ($Thumb -notmatch '^[0-9A-F]{40}$' -or
    (Get-FileHash "$Dir\hpc.cer").Hash -ne $DerHash) { throw 'Freigabe' }
$Leaf = [Security.Cryptography.X509Certificates.X509Certificate2]::new(
    [IO.File]::ReadAllBytes("$Dir\hpc.cer"))
if ($Leaf.Thumbprint -ne $Thumb -or $Leaf.HasPrivateKey -or
    $Leaf.NotBefore -gt (Get-Date) -or $Leaf.NotAfter -le (Get-Date)) {
    throw 'Öffentliches Blatt prüfen'
}
$Anchor = "Cert:\LocalMachine\Root\$Thumb"
if ($Issued) {
    if (Test-Path $Anchor) { throw 'CA-Blatt in Root' }
    $IssuerPin = (Read-Host 'SHA-256 des Ausstellers').Trim()
    $Pin = (Read-Host 'SHA-256 des genehmigten Stamms').Trim()
    $Chain = [Security.Cryptography.X509Certificates.X509Chain]::new($true)
    try {
        $Chain.ChainPolicy.RevocationMode = 'Online'
        $Chain.ChainPolicy.RevocationFlag = 'ExcludeRoot'
        if (!$Chain.Build($Leaf)) { $Chain.ChainStatus; throw 'Kette' }
        if ($Chain.ChainElements.Count -lt 2) { throw 'Aussteller fehlt' }
        $Issuer = $Chain.ChainElements[1].Certificate
        $Root = $Chain.ChainElements[$Chain.ChainElements.Count-1].Certificate
        $Sha = [Security.Cryptography.SHA256]::Create()
        $IssHash = [BitConverter]::ToString($Sha.ComputeHash($Issuer.RawData))
        if ($IssHash.Replace('-','') -ne $IssuerPin) { throw 'Fremder Aussteller' }
        $Actual = [BitConverter]::ToString($Sha.ComputeHash($Root.RawData))
        if ($Actual.Replace('-','') -ne $Pin) { throw 'Fremder Stamm' }
    } finally { $Chain.Dispose() }
} elseif (!(Test-Path $Anchor)) {
    Import-Certificate -FilePath "$Dir\hpc.cer" -CertStoreLocation Cert:\LocalMachine\Root
}
```

Bei Selbstsignierung die öffentliche Kopie mit `Get-Item $Anchor` nachlesen. `HasPrivateKey` muss falsch sein. Bei CA-Betrieb den Abruf auch im Dienstkontext testen. Windows kann aktuelle zwischengespeicherte Daten verwenden. Für die Sperrprobe gilt [Kapitel 21](#k21).

**Quellen**  
[Bindungen](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/guest/Certificates.ps1) · [Kettenprüfung](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/guest/Trust.ps1) · [Vertrauensspeicher](https://learn.microsoft.com/en-us/powershell/module/pki/import-certificate?view=windowsserver2025-ps) · [Sperrstatus](https://learn.microsoft.com/en-us/dotnet/api/system.security.cryptography.x509certificates.x509chainpolicy.revocationmode)

<a id="k20"></a>

## 20 · Den privaten Schlüssel auf jedem Knoten ablegen

**Windows PowerShell 5.1 x64, direkt nach [Kapitel 19](#k19).** Nur auf einem freigegebenen HPC-Server ausführen. `$Thumb`, `$Leaf` und `$Dir` aus der vorigen Prüfung beibehalten. Die Funktion aus [Kapitel 49](#k49) vorab laden. Sie legt einen neuen, nicht exportierbaren Maschinenschlüssel mit eingeschränkten Zugriffsrechten an. Bestehende Einträge bleiben unangetastet.

### Identität vor und während des Imports bestätigen

```powershell
$ErrorActionPreference = 'Stop'
if ($PSVersionTable.PSEdition -ne 'Desktop' -or
    ![Environment]::Is64BitProcess -or
    $env:COMPUTERNAME -notin 'HN01','CN01','CN02') { throw 'Kontext' }
$StorePath = "Cert:\LocalMachine\My\$Thumb"
if (Test-Path $StorePath) { throw 'Bestand prüfen, kein Neuimport' }
$PfxHash = (Read-Host 'Freigegebener PFX-SHA-256').Trim()
$Pfx = [IO.File]::ReadAllBytes("$Dir\hpc.pfx")
$Check = [Security.Cryptography.SHA256]::Create()
$Hex = [BitConverter]::ToString($Check.ComputeHash($Pfx)).Replace('-','')
if ($Hex -ne $PfxHash) { throw 'Paket abweichend' }
$Pw = Read-Host 'PFX-Kennwort' -AsSecureString
try {
    foreach ($Flags in 'EphemeralKeySet,Exportable','MachineKeySet,Exportable') {
        $Mode = [Security.Cryptography.X509Certificates.X509KeyStorageFlags]$Flags
        $Src = [Security.Cryptography.X509Certificates.X509Certificate2]::new(
            $Pfx,$Pw,$Mode)
        try {
            if (!$Src.HasPrivateKey -or $Src.Thumbprint -ne $Thumb -or
                [Convert]::ToBase64String($Src.RawData) -cne
                [Convert]::ToBase64String($Leaf.RawData)) { throw 'PFX-Inhalt' }
            if ($Flags -like 'Machine*') { Add-HpcMachineKey $Src }
        } finally { $Src.Dispose() }
    }
} finally {
    [Array]::Clear($Pfx,0,$Pfx.Length)
    $Pw.Dispose()
}
```

**Warum zwei Importe?** Das .NET Framework kann den flüchtigen Schlüssel prüfen, aber nicht zuverlässig an den klassischen Anbieter übergeben. Der zweite Import nutzt deshalb kurzzeitig den Maschinenkontext ohne `PersistKeySet`. Nur die geschützte Kopie bleibt bestehen. Vor Setup oder Wechsel den dauerhaften Schlüssel nach [Kapitel 50](#k50) prüfen. Bei einem Fehler Speicher und Container untersuchen, bevor Sie erneut importieren.

**Quellen**  
[Erzeugung](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/Certificates.ps1) · [Bindungen](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/guest/Certificates.ps1) · [Kettenprüfung](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/guest/Trust.ps1)

<a id="k21"></a>

## 21 · Die Sperrprüfung mit einem Wegwerfblatt testen

**Vor der ersten Freigabe einer CA.** Stellen Sie ein separates Testzertifikat mit eigenem Schlüssel aus. Es darf weder dem Kommunikationszertifikat entsprechen noch in HPC gebunden werden. Die PKI hält Antrag, Aussteller, Seriennummer und Fingerabdruck fest. Verteilen Sie ausschließlich das öffentliche Testblatt. Die CA muss ihre Sperrinformationen planmäßig veröffentlichen können.

### Positivtest und Negativtest am Standort

Führen Sie das Beispiel auf jedem Mitglied aus. Prüfen Sie vorab Datei, Aussteller und Stamm analog zu [Kapitel 19](#k19). Für die zweite Messung muss dieselbe Datei vorliegen. Verwenden Sie für die beiden Messungen je einen frischen Prüfvorgang.

```powershell
$ErrorActionPreference = 'Stop'
$Probe = [Security.Cryptography.X509Certificates.X509Certificate2]::new(
    [IO.File]::ReadAllBytes('C:\HPC-In\probe.cer'))
$Expected = (Read-Host 'Fingerabdruck der freigegebenen Probe').Trim()
if ($Probe.Thumbprint -ne $Expected -or $Probe.HasPrivateKey) { throw 'Probe' }
$Chain = [Security.Cryptography.X509Certificates.X509Chain]::new($true)
try {
    $Chain.ChainPolicy.RevocationMode = 'Online'
    $Chain.ChainPolicy.RevocationFlag = 'ExcludeRoot'
    $Ok = $Chain.Build($Probe)
    $Errors = @($Chain.ChainStatus | ForEach-Object { [string]$_.Status })
    $End = @($Chain.ChainElements[0].ChainElementStatus |
        ForEach-Object { [string]$_.Status })
    if ($Ok -and !$Errors.Count) { 'Gültig' }
    elseif (!$Ok -and ($Errors -join ',') -eq 'Revoked' -and
            ($End -join ',') -eq 'Revoked') { 'Explizit gesperrt' }
    else { throw "Unerwarteter Status $Errors" }
} finally { $Chain.Dispose() }
```

1. **Vor der Sperre** muss jeder Server „Gültig“ liefern. Die PKI sperrt danach nur die freigegebene Testseriennummer und veröffentlicht eine signierte, aktuelle Liste. Nummer, Aussteller, Zeitfenster und Eintrag bestätigen.
2. **Nach der Verteilung** muss jeder Server „Explizit gesperrt“ liefern. Bei einer alten Liste, einem unbekannten Status oder einem Abruffehler bleibt der Test offen. Den echten Verbindungsabbruch durch HPC mit einem isolierten Testpartner gesondert prüfen.

**Im Labor** akzeptierte die Windows-Kettenprüfung auf allen drei Rechnern das gültige Testblatt und erkannte es nach der Sperrung ausdrücklich als gesperrt. Der Controller verteilte signierte Listen und prüfte Alter, aufsteigende Listennummer und Seriennummer zusätzlich zum Windows-Modus `Offline`. Der selbstständige Abruf ist am Standort zu testen.

**Quellen**  
[AD CS](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/guest/Authority.ps1) · [PKI-Ablauf](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/Pki.ps1) · [Kettenprüfung](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/guest/Trust.ps1) · [Migration](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/docs/experiment-logs/20261220-07/A/events.csv) · [CA-Direktaufbau](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/docs/experiment-logs/20261220-07/B/events.csv) · [Certutil](https://learn.microsoft.com/en-us/windows-server/administration/windows-commands/certutil)

<a id="k22"></a>

## 22 · Medium und Ausführung absichern

**Erprobt.** Der Versuch bestätigte die Prüfsummen und die erforderlichen Microsoft-Signaturen. Verwenden Sie für die Neuinstallation das vollständige Microsoft-Paket `HPCPack2019Update3-Full-v8364.zip`. Das separate Update `KB5134825_x64.exe` ist für Bestandsinstallationen vorgesehen. Der Betreiber prüft und akzeptiert die Lizenz vor der unbeaufsichtigten Ausführung.

### Herkunft und Integrität

Beziehen Sie das unveränderte ZIP aus dem Microsoft Download Center und übertragen Sie es über den freigegebenen Softwareverteilweg. Die SHA-256-Werte sind Projektmessungen. Die Herkunft unabhängig prüfen.

```powershell
$ErrorActionPreference = 'Stop'
$Zip = 'D:\Freigabe\HPCPack2019Update3-Full-v8364.zip'
$ZipHash = '30d5949c3994812d93aeff7dd518f5fb421e9baf1a375f0cdd901831b32fe04f'
$ExeHash = '92b9fb2714f4ff914957e237178511c01fc7dbb93d4b864f7599efd7db9bcc98'
if ((Get-FileHash $Zip).Hash -ne $ZipHash) { throw 'ZIP' }
$Source = 'C:\HPC8364'
if (Test-Path $Source) { throw 'Leeres neues Ziel erforderlich' }
Expand-Archive -LiteralPath $Zip -DestinationPath $Source
if ((Get-FileHash "$Source\setup.exe").Hash -ne $ExeHash) { throw 'Setup' }
foreach ($F in 'setup.exe','setup\HpcSetupChainer.exe','setup\HpcServer_x64.msi',
               'setup\HpcCompute_x64.msi','setup\HpcClient_x64.msi') {
    $Sig = Get-AuthenticodeSignature -FilePath (Join-Path $Source $F)
    if ($Sig.Status -ne 'Valid' -or
        $Sig.SignerCertificate.Subject -notmatch '(^|, )CN=Microsoft Corporation(,|$)') {
        throw "Signatur $F"
    }
}
(Get-Item "$Source\setup.exe").VersionInfo.FileVersion
```

Erwartet wird `6.3.8364.0`. Signaturkette und Herausgeber nach der Softwarefreigabe des Standorts prüfen. Die Quelle anschließend gegen Änderungen schützen.

### Startbedingungen im Gast

- Verwenden Sie Windows PowerShell 5.1 x64 mit erhöhtem Domänenkonto. Prüfen Sie effektive lokale Administratorrechte, Sekundäre Anmeldung, Systemzeit, freien Speicher und ausstehende Neustarts. Auf dem Bedienrechner läuft PowerShell 7.4 oder neuer.
- Prüfen Sie Rolle, Zertifikat, privaten Schlüssel und vorhandene Installationsbelege. Bei gesetztem `InstalledRole` unter `HKLM:\SOFTWARE\Microsoft\HPC`, einem HPC-Dienst, lokaler SQL-Ersatzinstanz oder einem ungeklärten Versuch abbrechen.
- Erstellen Sie unmittelbar vor dem Start einen geschützten Beleg mit Host, Version, Zertifikat, Bootzeit und Status „gestartet“. Nach Prozessende Rückgabecode ergänzen. Das Labor nutzt dafür `installation.json` mit dem vorläufigen Code `-1`.

**Quellen**  
[Installation](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/guest/Setup.ps1) · [Medienanalyse](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/research/medium.md) · [Medientest](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/tests/Media.Tests.ps1) · [Vollmedium](https://www.microsoft.com/en-us/download/details.aspx?id=108895) · [CA-Nachweise](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/docs/experiment-logs/20261220-07/README.md)

<a id="k23"></a>

## 23 · Head Node unbeaufsichtigt installieren

**Erstinstallation mit einem ausgestellten Zertifikat.** Auf HN01 als `HPCLAB\hpcsetup` erhöht arbeiten. Den Fingerabdruck des ausgestellten Blatts verwenden. Im Labor griff HPC auf Azure SQL zu. Für SQL Server mit Windows-Anmeldung sind die sieben Verbindungen offline geprüft ([Kapitel 46](#k46)). Den Start nach [Kapitel 22](#k22) dokumentieren.

Beim Einzel-Head die geprüfte Form mit `-Quiet` und ohne `-ClusterName` verwenden. Das verlinkte Microsoft-Beispiel beschreibt eine andere Konfiguration.

### Argumente ohne Kennwörter bilden

```powershell
$ErrorActionPreference = 'Stop'
$source = 'C:\HPC8364'
$sql = 'sql01.hpc.test,1433'
if ($env:COMPUTERNAME -ne 'HN01') { throw 'Falscher Rechner' }
if (Get-Service | Where-Object Name -in 'HpcScheduler','HpcNodeManager',
    'HpcManagement','MSSQL$COMPUTECLUSTER') { throw 'Bestand prüfen' }
$approvedThumbprint = Read-Host 'Freigegebener Fingerabdruck'
$thumb = ([string]$approvedThumbprint).Trim()
if ($thumb -notmatch '^[A-Fa-f0-9]{40}$') { throw 'Fingerabdruck' }
$cert = Get-Item "Cert:\LocalMachine\My\$thumb"
if (!$cert.HasPrivateKey) { throw 'Privater Schlüssel fehlt' }

$map = [ordered]@{
  Mgmt = 'HPCManagement'; Schd = 'HPCScheduler'
  Rpt = 'HPCReporting'; Diag = 'HPCDiagnostics'
  Mon = 'HPCMonitoring'; HAStorage = 'HPCHAStorage'
  HAWitness = 'HPCHAWitness'
}
$flags = @('-Unattend','-Quiet','-HeadNode')
foreach ($entry in $map.GetEnumerator()) {
    $cs = "Data Source=tcp:$sql;Initial Catalog=$($entry.Value);" +
          'Integrated Security=True;Encrypt=True;TrustServerCertificate=False;'
    $flags += '-{0}DbConStr:"{1}"' -f $entry.Key,$cs
}
$flags += "-SSLThumbprint:$thumb"
```

### Erst nach sieben Erfolgen mit `-Phase Vor` starten

```powershell
$p = Start-Process -FilePath "$source\setup.exe" -WorkingDirectory $source `
    -ArgumentList ($flags -join ' ') -Wait -PassThru
if ($p.ExitCode -notin 0,3010) { throw "Setup-Code $($p.ExitCode)" }
$p.ExitCode
```

**Sofort nach Rückgabe 0 oder 3010** den Code protokollieren und in derselben Sitzung [Kapitel 48](#k48) ausführen. Bei 3010 neu starten und eine neue Startzeit bestätigen. Vor [Kapitel 24](#k24) die Dienste und die Bindung nach [Kapitel 28](#k28) sowie Tabellen und gespeicherte Ziele nach [Kapitel 12](#k12) und [Kapitel 52](#k52) prüfen. Ein offener Setup-Versuch sperrt den nächsten Start.

**Quellen**  
[Installation](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/guest/Setup.ps1) · [SQL-Prüfungen](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/guest/Database.ps1) · [Medienanalyse](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/research/medium.md) · [Microsoft-Setup](https://github.com/Azure/hpcpack-template/blob/dea762e0b8150a2fcf9788a8226a48e74f9cd366/SharedResources/Src/InstallPrimaryHeadNode/xHpcPack/DSCResources/MSFT_xHpcHeadNodeInstall/MSFT_xHpcHeadNodeInstall.psm1#L127-L181) · [CA-Direktaufbau](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/docs/experiment-logs/20261220-07/B/events.csv) · [Jobs · CA-Aufbau](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/docs/experiment-logs/20261220-07/B/jobs.csv)

<a id="k24"></a>

## 24 · Den Head für die Auftragsplanung einrichten

**Auf HN01.** Nach erfolgreichem Head-Setup und einem eventuell erforderlichen Neustart als `HPCLAB\hpcsetup` eine erhöhte Windows PowerShell 5.1 x64 öffnen. Die folgenden Beispiele gelten für eine Erstinstallation mit genau einer freigegebenen Netzwerkkarte im gemeinsamen HPC-Netz. Bei der Wartung nur die Zeilen bis einschließlich `Import-Module` verwenden. Die Erstprüfung erwartet noch keine Rechenknoten.

### Identität und Netz prüfen

```powershell
$ErrorActionPreference = 'Stop'
$Head = 'HN01'
$Nodes = @('CN01','CN02')
if ($env:COMPUTERNAME -ne $Head) { throw 'Falscher Rechner' }
$hpc = [Environment]::GetEnvironmentVariable('CCP_HOME','Machine')
if (!$hpc) { throw 'HPC-Installationspfad fehlt' }
Import-Module (Join-Path $hpc 'Bin\ccppsh.dll')
$hn = @(Get-HpcNode -Scheduler $Head)
if ($hn.Count -ne 1 -or $hn[0].NetBiosName -ne $Head -or
    !$hn[0].IsHeadNode) { throw 'Kein leerer Einzel-Head' }
$nic = @(Get-CimInstance Win32_NetworkAdapterConfiguration |
    Where-Object { $_.IPEnabled -and $_.IPAddress -contains '10.77.0.10' })
if ($nic.Count -ne 1) { throw 'Netzwerkkarte nicht eindeutig' }
try { $top = Get-HpcNetworkTopology -Scheduler $Head }
catch {
    if ($_.Exception.Message -cne 'Network topology has not been set.') {
        throw
    }
    Set-HpcNetwork -Scheduler $Head -Topology Enterprise `
        -Enterprise $nic[0].Description -EnterpriseFirewall $true
}
```

Nach Einrichtung auf die Anzeige `Enterprise` warten. Nur der erwartete englische Erstzustand löst die Einrichtung aus. Abweichende Meldungen untersuchen. Eine bestehende Topologie bleibt erhalten. Bei einem anderen Netzkonzept die folgenden Schritte aussetzen.

### Den Head von der Ausführung ausschließen

```powershell
if ((Get-HpcNetworkTopology -Scheduler $Head) -ne 'Enterprise') {
    throw 'Netz noch nicht bereit'
}
if ((Get-HpcNode -Scheduler $Head).NodeState -eq 'Online') {
    Set-HpcNodeState -Scheduler $Head -Name $Head -State Offline -Async
}
```

Bis zu drei Minuten alle fünf Sekunden mit `Get-HpcNode -Scheduler $Head` nachsehen. Erst bei `Offline` fortfahren. Bei Zeitüberschreitung den ausstehenden Vorgang untersuchen. Das betrifft die Platzierung von Jobs. Die Dienste `HpcScheduler` und `HpcManagement` müssen weiterlaufen.

**Quellen**  
[Cluster](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/guest/Cluster.ps1#L3-L215) · [Installation](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/guest/Setup.ps1) · [Systemtest](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/guest/Main.ps1#L125-L245) · [CA-Nachweise](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/docs/experiment-logs/20261220-07/README.md) · [Clusterkonfiguration](https://learn.microsoft.com/en-us/powershell/high-performance-computing/step-3-configure-the-cluster?view=hpc19-ps)

<a id="k25"></a>

## 25 · Rollen festlegen und Rechenknoten installieren

**Auf HN01.** Das Installationskonto betreut Domänenmitglieder. Vorab mit den Get-Befehlen am Blockende prüfen, dass das Installationskonto leer und der Jobbenutzer noch kein Mitglied ist. Beitrittskonto und Domänenadministrator bleiben außen vor. Bei unbeaufsichtigtem Aufbau das `PSCredential` aus dem Geheimnisspeicher beziehen.

```powershell
$hn = @(Get-HpcNode -Scheduler $Head)
if ($hn.Count -ne 1 -or !$hn[0].IsHeadNode -or
    $hn[0].NodeState -ne 'Offline') { throw 'Head prüfen' }
if ($hn[0].NodeRole -ne 'None'){ Set-HpcNode -Name $Head -Role None -Scheduler $Head }
$cred = Get-Credential 'HPCLAB\hpcsetup'
if ($cred.UserName -ne 'HPCLAB\hpcsetup') { throw 'Setupkonto' }
Set-HpcClusterProperty -Scheduler $Head -InstallCredential $cred
if (!(Get-HpcClusterProperty -Scheduler $Head -NodeNamingSeries).Value) {
    Set-HpcClusterProperty -Scheduler $Head -NodeNamingSeries 'CN%03%'
}
Set-HpcClusterProperty -Scheduler $Head -DisableCredentialReuse $true
$jobUser = 'HPCLAB\hpcjob'
Add-HpcMember -Scheduler $Head -Name $jobUser -Role User
Get-HpcMember -Scheduler $Head
Get-HpcClusterProperty -Scheduler $Head -Parameter -Name DisableCredentialReuse
Get-HpcClusterProperty -Scheduler $Head -InstallCredential
```

Mit `Get-HpcNode -Scheduler $Head` die Rolle `None` bestätigen. Erwartet werden genau ein Eintrag für `hpcjob` als `User`, der Schalter `1` oder `True` und `hpcsetup` als Installationskonto. Bei einer Fortsetzung zuerst lesen. Vorhandene Mitgliedschaften und Anmeldedaten nicht erneut setzen.

### Lokal auf CN01 und danach auf CN02

Vor jedem Start Medium, Lizenz, bisherige Installationsbelege und Schlüssel prüfen. Nur einen unbenutzten Server zulassen. Den bestätigten Fingerabdruck ohne Leerzeichen als `$Thumb` setzen und den Start im geschützten Journal vermerken.

```powershell
$ErrorActionPreference = 'Stop'
$Source = 'C:\HPC8364'
$Thumb = (Read-Host 'Freigegebener Fingerabdruck').Trim()
if ($env:COMPUTERNAME -notin 'CN01','CN02' -or
    $Thumb -notmatch '^[0-9A-F]{40}$') { throw 'Ziel oder Fingerabdruck' }
if (!(Get-Item "Cert:\LocalMachine\My\$Thumb").HasPrivateKey) { throw 'Schlüssel' }
$oldSvc = Get-Service | Where-Object Name -in 'HpcScheduler','HpcNodeManager'
if ($oldSvc) { throw 'HPC bereits vorhanden' }
$flags = @('-Unattend','-Quiet','-ComputeNode:"HN01"',"-SSLThumbprint:$Thumb")
$p = Start-Process "$Source\setup.exe" -WorkingDirectory $Source `
    -ArgumentList ($flags -join ' ') -Wait -PassThru
$p.ExitCode
if ($p.ExitCode -notin 0,3010) { throw 'Compute-Setup prüfen' }
```

Exitcode protokollieren. Noch in derselben Sitzung [Kapitel 48](#k48) ausführen. Bei 3010 neu starten und geänderte Bootzeit bestätigen. Je Rechenknoten vor der Aufnahme [Kapitel 28](#k28) prüfen.

**Quellen**  
[Cluster](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/guest/Cluster.ps1#L3-L215) · [Installation](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/guest/Setup.ps1) · [Systemtest](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/guest/Main.ps1#L125-L245) · [CA-Direktaufbau](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/docs/experiment-logs/20261220-07/B/events.csv) · [Clustereigenschaften](https://learn.microsoft.com/en-us/powershell/module/hpcpack2019/set-hpcclusterproperty?view=hpc19-ps)

<a id="k26"></a>

## 26 · Rechner vor der Aufnahme identifizieren

**Auf HN01.** Warten Sie, bis beide Rechenknoten im Scheduler erscheinen. Vergleichen Sie deren AD-Computerobjekte mit dem genehmigten Inventar. Die IP-Adressen und Namen im Beispiel stammen aus dem Testnetz. Die Prüfung erwartet für jeden Rechenknoten einen eindeutigen DNS-A-Eintrag. Nach einer neuen Anmeldung die Head-Variablen und das Modul erneut laden. Während der Aufnahme keine weiteren Änderungen am Cluster vornehmen.

### Den gesamten Bestand lesen

```powershell
$IP = @{ HN01='10.77.0.10'; CN01='10.77.0.11'; CN02='10.77.0.12' }
function Read-HpcInventory {
    $all = @(Get-HpcNode -Scheduler $Head)
    if ($all.Count -ne $IP.Count) { throw 'Knotenanzahl' }
    foreach ($name in $IP.Keys) {
        $hits = @($all | Where-Object NetBiosName -eq $name)
        if ($hits.Count -ne 1) { throw "Inventar $name" }
        $n = $hits[0]
        if ($n.IsHeadNode -ne ($name -eq $Head)) { throw "Head $name" }
        $addr = [string]$n.ManagementIpAddress
        if ($addr -and $addr -ne $IP[$name]) { throw "Adresse $name" }
        if ($name -eq $Head) {
            if ($n.NodeState -ne 'Offline' -or $n.NodeRole -ne 'None') {
                throw 'Benutzerlast auf Head möglich'
            }
            continue
        }
        $fqdn = "$name.hpc.test"; $dn = "CN=$name,OU=HPC,DC=hpc,DC=test"
        if ($n.DomainName -and $n.DomainName -notin 'HPCLAB','hpc.test',$dn) {
            throw "Domäne $name"
        }
        if (([string]$n.FullyQualifiedDnsName).TrimEnd('.') -ne $fqdn) {
            throw "DNS-Name $name"
        }
        $a = @(Resolve-DnsName $fqdn -Type A -DnsOnly | Where-Object Type -eq A)
        if ($a.Count -ne 1 -or $a[0].IPAddress -ne $IP[$name]) { throw $fqdn }
        $n
    }
}
```

Die Funktion liefert nur Rechenknoten zurück. Mit `Read-HpcInventory | Format-Table NetBiosName,NodeState,NodeRole,Template` den Zustand ansehen. Bei fehlender Verwaltungsadresse genügt im Beispiel der vom Scheduler gemeldete vollständige Name mit dem passenden A-Eintrag. Ein abweichender Wert sperrt die Aufnahme.

**Bei Zeitüberschreitung.** Wenn nach zehn Minuten noch ein Knoten fehlt, auf diesem Rechner `HpcNodeManager`, den Ziel-Head und die DNS-Auflösung prüfen. Keine Vorlage auf Verdacht anwenden.

**Quellen**  
[Cluster](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/guest/Cluster.ps1#L3-L215) · [Installation](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/guest/Setup.ps1) · [Systemtest](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/guest/Main.ps1#L125-L245) · [CA-Nachweise](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/docs/experiment-logs/20261220-07/README.md)

<a id="k27"></a>

## 27 · Vorlage zuweisen und Knoten aktivieren

**Nur für die erste Aufnahme auf HN01.** Sperren Sie parallele Änderungen. Der erste Block akzeptiert ausschließlich ungebundene Rechenknoten. Ist einem Knoten bereits eine Vorlage zugewiesen, auch die Standardvorlage, stoppen Sie. Prüfen Sie Aufgaben, Bindung und Bereitstellungsstatus. Erneutes Zuweisen kann einen Neuaufbau auslösen.

### Vorlage ohne Betriebssystemabbild

```powershell
function Read-Unassigned {
    foreach ($n in (Read-HpcInventory)) {
        if ($n.Template -or $n.NodeRole -notin 'None','ComputeNode' -or
            $n.NodeState -notin 'Unknown','Offline') { throw $n.NetBiosName }
        $n
    }
}
$null = Read-Unassigned
$id = 'HPC-' + [guid]::NewGuid().ToString('N')
New-HpcNodeTemplate -Scheduler $Head -Name $id -Type ComputeNode
$t = @(Get-HpcNodeTemplate -Scheduler $Head -Name $id)
if ($t.Count -ne 1 -or $t[0].Name -ne $id) { throw 'Vorlage prüfen' }
$targets = @(Read-Unassigned)
Assign-HpcNodeTemplate -Scheduler $Head -Node $targets -Template $t[0] -Async
```

`$id` und Zuweisungszeit protokollieren. Diese eigenständige Anleitung nutzt ein anderes Namenspräfix als die Laborautomation. Beide Verfahren getrennt halten. Bis zu zehn Minuten auf Registrierung warten. Vor dem nächsten Block müssen beide Rechner die geprüfte Vorlage und die Rolle `ComputeNode` melden. Beim Fortsetzen nach Unterbrechung `$id` aus dem Beleg übernehmen.

### Für Testjobs freigeben

```powershell
$workers = @(Read-HpcInventory)
foreach ($n in $workers) {
    if (!$id -or $n.Template -ne $id -or $n.NodeRole -ne 'ComputeNode' -or
        $n.NodeState -notin 'Offline','Online') { throw $n.NetBiosName }
}
foreach ($n in $workers) {
    if ($n.NodeState -eq 'Offline') {
        Set-HpcNodeState -Scheduler $Head -Name $n.NetBiosName -State Online -Async
    }
}
```

`Read-HpcInventory | Format-Table NetBiosName,NodeState,HealthState` alle fünf Sekunden für höchstens drei Minuten wiederholen. Erst wenn jeder Rechenknoten `Online` und `OK` meldet, gezielte Prüfjobs zulassen. Bei `Draining` auf das Ende der laufenden Aufgaben warten.

**Quellen**  
[Cluster](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/guest/Cluster.ps1#L3-L215) · [Installation](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/guest/Setup.ps1) · [Systemtest](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/guest/Main.ps1#L125-L245) · [CA-Nachweise](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/docs/experiment-logs/20261220-07/README.md)

<a id="k28"></a>

## 28 · Die Installation auf jedem Server prüfen

**Lesekontrolle auf HN01 und jedem CN.** Nach dem Setup, einem erforderlichen Neustart oder einem Wechsel in einer erhöhten Windows PowerShell 5.1 x64 prüfen. `$Thumb` ist der freigegebene Fingerabdruck der aktiven Generation. Maßgeblich ist die Dienstdatei. Das MSI kann weiter `6.3.8328.0` melden.

```powershell
$ErrorActionPreference = 'Stop'
$pc = $env:COMPUTERNAME
if (![Environment]::Is64BitProcess -or $pc -notin 'HN01','CN01','CN02') { throw $pc }
$role = if ($pc -eq 'HN01') { 'HN' } else { 'CN' }
$key = 'HKLM:\SOFTWARE\Microsoft\HPC'
$r = Get-ItemProperty $key
if ($r.InstalledRole -notcontains $role -or $r.NonDomainRole -isnot [int] -or
    $r.NonDomainRole -ne 0 -or $Thumb -notmatch '\A[A-F0-9]{40}\z' -or
    $r.SSLThumbprint -ne $Thumb) { throw 'Rolle, Domäne oder Bindung' }
if ($role -eq 'CN' -and $r.ClusterConnectionString -ne 'HN01') { throw 'Ziel' }
$n = 'CertificateValidationType'
foreach ($scope in 'Machine','User','Process') {
    if ($null -ne [Environment]::GetEnvironmentVariable("CCP_CONFIG_$n",$scope)) {
        throw "Übersteuerung in $scope"
    }
}
foreach ($path in $key,'HKLM:\SOFTWARE\WOW6432Node\Microsoft\HPC') {
    $k = Get-Item $path
    if ($k.GetValue($n) -ne 2 -or $k.GetValueKind($n) -ne 'DWord') { throw $path }
}
$fw = @(Get-NetFirewallProfile -PolicyStore ActiveStore)
if ($fw.Count -ne 3) { throw 'Firewallprofile' }
foreach ($f in $fw) {
    $off = $f.DisabledInterfaceAliases | Where-Object {$_ -and $_ -ne 'NotConfigured'}
    if ($f.Enabled -ne 'True' -or $off) { throw "Firewall $($f.Name)" }
}
$svc = @('HpcNodeManager')
if ($role -eq 'HN') { $svc = 'HpcScheduler','HpcManagement' }
foreach ($s in $svc) { (Get-Service $s).WaitForStatus('Running','00:04:00') }
if (9093 -in (Get-NetTCPConnection -State Listen).LocalPort) { throw 'TCP 9093' }
if (Get-Service | Where-Object Name -eq 'MSSQL$COMPUTECLUSTER') { throw 'Lokale DB' }
$dir = [Environment]::GetEnvironmentVariable('CCP_HOME','Machine')
$v = (Get-Item (Join-Path $dir "Bin\$($svc[0]).exe")).VersionInfo
$ver = $v.FileMajorPart,$v.FileMinorPart,$v.FileBuildPart,$v.FilePrivatePart -join '.'
if ($ver -ne '6.3.8364.0') { throw "Version $ver" }
"$pc $role $ver $Thumb"
```

Bei Fehlern die Aufnahme stoppen. Netzregeln mit [Kapitel 56](#k56) prüfen. Die Prüfung umfasst das aktuelle Benutzerprofil und den Prüfprozess. Andere Profile, die Dienstumgebung und den AD-Kanal gesondert prüfen. Nach dem Modulladen auf dem Head zusätzlich die Clusterbindung aus [Kapitel 34](#k34) mit `$Thumb` vergleichen.

**Quellen**  
[Systemtest](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/guest/Main.ps1#L125-L245) · [Prüfstufe](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/research/validation.md) · [Bindungen](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/guest/Certificates.ps1) · [Registry-Test](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/tests/Validation.Tests.ps1#L23-L45) · [Migration](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/docs/experiment-logs/20261220-07/A/events.csv) · [CA-Direktaufbau](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/docs/experiment-logs/20261220-07/B/events.csv)

<a id="k29"></a>

## 29 · SQL-Sitzungen den HPC-Diensten zuordnen

**Auf HN01 und SQL01 zeitgleich messen.** Nach dem Dienststart und während eines Prüfjobs wiederholen. Auf dem Head in einer erhöhten Windows PowerShell 5.1 ausführen. Die SQL-Adresse gegen das Inventar prüfen.

```powershell
$ErrorActionPreference = 'Stop'
[datetime]::UtcNow
$filter = "State='Running' AND Name LIKE 'Hpc%'"
$svc = @(Get-CimInstance Win32_Service -Filter $filter)
$ip = @(Resolve-DnsName sql01.hpc.test -Type A |
    Where-Object Type -eq A | ForEach-Object IPAddress)
$tcp = @(Get-NetTCPConnection -RemotePort 1433 -State Established |
    Where-Object {
        $_.RemoteAddress -in $ip -and $_.OwningProcess -in $svc.ProcessId
    })
if (!$tcp.Count) { throw 'Keine HPC-Verbindung zu SQL01 beobachtet' }
$svc | Select-Object Name,StartName,ProcessId
$tcp | Select-Object LocalAddress,LocalPort,OwningProcess,RemoteAddress
```

### Auf SQL01 als DBA mit Gesamtsicht ab SQL Server 2022

```sql
DECLARE @sid varbinary(85) = SUSER_SID(N'HPCLAB\HN01$');
IF @sid IS NULL OR
   ISNULL(HAS_PERMS_BY_NAME(NULL,NULL,'VIEW SERVER PERFORMANCE STATE'),0) <> 1
    THROW 51007, 'Check SID and permissions', 1;
SELECT SYSUTCDATETIME() AS utc, s.session_id, DB_NAME(s.database_id) AS db_name,
       c.local_net_address, c.local_tcp_port,
       c.client_net_address, c.client_tcp_port, s.host_process_id,
       s.login_name, s.original_login_name, c.encrypt_option, c.auth_scheme,
       CASE WHEN s.security_id = @sid AND s.original_security_id = @sid
            THEN 1 ELSE 0 END AS sid_ok
FROM sys.dm_exec_sessions AS s
JOIN sys.dm_exec_connections AS c ON c.session_id = s.session_id
WHERE s.is_user_process = 1 AND s.session_id <> @@SPID
  AND (c.client_net_address = '10.77.0.10' OR s.host_name = N'HN01'
       OR s.security_id = @sid OR s.original_security_id = @sid);
```

Direkte Verbindungen an beiden Enden über IP-Adressen und Ports abgleichen. `host_process_id` ist eine Clientangabe und muss zu `OwningProcess` und Dienst-PID passen. Für LocalSystem erwarten wir das Computerkonto, `sid_ok = 1`, `encrypt_option = TRUE` und das freigegebene Anmeldeverfahren, etwa Kerberos. Abweichungen sperren die Freigabe. Fehlende Sitzungen im SQL-Audit untersuchen.

**Azure SQL.** Je sieben Dienstprozesse und sechs aktive Kataloge. In 13 bzw. 14 Sitzungen stimmten aktuelle und ursprüngliche SID mit der jeweiligen Head-Identität überein. Kein Namenspaar entsprach `hpc_head`. Für `HPCHAWitness` sind Tabelle, Zugriff und Zuordnung belegt. Beide Stichproben enthielten dort keine aktive Sitzung.

**Quellen**  
[Verbindungen](https://learn.microsoft.com/en-us/sql/relational-databases/system-dynamic-management-views/sys-dm-exec-connections-transact-sql?view=sql-server-ver16) · [Sitzungen](https://learn.microsoft.com/en-us/sql/relational-databases/system-dynamic-management-views/sys-dm-exec-sessions-transact-sql?view=sql-server-ver16) · [SQL · Migration](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/docs/experiment-logs/20261220-07/A/sql-sessions.json) · [SQL · CA-Aufbau](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/docs/experiment-logs/20261220-07/B/sql-sessions.json) · [Sitzungsprüfung](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/guest/Database.ps1#L211-L239)

<a id="k30"></a>

## 30 · Ausführungsort und Prozesskonto nachweisen

**Auf HN01 vor und nach jedem Wechsel.** Windows PowerShell 5.1 mit geladenem HPC-Modul verwenden. Die Rechenknoten müssen `Online` und `OK` melden, der Head bleibt `Offline` ohne Nebenrolle. Das Jobkonto hat nur die Rolle `User`, die Wiederverwendung von Anmeldedaten ist gesperrt. Für die Statusabfrage gelten 180 Sekunden pro Ziel und 320 Sekunden für die Verteilungsprüfung.

```powershell
$ErrorActionPreference = 'Stop'
$user = 'HPCLAB\hpcjob'; $jobCred = Get-Credential $user
if ($jobCred.UserName -ne $user) { throw 'Falsches Konto' }
function Invoke-Probe($job,$seconds) {
    $null = Submit-HpcJob -Scheduler HN01 -Job $job -Credential $jobCred
    $jid = [int]$job.Id
    if ($jid -le 0) { throw 'Job-ID fehlt' }
    Write-Host "Job $jid"
    $clock = [Diagnostics.Stopwatch]::StartNew()
    do {
        $j = Get-HpcJob -Scheduler HN01 -Id $jid
        if ($j.State -in 'Finished','Failed','Canceled') { break }
        Start-Sleep 5
    } while ($clock.Elapsed.TotalSeconds -lt $seconds)
    if ($j.State -notin 'Finished','Failed','Canceled') {
        Stop-HpcJob -Scheduler HN01 -Id $jid -Confirm:$false
        throw "Zeitlimit für Job $jid"
    }
    if ($j.State -ne 'Finished' -or
        $j.RunAsUser -notin $user,'hpcjob@hpc.test') { throw "Job $jid prüfen" }
    Get-HpcTask -Scheduler HN01 -JobId $jid
}
```

```powershell
foreach ($target in 'CN01','CN02') {
    $job = New-HpcJob -Scheduler HN01 -Name "Probe-$target" `
        -RequestedNodes $target -NumNodes '1' -RunTime '0:2:0'
    $null = Add-HpcTask -Scheduler HN01 -Job $job -RequiredNodes $target `
        -CommandLine 'cmd.exe /d /c "hostname.exe && whoami.exe"'
    $tasks = @(Invoke-Probe $job 180)
    if ($tasks.Count -ne 1) { throw 'Aufgabenanzahl' }
    $t = $tasks[0]; $out = ([string]$t.Output).Trim() -split '\r?\n'
    if ($t.State -ne 'Finished' -or $t.ExitCode -ne 0 -or $out.Count -ne 2 -or
        $out[0] -ne $target -or [string]$t.AllocatedNodes -ne $target -or
        $out[1] -ne $user) { throw "Fehler auf $target" }
    $t | Select-Object State,ExitCode,AllocatedNodes,Output
}
```

Je Rechner eine eigene Job-ID und beide Ausgabezeilen sichern. Bei einem Abfragefehler nur diesen Job prüfen. Eine separate Einreichung durch einen regulären Benutzer bleibt Teil der Standortabnahme.

**Quellen**  
[Cluster](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/guest/Cluster.ps1#L3-L215) · [Aufgabenprüfung](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/guest/Cluster.ps1#L216-L333) · [Jobs · Migration](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/docs/experiment-logs/20261220-07/A/jobs.csv) · [Jobs · CA-Aufbau](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/docs/experiment-logs/20261220-07/B/jobs.csv) · [Submit-HpcJob](https://learn.microsoft.com/en-us/powershell/module/hpcpack2019/submit-hpcjob?view=hpc19-ps)

<a id="k31"></a>

## 31 · Die Verteilung von Rechenaufgaben prüfen

**Auf HN01 in derselben Konsole.** Beide Head-Dienste `HpcScheduler` und `HpcManagement` müssen laufen. Die Funktion `Invoke-Probe` aus dem vorigen Abschnitt und das Jobkonto weiterverwenden. Der Scheduler wählt die Rechner selbst. Der Job fordert zwei Rechner an, jede der acht Aufgaben nur einen.

```powershell
$job = New-HpcJob -Scheduler HN01 -Name 'Multi' -NumNodes '2' -RunTime '0:5:0'
$cmd = 'powershell.exe -NoLogo -NoProfile -NonInteractive -Command ' +
       '"$i=INDEX; hostname.exe; whoami.exe; $i; [math]::Pow($i,2)"'
foreach ($i in 1..8) {
    $null = Add-HpcTask -Scheduler HN01 -Job $job -NumNodes '1' `
        -CommandLine ($cmd.Replace('INDEX',[string]$i))
}
$tasks = @(Invoke-Probe $job 320)
if ($tasks.Count -ne 8) { throw 'Aufgabenanzahl' }
$seen = @{}
$used = @{}
foreach ($t in $tasks) {
    $out = ([string]$t.Output).Trim() -split '\r?\n'
    if ($t.State -ne 'Finished' -or $t.ExitCode -ne 0 -or $out.Count -ne 4 -or
        $out[0] -notin 'CN01','CN02' -or [string]$t.AllocatedNodes -ne $out[0] -or
        $out[1] -ne $user -or $out[2] -notmatch '^[1-8]$') { throw 'Aufgabe' }
    $n = [int]$out[2]
    if ($seen[$n] -or $out[3] -ne [string]($n*$n)) { throw "Eingabe $n" }
    $seen[$n] = $true
    $used[$out[0]] = $true
    $t | Select-Object State,ExitCode,AllocatedNodes,Output
}
if ($used.Count -ne 2) { throw 'Nur ein Rechner beteiligt' }
```

Jede Ausgabe enthält Rechner, Windows-Konto, Eingabe und Quadrat. Jede Zahl von 1 bis 8 muss genau einmal vorkommen. Für die Abnahme zählt die Beteiligung beider Rechner. Eine feste Aufteilung der Aufgaben ist nicht erforderlich.

### Weitere Prüffälle aus dem Labor

**Einzelaufgabe.** Einen Rechner ohne Zielvorgabe anfordern. Für die Eingabe `1` muss das Ergebnis `1` auf einem zugelassenen Rechenknoten vorliegen.

**Parameterreihe.** Mit `-Parametric -Start 1 -End 32 -Increment 1` und einem Stern anstelle von `INDEX` genau 32 Ergebnisse auf zwei Rechnern verlangen. Einen zusätzlichen übergeordneten Datensatz ohne Ausgabe ausnehmen. Alle eindeutigen Eingaben und Quadrate bis `32² = 1024` prüfen.

**Ergebnis.** Die drei Szenarien wurden jeweils fünfmal ausgeführt. Alle 205 Rechenergebnisse stimmten. Dazu kommen 24 gezielte Aufgaben zur Prüfung von Rechner und Konto. Die Zuordnung zu den Zertifikaten zeigt [Kapitel 44](#k44).

**Quellen**  
[Aufgabenprüfung](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/guest/Cluster.ps1#L216-L333) · [Jobs · Selbstsignierung](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/docs/experiment-logs/20261220-06/jobs.csv) · [Jobs · Migration](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/docs/experiment-logs/20261220-07/A/jobs.csv) · [Jobs · CA-Aufbau](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/docs/experiment-logs/20261220-07/B/jobs.csv) · [Submit-HpcJob](https://learn.microsoft.com/en-us/powershell/module/hpcpack2019/submit-hpcjob?view=hpc19-ps)

<a id="k32"></a>

## 32 · Der Ablauf eines Zertifikatswechsels

**Drei geprüfte Verfahren.** Die Reihenfolge gilt für die Erneuerung bei derselben CA, den Übergang von Selbstsignierung zur CA und den Austausch eines selbstsignierten Blatts. Bei gleicher CA vor der Umstellung die beiden Schlüssel anhand von [Kapitel 45](#k45) vergleichen.

```mermaid
flowchart TB
    live["Bestand mit Diensten und Jobs prüfen"]
    prep["Neuen Schlüssel und Zertifikat verteilen"]
    drain["Aufträge auslaufen lassen und beide Compute-Knoten offline setzen"]
    cn1["CN01 umstellen und neu starten"]
    cn2["CN02 umstellen und neu starten"]
    hn["HN01 umstellen und neu starten"]
    check["Dienste, Bindungen und SQL prüfen"]
    jobs["Compute-Knoten online setzen und Jobs auf beiden Knoten testen"]
    approval{"Tests bestanden und Rückfallfrist abgelaufen?"}
    keep["Alten Schlüssel behalten. Ursache prüfen und nur zu einem sicheren Schlüssel zurückwechseln."]
    retire["Alten Schlüssel entfernen, Entzug bestätigen und neue Jobs testen."]
    live --> prep --> drain
    drain --> cn1 --> cn2 --> hn
    hn --> check --> jobs --> approval
    approval -->|"Nein"| keep
    approval -.->|"Ja"| retire
```

*Abb. 3. Wechsel bei einem einzelnen Head. Die Freigabe des neuen Schlüssels und die endgültige Stilllegung des alten sind getrennte Entscheidungen.*

### Eingaben und Zuständigkeit

Der Betrieb genehmigt das Wartungsfenster. Die PKI stellt nach den Kapiteln 15 bis 21 ein neues Blatt mit neuem Schlüssel bereit. Die alte Generation bleibt bis zur Entscheidung gültig und verfügbar. Bei Schlüsselkompromittierung gilt das Sicherheitsverfahren des Standorts. Dann ist eine Rückkehr zum gefährdeten Schlüssel ausgeschlossen.

```powershell
$Head = 'HN01'
$Nodes = @('CN01','CN02')
$Old = (Read-Host 'Bisheriger Fingerabdruck').Trim()
$New = (Read-Host 'Neuer Fingerabdruck').Trim()
if ($Old -notmatch '^[A-F0-9]{40}$' -or $New -notmatch '^[A-F0-9]{40}$' -or
    $Old -eq $New) { throw 'Wechselauftrag prüfen' }
```

Eine Person führt die Änderung aus, eine zweite prüft Ziel, Eingaben und Reihenfolge. Auf dem Head nur den Modulimport aus [Kapitel 24](#k24) wiederholen. Nach jedem Neustart dieselben Eingaben aus dem Auftrag wiederherstellen. Der unabhängige Verwaltungsweg muss erreichbar bleiben.

**Quellen**  
[Ablaufsteuerung](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/Workflow.ps1#L218-L410) · [Folgewechsel](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/Workflow.ps1#L412-L463) · [Bindungen](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/guest/Certificates.ps1) · [CA-Direktaufbau](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/docs/experiment-logs/20261220-07/B/events.csv) · [HPC-Zertifikate](https://learn.microsoft.com/en-us/powershell/high-performance-computing/manage-hpc-pack-certificates?view=hpc19-ps) · [Wechselskript](https://github.com/Azure/hpcpack-template/blob/dea762e0b8150a2fcf9788a8226a48e74f9cd366/Scripts/Update-HpcNodeCertificate.ps1#L317-L360)

<a id="k33"></a>

## 33 · Wartung vorbereiten und Aufgaben auslaufen lassen

**Auf HN01 in Windows PowerShell 5.1 x64 mit Administratorrechten.** Die folgenden Blöcke setzen die im Cluster erprobte Reihenfolge lokal um. Speichern Sie die Definitionen getrennt von den Aufrufen. Das HPC-Modul muss auf HN01 geladen sein.

Zuerst die aktuelle Generation durch einen Job je Knoten bestätigen. Ersatzschlüssel, Zertifikat, Vertrauen und Sperrstatus auf allen Servern prüfen. Den unabhängigen Konsolenzugriff testen. Neue Einreichungen für die Wartung organisatorisch sperren und den Zugriff auf die Steuerung auf eine Person begrenzen.

```powershell
$ErrorActionPreference = 'Stop'
$Head = 'HN01'
$Nodes = @('CN01','CN02')
function Set-ComputeState {
    param([ValidateSet('Online','Offline')][string]$Target)
    if (!$Target -or $env:COMPUTERNAME -ne $Head) { throw 'Head oder Ziel' }
    $all = @(Get-HpcNode -Scheduler $Head)
    $expected = @($Head) + $Nodes
    if ($Head -in $Nodes -or !$Nodes.Count) { throw 'Liste' }
    if (Compare-Object $expected $all.NetBiosName) { throw 'Inventar' }
    $h = $all | Where-Object NetBiosName -eq $Head
    if (!$h.IsHeadNode -or $h.NodeRole -ne 'None' -or
        $h.NodeState -ne 'Offline') { throw 'Head-Rolle' }
    $cn = @($all | Where-Object NetBiosName -in $Nodes)
    foreach ($n in $cn) {
        if ($n.IsHeadNode -or $n.NodeRole -ne 'ComputeNode' -or
            $n.NodeState -notin 'Online','Offline') { throw 'Knotenstatus' }
    }
    foreach ($n in $cn) {
        if ($n.NodeState -ne $Target) {
            Set-HpcNodeState -Scheduler $Head -Name $n.NetBiosName `
                -State $Target -Async -Confirm:$false
        }
    }
}
```

**Jetzt nur definieren.** Gleichen Sie `$Nodes` mit dem genehmigten Inventar ab. Prüfen und sichern Sie zuerst die Bindungen auf der nächsten Seite. Der Aufruf `Set-ComputeState Offline` startet das Auslaufen der Aufgaben. Er bestätigt noch keinen Stillstand. Verzichten Sie auf `-Force`.

**Quellen**  
[Ablaufsteuerung](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/Workflow.ps1#L218-L410) · [Bindungen](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/guest/Certificates.ps1) · [CA-Direktaufbau](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/docs/experiment-logs/20261220-07/B/events.csv) · [Knotenzustand](https://learn.microsoft.com/en-us/powershell/module/hpcpack2019/set-hpcnodestate?view=hpc19-ps) · [Cluster](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/guest/Cluster.ps1#L3-L215)

<a id="k34"></a>

## 34 · Bindungen je Server erfassen und sichern

**Auf jedem HPC-Server lokal.** Setzen Sie `$Head` und `$Nodes` wie zuvor. Übernehmen Sie `$Old` und `$New` als reine Fingerabdrücke aus dem freigegebenen Wechselauftrag. Halten Sie beide in jeder neuen Sitzung gleich. Vergleichen Sie Servername, Domänenmitgliedschaft, installierte Rolle und bei Rechenknoten das Clusterziel mit dem Inventar. Verwenden Sie die folgende Funktion auch nach dem Neustart. Das Verfahren setzt ein gemeinsames Kommunikationszertifikat voraus.

```powershell
$ErrorActionPreference = 'Stop'
function Get-HpcBindingState {
    if (![Environment]::Is64BitProcess) { throw 'x64 erforderlich' }
    $pc = $env:COMPUTERNAME
    if ($pc -notin (@($Head) + $Nodes)) { throw 'Fremder Rechner' }
    $paths = 'HKLM:\SOFTWARE\Microsoft\HPC',
             'HKLM:\SOFTWARE\WOW6432Node\Microsoft\HPC'
    $map = [ordered]@{}
    foreach ($path in $paths) {
        $key = Get-Item -LiteralPath $path
        if ($key.GetValue('TrustedClusterCertThumbprints')) { throw 'Liste' }
        if ($key.GetValueKind('CertificateValidationType') -ne 'DWord' -or
            $key.GetValue('CertificateValidationType') -ne 2) { throw 'Stufe' }
        $v = $key.GetValue('SSLThumbprint')
        if ($path -eq $paths[0] -or $v) { $map[$path] = $v }
    }
    if ($pc -eq $Head) {
        $p = @(Get-HpcClusterRegistry -Scheduler $Head)
        $a = @($p | Where-Object Name -eq 'SSLThumbprint')
        $m = $p | Where-Object Name -eq 'TrustedClusterCertThumbprints'
        if ($a.Count -ne 1 -or ($m | Where-Object Value)) { throw 'Cluster' }
        $map['Cluster'] = $a[0].Value
    }
    return $map
}
Get-HpcBindingState
(Get-CimInstance Win32_OperatingSystem).LastBootUpTime.ToUniversalTime().Ticks
```

**Sollwerte.** Speichern Sie Rechnername, ausgegebene Pfade, Werte und Startzeit in einem geschützten Protokoll außerhalb des Servers. Die native Bindung, jeder belegte zweite Wert und die Clustereigenschaft auf HN01 müssen vor dem ersten Wechsel `$Old` entsprechen. Fehlt die zweite Registrierungsansicht mit Prüfstufe 2, stoppen Sie. Ein dort fehlender Fingerabdruck bleibt unbelegt. Mehrere gleichzeitig aktive Zertifikate oder eine vorhandene Vertrauensliste erfordern ein separates Verfahren.

**Quellen**  
[Ablaufsteuerung](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/Workflow.ps1#L218-L410) · [Bindungen](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/guest/Certificates.ps1) · [CA-Direktaufbau](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/docs/experiment-logs/20261220-07/B/events.csv) · [HPC-Zertifikate](https://learn.microsoft.com/en-us/powershell/high-performance-computing/manage-hpc-pack-certificates?view=hpc19-ps) · [Wechselskript](https://github.com/Azure/hpcpack-template/blob/dea762e0b8150a2fcf9788a8226a48e74f9cd366/Scripts/Update-HpcNodeCertificate.ps1#L317-L360)

<a id="k35"></a>

## 35 · Erst die Rechenknoten, dann den Head umstellen

**Auf HN01.** Nach vollständiger Vorbereitung starten Sie das Auslaufen. Die Zeitgrenze ist ein Beispiel. Bei Überschreitung bleiben die Knoten gesperrt. Klären Sie laufende Daueraufträge mit den Verantwortlichen.

```powershell
Set-ComputeState Offline
$limit = (Get-Date).AddMinutes(30)
do {
    $cn = @(Get-HpcNode -Scheduler $Head | Where-Object NetBiosName -in $Nodes)
    if (Compare-Object $Nodes $cn.NetBiosName) { throw 'Inventar' }
    if (!($cn | Where-Object NodeState -ne 'Offline')) { break }
    if ((Get-Date) -ge $limit) { throw 'Aufgaben noch aktiv' }
    Start-Sleep -Seconds 5
} while ($true)
```

**Lokal auf genau einem Server.** Prüfen Sie vor dem Start der Serie, dass alle Rechenknoten offline und alle Aufgaben beendet sind. Bestätigen Sie vor jedem Wechsel die Identität und Rolle des Zielrechners. Beginnen Sie auf CN01. Erst nach der lokalen Neustartkontrolle auf der Folgeseite wechseln Sie CN02 und zuletzt HN01. Für mehr Knoten gilt ebenfalls die freigegebene Reihenfolge. Auf dem Head wird die zentrale Bindung zuerst geschrieben, solange der alte lokale Schlüssel aktiv ist.

```powershell
if ($Old -notmatch '\A[A-F0-9]{40}\z' -or $New -notmatch '\A[A-F0-9]{40}\z' -or
    $Old -eq $New) { throw 'Fingerabdruck' }
$leaf = Get-Item -LiteralPath "Cert:\LocalMachine\My\$New"
if (!$leaf.HasPrivateKey -or $leaf.NotAfter -le (Get-Date) -or
    $leaf.NotBefore -gt (Get-Date)) { throw 'Neues Zertifikat' }
$state = Get-HpcBindingState
foreach ($v in $state.Values) { if ($v -ne $Old) { throw 'Abweichung' } }
if ($env:COMPUTERNAME -eq $Head) {
    Set-HpcClusterRegistry -Scheduler $Head -PropertyName SSLThumbprint `
        -PropertyValue $New
}
foreach ($path in $state.Keys) {
    if ($path -ne 'Cluster') {
        Set-ItemProperty -LiteralPath $path -Name SSLThumbprint -Value $New
    }
}
```

Nur nach fehlerfreiem Abschluss und dokumentierter Startzeit auf diesem Rechner `Restart-Computer -Confirm` ausführen. Bei Teilfehlern keine weitere Bindung ändern.

**Quellen**  
[Ablaufsteuerung](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/Workflow.ps1#L218-L410) · [Bindungen](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/guest/Certificates.ps1) · [CA-Direktaufbau](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/docs/experiment-logs/20261220-07/B/events.csv) · [HPC-Registrierung](https://learn.microsoft.com/en-us/powershell/module/hpcpack2019/set-hpcclusterregistry?view=hpc19-ps) · [Wechselskript](https://github.com/Azure/hpcpack-template/blob/dea762e0b8150a2fcf9788a8226a48e74f9cd366/Scripts/Update-HpcNodeCertificate.ps1#L317-L360)

<a id="k36"></a>

## 36 · Neustarts belegen und Jobs wieder zulassen

**Nach jedem Neustart lokal.** Öffnen Sie eine neue erhöhte x64-Sitzung. Laden Sie auf HN01 das HPC-Modul. Stellen Sie die Variablen und die Funktion `Get-HpcBindingState` wieder her. Übernehmen Sie für `$Before` die vor dem Wechsel protokollierte Startzeit dieses Rechners in Ticks. Warten Sie auf den Dienststart. Bis zum Wechsel des Heads kann die HPC-Verbindung zu umgestellten Knoten unterbrochen sein.

```powershell
$boot = (Get-CimInstance Win32_OperatingSystem).LastBootUpTime
if ([long]$Before -le 0 -or $boot.ToUniversalTime().Ticks -le [long]$Before) {
    throw 'Neustart fehlt'
}
$after = Get-HpcBindingState
foreach ($value in $after.Values) {
    if (!$value -or $value -ne $New) { throw 'Bindung' }
}
$services = if ($env:COMPUTERNAME -eq $Head) {
    'HpcScheduler','HpcManagement'
} else { 'HpcNodeManager' }
Get-Service -Name $services | ForEach-Object {
    $_.WaitForStatus('Running',[timespan]::FromMinutes(4))
}
$after
```

Vergleichen Sie auch **die Pfadliste** mit dem Ausgangszustand. Wiederholen Sie die Kontrollen von Schlüsselzugriff, Kette, Sperrstatus und Firewall nach [Kapitel 56](#k56) und [Kapitel 57](#k57). Nach dem letzten Neustart die SQL-Zuordnungen und Tabellenproben nach [Kapitel 52](#k52) und [Kapitel 12](#k12) bestätigen. Nach Entzug der Installationsrechte übernimmt der DBA die Tabellenkontrolle. Erst dann auf HN01 die Funktion `Set-ComputeState` erneut definieren und ausführen.

```powershell
Set-ComputeState Online
$limit = (Get-Date).AddMinutes(10)
do {
    $cn = @(Get-HpcNode -Scheduler $Head | Where-Object NetBiosName -in $Nodes)
    if (Compare-Object $Nodes $cn.NetBiosName) { throw 'Inventar' }
    $bad = @($cn | Where-Object {
        $_.NodeState -ne 'Online' -or $_.HealthState -ne 'OK'
    })
    if (!$bad.Count) { break }
    if ((Get-Date) -ge $limit) { throw 'Knoten nicht bereit' }
    Start-Sleep -Seconds 5
} while ($true)
```

Pro Ziel einen frischen Testjob nach [Kapitel 30](#k30) ausführen. Rechner, Konto, Exitcode und Job-ID prüfen. Erst nach erfolgreicher Wiederholung in einer neuen Sitzung Benutzeraufträge zulassen.

**Quellen**  
[Ablaufsteuerung](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/Workflow.ps1#L218-L410) · [Bindungen](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/guest/Certificates.ps1) · [CA-Direktaufbau](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/docs/experiment-logs/20261220-07/B/events.csv) · [Knotenzustand](https://learn.microsoft.com/en-us/powershell/module/hpcpack2019/set-hpcnodestate?view=hpc19-ps) · [Cluster](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/guest/Cluster.ps1#L3-L215)

<a id="k37"></a>

## 37 · Teilfehler, Rückwechsel und Schlüsselentzug

**Bei jeder Unterbrechung** die Wartungssperre beibehalten. Pro Rechner Startzeit, aktive Bindungen und Prozesszustand neu ermitteln. Ein Timeout lässt offen, ob die Änderung wirksam wurde.

| Befund | Vorgehen |
|---|---|
| Alle Bindungen lokal noch alt | Ursache klären, neuen Schlüssel prüfen und nur diesen Server wieder aufnehmen. |
| Alle Bindungen lokal bereits neu | Startzeit vergleichen. Fehlenden Neustart nachholen und anschließend erneut prüfen. |
| Gemischte Werte auf demselben Server, fremder Wert oder Cluster nicht lesbar | Keine weiteren Schreibzugriffe. Protokoll und lokalen Zustand sichern. Mit dem HPC-Verantwortlichen einen Wiederherstellungsplan festlegen. |

### Kontrollierter Rückwechsel

Das alte Schlüsselpaar muss überall verfügbar und vertrauenswürdig sein. Auf jedem schon umgestellten Server nach Prüfung des Istzustands die Eingaben vertauschen. Wechsel und Neustart wiederholen, zuerst auf Rechenknoten, zuletzt auf dem Head. Danach SQL und Jobs erneut prüfen.

```powershell
# Nur im Rückfall, ausgehend vom ursprünglichen Wechselauftrag
$Old, $New = $New, $Old
```

### Stilllegung nach Ablauf der Rückfallfrist

Nur nach erfolgreichem Vorwärtswechsel mit den ursprünglichen Eingaben. Auf jedem Server lesend nachweisen, dass die alte Generation nicht mehr gebunden ist.

```powershell
$active = Get-HpcBindingState
foreach ($v in $active.Values) {
    if (!$v -or $v -ne $New) { throw 'Stilllegung gesperrt' }
}
Get-ChildItem Cert:\LocalMachine\My,Cert:\LocalMachine\Root |
    Where-Object Thumbprint -eq $Old |
    Select-Object PSParentPath,Subject,Issuer,SerialNumber,HasPrivateKey
```

Bei CA-Ausstellung sperrt die PKI das alte Blatt und verteilt die aktualisierte Sperrliste. Bei direktem Vertrauen nur die alte öffentliche Blattkopie aus `Root` entfernen. Nach Freigabe das alte Blatt und dessen exklusiven Schlüssel entfernen. Sicherungskopien nach den geltenden Aufbewahrungsregeln behandeln. Keine Stamm-CA entfernen. Ablehnung der alten Gegenstelle und neue Jobs prüfen. Den endgültigen Entzug mit einem separaten Nachweis abnehmen.

**Quellen**  
[Ablaufsteuerung](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/Workflow.ps1#L218-L410) · [Bindungen](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/guest/Certificates.ps1) · [CA-Direktaufbau](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/docs/experiment-logs/20261220-07/B/events.csv) · [Folgewechsel](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/Workflow.ps1#L412-L463) · [Wiederanlauf](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/tests/Workflow.Tests.ps1#L151-L198) · [HPC-Zertifikate](https://learn.microsoft.com/en-us/powershell/high-performance-computing/manage-hpc-pack-certificates?view=hpc19-ps)

<a id="k38"></a>

## 38 · Regelmäßige Kontrollen und Sicherung

**Betriebsvorgabe für den Standort.** Die Gesundheitsprüfungen liefen im Cluster. Intervalle und Eskalationen sind Vorschläge. Der Wiederanlauf aus einer Sicherung ist vor Ort zu testen. Legen Sie Alarmgrenzen, Rufbereitschaft und Wiederherstellungsziele fest.

| Anlass | Verantwortung und Tätigkeit | Eskalation |
|---|---|---|
| Täglich und nach Änderungen | HPC-Betrieb prüft Scheduler, Management, Node Manager, Warteschlange und die Anzahl gesunder Knoten. Ein kleiner freigegebener Job liefert Host und Konto. | Unerwartete Rollen, fehlende Knoten oder ein Job auf dem Head sperren die Freigabe. |
| Täglich im CA-Betrieb | PKI überwacht Ablauf von Blatt, Aussteller und Sperrliste auf allen Hosts. Auf Listen mit kurzem Intervall rechtzeitig vor `NextUpdate` reagieren. | Bei fehlender oder veralteter Liste zunächst die Verteilung reparieren. Sperrprüfung aktiv lassen. |
| Wöchentlich und vor Updates | DBA prüft Wiederherstellbarkeit, Logwachstum, freie Kapazität und SQL-Audit. Betrieb gleicht Gruppen, Zugriff auf Schlüssel und effektive Firewallregeln ab. | Wachstum, fremde Identitäten und neue Listener an den jeweiligen Eigentümer melden. |
| Vor Zertifikatsablauf | Verantwortliche planen Ersatz und Rückfall. Beispiel für kurze Laufzeiten sind Vorwarnungen 30, 14 und 7 Tage vor Ablauf. | Bei zu wenig Zeit für einen sicheren Wechsel keine neue Last einplanen. |
| Nach Neustart oder Patch | Versionen, Rollen, Zertifikatsbindung, SQL und Testjobs erneut prüfen. | Bei abweichendem Stand den betroffenen Knoten aus der Jobvergabe nehmen. |

### Wiederherstellung planen und üben

1. Neue Jobs anhalten, laufende Aufgaben kontrolliert beenden und HPC-Dienste nach freigegebenem Plan stoppen. Alle sieben Datenbanken konsistent sichern. Rollen, Schlüssel, Vertrauenskette, Inventar und Zuordnungen ergänzen. CA-Schlüssel getrennt unter PKI-Verantwortung sichern.
2. In einem isolierten Wiederherstellungstest Datenbanken und Rechte wiederherstellen. Bei Serverwechsel die lokale `HAStorageDbConnectionString` und die sechs Zuordnungen in `HPCHAStorage.dbo.DataTable` nach Microsoft-Verfahren abgleichen.
3. Dienste starten, Bindungen und Anmeldungen kontrollieren. Jobs auf allen Zielen prüfen. Gemessene Wiederherstellungszeit und Datenverlust gegen die vereinbarten Ziele bewerten.

**Quellen**  
[Systemtest](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/guest/Main.ps1#L125-L245) · [Prüfstufe](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/research/validation.md) · [SQL-Prüfungen](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/guest/Database.ps1) · [Cluster](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/guest/Cluster.ps1#L3-L215) · [DB-Wiederanlauf](https://learn.microsoft.com/en-us/powershell/high-performance-computing/migrate-database-server-step-by-step-guide?view=hpc19-ps)

<a id="k39"></a>

## 39 · Störungen sicher eingrenzen

Stoppen Sie bei unklarem Zustand die Automatisierung. Notieren Sie Host, Phase, Fingerabdruck, Zeitpunkt, letzte erfolgreiche Aktion und die konkrete Fehlermeldung. Sichern Sie die Nachweise geschützt. Registrierungswerte, Zertifikate, Antragsbelege oder Datenbanken dürfen nicht zum Erzwingen eines Wiederanlaufs gelöscht werden.

| Symptom | Nächster sicherer Schritt |
|---|---|
| Domänenbeitritt scheitert | DNS, Zeit, AD-Objekt, OU-Delegation und `NetSetup.log` prüfen. Bei bestehendem Objekt dessen Eigentümer und freigegebenes Wiederverwendungsverfahren klären. |
| `0x80090014` oder `0x80070002` beim Schlüsselimport | PFX-Anbieterattribut und temporären Maschinenimport nach [Kapitel 20](#k20) prüfen. Beim erneuten Verpacken desselben Schlüssels muss der Fingerabdruck gleich bleiben. |
| Setup bricht ab oder meldet `-1` im Beleg | Prozesse, `C:\ProgramData\Hpc8364Lab\installation.json`, `%windir%\Temp\HPCSetupLogs` und DB-Zustand prüfen. `-1` ist ein offener Versuch, kein bestätigter Exitcode des Installers. |
| Topologie noch nicht gesetzt | Nur den eindeutigen Erstzustand auf frischem Head behandeln. IP und Netzwerkkarte abgleichen, `Enterprise` konfigurieren und erneut lesen. |
| Rechenknoten erscheint als `Unknown` | FQDN, A-Eintrag, AD-Objekt und bestehenden Vorlagenstatus kontrollieren. Bei unklarer Zuordnung keine Vorlage zuweisen. |
| Wechsel nur teilweise erfolgt | Keine neuen Jobs zulassen. Je Host aktuelle und vorherige Bindung, Bootzeit, Schlüssel und Dienststatus erheben. Gemäß [Kapitel 37](#k37) fortsetzen oder kontrolliert zurückwechseln. |

### Wiederanlauf nach unklarer Rückmeldung

Verwenden Sie je Cluster ein Journal, eine eindeutige Vorgangs-ID und eine Sperre gegen parallele Änderungen. Prüfen Sie, ob der betreffende Prozess noch läuft. Bestätigen Sie den Status des Installers, die gebundenen Zertifikate und den Datenbankzustand am Ziel. Ein Timeout der Steuerung beweist kein Prozessende.

Ist der Schritt vollständig belegt, setzen Sie beim nächsten ausstehenden Schritt fort. Bleibt der Ausgang unklar, muss der Betrieb den Widerspruch zuerst auflösen. Das Setup auf einem bereits eingerichteten Head kann vorhandene Daten gefährden. Bewahren Sie den ursprünglichen Beleg auf. Nach einem Rechnerersatz muss die Identität erneut bestätigt werden.

**Quellen**  
[Einstieg](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/Invoke-Lab.ps1) · [Ablaufsteuerung](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/Workflow.ps1#L218-L410) · [Installation](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/guest/Setup.ps1) · [Medienanalyse](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/research/medium.md) · [Bindungen](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/guest/Certificates.ps1) · [Wiederanlauf](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/tests/Workflow.Tests.ps1#L151-L198) · [CA-Nachweise](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/docs/experiment-logs/20261220-07/README.md)

<a id="k40"></a>

## 40 · Vom Pilotbetrieb zu acht Rechenknoten

Das lokale Team kann die Reihenfolge, die Rollen, die Prüfkriterien und die Fehlerbehandlung übernehmen. Die Automatisierung im Repository ist an Azure und drei feste HPC-Rechner gebunden. Die folgenden Änderungen gehören in die lokale Umsetzung.

| Baustein | Anpassung im Rechenzentrum |
|---|---|
| Server und Identitäten | Ersetzen Sie Terraform-IDs und feste IPs durch das freigegebene Inventar. Gleichen Sie HN01 und CN01 bis CN08 bei jedem Durchlauf mit AD, DNS und dem Scheduler ab. |
| Softwareverteilung | Ersetzen Sie Azure Run Command durch den geschützten Verwaltungsweg des Standorts. Bewahren Sie exklusive Ausführung, Journal und die Prüfung nach Neustart. Der Verwaltungszugang muss auch bei gestörter HPC-Bindung funktionieren. |
| SQL-Anmeldung | Ersetzen Sie den Azure-Anbieter durch Windows-Anmeldung. Prüfen Sie die Anmeldungen im SQL-Audit. Die Zuordnungen zu sieben Datenbanken und die Tabellenproben bleiben erhalten. |
| Zertifikatsprüfung | Bilden Sie die Namensliste aus dem Inventar. Passen Sie Antrag, Ausstellerregeln, Gastprüfung und Tests gemeinsam an. Sperrlisten und Kette müssen zum Standort passen. |
| Jobprüfung | Ersetzen Sie die festen Ziele und den Vergleich mit genau zwei Rechnern. Prüfen Sie je Generation alle acht Knoten einzeln und anschließend die freie Verteilung unter Last. |

### Neun Server benötigen in diesem Profil 18 DNS-Namen

Das Laborprofil nutzt je Server Kurzname und vollständigen DNS-Namen. Für drei Server passen sechs Einträge in 63 Nutzbytes. Für neun Server enthalten die signierten Testdaten **18 Einträge mit 189 Nutzbytes**. Die Funktion `Get-LabCertificateSanEncoding` akzeptiert nur die kurze DER-Längenkodierung unter 128 Byte. Die Grenze liegt im Laborprüfer. Der lokale Vergleich bestätigte 65 bzw. 192 Byte einschließlich DER-Kopf.

Verwenden Sie wie in [Kapitel 15](#k15) einen SAN-Builder mit variabler DER-Länge und gleichen Sie die Namen mit dem genehmigten Inventar ab. Testen Sie auch fehlende, doppelte und fremde Namen. Eine alleinige Erhöhung des Grenzwerts würde die längere Kodierung nicht korrekt verarbeiten.

### Abnahme in zwei Größen

Testen Sie zuerst den lokalen Aufbau mit zwei Knoten einschließlich Rückwechsel und Wiederanlauf. Nach dem Ausbau sind für zwei Zertifikatsgenerationen mindestens 16 gezielte Jobprüfungen vorgesehen. Lasttest und Wiederholungen kommen hinzu.

**Quellen**  
[Infrastruktur](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/infra/main.tf) · [Verzeichnis](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/guest/Forest.ps1#L123-L251) · [Cluster](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/guest/Cluster.ps1#L3-L215) · [Aufgabenprüfung](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/guest/Cluster.ps1#L216-L333) · [Bindungen](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/guest/Certificates.ps1) · [SQL-Prüfungen](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/guest/Database.ps1)

<a id="k41"></a>

## 41 · Wann der Standort den Betrieb freigeben kann

**Empfehlung.** Zuerst eine technisch vergleichbare Umgebung mit zwei Rechenknoten abnehmen. Anschließend den Betrieb mit acht Rechenknoten gegen dieselben Kriterien und eine realistische Last prüfen. Die Tabelle ist eine Vorlage für die Freigabe durch den Standort.

| Prüffeld | Laborbeleg | Für die lokale Freigabe erforderlich |
|---|---|---|
| Plattform und Verfügbarkeit | Windows Server 2025, ein Head, zwei Rechenknoten. | IT-Leitung bestätigt Ausfallfenster, Kapazität, Supportzeitraum und Ablöseplan. Bei Bedarf Hochverfügbarkeit getrennt testen. |
| Konten und Netz | Beitritt beendet, sichere Kanäle, normale Jobidentität und kein direkter SQL-Zugriff der Computes. | AD- und Netzteam bestätigen die effektiven Gruppen, Richtlinien, Ports und Negativtests im Standortnetz. |
| SQL Server | Sieben Azure-Kataloge geprüft. Zwei SID-Stichproben für jeweils sechs. | DBA belegt die Windows-Anmeldung, TLS und Zuordnungen für alle sieben. Wiederherstellung und laufende Überwachung testen. |
| Standort-PKI | Direkte CA-Installation, Erneuerung unter derselben CA und Migration erfolgreich. | Profil und Kette der Standort-CA prüfen. Sperrlistenabruf und Ausfall testen. Nachweisen, dass HPC einen gesperrten Partner ablehnt. |
| Wartung und Notfall | Vier Wechsel ohne Neuinstallation. Rückwechsel im Programmtest simuliert. | Betrieb übt Abbruch und Rückwechsel, erneuten Vorwärtswechsel, Entzug des alten Schlüssels und Wiederanlauf aus Sicherung. |
| Nutzer und Anwendung | Alle 229 Aufgaben auf den vorgesehenen Rechnern erfolgreich. | Einreichung am Benutzerclient, Berechtigungsfehler, Referenzjob und Leistung auf acht Rechenknoten testen. |

### Protokoll je Entscheidung

Erfassen Sie Prüfpunkt, Umgebung, Build, Ausführenden, Beobachter, Zeitpunkt mit Zeitzone, erwartetes und tatsächliches Ergebnis sowie den Ablageort des Nachweises. Offene Abweichungen erhalten einen Verantwortlichen und einen Termin. Kein Übergang in den Regelbetrieb bei ungeklärter Identität, ungeprüfter Wiederherstellung oder unwirksamer Sperrung.

Bei einem negativen Test muss die vorgesehene Schutzmaßnahme nachweislich ausgelöst haben. Ein Verbindungsfehler allein kann ebenso von einem falschen Namen, einer Störung oder einem abgelaufenen Kennwort stammen.

**Quellen**  
[Selbstsignierung](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/docs/experiment-logs/20261220-06/README.md) · [CA-Nachweise](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/docs/experiment-logs/20261220-07/README.md) · [SQL · Migration](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/docs/experiment-logs/20261220-07/A/sql-sessions.json) · [SQL · CA-Aufbau](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/docs/experiment-logs/20261220-07/B/sql-sessions.json) · [CA-Direktaufbau](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/docs/experiment-logs/20261220-07/B/events.csv) · [Abnahmeliste](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/docs/Abnahme.md)

<a id="k42"></a>

## 42 · Betriebswissen im Team verankern

**Abnahme durch ein zweites Team.** Eine Person, die am Aufbau nicht beteiligt war, soll mit dem Handbuch installieren, einen Fehler eingrenzen und nach einer Wartung den Cluster prüfen können. Das folgende Verfahren ist eine Vorlage für diese noch ausstehende Übergabe.

### Was übergeben wird

| Zuständigkeit | Verbindliches Arbeitsergebnis für den Standort |
|---|---|
| Technische Leitung | Genehmigtes Zielbild, Verfügbarkeits- und Wiederanlaufziele, benannte Vertretung, Freigabe und Ablösetermin. |
| Windows- und HPC-Betrieb | Versionierter Installationsstand, Knoteninventar, Aufgabenfolge, Abbruchbedingungen und Nachweis der Zustände vor und nach jedem Neustart. |
| AD, Netzwerk und DBA | Konten und Delegationen, genehmigte Kommunikationsbeziehungen, Zuordnung der sieben Datenbanken, Dienstanmeldungen und Wiederherstellungstest. |
| PKI und Sicherheit | Zertifikatsprofil, Seriennummern, Fingerabdrücke, Fristen, Sperrverfahren und dokumentierte Entscheidung über Rückwechsel und Schlüsselentzug. |
| Fachbereich | Referenzjob mit Eingaben, erwarteten Ergebnissen und vereinbarter Laufzeit. |

### Praktische Übergabe im isolierten Testcluster

1. **Aufbauen.** Die Vertretung erhält Inventar, freigegebenen Code und den vorgesehenen Zugriff auf den Geheimnisspeicher. Sie führt die Schritte aus [Kapitel 05](#k05) bis 31 ohne Hilfe des Entwicklungsteams aus. Fehlende Angaben oder manuelle Korrekturen führen zu einer Ergänzung und Wiederholung des betroffenen Schritts.
2. **Fehler erkennen.** Der Testleiter legt einen unvollständigen Knotenbeleg vor. Die Vertretung hält die Freigabe an, gleicht den tatsächlichen Zustand ab und setzt erst nach eindeutiger Zuordnung fort. Eine bestehende Installation bleibt erhalten.
3. **Wartung abnehmen.** Die Vertretung wechselt das Zertifikat, prüft Jobs, übt den Rückwechsel und dokumentiert den erneuten Wechsel. Anschließend die Wiederherstellung getrennt testen und die Zeiten mit dem vereinbarten Ziel vergleichen.

**Eintrag im Betriebsprotokoll.** Standort, Datum, Ausführender und Prüfer, Git-Stand, Host, Sollwert, Istwert, Job-ID, Belegpfad und Entscheidung festhalten. Keine Kennwörter, privaten Schlüssel oder unbereinigten Protokolle anhängen. Nach Änderungen an Build, PKI oder Richtlinien die betroffenen Nachweise erneuern.

**Quellen**  
[Abnahmeliste](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/docs/Abnahme.md) · [Testprogramm](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/tests/Run.ps1) · [SQL-Test](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/tests/Database.Tests.ps1#L133-L198) · [Knotentest](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/tests/Cluster.Tests.ps1#L221-L292) · [Registry-Test](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/tests/Validation.Tests.ps1#L23-L45) · [Wiederanlauf](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/tests/Workflow.Tests.ps1#L151-L198)

<a id="k43"></a>

## 43 · Was das Labor am Standort abbildet

**Vergleichbare Umgebungen.** Die drei Cluster nutzten jeweils fünf virtuelle Maschinen mit Windows Server 2025 in Sweden Central. Keine VM hatte eine öffentliche IP-Adresse. Das Unternehmen kann die Windows-Rollen und Prüfungen übernehmen. Bereitstellung, Verwaltungszugang und Datenbankdienst sind standortspezifisch.

```mermaid
flowchart TB
    ctl["PowerShell-Controller für Azure Run Command"]
    ca["CA01 außerhalb von AD. AD CS und lokale Sperrlisten"]
    sql["Privater Endpunkt für sieben Azure-SQL-Datenbanken"]
    subgraph ad["Domäne hpc.test"]
        dc["DC01 für AD DS und DNS"]
        hn["HN01 für die Auftragsplanung"]
        cn1["CN01 als Compute-Knoten"]
        cn2["CN02 als Compute-Knoten"]
        hn --> cn1
        hn --> cn2
    end
    ctl --> ad
    ctl -.->|"Anträge und Sperrlisten"| ca
    hn -->|"TLS"| sql
```

*Abb. 4. Labor mit getrennter Zertifizierungsstelle. Die Steuerung übermittelt Anträge, öffentliche Antworten und signierte Sperrlisten. Der Head greift über einen privaten Endpunkt auf die Datenbanken zu.*

| Ebene | Rolle im Versuch |
|---|---|
| DC01 und CA01 | DC01 stellt Active Directory und DNS bereit. CA01 ist eine eigenständige AD-CS-Stamm-CA außerhalb der Domäne. Sie veröffentlicht keine PKI-Objekte in AD. |
| HN01, CN01, CN02 | Der Head verarbeitet Benutzeraufträge und führt die beiden Rechenknoten. Der Scheduler platziert die Prozesse ausschließlich auf den Compute-Knoten. |
| Steuerung | Terraform stellt die Ressourcen bereit. PowerShell steuert die Gäste. Die Laboridentität hatte begrenzte Rechte. Sie konnte weder das Azure-Profil des Administrators lesen noch auf die fremde Prüfgruppe zugreifen. |
| Datenbank | Eine verwaltete Identität des Heads berechtigt den Zugriff auf sieben Kataloge. Das Zielbild verwendet dafür Windows-Authentifizierung an SQL01. |

**Übertragungsgrenze.** Die lokale Installation benötigt weder Terraform noch Azure Run Command. Der Betrieb muss eine vom HPC-Zertifikat unabhängige Steuerung bereitstellen. Ebenso braucht er eigene Verfahren für Geheimnisse, Zustandsprotokolle, Sperrlisten und gesicherten Wiederanlauf.

**Quellen**  
[Leserechte](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/docs/experiment-logs/20261219-01/README.md#L20-L21) · [Zugriffstest](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/docs/experiment-logs/20261219-02/README.md#L13-L18) · [Startbedingungen](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/agent/access/LocalHpc.Verification.ps1#L152-L190) · [Infrastruktur](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/infra/main.tf) · [Server](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/infra/compute.tf) · [Selbstsignierung](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/docs/experiment-logs/20261220-06/README.md) · [CA-Nachweise](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/docs/experiment-logs/20261220-07/README.md)

<a id="k44"></a>

## 44 · Ergebnisse nach Installationsweg und Zertifikat

**Drei unabhängig eingerichtete Cluster** mit jeweils einem Head und zwei Rechenknoten bilden die Grundlage. Die neun Server meldeten je einen Setup-Aufruf mit Rückgabecode 0. Die vier Zertifikatswechsel erforderten keine erneute Installation. Die Tabelle ordnet jede Ausführung dem Zertifikat zu, das beim Start des Jobs aktiv war.

| Betriebszustand | Jobs | CN01 | CN02 | Aufgaben |
|---|---|---|---|---|
| CA-Zertifikat ab Erstinstallation | 7 | 23 | 22 | 45 |
| Erneuerung unter derselben CA | 7 | 23 | 22 | 45 |
| Migration von Selbstsignierung zur CA | 7 | 23 | 22 | 45 |
| Selbstsignierte Erstinstallation | 4 | 2 | 2 | 4 |
| Erneuerung bei Selbstsignierung | 14 | 46 | 44 | 90 |
| **Alle drei Installationen** | **39** | **117** | **112** | **229** |

### Was die Aufgaben tatsächlich geprüft haben

**Identität und Ausführungsort.** 24 gezielte Aufträge liefen je zur Hälfte auf CN01 und CN02. Der Prozess meldete über `hostname` und `whoami` den zugewiesenen Rechner und das vorgesehene Jobkonto zurück. Nach der Erneuerung unter derselben CA liefen zwei gezielte Aufträge je Knoten.

**Verteilung und Berechnung.** 15 weitere Jobs umfassten fünf Einzelaufgaben, fünf Gruppen zu acht Aufgaben und fünf Parameterreihen mit je 32 Werten. Die 205 Ergebnisse entsprachen jeweils dem erwarteten Quadrat. An jeder Gruppe und jeder Parameterreihe beteiligten sich beide Knoten. Alle 229 Ausführungen meldeten `Finished` und Exitcode 0.

**Wartungsfenster.** Je Wechsel bestätigten alle drei Server einen neuen Systemstart. Zwischen `Drain` und `Resume` lagen 16 Minuten 48 Sekunden bis 17 Minuten 47 Sekunden. Bei der Erneuerung unter derselben CA waren es 17 Minuten 28 Sekunden. Diese Zeit enthält die Steuerung des Labors. Planen Sie für ablaufende Nutzerjobs und die Abnahme zusätzliche Zeit ein.

> **Zählregel.** Die drei Jobdateien verwenden eigene Jobnummern. Ein Job wird innerhalb seiner Datei einmal gezählt, jede ausgeführte Aufgabe einmal je Zeile. Die 135 Aufgaben unter CA-Zertifikaten sind in den 229 enthalten. Für eine Leistungsprognose ist ein Test mit der Fachanwendung erforderlich.

**Quellen**  
[Jobs · Selbstsignierung](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/docs/experiment-logs/20261220-06/jobs.csv) · [Jobs · Migration](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/docs/experiment-logs/20261220-07/A/jobs.csv) · [Jobs · CA-Aufbau](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/docs/experiment-logs/20261220-07/B/jobs.csv) · [Selbstsignierung](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/docs/experiment-logs/20261220-06/README.md) · [CA-Nachweise](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/docs/experiment-logs/20261220-07/README.md) · [Aufgabenprüfung](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/guest/Cluster.ps1#L216-L333)

<a id="k45"></a>

## 45 · Die Erneuerung unter derselben CA nachweisen

**Geprüftes Ergebnis.** Die CA stellte für denselben Cluster zwei Zertifikate mit verschiedenen Seriennummern, Fingerabdrücken und öffentlichen RSA-Schlüsseln aus. Beide Signaturen wurden gegen denselben Aussteller geprüft. Der Projektbericht dokumentiert diesen Vergleich. Die Zertifikatsdateien selbst bleiben geschützt.

### Vor dem Umschalten am Standort

Prüfen Sie zunächst beide gültigen Zertifikate nach [Kapitel 19](#k19) und [Kapitel 50](#k50). Verwenden Sie die Fingerabdrücke `$Old` und `$New` aus [Kapitel 32](#k32). Das Beispiel prüft mit Windows PowerShell 5.1 auf jedem Server den **unmittelbaren Aussteller** anhand des von der PKI bestätigten SHA-256-Werts. Es gilt für die Erneuerung bei identischem Ausstellerzertifikat und online erreichbarer Sperrinformation.

```powershell
$ErrorActionPreference = 'Stop'
$Pin = (Read-Host 'SHA-256 des Ausstellerzertifikats').Trim()
if ($Pin -notmatch '^[A-F0-9]{64}$' -or $Old -eq $New) { throw 'Auftrag' }
$Pair = foreach ($Id in $Old,$New) {
    if ($Id -notmatch '^[A-F0-9]{40}$') { throw 'Fingerabdruck' }
    $C = Get-Item -LiteralPath "Cert:\LocalMachine\My\$Id"
    $Chain = [Security.Cryptography.X509Certificates.X509Chain]::new($true)
    $Hash = [Security.Cryptography.SHA256]::Create()
    try {
        $Chain.ChainPolicy.RevocationMode = 'Online'
        $Chain.ChainPolicy.RevocationFlag = 'ExcludeRoot'
        if (!$C.HasPrivateKey -or !$Chain.Build($C) -or
            $Chain.ChainElements.Count -lt 2) { throw 'Kette oder Schlüssel' }
        $Ca = $Chain.ChainElements[1].Certificate
        $Hex = [BitConverter]::ToString($Hash.ComputeHash($Ca.RawData))
        if ($Hex.Replace('-','') -ne $Pin) { throw 'Anderer Aussteller' }
        [pscustomobject]@{
            Serial = $C.SerialNumber
            Key = [Convert]::ToBase64String($C.GetPublicKey())
        }
    } finally { $Hash.Dispose(); $Chain.Dispose(); $C.Dispose() }
}
if ($Pair.Count -ne 2 -or $Pair[0].Serial -eq $Pair[1].Serial -or
    $Pair[0].Key -ceq $Pair[1].Key) { throw 'Neue Generation prüfen' }
'Aussteller bestätigt, neue Seriennummer und neuer Schlüssel'
```

**Abnahme.** Nach der Umstellung bestätigten Head und Rechenknoten die neue Bindung. Der Head prüfte alle sieben Datenbanken. Vor und nach der Erneuerung liefen jeweils sieben Jobs mit 45 Aufgaben erfolgreich auf beiden Knoten. Bei einem Wechsel des Ausstellers gilt ein gesondert freizugebender Vertrauensplan.

**Quellen**  
[CA-Nachweise](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/docs/experiment-logs/20261220-07/README.md) · [CA-Direktaufbau](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/docs/experiment-logs/20261220-07/B/events.csv) · [Jobs · CA-Aufbau](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/docs/experiment-logs/20261220-07/B/jobs.csv) · [Kettenprüfung](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/guest/Trust.ps1) · [Ablaufsteuerung](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/Workflow.ps1#L218-L410) · [Sperrstatus](https://learn.microsoft.com/en-us/dotnet/api/system.security.cryptography.x509certificates.x509chainpolicy.revocationmode)

<a id="k46"></a>

## 46 · Welche Befehle und Ergebnisse geprüft wurden

**Prüfgrundlage.** Das Handbuch trennt die veröffentlichten Windows-Ergebnisse von den Offline-Tests der lokalen Beispiele. Übernehmen Sie für den eigenen Einsatz das genehmigte Inventar und das Zertifikatsprofil Ihrer Organisation.

| Prüfweg | Ergebnis und Grenze |
|---|---|
| Originaldaten | Die Prüfdateien wurden mit dem in [Kapitel 47](#k47) genannten Git-Stand abgeglichen. Die drei Jobdateien liefern die Summen. Ereignisse, Clusterzustände und Systemprotokolle belegen Setup, Neustarts und Wiederaufnahme der Arbeit. |
| Repository | Die Tests unter PowerShell 7.4.19 auf Linux ergaben 25 PASS-Meldungen. Der separate Vollmediumtest, Windows-`crypt32` und der Windows-PowerShell-PFX-Test liefen dabei nicht. |
| SQL und Setup | Das DBA-Skript vom 8364-Medium wurde mit simulierter SQL-Schnittstelle geprüft. Mit Berichtsgruppe entstanden 17 Aufrufe, ohne sie 16. Die sieben Verbindungszeichenfolgen und die Prüfungen vor und nach Setup wurden offline abgeglichen. |
| Zertifikate | Mit PowerShell und .NET wurden selbstsignierte sowie testweise ausgestellte Blätter für 1+2 und 1+8 erzeugt und als PFX wieder eingelesen. Fremder Schlüssel, fehlender CDP, zusätzlicher Name und fehlende Basic Constraints führten zum Stopp. |
| Cluster und Betrieb | Alle 53 PowerShell-Blöcke bestanden die Syntaxprüfung. Tests mit simulierten Systembefehlen prüften Rollen, Knotenaufnahme, Prüfstufe, Jobs, den Wechsel einschließlich der Ausstellerkontrolle und die Rückkehr zur vorherigen Bindung. |

### Was nur auf der Zielplattform geprüft werden kann

Die lokalen Tests führten keine neue Windows-Installation aus. Sie ersetzten weder den Zugriff auf SQL Server noch die Anmeldung an AD CS. Insbesondere die Firewallregeln, `certreq`, die tatsächlichen Maschinencontainer und ACLs, die Sperrlistenverteilung, die Neustarts sowie die Unternehmensrichtlinien sind mit den Standortwerten zu prüfen. Der Laborbeleg für die entsprechenden Schritte betrifft die verlinkte Implementierung.

**Prüfregel.** Ein erfolgreiches Skriptende reicht für die Abnahme nicht. Für jede Generation die unabhängige Messung von Rollen, Bindungen und Auftragsausführung ablegen. Ein erfolgreiches Testergebnis aus simulierten Schnittstellen zählt niemals als ausgeführter Nutzerjob.

**Quellen**  
[Projektarchiv](https://github.com/slawak/hpc-azure/tree/c7855baff1f7520eedcc756150d1f3a45716c516) · [Testprogramm](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/tests/Run.ps1) · [Medientest](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/tests/Media.Tests.ps1) · [SQL-Test](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/tests/Database.Tests.ps1#L133-L198) · [Knotentest](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/tests/Cluster.Tests.ps1#L221-L292) · [Registry-Test](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/tests/Validation.Tests.ps1#L23-L45) · [Wiederanlauf](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/tests/Workflow.Tests.ps1#L151-L198)

<a id="k47"></a>

## 47 · Wo die technischen Nachweise liegen

**Quellenstand.** Die Projektlinks zeigen auf den Git-Stand `c7855baff1f7520eedcc756150d1f3a45716c516`. Die folgenden Belege sind nach Betriebsaufgabe geordnet. Die Tabelle in [Kapitel 44](#k44) erfasst alle drei Jobdateien. Die [Protokollprüfung](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/docs/experiment-logs/20261220-07/verify.py) prüft die beiden Installationen mit CA-Einsatz.

| Fragestellung | Direktverweise |
|---|---|
| Welche Installationswege sind belegt? | [CA-Direktaufbau](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/docs/experiment-logs/20261220-07/B/events.csv), [Migration](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/docs/experiment-logs/20261220-07/A/events.csv) und [Selbstsignierung](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/docs/experiment-logs/20261220-06/README.md). Für die Erneuerung bei gleichbleibendem Aussteller siehe [Zertifikatsvergleich](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/docs/experiment-logs/20261220-07/README.md#L165-L167). |
| Was wurde ausgeführt? | [Jobs · CA-Aufbau](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/docs/experiment-logs/20261220-07/B/jobs.csv), [Jobs · Migration](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/docs/experiment-logs/20261220-07/A/jobs.csv), [Jobs · Selbstsignierung](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/docs/experiment-logs/20261220-06/jobs.csv). Die [Aufgabenprüfung](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/guest/Cluster.ps1#L216-L333) vergleicht Konto, Rechner und Rechenergebnis mit den Sollwerten. |
| Wie wird installiert? | [Verzeichnis](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/guest/Forest.ps1#L123-L251), [Beitritt](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/guest/Member.ps1), [Installation](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/guest/Setup.ps1), [Cluster](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/guest/Cluster.ps1#L3-L215), [Systemtest](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/guest/Main.ps1#L125-L245) und [Medienanalyse](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/research/medium.md). |
| Wer nutzt die Datenbanken? | [SQL-Prüfungen](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/guest/Database.ps1), [Sitzungsprüfung](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/guest/Database.ps1#L211-L239), [SQL · Migration](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/docs/experiment-logs/20261220-07/A/sql-sessions.json) und [SQL · CA-Aufbau](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/docs/experiment-logs/20261220-07/B/sql-sessions.json). Die beiden Stichproben enthalten aggregierte Werte. |
| Wie entstehen Schlüssel und Vertrauen? | [Erzeugung](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/Certificates.ps1), [Bindungen](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/guest/Certificates.ps1), [AD CS](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/guest/Authority.ps1), [Antragsregeln](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/guest/RequestPolicy.ps1), [Ausstellung](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/guest/Issuance.ps1#L51-L264), [Kettenprüfung](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/guest/Trust.ps1) und [PKI-Ablauf](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/Pki.ps1). |
| Wie wird gewechselt? | [Ablaufsteuerung](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/Workflow.ps1#L218-L410), [Folgewechsel](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/Workflow.ps1#L412-L463) und [Startbedingungen](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/agent/access/LocalHpc.Verification.ps1#L152-L190) für die Auswahl des Verfahrens. Weitere Belege liefern die [Wartungszeiten](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/docs/experiment-logs/20261220-06/console.txt) und das [Betriebsprotokoll](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/docs/experiment-logs/20261220-07/console.txt). |

### Herstellerunterlagen für die Umsetzung

**Plattform und Netz.** [Systemanforderungen](https://learn.microsoft.com/en-us/powershell/high-performance-computing/system-requirements-for-hpc-pack?view=hpc19-ps), [Vollmedium](https://www.microsoft.com/en-us/download/details.aspx?id=108895), [AD-Vorbereitung](https://learn.microsoft.com/en-us/powershell/high-performance-computing/step-1-prepare-for-your-deployment?view=hpc19-ps), [HPC-Rollen und Ports](https://learn.microsoft.com/en-us/powershell/high-performance-computing/hpcpack-burst-to-azure-iaas-nodes?view=hpc19-ps#configure-network-security-group-for-azure-virtual-network), [HPC-Ports](https://learn.microsoft.com/en-us/powershell/high-performance-computing/appendix-1-hpc-cluster-networking?view=hpc19-ps), [HPC-Firewall](https://learn.microsoft.com/en-us/powershell/high-performance-computing/understanding-firewall-configuration-for-hpc-networks?view=hpc19-ps) und [AD-Ports](https://learn.microsoft.com/en-us/troubleshoot/windows-server/active-directory/config-firewall-for-ad-domains-and-trusts). Die Betriebssystemfreigabe gilt für den angegebenen Build. Den Einsatzzeitraum an [Supportende](https://learn.microsoft.com/en-us/powershell/high-performance-computing/hpc-pack-2019-retirement-migration-guide?view=hpc19-ps) ausrichten.

**Datenbank und Betrieb.** [Externer SQL Server](https://learn.microsoft.com/en-us/powershell/high-performance-computing/step-1-prepare-the-remote-database-servers?view=hpc19-ps), [DB-Planung](https://learn.microsoft.com/en-us/powershell/high-performance-computing/database-capacity-planning-and-tuning-for-microsoft-hpc-pack?view=hpc19-ps), [SQL-TLS](https://learn.microsoft.com/en-us/sql/database-engine/configure-windows/configure-sql-server-encryption?view=sql-server-ver16), [DB-Wiederanlauf](https://learn.microsoft.com/en-us/powershell/high-performance-computing/migrate-database-server-step-by-step-guide?view=hpc19-ps), [Verbindungen](https://learn.microsoft.com/en-us/sql/relational-databases/system-dynamic-management-views/sys-dm-exec-connections-transact-sql?view=sql-server-ver16) und [Sitzungen](https://learn.microsoft.com/en-us/sql/relational-databases/system-dynamic-management-views/sys-dm-exec-sessions-transact-sql?view=sql-server-ver16). Das Datenbankschema wird mit den Dateien des geprüften Vollmediums angelegt. Versionsunterschiede vor dem Ausführen klären.

**Zertifikate und Wartung.** [HPC-Zertifikate](https://learn.microsoft.com/en-us/powershell/high-performance-computing/manage-hpc-pack-certificates?view=hpc19-ps), [Versionshinweise](https://github.com/Azure/hpcpack/blob/25374c26eadcbc6a206c5db89bee4aa3271a596b/CHANGELOG.md#L15-L33), [Wechselskript](https://github.com/Azure/hpcpack-template/blob/dea762e0b8150a2fcf9788a8226a48e74f9cd366/Scripts/Update-HpcNodeCertificate.ps1#L317-L360), [Certreq](https://learn.microsoft.com/en-us/windows-server/administration/windows-commands/certreq_1), [Certutil](https://learn.microsoft.com/en-us/windows-server/administration/windows-commands/certutil), [CA-Richtlinie](https://learn.microsoft.com/en-us/windows/win32/api/certadm/nf-certadm-icertadmin-resubmitrequest) und [RFC 5280 Abs. 4.2.1.9](https://www.rfc-editor.org/rfc/rfc5280.html#section-4.2.1.9). Allgemeine Anleitungen immer mit dem Verhalten der eingesetzten Buildnummer und dem genehmigten Zertifikatsprofil abgleichen.

> **Leseschlüssel.** Der Quellcode beschreibt das Verfahren. Die Jobdateien zeigen die Ergebnisse. Die Ereignisprotokolle ordnen ihnen Zertifikate, Dienste und Neustarts zu. [Kapitel 41](#k41) führt die Kriterien der Standortabnahme auf.

**Quellen**  
[Projektarchiv](https://github.com/slawak/hpc-azure/tree/c7855baff1f7520eedcc756150d1f3a45716c516) · [CA-Nachweise](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/docs/experiment-logs/20261220-07/README.md) · [Supportende](https://learn.microsoft.com/en-us/powershell/high-performance-computing/hpc-pack-2019-retirement-migration-guide?view=hpc19-ps) · [Systemanforderungen](https://learn.microsoft.com/en-us/powershell/high-performance-computing/system-requirements-for-hpc-pack?view=hpc19-ps) · [Vollmedium](https://www.microsoft.com/en-us/download/details.aspx?id=108895)

<a id="k48"></a>

## 48 · Die Zertifikatsprüfung auf Stufe 2 setzen

**Einmal direkt nach jedem erfolgreichen Setup.** Das Installationskonto `HPCLAB\hpcsetup` setzt die Prüfstufe lokal auf HN01 und jedem CN. In derselben erhöhten x64-Sitzung vor einem angeforderten Neustart ausführen. `$p` ist der gerade beendete Setup-Prozess, `$Thumb` der für diesen Server freigegebene Fingerabdruck. Bei Bedarf legt der Block die fehlende 32-Bit-Ansicht an. Er setzt keinen Fingerabdruck.

```powershell
$ErrorActionPreference = 'Stop'
if (![Environment]::Is64BitProcess -or $p.ExitCode -notin 0,3010) { throw 'Setup' }
if ($env:COMPUTERNAME -notin 'HN01','CN01','CN02') { throw 'Rechner' }
$path = 'SOFTWARE\Microsoft\HPC'
$r = Get-ItemProperty "HKLM:\$path"
$role = if ($env:COMPUTERNAME -eq 'HN01') { 'HN' } else { 'CN' }
if ($r.InstalledRole -notcontains $role -or $Thumb -notmatch '\A[A-F0-9]{40}\z' -or
    $r.SSLThumbprint -ne $Thumb) { throw 'Installation oder Fingerabdruck' }
$n = 'CertificateValidationType'
foreach ($scope in 'Machine','User','Process') {
    if ($null -ne [Environment]::GetEnvironmentVariable("CCP_CONFIG_$n",$scope)) {
        throw "Übersteuerung in $scope"
    }
}
foreach ($view in 'Registry64','Registry32') {
    $base = [Microsoft.Win32.RegistryKey]::OpenBaseKey('LocalMachine',$view)
    try {
        $k = if ($view -eq 'Registry64') { $base.OpenSubKey($path,$true) }
             else { $base.CreateSubKey($path) }
        if (!$k) { throw "HPC fehlt in $view" }
        try {
            $k.SetValue($n,2,[Microsoft.Win32.RegistryValueKind]::DWord)
            if ($k.GetValue($n) -ne 2 -or $k.GetValueKind($n) -ne 'DWord') {
                throw "Prüfstufe in $view"
            }
        } finally { $k.Dispose() }
    } finally { $base.Dispose() }
}
```

**Warum 2?** In Build 8364 steht `CheckCACN` für die Prüfung von Zertifizierungsstelle und Namen. Bei 1 entfällt die Namensprüfung, bei 0 beides. Den Endwert nicht aus MSI-Vorgaben ableiten. Bei Abweichungen die Ursache klären und den Server gesperrt lassen.

Nach Rücklesen beider Werte das Ergebnis dokumentieren. Bei `3010` neu starten. Vor Freigabe und später im Betrieb nur die Lesekontrolle ausführen. Einen falschen Namen und fehlendes Vertrauen separat in einer isolierten Umgebung testen.

**Quellen**  
[Systemtest](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/guest/Main.ps1#L125-L245) · [Prüfstufe](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/research/validation.md) · [Bindungen](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/guest/Certificates.ps1) · [Registry-Test](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/tests/Validation.Tests.ps1#L23-L45) · [CA-Direktaufbau](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/docs/experiment-logs/20261220-07/B/events.csv)

<a id="k49"></a>

## 49 · Den Windows-Maschinenschlüssel erzeugen

**Hilfsfunktion für [Kapitel 20](#k20).** In der erhöhten Windows PowerShell 5.1 x64 vor dem Aufruf definieren. Sie setzt für das Einzel-Head-Modell die Dienste unter LocalSystem voraus. Prüfen Sie die Anmeldekonten mit `Get-CimInstance Win32_Service` und dem Feld `StartName`. Bei abweichenden Dienstkonten die Rechte vor dem ersten Start im Pilot qualifizieren.

```powershell
function Add-HpcMachineKey($Source) {
    $ErrorActionPreference = 'Stop'
    $Provider = 'Microsoft Enhanced RSA and AES Cryptographic Provider'
    $Name = "HPC8364-$([guid]::NewGuid())"
    $Params = [Security.Cryptography.CspParameters]::new(24,$Provider,$Name)
    $Params.KeyNumber = 1
    $Params.Flags = 'UseMachineKeyStore,UseNonExportableKey,NoPrompt'
    $Bridge = [Security.Cryptography.X509Certificates.RSACertificateExtensions]
    $From = $Bridge::GetRSAPrivateKey($Source)
    $Rsa = [Security.Cryptography.RSACryptoServiceProvider]::new($Params)
    $Public = [Security.Cryptography.X509Certificates.X509Certificate2]::new(
        $Source.RawData)
    $Store = [Security.Cryptography.X509Certificates.X509Store]::new(
        'My','LocalMachine')
    try {
        $Rsa.PersistKeyInCsp = $false
        $Private = $From.ExportParameters($true)
        try { $Rsa.ImportParameters($Private) }
        finally {
            foreach ($Field in 'D','P','Q','DP','DQ','InverseQ') {
                [Array]::Clear($Private.$Field,0,$Private.$Field.Length)
            }
        }
        $Base = "$env:ProgramData\Microsoft\Crypto\RSA\MachineKeys"
        $Path = Join-Path $Base $Rsa.CspKeyContainerInfo.UniqueKeyContainerName
        $Acl = Get-Acl -LiteralPath $Path
        $Acl.SetSecurityDescriptorSddlForm('D:P(A;;FA;;;SY)(A;;FA;;;BA)','Access')
        Set-Acl -LiteralPath $Path -AclObject $Acl
        $Public.PrivateKey = $Rsa
        $Store.Open('ReadWrite')
        $Store.Add($Public)
        $Rsa.PersistKeyInCsp = $true
    } finally {
        $Store.Dispose(); $Public.Dispose(); $Rsa.Dispose(); $From.Dispose()
    }
}
```

Der Container erhält den Typ 24 und die Schlüsselspezifikation `AT_KEYEXCHANGE`. Nur SYSTEM und die lokale Administratorgruppe erhalten Vollzugriff. Die Funktion weicht bei der Benennung vom Labor ab. Dessen Aufräumroutine nur mit den zugehörigen Laborobjekten verwenden.

**Quellen**  
[Bindungen](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/guest/Certificates.ps1) · [Erzeugung](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/Certificates.ps1) · [Systemtest](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/guest/Main.ps1#L125-L245)

<a id="k50"></a>

## 50 · Schlüssel und Zugriffsrechte nachlesen

**Nach [Kapitel 20](#k20) und nach jedem Wechsel.** Als lokaler Administrator mit Windows PowerShell 5.1 x64 den freigegebenen Fingerabdruck der betreffenden Generation einsetzen. Die Prüfung erwartet den in [Kapitel 49](#k49) angelegten Container. Eine neue Sitzung verwenden, damit der persistente Schlüssel unabhängig vom Importprozess geöffnet wird.

```powershell
$ErrorActionPreference = 'Stop'
$Thumb = (Read-Host 'Freigegebener Fingerabdruck').Trim()
if ($Thumb -notmatch '^[A-F0-9]{40}$') { throw 'Fingerabdruck' }
$Cert = Get-Item -LiteralPath "Cert:\LocalMachine\My\$Thumb"
if (!$Cert.HasPrivateKey -or $Cert.NotBefore -gt (Get-Date) -or
    $Cert.NotAfter -le (Get-Date)) { throw 'Zertifikat' }
$PrivateKey = $Cert.PrivateKey
if ($PrivateKey -isnot [Security.Cryptography.RSACryptoServiceProvider]) {
    throw 'Unerwarteter Anbieter'
}
$Info = $PrivateKey.CspKeyContainerInfo
if (!$Info.MachineKeyStore -or $Info.Exportable -or $Info.ProviderType -ne 24 -or
    [int]$Info.KeyNumber -ne 1 -or $Info.KeyContainerName -notlike 'HPC8364-*') {
    throw 'Maschinenschlüssel'
}
$Base = "$env:ProgramData\Microsoft\Crypto\RSA\MachineKeys"
$Path = Join-Path $Base $Info.UniqueKeyContainerName
$Acl = Get-Acl -LiteralPath $Path
$Rules = $Acl.GetAccessRules($true,$true,[Security.Principal.SecurityIdentifier])
$Ids = @($Rules | ForEach-Object { $_.IdentityReference.Value })
if (!$Acl.AreAccessRulesProtected -or $Ids.Count -ne 2 -or
    $Ids -notcontains 'S-1-5-18' -or $Ids -notcontains 'S-1-5-32-544') {
    throw 'Zugriffsberechtigte prüfen'
}
foreach ($Rule in $Rules) {
    if ($Rule.AccessControlType -ne 'Allow' -or
        $Rule.FileSystemRights -ne 'FullControl') { throw 'Zugriffsrechte' }
}
$Cert | Select-Object Subject,Thumbprint,NotAfter,HasPrivateKey
$PrivateKey.Dispose()
$Cert.Dispose()
```

**Erwartung.** Der richtige Fingerabdruck, ein künftiges Ablaufdatum und `HasPrivateKey=True` erscheinen ohne Fehler. Dokumentieren Sie je Rechner die geprüfte Seriennummer, den Containerbezug und das Ergebnis der Kettenprüfung. Erst die nachfolgenden Prüfungen der Bindung, der Dienste und der Jobs belegen die Verwendung. Für Erstinstallationen mit [Kapitel 22](#k22) fortfahren, für die Wartung mit [Kapitel 33](#k33).

**Quellen**  
[Bindungen](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/guest/Certificates.ps1) · [Kettenprüfung](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/guest/Trust.ps1) · [Systemtest](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/guest/Main.ps1#L125-L245)

<a id="k51"></a>

## 51 · Den Domänenbeitritt auf eine OU begrenzen

**Zu [Kapitel 07](#k07).** Ein AD-Administrator verwaltet die einmalige Delegation auf der Pilot-OU. Vorher deren Zugriffsliste sichern, Inhaber und Gruppenmitgliedschaften kontrollieren und parallele Änderungen ausschließen. Diese Funktion setzt eine frische OU ohne vorhandene Einzelrechte des Beitrittskontos voraus. Die SID kommt direkt vom ausgewählten Domänencontroller.

```powershell
function Set-HpcJoinRight {
    param([Parameter(Mandatory)][ValidateSet('Grant','Revoke')]$Action)
    $ErrorActionPreference = 'Stop'
    $Dc = 'DC01.hpc.test'
    $Dn = 'OU=HPC,DC=hpc,DC=test'
    $User = Get-ADUser -Identity hpcjoin -Server $Dc
    $Sid = $User.SID
    $Grant = $Action -eq 'Grant'
    if ($Grant -ne $User.Enabled) { throw 'Kontostatus prüfen' }
    $Class = [guid]'bf967a86-0de6-11d0-a285-00aa003049e2'
    $Rule = [DirectoryServices.ActiveDirectoryAccessRule]::new(
        $Sid,'CreateChild','Allow',$Class,'None')
    $Ou = [DirectoryServices.DirectoryEntry]::new("LDAP://$Dc/$Dn")
    try {
        $Ou.PSBase.Options.SecurityMasks = 'Dacl'
        foreach ($Pass in 'Vor','Nach') {
            $Ou.PSBase.RefreshCache()
            $Acl = $Ou.PSBase.ObjectSecurity
            $All = $Acl.GetAccessRules($true,$true,[Security.Principal.SecurityIdentifier])
            $Rows = @($All | Where-Object { $_.IdentityReference.Value -eq $Sid.Value })
            $One = ($Pass -eq 'Nach') -eq $Grant
            if ($Rows.Count -ne [int]$One) { throw "Unerwartete ACL $Pass" }
            if ($One -and ($Rows[0].IsInherited -or $Rows[0].ObjectType -ne $Class -or
                $Rows[0].ActiveDirectoryRights -ne 'CreateChild' -or
                $Rows[0].AccessControlType -ne 'Allow' -or
                $Rows[0].InheritanceType -ne 'None')) { throw 'Fremde Delegation' }
            if ($Pass -eq 'Nach') { break }
            if ($Grant) { $Acl.AddAccessRule($Rule) }
            else { $Acl.RemoveAccessRuleSpecific($Rule) }
            $Ou.PSBase.ObjectSecurity = $Acl
            $Ou.PSBase.CommitChanges()
        }
    } finally { $Ou.PSBase.Dispose() }
}
```

Vor dem ersten Beitritt `Set-HpcJoinRight Grant` aufrufen. Nach allen Beitritten `Disable-ADAccount hpcjoin -Server DC01.hpc.test` und dann `Set-HpcJoinRight Revoke` ausführen. Replikation abwarten und effektive Rechte auch über Gruppen und die Eigentümerschaft der Computerobjekte prüfen.

**Quellen**  
[Verzeichnis](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/guest/Forest.ps1#L123-L251) · [Beitritt](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/guest/Member.ps1) · [Join-Rechte](https://learn.microsoft.com/en-us/windows-server/identity/ad-ds/manage/active-directory-domain-join-permissions) · [AD-Konto](https://learn.microsoft.com/en-us/powershell/module/activedirectory/new-aduser?view=windowsserver2025-ps)

<a id="k52"></a>

## 52 · Gespeicherte Datenbankziele prüfen

**Auf HN01 nach [Kapitel 12](#k12) und nach jedem Wechsel.** Im erhöhten, berechtigten Prüfkontext lesen. Das Beispiel prüft die Windows-Verbindungen aus [Kapitel 23](#k23). Ein Katalog steht in der Registrierung, sechs in der Tabelle `dbo.DataTable`. Logins oder ungeprüfte Verbindungszeichenfolgen dürfen nicht ausgegeben werden.

```powershell
$ErrorActionPreference = 'Stop'
if ($env:COMPUTERNAME -ne 'HN01') { throw 'Nur auf HN01' }
function Assert-HpcTarget([string]$Text,[string]$Name) {
    try { $Cfg = [System.Data.SqlClient.SqlConnectionStringBuilder]::new($Text) }
    catch { throw "Verbindung unlesbar für $Name" }
    if ($Cfg.get_DataSource() -ne 'tcp:sql01.hpc.test,1433' -or
        $Cfg.get_InitialCatalog() -ne $Name -or !$Cfg.get_IntegratedSecurity() -or
        !$Cfg.get_Encrypt() -or $Cfg.get_TrustServerCertificate() -or
        $Cfg.get_UserID() -or $Cfg.get_Password() -or $Cfg.get_AttachDBFilename() -or
        $Cfg.get_FailoverPartner()) { throw "Ziel oder Sicherheit für $Name" }
}
$Reg = 'HKLM:\SOFTWARE\Microsoft\HPC\Security'
$Value = Get-ItemPropertyValue $Reg -Name HAStorageDbConnectionString
Assert-HpcTarget $Value HPCHAStorage
$Conn = [System.Data.SqlClient.SqlConnection]::new(
    'Server=tcp:sql01.hpc.test,1433;Database=HPCHAStorage;Integrated Security=SSPI;' +
    'Encrypt=True;TrustServerCertificate=False')
try {
    $Conn.Open()
    foreach ($Key in 'Management','Scheduler','Reporting','Diagnostics',
                     'Monitoring','HAWitness') {
        $Cmd = $Conn.CreateCommand()
        $Cmd.CommandText = @"
SELECT CASE WHEN COUNT(*)=1 THEN MAX(CONVERT(nvarchar(max),dvalue)) END
FROM dbo.DataTable WHERE dpath=N'HKEY_LOCAL_MACHINE\Software\Microsoft\HPC\Security'
AND dkey=N'$($Key)DbConnectionString'
"@
        $Stored = $Cmd.ExecuteScalar()
        $Cmd.Dispose()
        Assert-HpcTarget $Stored "HPC$Key"
    }
    'Sieben Ziele geprüft'
} finally { $Conn.Dispose() }
```

Bei Abweichung die tatsächliche Instanz, den Katalognamen, zusätzliche Optionen und die gespeicherte Schreibweise mit dem DBA klären. Keine direkte Tabellenänderung vornehmen. Erst der Abgleich der laufenden Verbindungen nach [Kapitel 29](#k29) zeigt, welcher Prozess die Datenbanken erreicht.

**Quellen**  
[SQL-Prüfungen](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/guest/Database.ps1) · [Medienanalyse](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/research/medium.md) · [SQL-TLS](https://learn.microsoft.com/en-us/sql/database-engine/configure-windows/configure-sql-server-encryption?view=sql-server-ver16) · [DB-Wiederanlauf](https://learn.microsoft.com/en-us/powershell/high-performance-computing/migrate-database-server-step-by-step-guide?view=hpc19-ps) · [SQL · Migration](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/docs/experiment-logs/20261220-07/A/sql-sessions.json) · [SQL · CA-Aufbau](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/docs/experiment-logs/20261220-07/B/sql-sessions.json)

<a id="k53"></a>

## 53 · Domäne, Namensauflösung und SQL Server

**Vor dem Domänenbeitritt.** Ordnen Sie den Namen für die Netzregeln die freigegebenen Adressen zu. Die Pfeile bezeichnen den Initiator und das Ziel. Die Ports sind Zielports. Prüfen Sie Ausgangsfilter, Netzgrenzen und die eingehende Hostregel. Eine zustandsbehaftete Firewall lässt zugehörige Antworten zurück. Sie benötigt dafür keine pauschale Freigabe in Gegenrichtung.

### Basis für Windows Server 2025

| Quelle → Ziel | Protokoll und Zielport | Zweck und Geltung |
|---|---|---|
| Mitglieder → AD-DNS | TCP und UDP 53 | Namen und SRV-Einträge auflösen. Auch den alternativen Resolver eintragen. |
| Mitglieder → DCs | TCP und UDP 88, 389 | Kerberos, LDAP und Suche nach Domänencontrollern. Den Standort und Ausweich-DCs berücksichtigen. |
| Mitglieder → Zeitquelle | UDP 123 | Domänenzeit synchronisieren. Die gültige Zeitquelle mit `w32tm /query /source` prüfen. |
| Mitglieder → DCs | TCP 445, 135 und dynamisches RPC über TCP 49152–65535 | SMB für SYSVOL und Richtlinien. Port 135 vermittelt den RPC-Endpunkt für Beitritt und sicheren Kanal. Bei festgelegten RPC-Ports gilt die bestätigte Serverkonfiguration. |
| Mitglieder → DCs oder globaler Katalog | TCP und UDP 464, TCP 3268 nach Bedarf | Kennwortwechsel bzw. globale Suche. Für tatsächlich genutztes LDAP über TLS TCP 636 bzw. 3269 zum globalen Katalog. |
| AD-Verwaltung → DCs | TCP 9389 | Active Directory Web Services für das AD-Modul in [Kapitel 07](#k07) und [Kapitel 51](#k51). Zusätzlich gilt das Domänenprofil. |
| HN01 → SQL01 | TCP 1433 | Ein fester Instanzport für alle sieben Kataloge. DBA-Zugriff über eine eigene Regel von der Verwaltungsstation. |

**Geltungsbereich.** Mitglieder sind HN01, alle CN und die übrigen Domänenrechner wie SQL01. DNS, Zeit und Verzeichnisdienste können auf unterschiedlichen Servern liegen. Das Labor erlaubt ICMP zu DC01 für die Erreichbarkeitsprüfung. Stimmen Sie ICMP-Typen und Pfad-MTU mit dem Netzbetrieb ab. Replikation zwischen DCs gehört in ein eigenes Regelwerk.

**SQL begrenzen.** Bei explizitem Instanzport bleibt SQL Browser auf UDP 1434 geschlossen. Einen abweichenden TCP-Port in allen Verbindungszeichenfolgen und Prüfungen ersetzen. Keinem CN Zugriff auf SQL01 geben. [Kapitel 57](#k57) prüft diese Grenze.

**Quellen**  
[AD-Ports](https://learn.microsoft.com/en-us/troubleshoot/windows-server/active-directory/config-firewall-for-ad-domains-and-trusts) · [SQL-Ports](https://learn.microsoft.com/en-us/sql/database-engine/configure-windows/configure-a-windows-firewall-for-database-engine-access?view=sql-server-ver16) · [Windows-Dienste](https://learn.microsoft.com/en-us/troubleshoot/windows-server/networking/service-overview-and-network-port-requirements) · [Netzfilter](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/infra/security.tf) · [Wirksame Netzfilter](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/agent/access/LocalHpc.Verification.ps1#L111-L150)

<a id="k54"></a>

## 54 · Datenverkehr zwischen Head und Rechenknoten

**Planung für Windows-Knoten.** Die Microsoft-Tabelle für hybride Cluster nennt Zielports für Compute-Knoten und ausgehende Verbindungen zum Head. Die folgenden Gruppen dienen der Inbetriebnahme im isolierten Pilotnetz. Die tatsächlich benötigten Ports für Build 8364 bestimmen Sie mit [Kapitel 56](#k56) und [Kapitel 57](#k57). Eine Liste von Listenern allein belegt keinen Verbindungsbedarf.

| Quelle → Ziel | Zielports | Aufgabe und Entscheidung |
|---|---|---|
| CN → HN01 | TCP 5970, 6729, 6730, 9892, 9893, 9894 und UDP 9894 | Scheduler, Verwaltung, Status und Überwachung. Beide Protokolle für 9894 getrennt bewerten. |
| HN01 → CN | TCP 1856, 6729, 6730 | Node Manager und Verwaltung. Registrierung, Status und Jobstart mit jedem CN prüfen. |
| CN → HN01 | TCP 443, 8677 | Weitere Ziele der Hybridliste. Nur bei belegtem Bedarf für Port 443 bzw. für MPI im lokalen Aufbau übernehmen. |
| HN01 oder Teilnehmer → CN | TCP 8677 | MPI-Dienst bei Bedarf. Für MPI zwischen CN zusätzlich die Datenverbindungen der konkreten Anwendung ermitteln. Die Funktionsjobs belegen diese nicht. |
| CN → HN01 und HN01 → CN | TCP 7997 zum Head, TCP 7998 zum CN | Nur bei HPC-Dateiübertragung. Eine SMB-Freigabe benötigt separat TCP 445 zum tatsächlichen Dateiserver. |
| Dienste → CN | TCP 9096, 9100–9611, 42323, 42324 | Weitere Listener der Windows-Compute-Liste, darunter SOA-Diagnose. Im Basisprofil geschlossen lassen. Nur belegte Dienste, Gegenstellen und Ports ergänzen. |

### Regeln beim Setup überprüfen

Das Setup richtet rollenbezogene Windows-Regeln ein. [Kapitel 24](#k24) setzt `-EnterpriseFirewall $true`. Prüfen Sie auch bei gemeinsamer Netzwerkkarte, ob die Gruppenrichtlinie lokale Regeln zulässt. Stellen Sie erforderliche Regeln zentral bereit, wenn deren lokale Übernahme gesperrt ist. Kein Netzadapter darf vom Schutz ausgenommen sein.

> **Build 8364.** Die interne SOA-Brokerverwaltung verwendet lokale Named Pipes. TCP 9093 bleibt geschlossen. Bei einem Listener auf diesem Port die Freigabe nach [Kapitel 28](#k28) stoppen und den Prozess identifizieren. Die Laborregeln erlaubten weitreichenden Verkehr zwischen den drei HPC-Adressen. Ein minimaler Portsatz wurde dort nicht erprobt.

**Quellen**  
[HPC-Rollen und Ports](https://learn.microsoft.com/en-us/powershell/high-performance-computing/hpcpack-burst-to-azure-iaas-nodes?view=hpc19-ps#configure-network-security-group-for-azure-virtual-network) · [HPC-Ports](https://learn.microsoft.com/en-us/powershell/high-performance-computing/appendix-1-hpc-cluster-networking?view=hpc19-ps) · [HPC-Firewall](https://learn.microsoft.com/en-us/powershell/high-performance-computing/understanding-firewall-configuration-for-hpc-networks?view=hpc19-ps) · [Vollmedium](https://www.microsoft.com/en-us/download/details.aspx?id=108895) · [Gastprüfung](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/guest/Main.ps1) · [Netzfilter](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/infra/security.tf)

<a id="k55"></a>

## 55 · Zertifikate, Benutzerzugriff und Verwaltung

**Zertifikate ausstellen und prüfen.** Die Ausstellungsstation beantragt das Zertifikat. Später prüfen auch die Dienste auf den Clusterrechnern dessen Vertrauenskette. Für diese beiden Vorgänge gelten unterschiedliche Freigaben.

| Quelle → Ziel | Zielports | Wann die Regel benötigt wird |
|---|---|---|
| Ausstellungsstation → ausstellende CA | TCP 135 und RPC über TCP 49152–65535 im Standard | Für `certreq -submit` und `-retrieve` aus [Kapitel 16](#k16) über RPC/DCOM. Den tatsächlichen RPC-Bereich verwenden. TCP 445 nur für benötigte SMB-Pfade. |
| Prüfende Systeme → PKI-Verteilpunkte | Je URI, meist TCP 80, ggf. TCP 443 oder LDAP über TCP 389 | HN01, alle CN und weitere Prüfer müssen die veröffentlichten Zwischenzertifikate (AIA), Sperrlisten (CDP) und ggf. OCSP erreichen. Ziel je Kettenglied prüfen. |
| Jobclient → HN01 | TCP 443 für die konfigurierte HTTPS-Schnittstelle | Nur für diesen Einreichungsweg. Servername, Zertifikatsvertrauen und Berechtigung mit einem echten Job vom Client prüfen. |
| Native Clients oder Verwaltungsstation → HN01 | Je Funktion TCP 5800, 5802, 5969, 5999 bzw. 5974 für Diagnosen | Scheduler- und Diagnoselistener abgleichen. Für Verwaltung auch 6729 und 6730 prüfen. Nur die vom eingesetzten Client benötigten Ziele zulassen. |
| Mitglieder → interne Paketquelle | TCP 443 oder 445 | Nur bei Bezug über HTTPS bzw. SMB zum genehmigten Server. Nach lokaler Bereitstellung temporäre Regeln entfernen. |

**Vertrauen während des Wechsels.** Die Verteilpunkte beider Generationen bis zum Ende der Rückwechselfrist erreichbar halten. Auch im Dienstkontext eine aktuelle, signierte Sperrliste nachweisen. Ein Treffer im Cache belegt keinen erneuten Abruf. Im Labor verteilte der Controller die Liste. Im beschriebenen Verfahren benötigt nur die Ausstellungsstation direkten CA-RPC-Zugriff.

**Weitere Ports.** Die ältere Microsoft-Tabelle nennt auch TCP 5801 für den Scheduler und 9794 für die Bereitstellung. Übernehmen Sie diese nur bei einem nachgewiesenen Bedarf des eingesetzten Builds.

**Zusatzrollen.** Für SOA und Broker kommen je nach Rolle TCP 9087, 9090–9092, 9094, 9095, 80 und 443 hinzu. Dafür ein eigenes Regelwerk anlegen. RDP (3389) und WinRM (5985/5986) sind keine HPC-Freigaben. Im Labor waren sie eingehend gesperrt. Einen erforderlichen Verwaltungszugang auf autorisierte Systeme und Konten beschränken.

**Quellen**  
[Windows-Dienste](https://learn.microsoft.com/en-us/troubleshoot/windows-server/networking/service-overview-and-network-port-requirements) · [Sperrlistenabruf](https://learn.microsoft.com/en-us/windows-server/identity/ad-cs/operate-certificate-revocation-crl-cdp) · [HPC-Rollen und Ports](https://learn.microsoft.com/en-us/powershell/high-performance-computing/hpcpack-burst-to-azure-iaas-nodes?view=hpc19-ps#configure-network-security-group-for-azure-virtual-network) · [HPC-Ports](https://learn.microsoft.com/en-us/powershell/high-performance-computing/appendix-1-hpc-cluster-networking?view=hpc19-ps) · [HTTPS-Zugang](https://learn.microsoft.com/en-us/powershell/high-performance-computing/hpcpack-cluster-submit-jobs-in-azure?view=hpc19-ps) · [Netzfilter](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/infra/security.tf)

<a id="k56"></a>

## 56 · Wirksame Regeln und Listener vergleichen

**Vor und nach Setup, nach Richtlinienänderungen und nach Neustarts.** Lokal mit erhöhten Rechten ausführen. Denselben Vergleich während eines Jobs wiederholen. Die Ausgabe nur im geschützten Betriebsprotokoll ablegen. Sie enthält die Netzstruktur.

```powershell
$ErrorActionPreference = 'Stop'
Get-NetConnectionProfile | Select-Object InterfaceAlias,NetworkCategory
Get-NetFirewallProfile -PolicyStore ActiveStore |
    Select-Object Name,Enabled,DefaultInboundAction,DefaultOutboundAction,
        AllowLocalFirewallRules,DisabledInterfaceAliases
Get-NetTCPConnection -State Listen |
    Sort-Object LocalPort | Select-Object LocalAddress,LocalPort,OwningProcess
Get-NetUDPEndpoint |
    Sort-Object LocalPort | Select-Object LocalAddress,LocalPort,OwningProcess
$Rules = Get-NetFirewallRule -PolicyStore ActiveStore -TracePolicyStore `
    -Enabled True
$Rules | ForEach-Object {
    $P = $_ | Get-NetFirewallPortFilter
    $A = $_ | Get-NetFirewallAddressFilter
    [pscustomobject]@{
        Name = $_.Name
        Origin = $_.PolicyStoreSource
        Profile = $_.Profile
        Direction = $_.Direction
        Action = $_.Action
        Protocol = $P.Protocol
        LocalPort = $P.LocalPort -join ','
        RemotePort = $P.RemotePort -join ','
        LocalIP = $A.LocalAddress -join ','
        Peer = $A.RemoteAddress -join ','
        Program = ($_ | Get-NetFirewallApplicationFilter).Program
        Service = ($_ | Get-NetFirewallServiceFilter).Service
    }
} | Format-List
```

### So werten Sie die Ausgabe aus

1. **Profil prüfen.** Auf dem Clusteradapter nach dem Beitritt `DomainAuthenticated` bestätigen. Prüfen Sie alle drei Firewallprofile nach [Kapitel 28](#k28). Eine lokal angelegte Regel kann durch die Gruppenrichtlinie wirkungslos sein.
2. **Dienst zuordnen.** Über `Get-Process -Id <PID>` und die Dienstverwaltung den Besitzer des Ports ermitteln. Lokale Adresse, Programm, Dienst und zulässige Gegenstellen vergleichen. Am Ziel zählt der lokale Port, an der Quelle der entfernte.
3. **Abweichungen klären.** Explizite Sperren haben Vorrang. Eine zusätzliche enge Erlaubnis beschränkt eine bereits vorhandene breite Erlaubnis nicht. Alle zutreffenden Regeln und die Netzfilter prüfen. Neue Verbindungen erst nach bestandenem Funktionstest freigeben.

**Quellen**  
[Aktive Regeln](https://learn.microsoft.com/en-us/powershell/module/netsecurity/get-netfirewallrule?view=windowsserver2025-ps) · [Portfilter](https://learn.microsoft.com/en-us/powershell/module/netsecurity/get-netfirewallportfilter?view=windowsserver2025-ps) · [Regelvorrang](https://learn.microsoft.com/en-us/windows/security/operating-system-security/network-security/windows-firewall/rules) · [Regel anlegen](https://learn.microsoft.com/en-us/powershell/module/netsecurity/new-netfirewallrule?view=windowsserver2025-ps) · [HPC-Firewall](https://learn.microsoft.com/en-us/powershell/high-performance-computing/understanding-firewall-configuration-for-hpc-networks?view=hpc19-ps)

<a id="k57"></a>

## 57 · Freigaben einrichten und abnehmen

**Beispiel für SQL01.** HN01 hat im Beispiel die feste Adresse `10.77.0.10`. Port und IP-Adressen mit dem DBA abgleichen. Bei zentraler Verwaltung dieselben Werte im zuständigen Gruppenrichtlinienobjekt hinterlegen. Die Vorschau ändert keine Regel.

```powershell
$ErrorActionPreference = 'Stop'
if ($env:COMPUTERNAME -ne 'SQL01') { throw 'Falscher Zielserver' }
$Rule = @{
    Name = 'HPC-HN01-SQL01-TCP1433'
    DisplayName = 'HPC HN01 zu SQL01'
    Profile = 'Domain'
    Direction = 'Inbound'
    Action = 'Allow'
    Protocol = 'TCP'
    LocalPort = 1433
    RemoteAddress = '10.77.0.10'
}
New-NetFirewallRule @Rule -WhatIf
```

Bei mehreren Schnittstellen `LocalAddress` auf die SQL-IP begrenzen. Die genehmigte Regel einmal über die zentrale Richtlinie oder lokal ohne `-WhatIf` anlegen. Breitere Altregeln zuvor mit dem DBA klären. Bei Rücknahme nur die eigene Regel am ursprünglichen Speicherort entfernen. Den bisherigen Zustand und die verbliebenen Zugriffe erneut prüfen.

### Funktionsprüfung von den jeweiligen Quellrechnern

```powershell
# Auf HN01 und danach auf jedem CN des Beispielclusters
$ErrorActionPreference = 'Stop'
$Pc = $env:COMPUTERNAME
if ($Pc -notmatch '^(HN01|CN0[1-8])$') { throw 'Unbekannter Rechner' }
$Sql = 'sql01.hpc.test'
$Ip = @(Resolve-DnsName $Sql -Type A -DnsOnly |
    Where-Object Type -eq 'A' | Select-Object -ExpandProperty IPAddress)
if ($Ip.Count -ne 1) { throw 'Eine freigegebene IPv4-Adresse erwartet' }
$Approved = (Read-Host 'Freigegebene IPv4 von SQL01 laut Inventar').Trim()
if ($Ip[0] -ne $Approved) { throw 'SQL-Adresse weicht vom Inventar ab' }
$Test = Test-NetConnection -ComputerName $Ip[0] -Port 1433
$Test | Select-Object SourceAddress,RemoteAddress,RemotePort,TcpTestSucceeded
if ($null -eq $Test.TcpTestSucceeded -or
    $Test.TcpTestSucceeded -ne ($Pc -eq 'HN01')) { throw 'SQL-Pfad prüfen' }
```

**Abnahmeprotokoll.** Überall dieselbe genehmigte Ziel-IP bestätigen. HN01 muss SQL erreichen und [Kapitel 12](#k12) bestehen. Bei jedem CN die Ablehnung im Firewallprotokoll zuordnen. Weitere Adressen und IPv6 separat prüfen. Für jeden HPC-Pfad reale Registrierung, Status und Jobs nach [Kapitel 30](#k30) und [Kapitel 31](#k31) prüfen. TCP-Tests erfassen weder UDP noch die Dienstanmeldung. Quelle, Ziel, Regel-ID, Uhrzeit und Ergebnis vor und nach dem Wechsel dokumentieren.

**Quellen**  
[Regelvorrang](https://learn.microsoft.com/en-us/windows/security/operating-system-security/network-security/windows-firewall/rules) · [Regel anlegen](https://learn.microsoft.com/en-us/powershell/module/netsecurity/new-netfirewallrule?view=windowsserver2025-ps) · [TCP testen](https://learn.microsoft.com/en-us/powershell/module/nettcpip/test-netconnection?view=windowsserver2025-ps) · [SQL-Ports](https://learn.microsoft.com/en-us/sql/database-engine/configure-windows/configure-a-windows-firewall-for-database-engine-access?view=sql-server-ver16) · [Gastprüfung](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/src/guest/Main.ps1) · [Wirksame Netzfilter](https://github.com/slawak/hpc-azure/blob/c7855baff1f7520eedcc756150d1f3a45716c516/agent/access/LocalHpc.Verification.ps1#L111-L150)
