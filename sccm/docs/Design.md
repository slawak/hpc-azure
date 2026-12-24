# Designhandbuch · HPC mit Microsoft Configuration Manager

Ein Head, zwei bis acht Compute-Knoten und eine dedizierte SQL-Instanz bilden die Zielumgebung. Die Lösung verteilt HPC Pack 2019 Update 3, Build **6.3.8364.0**, installiert die Betriebswerkzeuge und steuert den vollständigen Lebenszyklus einer gemeinsamen Zertifikatsgeneration. Die Installation und jeder Wechsel sind eigene, überprüfbare Änderungen mit einer Entscheidung vor dem nächsten Schritt.

## 1. Ziel und Grenzen

**Microsoft Configuration Manager (MCM)** ist das hier eingesetzte Produkt. Microsoft hat Microsoft Endpoint Configuration Manager mit [Version 2303 umbenannt](https://learn.microsoft.com/de-de/lifecycle/products/microsoft-configuration-manager). **SCCM** bezeichnet historisch System Center Configuration Manager. Der Pfad `sccm/` dient als vertrauter Einstieg. Die Modulbezeichnung `ConfigurationManager`, der Anbieter `CMSite`, die Cmdlets `*-CM*` und die Abkürzung ConfigMgr folgen den technischen Schnittstellen von Microsoft. Es gibt eine gemeinsame Implementierung für eine aktuelle MCM-Site. Alte SCCM-Versionen sind keine freigegebene Zielplattform.

Die Bausteine setzen Windows Server 2025 x64, eine funktionierende Domäne mit DNS, eine betreute MCM-Site, eigene Transportidentitäten, einen geschützten Dateiserver und vorbereitete SQL-Datenbanken voraus. Die Lösung stellt weder die Domäne noch SQL, CA oder MCM selbst bereit. AD CS ist optional. Ein vorhandener Unternehmensdienst kann Zertifikate auch außerhalb der Umgebung ausstellen. Die optionale Einrichtung einer neuen SMB-Freigabe ist getrennt von der Paketverteilung.

Die Skripte und Offline-Tests lassen sich aus einer eigenständigen Kopie von `sccm/` verwenden. Es gibt keinen Rückgriff auf Terraform, einen Cloud-Agenten, eine Metadatenschnittstelle oder andere Verzeichnisse im Repository. Die Beispiele enthalten absichtlich fiktive Adressen, Hashwerte und Gerätekennungen. Das Originalmedium und produktive Signaturen liefert der Betreiber.

### 1.1 Technische Freigabe

**Installation und Rotation sind im MCM-Labor belegt.** Ein Head und zwei Computes liefen unter zwei aufeinanderfolgenden CA-Zertifikaten mit separatem SQL Server. Alle 90 Aufgaben endeten mit Exitcode 0. Abschnitt 7 ordnet die Ergebnisse den Komponenten zu.

Das Labor verwendete ein gemeinsames Paket und erforderte Eingriffe. Die drei Clusterpakete und das eigenständige Clientpaket müssen ihre [Abnahme auf einer realen Site](Run10.md) mit einem unveränderten, signierten Release noch bestehen. Dies gilt insbesondere für den Rückwechsel, die Ausmusterung, die Unternehmens-PKI und die größere Topologie.

Es gibt einen Head und keine Hochverfügbarkeitsumschaltung. Die SQL-Katalognamen mit `HA` ändern daran nichts. Installation und Bindungswechsel verursachen Neustarts. Für die Rotation wird ein Wartungsfenster mit unterbrochener Jobannahme vorausgesetzt. Die Vorgaben für die DNS-Auflösung und für eine feste Standardinstanz vereinfachen die Überprüfung. Zusätzliche Rollen, parallele Heads, Domänen ohne Vertrauen und ein Austausch während laufender Jobs erfordern eine eigene Auslegung.

## 2. Topologie und Datenflüsse

![Rollen und logische Datenflüsse der MCM-Verteilung](Topologie.png)

Die Pfeile zeigen die logische Übergabe. Sie ersetzen keine Firewallmatrix. MP steht für Management Point und DP für Distribution Point. Die Rollen können auf unterschiedlichen Servern liegen. Die Abbildung fasst deren Funktion für die Verteilung zusammen. Auch OPS01 ist ein genehmigter MCM-Client. Die Verwaltungswerkzeuge werden dort unabhängig von den HPC-Knoten installiert.

| Verbindung | Zweck und technische Kontrolle |
|---|---|
| Herausgeber zur Site | Versionsgebundener UNC-Ordner. Site-Server und Betreiber lesen die freigegebenen Dateien. Nur der Herausgeber ändert die Quelle beim Bau eines neuen Stands. |
| Konsole zum Provider | Das ConfigurationManager-Modul veröffentlicht Pakete und Tasksequenzen. Über den SMS Provider liest der Controller parallel die tatsächlichen Mitglieder, Versionen und Rückmeldungen. |
| MCM zu Clients | Das operative Ziel ist genau ein Gerät je Bereitstellung. Alle Inhalte müssen vor Beginn lokal vorliegen. Die Clientsequenz enthält Revision und Phase. Für Aufträge des Clusters kommt die Operations-ID hinzu. |
| CL01 zum Head | Ein normales Benutzerkonto reicht Jobs ein. CL01 benötigt keine Verbindung zu den Computes, zum Auftragsverzeichnis oder zur SQL-Instanz. |
| OPS01 und Clusterknoten zum Dateiserver | Der Betreiber schreibt signierte, verschlüsselte Aufträge. Jedes Computerkonto liest nur seine Aufträge und schreibt in den eigenen Belegordner. |
| HPC untereinander | Der Scheduler auf dem Head steuert die Computes. Die beteiligten Dienste prüfen das gemeinsame HPC-Zertifikat und die Namensbindung. |
| Head zu SQL | Integrierte Windows-Anmeldung und überprüftes TLS. Die Computes müssen beim Verbindungsversuch zum SQL-Port scheitern. |

Die konkreten Freischaltungen, Quell- und Zielrollen und lokalen Prüfungen stehen im [Betriebshandbuch Setup](Betrieb-Setup.md). Neben den gezeichneten Verbindungen bleiben AD, Zeit, DNS sowie Ketten- und Sperrprüfung durch die zuständigen Betreiber bereitzustellen.

## 3. Aufteilung der Software

[Build.ps1](../Build.ps1) definiert die vollständige Dateiliste. Mit `-ClusterPath` entstehen drei klassische MCM-Pakete ohne Programm. Eine Tasksequenz steuert die Reihenfolge der PowerShell-Schritte. Damit bleiben Neustart, Zeitfenster und Gerätestatus für MCM sichtbar. Für eine erneute Auftragsausführung gibt es keine automatische Erkennungsregel, die eine bereits laufende Installation neu anstößt.

| Paket | Ziel | Lebensdauer und Schnittstelle |
|---|---|---|
| **Management** | OPS01 | Enthält die PKI-Funktionen, Auftragsausgabe, Provider, Planerstellung und Belegprüfung. Der Betreiber lädt die signierten Skripte aus einer revisionsgebundenen lokalen Installation. |
| **Operations** | Head und Computes | Wird beim Staging auch unter `%ProgramFiles%\HPC-Operations` abgelegt. Bleibt nach der Leerung des MCM-Clientcaches erhalten. Eine neue Revision bekommt ein neues Verzeichnis. |
| **Setup** | Head und Computes | Liefert das geprüfte Microsoft-Vollmedium und das Installationsskript. Nur der Schritt `Setup` fordert das große Paket an. Ein Zertifikatswechsel kommt ohne Setup-Paket auf dem Knoten aus. |

### 3.1 Der gemeinsame Stand des Clusters

Die Buildstation liest das öffentliche Clusterprofil, prüft die erlaubten Felder und den SHA-256-Wert des Vollmediums und signiert die ausgewählten PowerShell-Dateien. Sie ermittelt die Dateihashes nach dem Signieren. Das Manifest enthält relativ aufgelöste Pfade und Hashwerte. Seine eigenen Bytes bestimmen die Paketrevision. Die Reihenfolge beginnt mit Operations. Setup und Management tragen die erwartete Operations-Revision in ihren Manifesten. Alle drei Pakete enthalten dasselbe Clusterprofil und dieselbe Release-ID.

`Release.json` liegt außerhalb der drei Pakete. Sein unabhängig freigegebener Hash bindet die Veröffentlichung an das geprüfte Ergebnis. [Publish.ps1](../ConfigMgr/Publish.ps1) überprüft vor dem ersten Schreibzugriff alle drei Bäume und lehnt zusätzliche Dateien oder indirekte Pfade ab. Der Betreiber darf keinen neuen Hash aus einer nachträglich veränderten Quelle als Freigabe übernehmen. Die erfolgreiche Veröffentlichung liefert die Paket-IDs, Quellpfade, Versionen und Revisionen für den Controller.

### 3.2 Lokale Ausführung

[Install-Tools.ps1](../Install-Tools.ps1) läuft als LocalSystem. Es prüft Domäne, Gerätetyp, Rollenzuordnung und Inhalt und legt eine geschützte Kopie unter der betreffenden Revision an. Ein bereits vorhandener Stand muss erneut vollständig passen. [Invoke-Step.ps1](../Invoke-Step.ps1) prüft MCM-Kontext, laufendes Betriebssystem, zugewiesene Bereitstellung, Cacheinhalt und lokale Operations-Revision. Es gibt keinen beschreibbaren Verweis auf eine jeweils neueste Version.

Die Installation der Verwaltungswerkzeuge erfolgt über den separaten Managementauftrag. Die **erste** Veröffentlichung startet deshalb aus einem vorab überprüften, vertrauenswürdigen Quellstand auf einer Konsole. Für die Folgeaufträge wird der lokal verteilte Stand verwendet. Die Konsole benötigt Windows PowerShell 5.1 x64. Für neue Schlüssel, Signatur und Auftragsausgabe ist PowerShell 7.4 oder neuer vorgesehen. Ein Wechsel der Sitzung überträgt ausschließlich ausdrücklich benannte Dateien.

### 3.3 Eigenständige Client Utilities

Die vierte Paketart versorgt einen separaten Domänenrechner. Der Betreiber kann sie auch für einen bereits vorhandenen Cluster mit CA-Zertifikat verwenden. Für `-ClientPath` gibt [Build.ps1](../Build.ps1) eine separate Release-ID, ein MCM-Paket und einen signierten Satz Benutzertests aus. Das [Clienthandbuch](Betrieb-Client.md) beschreibt den vollständigen Ablauf.

| Grenze | Umsetzung | Nachweis |
|---|---|---|
| Veröffentlichung | [Publish-HpcClient](../ConfigMgr/Client.ps1) prüft genau ein freigegebenes Gerät. Eigene Quelle und eigenes Journal, keine Abhängigkeit von Operations oder Auftragsfreigabe. | Freigegebene Release-Prüfsumme, Paketversion, Sequenz und Zuweisung |
| Gerät | [Invoke-Client](../Invoke-Client.ps1) läuft unter SYSTEM. Der Client verwendet das identische Vollmedium über [Media.ps1](../Media.ps1). Der Parameter `-Client` begrenzt die installierte Rolle. | `Execute`, nativer Neustart nur bei 3010, immer `Verify`. Die drei Schritte gehören zur selben Tasksequenz. |
| Vertrauensstellung | Der Rechner erhält über den Standort öffentliche CA-Zertifikate und Sperrinformationen. Die freigegebenen SHA-256-Werte prüfen vorhandene Wurzeln. | Keine HPC-Bindung, keine privaten Clusterschlüssel und keine direkte SQL-Verbindung. Den tatsächlichen TLS-Partner separat prüfen. |
| Nutzung | Ein normaler Benutzer prüft Verbindung und Jobs über [UserCheck](../Client/Test-ClientAccess.ps1). Ein separates Konto prüft den fehlenden Zugriff. | Unabhängige Kontrolle am Head. Unklare Ablehnung, falscher Besitzer oder fehlende Tasks sperren die Freigabe. |

`Client` und `UserCheck` enthalten dasselbe öffentliche Profil. Nur `Client` gelangt zum Verteilungspunkt. Die Benutzerprüfung erbt keine Rechte aus der Tasksequenz. Die Betriebsverantwortlichen entscheiden über den Zertifikatswechsel anhand beider Nachweise. Die Clustersteuerung liest das Clientjournal nicht. Vor einem Wechsel der CA die künftige Vertrauenskette parallel zur bisherigen bereitstellen.

## 4. Identitäten und Vertrauensgrenzen

| Identität | Befugnis | Grenze |
|---|---|---|
| Herausgeber des Skriptcodes | Authenticode-Signaturen und Freigabe des Paketstands | Der private Schlüssel verbleibt auf der Signierstation. Das Vertrauen in den Herausgeber ist vorab einzurichten. |
| Auftragssignierer | Genehmigte Aktionen und Zielbindung kryptografisch signieren | Eigener Schlüssel mit Dokumentensignatur-EKU. Das Maschinenprofil bindet den SHA-256-Wert des öffentlichen Zertifikats. |
| MCM-Betreiber | Zuweisung und Kontrolle im delegierten Umfang | Getrennte Freigabe für Sammlungen. Rechte und Sichtbarkeit müssen auf der realen Site geprüft werden. |
| LocalSystem | MCM-Schritt, lokale Kopie, Entschlüsselung, Zertifikats-Staging, SQL-Maschinenprobe | Netzwerkzugriff mit dem jeweiligen Computerkonto. Nur der Head hat SQL-Rechte. |
| Setup-Konto | Lokale erhöhte Aufgabe, Setup, Schedulerverwaltung und Umschaltung | Lokaler Administrator der HPC-Server mit Stapelanmeldung. Keine Domänenadministration. |
| Jobkonto | Fachliche Proben über den Scheduler | Getrennter HPC-Benutzer. Der Ergebnisbeleg muss diese Identität auf den Compute-Knoten melden. |

Der **MCM-Administrator** mit freiem Zugriff auf Tasksequenzen ist ein privilegierter Administrator der Zielmaschinen. Paketprüfungen begrenzen Verwechslungen und Manipulationen innerhalb des vorgesehenen Ablaufs. Wer alternativ beliebigen Code als SYSTEM verteilen oder die Vertrauensanker verändern darf, kann diesen Ablauf umgehen. Rollen trennen, administrative Stationen absichern und privilegierte Änderungen unabhängig protokollieren.

### 4.1 Schlüssel und Kennwörter

Es gibt vier getrennte Aufgaben für Schlüsselmaterial. Authenticode identifiziert den Skriptherausgeber. Der Auftragssignierer bestätigt einen verschlüsselten Umschlag. Das Maschinenzertifikat entschlüsselt den Umschlag genau eines Geräts. Das gemeinsame HPC-Zertifikat schützt die Clusterkommunikation. Ein SQL-TLS-Zertifikat ist eine weitere, vom DBA verantwortete Identität.

[Orders.ps1](../Management/Orders.ps1) erzeugt für jedes Ziel und jede Aktion einen eigenen Auftrag. [Envelope.ps1](../Operations/Envelope.ps1) verschlüsselt den Inhalt für einen Empfänger und signiert anschließend einen Umschlag mit dessen Zertifikatshash. Die signierten Bytes binden verschlüsselte Nutzdaten und Empfänger aneinander. Der Client kontrolliert vor der Verarbeitung Signatur, Zertifikatspins, Aktionsart, Ziel, Revision und Zeitfenster. Standardmäßig sind es acht Stunden, höchstens 24 Stunden. Der Zeitablauf verhindert spätere reguläre Ausführung. Er macht bereits kopierte Geheiminformationen nicht unlesbar.

Nur Stage überträgt bei Bedarf das gemeinsame PFX und dessen Kennwort. Das Jobkennwort gelangt ausschließlich an die vier Jobaktionen des Heads. Ein Setup-Kennwort wird nur für Aktionen mit Domänenaufgabe übertragen. Ein geschütztes, lokales DPAPI-Ticket überbrückt den Prozesswechsel. Der Worker benötigt das Setup-Kennwort im Ticket selbst nur für Configure. Die Aufgabenplanung verarbeitet die Anmeldedaten ebenfalls. Der Schutz setzt vertrauenswürdige lokale Administratoren und geschützte Verzeichnisse voraus.

Kompromittiert ein Angreifer einen HPC-Knoten mit lokalen Administratorrechten, muss der Betreiber auch den gemeinsamen privaten Schlüssel sowie dort benutzte Zugangsdaten als gefährdet betrachten. Die Knoten gehören zu einer gemeinsamen Sicherheitszone. Für unterschiedliche Schutzbedarfe getrennte Cluster und Konten vorsehen. Nach Abnahme und Abschluss der Rückfragen verschlüsselte Aufträge kontrolliert entfernen. Belege ohne Geheimnisse und gesicherte Schlüsselbestände nach dem organisationsweiten Aufbewahrungsplan behandeln. Nach einem Abbruch explizit nach übrig gebliebenen Aufträgen, temporären Aufgaben und Tickets suchen.

## 5. Tasksequenzen und Wiederanlauf

### 5.1 Was eine Tasksequenz ausführt

Ein Plan ist die geordnete Liste aller Aktionen für einen Cluster. **Eine Planzeile erzeugt eine eigene MCM-Tasksequenz für genau einen Rechner.** Ein Neustart und seine Kontrolle sind Schritte innerhalb derselben Tasksequenz. Die separate Erstverteilung der Verwaltungswerkzeuge zählt nicht zu den Planzeilen.

Die Konsole zeigt `HPC-MGMT-<Release-ID>` für die Veröffentlichung und `HPC-<Operations-ID>` für eine Planzeile. Der Modus, etwa `Rollback`, steht im freigegebenen Plan. Wer einen Fehler sucht, nimmt daraus die ID der betroffenen Zeile und gleicht sie mit Journal, Tasksequenz und Bereitstellung ab. Die Plan-ID bezeichnet dagegen das gesamte Wartungsvorhaben.

| Anlass | Paket und Ziel | Schritte in der MCM-Konsole |
|---|---|---|
| Veröffentlichung | Management auf OPS01 | `Install tools` kopiert die geprüften Werkzeuge. Für die Annahme zählt der Status der MCM-Bereitstellung. |
| Stage | Operations auf jedem Mitglied | `Install tools` prüft oder installiert die lokale Revision. `Execute` stellt die Generation bereit und prüft sie auf genau diesem Rechner. |
| Setup | Setup auf einem Mitglied | `Execute` prüft zunächst das Zertifikat und installiert die Rolle. `Restart Windows` startet das installierte Windows. `Verify` prüft Bootzeit und Betriebszustand. |
| Switch | Operations auf einem Mitglied | `Execute` prüft Ausgang und Ziel, dann ändert es die Bindung. `Restart Windows` und `Verify` sind Teil derselben Sequenz. |
| Alle weiteren Aktionen | Operations auf dem jeweiligen Ziel | `Execute` führt eine einzelne Aktion aus. Das gilt auch für `Check`, `Test`, `Drain`, `SqlMachine`, `Resume` und die vier Jobaktionen. |

[Publish.ps1](../ConfigMgr/Publish.ps1) erzeugt die Erstverteilung. Für die Planzeilen liefert [Get-HpcSequenceSteps](../ConfigMgr/Rollout.ps1) dem [Provider](../ConfigMgr/Provider.ps1) die einzelnen Schritte. `Install tools` ruft `Install-Tools.ps1` auf. `Execute` und `Verify` rufen `Invoke-Step.ps1` mit derselben Revision und Vorgangs-ID und der jeweiligen Phase auf. `Restart Windows` ist der native [MCM-Neustartschritt](https://learn.microsoft.com/en-us/intune/configmgr/osd/understand/task-sequence-steps#restart-computer). Die PowerShell-Schritte verwenden `AllSigned`, jeweils 45 Minuten Zeitlimit und ausschließlich 0 als Erfolgscode für MCM.

Die folgende Tabelle zählt Tasksequenzen je Plan. Die letzten beiden Spalten zählen nur die enthaltenen Neustarts. Die große Topologie wiederholt die Geräteschritte für alle acht Computes. Aktionen am Head wie `Join` oder `Job` bleiben einzelne Sequenzen, auch wenn sie mehrere Knoten betreffen.

| Planmodus | TS bei 1+2 | TS bei 1+8 | Neustarts bei 1+2 | Neustarts bei 1+8 |
|---|---:|---:|---:|---:|
| Install | 16 | 34 | 3 | 9 |
| Stage | 3 | 9 | 0 | 0 |
| Rotate | 19 | 43 | 3 | 9 |
| Rollback | 19 | 43 | 3 | 9 |
| Validate | 8 | 14 | 0 | 0 |
| Retire | 14 | 32 | 0 | 0 |

**Beispiel für einen Rückwechsel bei 1+2.** Die achte Sequenz im Plan schaltet den ersten Compute um. Sie enthält drei MCM-Schritte. Die neunte Sequenz für den zweiten Compute entsteht erst, wenn die achte im Provider erfolgreich ist und der zugehörige Abschlussbeleg die Prüfung bestanden hat. Im Fehlerfall deshalb immer Planzeile und internen Schritt zusammen angeben.

### 5.2 Vom Plan zur Zuweisung

[Plan.ps1](../ConfigMgr/Plan.ps1) erzeugt einen geordneten Plan mit zufälliger Vorgangs-ID pro Knoten und Aktion. Der öffentliche Plan enthält die Hashwerte der Umschläge und die öffentlichen Zertifikatsmerkmale. Der Betreiber überprüft Plan, Geräte, Zeitpunkt und Zielgeneration und gibt den Hash über einen getrennten Weg weiter. Die technische Kontrolle vergleicht den Hash. Die organisatorische Trennung der freigebenden Personen muss die Betriebsorganisation durchsetzen.

[Rollout.ps1](../ConfigMgr/Rollout.ps1) erzeugt die erwartete Reihenfolge aus dem Profil erneut und vergleicht sie mit dem genehmigten Plan. Ein lokales Journal sperrt parallele Änderungen am selben Verwaltungsort. **Eine feste Verwaltungsstation und ein verbindlicher Journalpfad pro Cluster** sind Betriebsvoraussetzungen. Das Dateischloss koordiniert keine unabhängigen Arbeitsstationen. Das Kennzeichen `active.json` bleibt auch über eine gewollte Pause bestehen.

| Zeitpunkt | Persistenter Eintrag | Entscheidung beim Wiederanlauf |
|---|---|---|
| Vor Anlage der Tasksequenz | `.reserved` | Bei fehlender Sequenzreferenz die Konsole prüfen. Keine zweite Sequenz anlegen. |
| Vor der Pflichtbereitstellung | `.intent` | Eine vorhandene, eindeutig passende Zuweisung beobachten. Fehlt sie, stoppt der Ablauf. |
| Nach Sichtbarkeit am Provider | `.assignment` | Bereitstellungs-ID und Tasksequenz-ID müssen gleich bleiben. |
| Nach Erfolg und Belegprüfung | `.done` | Bereits bestätigte Schritte beim Fortsetzen erneut prüfen und Änderungen am Beleg ablehnen. |
| Nach dem letzten Schritt | `accepted.json` | Der Plan ist abgeschlossen. Eine neue fachliche Ausführung erfordert einen neuen Plan. |

Bei einer genehmigten Pause bleiben die Belege und Auftragsdateien aller bisherigen Aktionen erforderlich. Die Veröffentlichungsdateien der Management-Werkzeuge haben eigene Namen und ein eigenes Journal. Nur bei dieser Erstverteilung gibt es den Parameter `-Resume`. Die Aktion `Resume` innerhalb der Rotation setzt hingegen die Computes wieder online.

### 5.3 Vom Client zum Neustartbeleg

[Runtime.ps1](../Operations/Runtime.ps1) beansprucht die Phase mit einer exklusiv neu angelegten Datei. Bei Setup und Switch legt die erfolgreiche Execute-Phase den vorherigen Bootzeitpunkt, die Vorgangskennung, die Geräte- und Zertifikatsbindung sowie die beiden MCM-IDs ab. Das Setup darf 0 oder 3010 melden. Der Tasksequenzschritt gibt nach sicherem Speichern 0 zurück. MCM startet Windows in beiden Fällen über den nativen Neustartschritt neu.

Nach der Fortsetzung wartet Verify begrenzt auf den Dienst CcmExec und den sicheren Domänenkanal. Der neue Bootzeitpunkt muss größer sein. Erst die Prüfung der Rolle, Dienste, Bindung und gegebenenfalls SQL-Verbindungen erzeugt den Abschlussbeleg. Eine neu zugewiesene Sequenz mit anderer ID gilt nicht als Fortsetzung. Bei beschädigter lokaler Historie oder nach einem System-Restore muss der tatsächliche Zustand neu bewertet werden.

### 5.4 Fachliche Abnahme

Der Provider kontrolliert den Gerätestatus der konkreten Bereitstellung über [SMS_ClassicDeploymentAssetDetails](https://learn.microsoft.com/en-us/intune/configmgr/develop/reference/core/servers/configure/sms_classicdeploymentassetdetails-server-wmi-class). [Receipt.ps1](../ConfigMgr/Receipt.ps1) prüft unabhängig davon Struktur und Inhalt des Maschinenbelegs. Für Jobs zählen positive eindeutige IDs, tatsächliche Benutzeridentität und Zielknoten, Exitcodes und Rechenergebnisse. Die Auswertung in Lauf 10 prüft die Eindeutigkeit zusätzlich über die Plangrenzen hinweg.

Ein Schriftzug „Erfolgreich“ in der Konsole allein reicht nicht. Ebenso wenig darf eine JSON-Datei ohne passenden Providerstatus den nächsten Schritt auslösen. Die Belege sind über Berechtigungen und Hashvergleich abgesichert. Sie sind keine kryptografische Fernattestierung eines kompromittierten Computers. Für revisionssichere Speicherung zeitnah in ein unabhängig verwaltetes Archiv überführen.

### 5.5 Welche Wiederherstellung ist möglich?

Die erste Entscheidung betrifft den Zustand des **laufenden Auftrags**. Das Zurücksetzen eines Fensters in der Konsole oder das Beenden des Steuerprozesses beendet keine bereits zugestellte Pflichtbereitstellung. Zuerst laufende Aufträge ermitteln und neue produktive Arbeit sperren. A bezeichnet die bisherige Generation und B die neue.

![Entscheidung über Wiederaufnahme, Reparatur oder Rückwechsel](Recovery.png)

Die linke Abzweigung gilt ausschließlich für einen eindeutig zugeordneten, noch offenen Vorgang. Ein fremder aktiver Plan, widersprüchliche Belege oder eine bereits abgeschlossene Rotation mit verbliebener Sperre erfordern die mittlere Abzweigung.

| Befund | Entscheidung und sichere Grenze |
|---|---|
| Betreiberprozess beendet, Freigabe gültig, ursprüngliche Zuweisung eindeutig | Die gleiche Konfiguration, denselben Plan samt Hash und dasselbe Journal verwenden. Zum Fortsetzen zunächst nur die betroffene Zeile als Obergrenze setzen. Vorher anhand der Konsole sicherstellen, dass sie bereits zugewiesen wurde. |
| MCM meldet laufenden Neustart | Originalsequenz weiterarbeiten lassen. Lokale Phasenmarker, Bootzeit und `smsts.log` abgleichen. Keine zweite Zuweisung und kein zusätzliches Verify erzeugen. |
| Gerät meldet Fehler, Auftrag ist abgelaufen oder Status und Belege widersprechen sich | Belege und letzten Status sichern. Fehlende Geräte oder SQL-Zuordnungen durch die zuständigen Teams klären. Die Automatik setzt weder diese Sperre zurück noch entfernt sie bereits ausgeführte Änderungen. |
| Der Wechsel ist endgültig fehlgeschlagen und nur einige Knoten verwenden B | Keine Produktivfreigabe. Die Bindungen je Gerät und am Scheduler erfassen. Mit HPC, MCM und PKI eine konsistente Wiederherstellung festlegen. Ein allgemeiner Rückwechsel setzt eine einheitliche aktive Generation voraus. |
| Alle Mitglieder verwenden B, aber Resume oder eine Jobprüfung ist gescheitert | Wartungszustand wieder absichern und Warteschlange prüfen. Selbst bei gültigem A verhindert der offene Plan einen neuen Rollback. Die Ursache des fehlenden Abschlusses separat behandeln. |
| B ist abgenommen, alle Mitglieder sind einheitlich, A ist noch geeignet | Neuen Plan vom Typ `Rollback` genehmigen. Der Plan prüft B als derzeit aktive und A als bereitgestellte Generation, bevor er Änderungen zulässt. |

**Wichtig für den Wiederanlauf.** `-Through` erlaubt dem Controller, bis einschließlich dieser Zeile **neue** Zuweisungen anzulegen. Zum ausschließlich lesenden Abgleich die [Diagnose im Management-Handbuch](Betrieb-Management.md) verwenden. Der Controller prüft bei jedem Wiederaufruf die früheren Zuweisungen, Auftragsdateien, Verteilungspunktversionen und Belege erneut. Ein schon angenommener `Check` wird dadurch nicht erneut auf dem Gerät ausgeführt. Bei längeren Pausen den Ist-Zustand vor der Fortsetzung nochmals prüfen.

### 5.6 Wenn der reguläre Weg endet

1. **Eindämmen.** Offene Richtlinien und lokale Aufgaben erfassen. Den Zugang für Produktivjobs gesperrt halten. Bei einem Fehler nach `Resume` können die Computes bereits online sein. Den tatsächlichen Scheduler-Zustand ermitteln und Änderungen mit der Betriebsleitung abstimmen.
2. **Beweise sichern.** Den letzten bestätigten und den ersten unbestätigten Schritt dokumentieren. Pro Knoten gehören UTC-Zeit, Sequenz- und Bereitstellungs-ID, Bootzeit, Zertifikatsbindungen, öffentlicher Blattwert und Dienststatus in die Störungsakte. Auftragsinhalte, Schlüssel und Kennwörter bleiben außerhalb der Akte.
3. **Wiederherstellungsziel wählen.** Für eine Teilinstallation Windows-Zustand und SQL-Kataloge gemeinsam bewerten. Für einen Teilwechsel prüfen, welche Schlüsseleinträge und Vertrauensketten auf allen Rechnern nutzbar sind. Der technische Verantwortliche legt den konsistenten Zielzustand und das getestete standortspezifische Reparatur- oder Sicherungsverfahren fest.
4. **Übergang freigeben.** Das Paket besitzt keinen allgemeinen Abbruch- oder Entsperrbefehl. Bei einer unumkehrbar fehlgeschlagenen Zuweisung endet der unterstützte automatische Wiederanlauf. Sperren und Marker beibehalten. Weder auf ein zweites Journal ausweichen noch fehlende Belege konstruieren. Im isolierten Labor bei Bedarf einen frischen Ausgangsstand aufbauen und die Abnahme neu beginnen.
5. **Dienst wieder freigeben.** Die Wiederherstellung getrennt dokumentieren. Erst bei geklärter Auftragslage und konsistenten Bindungen eine neue genehmigte Prüfung zulassen. Dienste, sieben Kataloge, Onlinezustand der Computes und tatsächliche Jobs müssen erfolgreich sein. Ein reparierter Zwischenstand ist kein bestandener automatischer Testlauf.

## 6. Zertifikatslebenszyklus

[Hpc.Pki.ps1](../Management/Hpc.Pki.ps1) unterscheidet Herkunft und Vertrauen. Das erlaubt beispielsweise ein extern importiertes selbstsigniertes Blatt, ohne dem Paket später automatisch Löschrechte für den fremden Bestand zu geben. Ein gemeinsames Profil prüft Namen, Verwendungen, Laufzeit und Schlüsseltyp sowohl auf der Verwaltungsstation als auch auf dem Knoten.

| Modus | Wirkung und Abnahmepunkt |
|---|---|
| Install | Eine Generation bereitstellen, anschließend Head, Konfiguration und Computes installieren. Bindungen und SQL kontrollieren, Knoten aufnehmen und Jobs ausführen. |
| Stage | Neue Generation auf allen Rechnern bereitstellen und prüfen. Die bestehende HPC-Bindung bleibt unverändert. |
| Rotate | Alte aktive und neue bereitgestellte Generation prüfen, Computes entleeren, Geräte einzeln wechseln, SQL und Bindungen abnehmen, wieder freigeben und testen. |
| Rollback | Dieselben Sperren und dieselbe Reihenfolge mit vertauschten Generationen anwenden. Ziel muss weiterhin gültig sein und die Restlaufzeit erfüllen. |
| Validate | Betrieb, SQL, Zertifikate und Testjobs ohne Bindungsänderung prüfen. Die Aufträge erzeugen reale Testlast und Jobhistorie. |
| Retire | Nach separater Genehmigung genau einen in eigener Verantwortung erzeugten Vorgänger entfernen, dann Betrieb neu prüfen. |

Während eines Wechsels erhalten die Computes zuerst die neue Bindung und der Head zuletzt. Eine vorübergehende gemischte Generation ist während dieses Wartungsfensters erwartbar. Es gibt keine verteilte Transaktion über die Registry aller Geräte und den Scheduler. Ein gestörter Zwischenzustand ist kein zulässiger Start für den normalen Rückwechsel. Die zuständigen Administratoren erheben zuerst alle lokalen Bindungen und die zentrale Sicht, lassen die Computes offline und entscheiden über kontrollierte Reparatur oder Wiederherstellung.

### 6.1 Wahl der Vertrauenskette

Für eine bestehende Unternehmens-PKI ist eine CA-Ausstellung der bevorzugte Weg, soweit gemeinsame Schlüssel und alle erforderlichen DNS-Namen zugelassen sind. Der Betreiber muss die ausstellende CA und die Wurzel vorab freigeben und Sperrprüfungen unter den tatsächlichen Konten ermöglichen. Ein fehlender Prüfdienst kann dadurch eine Freigabe verhindern. Die Verfügbarkeit dieser Endpunkte gehört zur Wartungsplanung.

Selbstsignierte Zertifikate vereinfachen ein isoliertes Labor. Das öffentliche Blatt wird dabei zum expliziten lokalen Vertrauensanker. Ein automatisches Sperrverfahren einer Unternehmens-CA steht nicht zur Verfügung. Austausch, Vertrauensentzug und Inventarpflege liegen beim Betreiber. Bei externen Verfahren sind Herkunft, Fingerabdruck, Besitz des privaten Schlüssels und Zuständigkeit für dessen spätere Löschung gesondert nachzuweisen. Das Paket löscht keine extern übernommenen Schlüssel.

### 6.2 Was der Rollback rückgängig macht

`Rollback` stellt die Bindung an ein **noch vorhandenes** früheres HPC-Zertifikat wieder her. Ein Bediener übergibt den ursprünglichen öffentlichen Datensatz von A als `Generation` und den von B als `Previous`. Die Reihenfolge der Geräte bleibt gleich. Nur die Richtung des Wechsels wird umgekehrt. Ein erneuter Import desselben Blatts mit neuer Generations-ID ersetzt die gespeicherte A-Quittung nicht.

| Entscheidung | Konsequenz für die Wiederherstellung |
|---|---|
| A und B gültig, A liegt mit Schlüssel und passender Quittung auf allen Knoten vor | Neue Auftrags-IDs und neue Genehmigung. Aktives B prüfen, Ziel A testen, Computes entleeren, Computes einzeln und zuletzt den Head umstellen. |
| A wurde entfernt, gesperrt oder unterschreitet die Mindestrestlaufzeit | Das Rollback-Ziel ist nicht mehr verfügbar. Bei gesundem B eine neue geeignete Generation gesondert vorbereiten und rotieren. |
| Aktives B ist nicht mehr vertrauenswürdig oder kompromittiert | Reguläre Prüfungen dürfen nicht umgangen werden. Den Notfallprozess für HPC und PKI einsetzen und betroffene Zugangsdaten prüfen. |
| Falsche Skriptrevision, fehlerhafte MSI-Installation oder beschädigte Datenbanken | Die Rückkehr zu A ändert weder Softwareversion noch Datenbankschema. Die jeweiligen Verantwortlichen entscheiden über ein geeignetes Release oder die Wiederherstellung eines zusammengehörigen System- und Datenbankstands. |

Der [ausführliche Rückwechsel in Operations](Betrieb-Operations.md) enthält die PowerShell-Befehle, Pausen und die Freigabeprüfung. Die ursprüngliche Generation erst nach vereinbarter Rückfallfrist und unabhängiger Löschfreigabe stilllegen. Das [Abnahmeverfahren](Run10.md) wechselt ausdrücklich von A nach B, zurück auf A und wieder auf B.

## 7. Übertragung der Laborergebnisse und Änderungsstrategie

### 7.1 Was der Abschluss belegt

Der [Abschlussbericht des MCM-Labors](https://github.com/slawak/hpc-azure/blob/2717840293c8cf4de9f604dc09ad84215ee70a24/docs/experiment-logs/20261221-08/README.md) bestätigt 39 Schritte und 64 abgenommene Gerätezuweisungen. Der Export zählt die bestätigten Ergebnisse. Er enthält keine verworfenen Zuweisungen. Auf einem Head und zwei Computes wurde HPC Pack 6.3.8364.0 mit einem Zertifikat der eigenen CA installiert und auf ein zweites CA-Zertifikat mit neuem Schlüssel umgestellt.

| Nachweis | Vor dem Wechsel | Nach dem Wechsel |
|---|---|---|
| [Neustarts](https://github.com/slawak/hpc-azure/blob/2717840293c8cf4de9f604dc09ad84215ee70a24/docs/experiment-logs/20261221-08/reboots.csv) | Setup von HN01, CN01, CN02 | Bindungswechsel auf CN01, CN02, HN01 |
| [Jobdaten](https://github.com/slawak/hpc-azure/blob/2717840293c8cf4de9f604dc09ad84215ee70a24/docs/experiment-logs/20261221-08/jobs.csv) | 7 Jobs und 45 Tasks | 7 Jobs und 45 Tasks |
| Erfolgreiche Tasks je Gerät | CN01 27 und CN02 18 | CN01 25 und CN02 20 |

Die [Kontrollpunkte](https://github.com/slawak/hpc-azure/blob/2717840293c8cf4de9f604dc09ad84215ee70a24/docs/experiment-logs/20261221-08/checkpoints.md) belegen nach dem Wechsel die Bindungen aller Geräte, die Prüfung der Datenbanken, die Wiederaufnahme der Arbeit und erneute Jobs. Abschließend wurde auch der SQL-Zugriff über das Computerkonto geprüft. Der [Export](https://github.com/slawak/hpc-azure/blob/2717840293c8cf4de9f604dc09ad84215ee70a24/docs/experiment-logs/20261221-08/summary.json) enthält keinen Rückwechsel und keine Stilllegung.

Das Labor führte pro Generation zwei Runden gezielter Jobs aus. Die drei Pakete führen je Abnahme eine Runde aus. Bei zwei Computes sind das zusammen mit automatischer Zuteilung, Parallel- und Parameterlauf fünf Jobs und 43 Tasks. Die Nummern der Laboraktionen gelten nur für den [Laborplan](https://github.com/slawak/hpc-azure/blob/2717840293c8cf4de9f604dc09ad84215ee70a24/mcm/common/Plan.ps1). Für den Betrieb der Pakete gilt Abschnitt 5.

### 7.2 Konsequenzen für die Pakete

Die Betreiber mussten im Labor Zeitpläne erneut anstoßen, SQL-Komponenten korrigieren, Kataloge neu vorbereiten und die erste Head-Verifikation separat ausführen. Für eine reproduzierbare Freigabe müssen die regulären Tasksequenzen ohne diese Eingriffe durchlaufen. Der Laborversuch mit lokal verteilter Sperrliste belegt auch keine automatische Sperrlistenaktualisierung in der Standort-PKI.

| Erkenntnis | Umsetzung im Paket |
|---|---|
| Ein vom Datenbanktreiber akzeptierter Verbindungsstring kann im HPC-Installer scheitern. | [Health.ps1](../Operations/Health.ps1) liefert dem Installer den echten FQDN mit festem Port ohne vorangestelltes `tcp:`. Es kontrolliert die gespeicherten Zuordnungen der sieben Kataloge. |
| Nach einem Installationsfehler können SQL-Schemata bereits befüllt sein. | [Install.ps1](../Setup/Install.ps1) verlangt bei Erstinstallation leere Kataloge und sperrt eine unsichere Wiederholung über einen lokalen Beleg. |
| Die Richtlinie einer Tasksequenz kann vor ihrer Paketabhängigkeit eintreffen. | Der [Provider](../ConfigMgr/Provider.ps1) beobachtet die ursprüngliche Zuweisung und prüft den Paketstand erneut. Eine Richtlinienanforderung startet keinen Zeitplan. |
| Der MCM-Client kann nach dem Neustart verzögert starten. | [Runtime.ps1](../Operations/Runtime.ps1) wartet auf `CcmExec` und Domänenkanal. Ohne passende Ausführungs- und Neustartmarker bleibt `Verify` gesperrt. |
| Eine MSI-Anzeige allein kann den tatsächlich laufenden Build verschleiern. | [Health.ps1](../Operations/Health.ps1) prüft pro Serverrolle drei Dateien auf Version, SHA-256 und Microsoft-Signatur. Die Prüfsummen gelten für das Vollmedium 8364. |
| Erfolgreiche Installation belegt noch keine arbeitende Warteschlange. | [Cluster.ps1](../Operations/Cluster.ps1) startet vier unterschiedliche fachliche Proben und prüft tatsächliche Ausführungsorte und Ergebnisse. |

Änderungen an Profil, Betriebscode oder Schlüssel-Pins erfordern einen neuen signierten Release-Stand. Zuerst eine getrennte Testumgebung mit denselben Richtlinien und demselben Berechtigungsmodell verwenden. Den neuen Operations-Stand über Stage vorbereiten und vor einem Wechsel die bestehende Generation überprüfen. Bei einem Wechsel des Ausstellers beide zugelassenen Ketten während der Überlappung einplanen. Die Neuinstallation des HPC-Produkts, ein In-Place-Upgrade und die bloße Verteilung einer Skriptrevision sind verschiedene Betriebsaufträge.

### 7.3 Was auf dem Client belegt ist

Im [Clientversuch](https://github.com/slawak/hpc-azure/blob/fdf0097f2dd1716642852295bc6e8ed489f76986/docs/experiment-logs/20261222-09/README.md) lief das Setup direkt über PowerShell. Sieben Dateien auf CL01 und je drei auf den drei Clusterknoten ergaben 16 Prüfungen. Zwei gezielt platzierte und ein automatisch zugeteilter Job wurden von CL01 und HN01 bestätigt. Die Ablehnung eines zweiten Kontos war mehrdeutig. Daher fehlen dort die weitere Jobserie und der Nachweis nach der Rotation. Die Ergebnisse begründen die Prüfungen im neuen Paket. Für die MCM-Umsetzung gilt der [eigene Abnahmeplan](Run10.md).

## 8. Wegweiser für den Betrieb

### 8.1 Welche Dateien gehören zusammen?

Die Tabelle ordnet typische Änderungswünsche den Quellen und dem erforderlichen Mindesttest zu. Ein Erfolg der Einzelprüfung ersetzt den vollständigen Durchlauf vor einer Produktionsfreigabe nicht.

| Änderung | Führende Datei | Nachweis |
|---|---|---|
| Zulässige Paketdatei ergänzen | [Build](../Build.ps1) | [Build-Tests](../tests/Build.Tests.ps1), betroffenen Build vollständig neu signieren und verteilen. Bei gemeinsamem Code beide Builds prüfen |
| Neue Zertifikatsquelle | [PKI](../Management/Hpc.Pki.ps1) und [Knoten](../Operations/Certificate.ps1) | [PKI-Tests](../tests/Pki.Tests.ps1), [Maschinenprüfungen](../tests/NodeCert.Tests.ps1) und echter Test unter SYSTEM |
| Weitere Aktion oder neue Reihenfolge | [Plan](../ConfigMgr/Plan.ps1), [Aufträge](../Management/Orders.ps1) und [Runtime](../Operations/Runtime.ps1) | Auftrag, erforderliche Identität und Belegformat in [Orders](../tests/Orders.Tests.ps1) und [Rollout](../tests/Rollout.Tests.ps1) prüfen |
| Neue MCM-Version | [Provider](../ConfigMgr/Provider.ps1) | [Provider-Tests](../tests/Provider.Tests.ps1) und Pilot auf der konkreten Site mit den effektiven Delegationen |
| Geänderte SQL-Vorgaben | [Health](../Operations/Health.ps1) und [Installer](../Setup/Install.ps1) | [Setup-Tests](../tests/Setup.Tests.ps1), frische Kataloge und positive sowie negative Anmeldung unter beiden Identitäten |

### 8.2 Übergabe an die zuständigen Teams

- [Setup](Betrieb-Setup.md) behandelt Server, Firewall, SQL-Rechte, Medienprüfung, Erstinstallation und Wiederanlauf.
- [Management](Betrieb-Management.md) beschreibt Site-Rollen, Veröffentlichung, PKI, externe Zertifikate und Freigaben.
- [Operations](Betrieb-Operations.md) führt durch Regelbetrieb, Rotation, Rückwechsel, Stilllegung und Störungen.
- [Client](Betrieb-Client.md) erklärt die separate Installation und die Abnahme unter zwei normalen Konten.
- [Prüfplan für Lauf 10](Run10.md) enthält Abnahmekriterien, Negativproben und die maschinelle Auswertung.
- [Topologie](Topologie.dot), [Entscheidungsbaum](Recovery.dot) und [PDF-Erzeugung](render.py) halten die Grafiken und Handbücher reproduzierbar.
