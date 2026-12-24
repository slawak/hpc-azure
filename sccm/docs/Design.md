# Designhandbuch · HPC mit Microsoft Configuration Manager

Ein Head, zwei bis acht Compute-Knoten und eine dedizierte SQL-Instanz bilden die Zielumgebung. Die Lösung verteilt HPC Pack 2019 Update 3, Build **6.3.8364.0**, installiert die Betriebswerkzeuge und steuert den vollständigen Lebenszyklus einer gemeinsamen Zertifikatsgeneration. Die Installation und jeder Wechsel sind eigene, überprüfbare Änderungen mit einer Entscheidung vor dem nächsten Schritt.

## 1. Ziel und Grenzen

**Microsoft Configuration Manager (MCM)** ist das hier eingesetzte Produkt. Microsoft hat Microsoft Endpoint Configuration Manager mit [Version 2303 umbenannt](https://learn.microsoft.com/de-de/lifecycle/products/microsoft-configuration-manager). **SCCM** bezeichnet historisch System Center Configuration Manager. Der Pfad `sccm/` dient als vertrauter Einstieg. Die Modulbezeichnung `ConfigurationManager`, der Anbieter `CMSite`, die Cmdlets `*-CM*` und die Abkürzung ConfigMgr folgen den technischen Schnittstellen von Microsoft. Es gibt eine gemeinsame Implementierung für eine aktuelle MCM-Site. Alte SCCM-Versionen sind keine freigegebene Zielplattform.

Die Bausteine setzen Windows Server 2025 x64, eine funktionierende Domäne mit DNS, eine betreute MCM-Site, eigene Transportidentitäten, einen geschützten Dateiserver und vorbereitete SQL-Datenbanken voraus. Die Lösung stellt weder die Domäne noch SQL, CA oder MCM selbst bereit. AD CS ist optional. Ein vorhandener Unternehmensdienst kann Zertifikate auch außerhalb der Umgebung ausstellen. Die optionale Einrichtung einer neuen SMB-Freigabe ist getrennt von der Paketverteilung.

Die Skripte und Offline-Tests lassen sich aus einer eigenständigen Kopie von `sccm/` verwenden. Es gibt keinen Rückgriff auf Terraform, einen Cloud-Agenten, eine Metadatenschnittstelle oder andere Verzeichnisse im Repository. Die Beispiele enthalten absichtlich fiktive Adressen, Hashwerte und Gerätekennungen. Das Originalmedium und produktive Signaturen liefert der Betreiber.

### 1.1 Technische Freigabe

Die Verfahren bauen auf einem Labor mit MCM auf. Für dieses Paketdesign ist die reale Abnahme nach [Laufplan 10](Run10.md) offen. Erfolgreiche Tests der Vorläufer und lokale Tests mit simulierten Windows-Diensten sind getrennte Nachweise. Erst ein erfolgreicher Durchlauf des **erzeugten und signierten Paketstands** auf der vorgesehenen Site erlaubt eine Aussage zur durchgängigen Betriebsfähigkeit.

Es gibt einen Head und keine Hochverfügbarkeitsumschaltung. Die SQL-Katalognamen mit `HA` ändern daran nichts. Installation und Bindungswechsel verursachen Neustarts. Für die Rotation wird ein Wartungsfenster mit unterbrochener Jobannahme vorausgesetzt. Die Vorgaben für die DNS-Auflösung und für eine feste Standardinstanz vereinfachen die Überprüfung. Zusätzliche Rollen, parallele Heads, Domänen ohne Vertrauen und ein Austausch während laufender Jobs erfordern eine eigene Auslegung.

## 2. Topologie und Datenflüsse

![Rollen und logische Datenflüsse der MCM-Verteilung](Topologie.png)

Die Pfeile zeigen die logische Übergabe. Sie ersetzen keine Firewallmatrix. MP steht für Management Point und DP für Distribution Point. Die Rollen können auf unterschiedlichen Servern liegen. Die Abbildung fasst deren Funktion für die Verteilung zusammen. Auch OPS01 ist ein genehmigter MCM-Client. Die Verwaltungswerkzeuge werden dort unabhängig von den HPC-Knoten installiert.

| Verbindung | Zweck und technische Kontrolle |
|---|---|
| Herausgeber zur Site | Versionsgebundener UNC-Ordner. Site-Server und Betreiber lesen die freigegebenen Dateien. Nur der Herausgeber ändert die Quelle beim Bau eines neuen Stands. |
| Konsole zum Provider | Das ConfigurationManager-Modul veröffentlicht Pakete und Tasksequenzen. Über den SMS Provider liest der Controller parallel die tatsächlichen Mitglieder, Versionen und Rückmeldungen. |
| MCM zu Clients | Das operative Ziel ist genau ein Gerät je Bereitstellung. Alle Inhalte müssen vor Beginn lokal vorliegen. Die Richtlinie enthält Revisionshash, Vorgangs-ID und Phase. |
| OPS01 und Geräte zum Dateiserver | Der Betreiber schreibt signierte, verschlüsselte Aufträge. Jedes Computerkonto liest nur seine Aufträge und schreibt in den eigenen Belegordner. |
| HPC untereinander | Der Scheduler auf dem Head steuert die Computes. Die beteiligten Dienste prüfen das gemeinsame HPC-Zertifikat und die Namensbindung. |
| Head zu SQL | Integrierte Windows-Anmeldung und überprüftes TLS. Die Computes müssen beim Verbindungsversuch zum SQL-Port scheitern. |

Die konkreten Freischaltungen, Quell- und Zielrollen und lokalen Prüfungen stehen im [Betriebshandbuch Setup](Betrieb-Setup.md). Neben den gezeichneten Verbindungen bleiben AD, Zeit, DNS sowie Ketten- und Sperrprüfung durch die zuständigen Betreiber bereitzustellen.

## 3. Aufteilung der Software

[Build.ps1](../Build.ps1) definiert die vollständige Dateiliste. Es entstehen drei klassische MCM-Pakete ohne Programm. Eine Tasksequenz steuert die Reihenfolge der PowerShell-Schritte. Damit bleiben Neustart, Zeitfenster und Gerätestatus für MCM sichtbar. Für eine erneute Auftragsausführung gibt es keine automatische Erkennungsregel, die eine bereits laufende Installation neu anstößt.

| Paket | Ziel | Lebensdauer und Schnittstelle |
|---|---|---|
| **Management** | OPS01 | Enthält die PKI-Funktionen, Auftragsausgabe, Provider, Planerstellung und Belegprüfung. Der Betreiber lädt die signierten Skripte aus einer revisionsgebundenen lokalen Installation. |
| **Operations** | Head und Computes | Wird beim Staging auch unter `%ProgramFiles%\HPC-Operations` abgelegt. Bleibt nach der Leerung des MCM-Clientcaches erhalten. Eine neue Revision bekommt ein neues Verzeichnis. |
| **Setup** | Head und Computes | Liefert das geprüfte Microsoft-Vollmedium und das Installationsskript. Nur der Schritt `Setup` fordert das große Paket an. Ein Zertifikatswechsel kommt ohne Setup-Paket auf dem Knoten aus. |

### 3.1 Der gemeinsame Stand

Die Buildstation liest das öffentliche Clusterprofil, prüft die erlaubten Felder und den SHA-256-Wert des Vollmediums und signiert die ausgewählten PowerShell-Dateien. Sie ermittelt die Dateihashes nach dem Signieren. Das Manifest enthält relativ aufgelöste Pfade und Hashwerte. Seine eigenen Bytes bestimmen die Paketrevision. Die Reihenfolge beginnt mit Operations. Setup und Management tragen die erwartete Operations-Revision in ihren Manifesten. Alle drei Pakete enthalten dasselbe Clusterprofil und dieselbe Release-ID.

`Release.json` liegt außerhalb der drei Pakete. Sein unabhängig freigegebener Hash bindet die Veröffentlichung an das geprüfte Ergebnis. [Publish.ps1](../ConfigMgr/Publish.ps1) überprüft vor dem ersten Schreibzugriff alle drei Bäume und lehnt zusätzliche Dateien oder indirekte Pfade ab. Der Betreiber darf keinen neuen Hash aus einer nachträglich veränderten Quelle als Freigabe übernehmen. Die erfolgreiche Veröffentlichung liefert die Paket-IDs, Quellpfade, Versionen und Revisionen für den Controller.

### 3.2 Lokale Ausführung

[Install-Tools.ps1](../Install-Tools.ps1) läuft als LocalSystem. Es prüft Domäne, Gerätetyp, Rollenzuordnung und Inhalt und legt eine geschützte Kopie unter der betreffenden Revision an. Ein bereits vorhandener Stand muss erneut vollständig passen. [Invoke-Step.ps1](../Invoke-Step.ps1) prüft MCM-Kontext, laufendes Betriebssystem, zugewiesene Bereitstellung, Cacheinhalt und lokale Operations-Revision. Es gibt keinen beschreibbaren Verweis auf eine jeweils neueste Version.

Die Installation der Verwaltungswerkzeuge erfolgt über den separaten Managementauftrag. Die **erste** Veröffentlichung startet deshalb aus einem vorab überprüften, vertrauenswürdigen Quellstand auf einer Konsole. Für die Folgeaufträge wird der lokal verteilte Stand verwendet. Die Konsole benötigt Windows PowerShell 5.1 x64. Für neue Schlüssel, Signatur und Auftragsausgabe ist PowerShell 7.4 oder neuer vorgesehen. Ein Wechsel der Sitzung überträgt ausschließlich ausdrücklich benannte Dateien.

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

## 5. Zustandsübergänge und Sperren

### 5.1 Vom Plan zur Zuweisung

[Plan.ps1](../ConfigMgr/Plan.ps1) erzeugt einen geordneten Plan mit zufälliger Vorgangs-ID pro Knoten und Aktion. Der öffentliche Plan enthält die Hashwerte der Umschläge und die öffentlichen Zertifikatsmerkmale. Der Betreiber überprüft Plan, Geräte, Zeitpunkt und Zielgeneration und gibt den Hash über einen getrennten Weg weiter. Die technische Kontrolle vergleicht den Hash. Die organisatorische Trennung der freigebenden Personen muss die Betriebsorganisation durchsetzen.

[Rollout.ps1](../ConfigMgr/Rollout.ps1) erzeugt die erwartete Reihenfolge aus dem Profil erneut und vergleicht sie mit dem genehmigten Plan. Ein lokales Journal sperrt parallele Änderungen am selben Verwaltungsort. **Eine feste Verwaltungsstation und ein verbindlicher Journalpfad pro Cluster** sind Betriebsvoraussetzungen. Das Dateischloss koordiniert keine unabhängigen Arbeitsstationen. Das Kennzeichen `active.json` bleibt auch über eine gewollte Pause bestehen.

| Zeitpunkt | Persistenter Eintrag | Entscheidung beim Wiederanlauf |
|---|---|---|
| Vor Anlage der Tasksequenz | `.reserved` | Bei fehlender Sequenzreferenz die Konsole prüfen. Keine zweite Sequenz anlegen. |
| Vor der Pflichtbereitstellung | `.intent` | Eine vorhandene, eindeutig passende Zuweisung beobachten. Fehlt sie, stoppt der Ablauf. |
| Nach Sichtbarkeit am Provider | `.assignment` | Bereitstellungs-ID und Tasksequenz-ID müssen gleich bleiben. |
| Nach Erfolg und Belegprüfung | `.done` | Bereits bestätigte Schritte beim Fortsetzen erneut prüfen und Änderungen am Beleg ablehnen. |
| Nach dem letzten Schritt | `accepted.json` | Der Plan ist abgeschlossen. Eine neue fachliche Ausführung erfordert einen neuen Plan. |

Eine unterbrochene Beobachtung lässt sich mit identischen Eingaben fortsetzen. `-Through` begrenzt die Prüfung auf einen Präfix. Dieser Parameter löst keinen Rückwechsel aus. Ein Maschinenfehler, ein unerklärter Zustandswechsel oder eine abgelaufene Genehmigung erfordern eine bewusste Betriebsentscheidung. Niemals zur Fehlerbehebung einfach Sperren oder Installationsbelege löschen.

### 5.2 Vom Client zum Neustartbeleg

[Runtime.ps1](../Operations/Runtime.ps1) beansprucht die Phase mit einer exklusiv neu angelegten Datei. Bei Setup und Switch legt die erfolgreiche Execute-Phase den vorherigen Bootzeitpunkt, die Vorgangskennung, die Geräte- und Zertifikatsbindung sowie die beiden MCM-IDs ab. Das Setup darf 0 oder 3010 melden. Der Tasksequenzschritt gibt nach sicherem Speichern 0 zurück. MCM startet Windows in beiden Fällen über den nativen Neustartschritt neu.

Nach der Fortsetzung wartet Verify begrenzt auf den Dienst CcmExec und den sicheren Domänenkanal. Der neue Bootzeitpunkt muss größer sein. Erst die Prüfung der Rolle, Dienste, Bindung und gegebenenfalls SQL-Verbindungen erzeugt den Abschlussbeleg. Eine neu zugewiesene Sequenz mit anderer ID gilt nicht als Fortsetzung. Bei beschädigter lokaler Historie oder nach einem System-Restore muss der tatsächliche Zustand neu bewertet werden.

### 5.3 Fachliche Abnahme

Der Provider kontrolliert den Gerätestatus der konkreten Bereitstellung über [SMS_ClassicDeploymentAssetDetails](https://learn.microsoft.com/en-us/intune/configmgr/develop/reference/core/servers/configure/sms_classicdeploymentassetdetails-server-wmi-class). [Receipt.ps1](../ConfigMgr/Receipt.ps1) prüft unabhängig davon Struktur und Inhalt des Maschinenbelegs. Für Jobs zählen positive eindeutige IDs, tatsächliche Benutzeridentität und Zielknoten, Exitcodes und Rechenergebnisse. Die Auswertung in Lauf 10 prüft die Eindeutigkeit zusätzlich über die Plangrenzen hinweg.

Ein Schriftzug „Erfolgreich“ in der Konsole allein reicht nicht. Ebenso wenig darf eine JSON-Datei ohne passenden Providerstatus den nächsten Schritt auslösen. Die Belege sind über Berechtigungen und Hashvergleich abgesichert. Sie sind keine kryptografische Fernattestierung eines kompromittierten Computers. Für revisionssichere Speicherung zeitnah in ein unabhängig verwaltetes Archiv überführen.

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

## 7. Übertragung der Laborergebnisse und Änderungsstrategie

Der [Laborstand bis Schritt 20](https://github.com/slawak/hpc-azure/commit/e02dbaeb4457cb4e7565b4204555f689af8103be) dokumentiert die gezielten Jobs, die automatische Zuteilung, acht parallele Tasks und den Parameterlauf mit der ersten Generation. Die [Aufteilung der ursprünglichen Schritte](https://github.com/slawak/hpc-azure/blob/e02dbaeb4457cb4e7565b4204555f689af8103be/mcm/common/Plan.ps1) liefert die Reihenfolge für Installation und Wechsel. Die neue Paketierung ordnet diese Aufgaben geräteweise und verlangt für jeden Wechsel die komplette Jobprüfung.

| Erkenntnis | Umsetzung im Paket |
|---|---|
| Ein vom Datenbanktreiber akzeptierter Verbindungsstring kann im HPC-Installer scheitern. | [Health.ps1](../Operations/Health.ps1) liefert dem Installer den echten FQDN mit festem Port ohne vorangestelltes `tcp:`. Es kontrolliert die gespeicherten Zuordnungen der sieben Kataloge. |
| Nach einem Installationsfehler können SQL-Schemata bereits befüllt sein. | [Install.ps1](../Setup/Install.ps1) verlangt bei Erstinstallation leere Kataloge und sperrt eine unsichere Wiederholung über einen lokalen Beleg. |
| Startreihenfolgen nach dem Reboot können variieren. | CcmExec und Domänenkanal erhalten eigene, begrenzte Wartezeiten. Der Bootnachweis bleibt zwingend. |
| Eine MSI-Anzeige allein kann den tatsächlich laufenden Build verschleiern. | Das Health-Skript liest die Dateiversion der rollenbezogenen Binärdatei. |
| Erfolgreiche Installation belegt noch keine arbeitende Warteschlange. | [Cluster.ps1](../Operations/Cluster.ps1) startet vier unterschiedliche fachliche Proben und prüft tatsächliche Ausführungsorte und Ergebnisse. |

Änderungen an Profil, Betriebscode oder Schlüssel-Pins erfordern einen neuen signierten Release-Stand. Zuerst eine getrennte Testumgebung mit denselben Richtlinien und demselben Berechtigungsmodell verwenden. Den neuen Operations-Stand über Stage vorbereiten und vor einem Wechsel die bestehende Generation überprüfen. Bei einem Wechsel des Ausstellers beide zugelassenen Ketten während der Überlappung einplanen. Die Neuinstallation des HPC-Produkts, ein In-Place-Upgrade und die bloße Verteilung einer Skriptrevision sind verschiedene Betriebsaufträge.

## 8. Wegweiser für den Betrieb

### 8.1 Welche Dateien gehören zusammen?

Die Tabelle ordnet typische Änderungswünsche den Quellen und dem erforderlichen Mindesttest zu. Ein Erfolg der Einzelprüfung ersetzt den vollständigen Durchlauf vor einer Produktionsfreigabe nicht.

| Änderung | Führende Datei | Nachweis |
|---|---|---|
| Zulässige Paketdatei ergänzen | [Build](../Build.ps1) | [Build-Tests](../tests/Build.Tests.ps1), alle drei Pakete neu signieren und verteilen |
| Neue Zertifikatsquelle | [PKI](../Management/Hpc.Pki.ps1) und [Knoten](../Operations/Certificate.ps1) | [PKI-Tests](../tests/Pki.Tests.ps1), [Maschinenprüfungen](../tests/NodeCert.Tests.ps1) und echter Test unter SYSTEM |
| Weitere Aktion oder neue Reihenfolge | [Plan](../ConfigMgr/Plan.ps1), [Aufträge](../Management/Orders.ps1) und [Runtime](../Operations/Runtime.ps1) | Auftrag, erforderliche Identität und Belegformat in [Orders](../tests/Orders.Tests.ps1) und [Rollout](../tests/Rollout.Tests.ps1) prüfen |
| Neue MCM-Version | [Provider](../ConfigMgr/Provider.ps1) | [Provider-Tests](../tests/Provider.Tests.ps1) und Pilot auf der konkreten Site mit den effektiven Delegationen |
| Geänderte SQL-Vorgaben | [Health](../Operations/Health.ps1) und [Installer](../Setup/Install.ps1) | [Setup-Tests](../tests/Setup.Tests.ps1), frische Kataloge und positive sowie negative Anmeldung unter beiden Identitäten |

### 8.2 Übergabe an die zuständigen Teams

- [Setup](Betrieb-Setup.md) behandelt Server, Firewall, SQL-Rechte, Medienprüfung, Erstinstallation und Wiederanlauf.
- [Management](Betrieb-Management.md) beschreibt Site-Rollen, Veröffentlichung, PKI, externe Zertifikate und Freigaben.
- [Operations](Betrieb-Operations.md) führt durch Regelbetrieb, Rotation, Rückwechsel, Stilllegung und Störungen.
- [Prüfplan für Lauf 10](Run10.md) enthält Abnahmekriterien, Negativproben und die maschinelle Auswertung.
- [Topologiequelle](Topologie.dot) und [PDF-Erzeugung](render.py) halten die Grafiken und Handbücher reproduzierbar.
