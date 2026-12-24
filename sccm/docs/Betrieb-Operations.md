# Betriebshandbuch · Operations

**Microsoft HPC Pack 2019, Build 6.3.8364.0 · Windows Server 2025 · Microsoft Configuration Manager (MCM)**

Das Paket Operations hält den Cluster nach der Installation prüfbar und steuert den Wechsel des gemeinsamen HPC-Kommunikationszertifikats. Dieses Handbuch richtet sich an die Verantwortlichen für den HPC-Betrieb, den MCM-Betrieb und die technische Freigabe. Es gilt für einen Head und zwei bis acht Compute-Knoten in einer AD-Domäne mit separatem SQL Server.

**Die Freigabe für Benutzerarbeit erfolgt in zwei Schritten.** Zuerst müssen die Knoten und die Datenbanken die technischen Prüfungen bestehen. Dann darf der Scheduler die Computes wieder verwenden. Die betriebliche Sperre für Benutzerarbeit bleibt bestehen, bis die Testjobs erfolgreich sind und der Betreiber die Belege geprüft hat. Schon wartende Jobs können beim Einschalten der Computes sofort starten. Deshalb gehört auch die Kontrolle der Warteschlange zum Wartungsfenster.

## 1. Den richtigen Auftrag wählen

| Ziel | Plan | Wirkung |
|---|---|---|
| Einen bestehenden Cluster regelmäßig prüfen | `Validate` | Prüft die aktive Generation, die Knoten und SQL. Startet vier Arten von Testjobs. |
| Das Nachfolgezertifikat vorab verteilen | `Stage` | Schreibt oder kontrolliert Zertifikate und Schlüssel auf allen Servern. Die HPC-Bindung bleibt unverändert. |
| Auf die bereitgestellte Generation wechseln | `Rotate` | Prüft beide Generationen, lässt die Aufgaben auslaufen und sperrt die Computes, ändert die Bindungen, startet die Server einzeln neu und prüft den Betrieb. |
| Zur vorherigen Generation zurückkehren | `Rollback` | Führt den gleichen kontrollierten Wechsel in umgekehrter Richtung aus. Voraussetzung ist ein einheitlicher Ausgangszustand. |
| Den alten Schlüssel nach der Rückfallfrist entfernen | `Retire` | Entfernt ausdrücklich freigegebene eigene Altbestände. Prüft danach erneut den Cluster und führt Jobs aus. |
| Einen neuen Cluster aufbauen | `Install` | Verbindet die erste Zertifikatsbereitstellung mit der Installation, der Aufnahme der Computes und der Betriebsprüfung. |

Die Planmodi sind in [Plan.ps1](../ConfigMgr/Plan.ps1) definiert. [Orders.ps1](../Management/Orders.ps1) erzeugt daraus die einzelnen Geräteaufträge. Ein Plan umfasst mehrere Aktionen. Beispielsweise ist `Switch` die Umschaltung eines einzelnen Servers innerhalb eines Plans. `Test` prüft nur das bereitgestellte Zertifikat auf einem Server. Zur vollständigen Betriebsprüfung dient `Validate`.

Das [Handbuch Setup](Betrieb-Setup.md) behandelt die Erstinstallation. Das [Handbuch Management](Betrieb-Management.md) beschreibt Ausstellung, externe Übernahme und Beauftragung. Das [Design](Design.md) erläutert die Vertrauensgrenzen. Für eine Laborabnahme gilt der [Prüfplan](Run10.md).

## 2. Betriebsumgebung und Zuständigkeiten

### 2.1 Was vor jedem Auftrag stimmen muss

- **Inventar**. Das freigegebene Clusterprofil nennt Head, Computes, Domäne, Adressen, getrennte Konten und SQL-Endpunkt. Auf jedem Server müssen Kurzname und vollständiger DNS-Name aller HPC-Mitglieder jeweils genau die freigegebene Adresse liefern. Der sichere Kanal zur Domäne muss funktionieren.
- **Verteilung**. Jedes MCM-Ziel entspricht genau einem freigegebenen Gerät. Die Operations-Revision ist am Verteilungspunkt verfügbar. Der erste `Stage`-Schritt installiert die Werkzeuge lokal. Spätere Schritte setzen genau die freigegebene lokale Revision voraus. Während des Fensters bleiben Zuordnung, Paketinhalt und Sammlungsmitgliedschaft unverändert. Alle benötigten Skriptsignaturen sind vertrauenswürdig.
- **Vertrauen**. Serverzeit, Kettenvertrauen, Sperrinformationen, Zertifikatslaufzeiten und Rechte auf den privaten Schlüssel sind geprüft. Signierschlüssel für Aufträge, Transportschlüssel je Gerät und gemeinsamer HPC-Schlüssel haben getrennte Aufgaben. Die geschützte Austauschfreigabe ist erreichbar.
- **Wiederherstellung**. Vor einem Wechsel liegen die freigegebenen Metadaten beider Generationen vor. Der Betreiber kennt das Ende der Rückfallfrist und die zuständigen Personen für PKI, SQL, MCM und HPC. Die alte Generation bleibt bis dahin gültig, vertrauenswürdig und auf allen Knoten vorhanden.
- **Kapazität**. Das MCM-Wartungsfenster und die Gültigkeit der Aufträge reichen für die ganze Folge aus. Verteilung, Richtlinienabruf, Neustart und der Anlauf verzögert gestarteter Dienste benötigen jeweils Zeit. Die standardmäßige Plangültigkeit beträgt acht Stunden. Nach Ablauf ist eine erneute Freigabe erforderlich.

### 2.2 Unter welcher Identität die Arbeit läuft

| Identität | Aufgabe und Grenze |
|---|---|
| MCM-Client als `SYSTEM` | Prüft den Auftrag, entschlüsselt ihn mit dem Geräteschlüssel, sperrt parallele lokale Ausführung und schreibt Belege. Führt `Stage`, `Test` und `SqlMachine` selbst aus. |
| `SetupUser` | Startet als erhöhte, zeitlich begrenzte Aufgabe auf dem jeweiligen Server. Benötigt lokale Administratorrechte und Stapelanmeldung, auf dem Head zusätzlich die vorgesehenen Scheduler- und SQL-Rechte. |
| `JobUser` | Führt Testaufgaben als direkter HPC-Benutzer mit Rolle `User` aus. Lokale Administratorrechte und SQL-Rechte wären eine Fehlkonfiguration. Auch verschachtelte Gruppen prüfen. |
| Computerkonto des Heads | Greift bei `SqlMachine` unter der Domänenidentität des Heads auf die sieben HPC-Datenbanken zu. Der SQL-Administrator prüft die Rechte getrennt vom Setup-Konto. |

Die Auftragsdaten gehören ausschließlich in die dafür vorgesehene [geschützte Übergabe](Transport.md). Auf den Servern laufen die Skripte in Windows PowerShell 5.1 x64. [Install-Tools.ps1](../Install-Tools.ps1) richtet die Werkzeuge unter `%ProgramFiles%\HPC-Operations\<Revision>` ein. Die Revision entspricht dem SHA-256-Wert des freigegebenen Manifests. Die Aktivität eines konkreten Geräts ist unter `%ProgramData%\HPC-Operations` nachvollziehbar.

[Invoke-Step.ps1](../Invoke-Step.ps1) arbeitet im vollständig gestarteten Betriebssystem. Es vergleicht Paket, lokale Werkzeuge, Clusterprofil und Zuordnung der Tasksequenz. Die [Laufzeitsteuerung](../Operations/Runtime.ps1) bindet den Auftrag an Server, Aktion, Zeitfenster und Revision. Der [lokale Prozess](../Operations/Worker.ps1) erhält bei Bedarf eine kurzlebige, mit Windows-Datenschutzfunktionen geschützte Anforderungsdatei. Da der Schutz an die Maschine gebunden ist, bleiben restriktive Dateirechte unverzichtbar. Kennwörter, entschlüsselte Aufträge und PFX-Dateien aus Protokollen und Tickets heraushalten.

## 3. Einen Plan prüfen und ausführen

Auf der Verwaltungsstation erzeugt der berechtigte Betreiber einen Plan und die verschlüsselten Einzelaufträge. Die ausführende Stelle erhält den Pfad und über den Freigabeprozess den erwarteten SHA-256-Wert. Auf derselben freigegebenen Verwaltungsstation liegen die geprüfte Site-Konfiguration `$site`, das Clusterprofil `$c`, die Release-Daten `$release` und die Paketzuordnung `$packages` bereit. In einer neuen Windows PowerShell 5.1 x64 mit der vorgesehenen MCM-Konsole die geprüfte Management-Installation gemäß Abschnitt 4 im [Handbuch Management](Betrieb-Management.md) einlesen. `$base` bezeichnet dort den lokalen Installationspfad der genehmigten Revision.

### 3.1 Freigabe vor jeder Zuweisung lesen

Das folgende Beispiel liest den bereits freigegebenen Plan. Es erzeugt keine Bereitstellung. Bei einer Abweichung die Quelle und Freigabe klären. Ein neu berechneter Hash des empfangenen Dokuments ersetzt die unabhängige Freigabe nicht.

```powershell
$ErrorActionPreference = 'Stop'
. "$base\ConfigMgr\Rollout.ps1"
$path = Read-Host 'Vollstaendiger Pfad zum Plan'
$hash = (Read-Host 'Freigegebener SHA-256').Trim().ToLowerInvariant()
$plan = Read-HpcApprovedPlan $c $release $path $hash
Assert-HpcPlanTime $plan
$plan | Select-Object Id,Mode,Cluster,ReleaseId
[DateTimeOffset]::FromUnixTimeSeconds($plan.Expires).UtcDateTime
$plan.Generation | Select-Object Id,Source,Trust,Thumbprint,LeafSha256
$plan.Previous | Select-Object Id,Source,Trust,Thumbprint,LeafSha256
$plan.Steps | Select-Object Node,Action,Reboot,
    @{Name='Generation';Expression={$_.Generation.Id}},Id
```

Vor der Ausführung die Richtung des Wechsels, die Reihenfolge der Geräte und die Zahl der Schritte mit dem genehmigten Wartungsauftrag vergleichen. Bei `Rotate` und `Rollback` bezeichnet `Previous` immer die derzeit aktive Generation. Bei `Retire` bezeichnet es den zu entfernenden Vorgänger.

### 3.2 Bereitstellung starten

**Der folgende Befehl erzeugt echte MCM-Zuweisungen.** Nur mit freigegebenem Plan im vorgesehenen Betriebsfenster ausführen. `D:\HpcState` ist ein Beispiel für ein geschütztes lokales Journalverzeichnis. Dieses Verzeichnis für denselben Vorgang beibehalten.

```powershell
$rollout = @{
    Site        = $site
    Cluster     = $c
    Release     = $release
    Packages    = $packages
    PlanPath    = $path
    PlanSha256  = $hash
    JournalRoot = 'D:\HpcState'
}
Invoke-HpcRollout @rollout
```

Für eine bewusst begrenzte Ausführung kann der Betreiber **anstelle des letzten Befehls** `Invoke-HpcRollout @rollout -Through 3` verwenden. Bei einem separaten `Stage`-Plan für einen Head und zwei Computes umfasst das alle drei Geräte. Bei einer Rotation derselben Größe sind die ersten drei Schritte nur die Prüfung des aktiven Bestands. Die Nummer immer aus dem konkreten Plan ableiten. Keine geplante Pause zwischen der ersten Umschaltung und dem Abschluss aller Knoten vorsehen. `-RequestPolicy` ist optional und fordert den Richtlinienabruf an. Der [MCM-Provider](Provider.md) prüft unabhängig davon den Gerätestatus.


## 4. Regelbetrieb und technische Freigabe

### 4.1 Erstaufnahme der Knoten

Bei `Install` prüft der Head nach der Installation die Netzwerkkarte über die freigegebene IP-Adresse. `Configure` wählt bei fehlender Topologie das Enterprise-Netz mit Firewall. Es belässt den Head für Benutzerjobs auf `Offline` und entfernt Zusatzrollen. Das ist der gewünschte Zustand für den SQL-berechtigten Head. Scheduler und Management bleiben aktiv. Das Skript hinterlegt das Installationskonto, wenn dieses noch fehlt, deaktiviert die Wiederverwendung von Jobanmeldedaten und prüft die direkte HPC-Rolle des Jobkontos.

Nach der Installation der Computes prüft `Join` das vollständige Scheduler-Inventar. Ein zusätzlicher Rechner, eine falsche Domäne oder abweichende Adressen blockieren die Freigabe. Bei leerer HPC-Managementadresse muss ein eindeutiger DNS-Eintrag den vollständigen Namen bestätigen. Unzugewiesene Rechner erhalten eine neue Compute-Vorlage ohne Betriebssystemabbild. Bereits zugeordnete Knoten behalten ihre zulässige Vorlage. Die zulässigen Zustände und Vorlagennamen beschreibt die [Clusterreferenz](Cluster.md).

### 4.2 Regelprüfung eines bestehenden Clusters

`Validate` eignet sich zur Abnahme nach Wartungsarbeiten und für wiederkehrende Funktionsprüfungen. Der Plan setzt ein bereits einheitlich aktives Zertifikat und betriebsbereite Computes voraus. Er verändert keine Bindung und startet keinen Server neu. Er erzeugt echte Jobs und benötigt freie Rechenkapazität. Zeitpunkt und Wiederholungsintervall mit dem Fachbetrieb vereinbaren.

| Kontrolle | Erwarteter Befund |
|---|---|
| Jedes Mitglied | Richtige AD-Domäne und Serverrolle, eindeutige Namensauflösung, alle Firewallprofile aktiv und keine ausgenommenen Schnittstellen. |
| HPC-Installation | Die Rollenbinärdatei meldet `6.3.8364.0`. Auf dem Head laufen `HpcScheduler` und `HpcManagement`, auf Computes `HpcNodeManager`. Keine lokale Instanz `MSSQL$COMPUTECLUSTER` und kein TCP-Listener auf 9093. |
| Zertifikatsprüfung | `CertificateValidationType` als DWORD 2 in beiden Registry-Ansichten, keine überschreibende Umgebungsvariable im geprüften Kontext. Alle belegten Bindungen stimmen mit der aktiven Generation überein. |
| Head und SQL | Sieben erwartete Kataloge, richtige Zielinstanz und Datenbankkonten. Integrierte Anmeldung, verschlüsselte Verbindung und Prüfung des SQL-Serverzertifikats. Die verwendeten Identitäten dürfen weder `sysadmin` noch `db_owner` sein. |
| Compute und SQL | Der im Profil festgelegte SQL-Endpunkt ist für Computes über den konfigurierten TCP-Port nicht erreichbar. Eine ausbleibende TCP-Antwort allein belegt die beabsichtigte Firewallregel nicht. Die wirksamen Regeln zusätzlich prüfen. |

Die [Gesundheitsprüfung](../Operations/Health.ps1) prüft am Head die hinterlegten Verbindungsdaten unter dem Setup-Konto. Die separate Aktion `SqlMachine` kontrolliert zusätzlich den Zugriff als Head-Computerkonto und sucht eine aktive SQL-Verbindung eines laufenden HPC-Dienstes. Wenn nur eine der beiden Identitäten funktioniert, die Abnahme anhalten und den SQL-Verantwortlichen hinzuziehen.

**Laufzeiten separat überwachen.** `Check` akzeptiert ein noch gültiges Blatt auch unterhalb der Mindestrestlaufzeit `MinDays`. Die Regelprüfung allein meldet daher keinen rechtzeitigen Bedarf für eine Erneuerung. Die Vorwarnfrist muss Ausstellung, Verteilung, Rückfallfrist und mindestens ein zusätzliches Wartungsfenster abdecken.

### 4.3 Was die Testjobs belegen

| Aktion | Erfolgskriterium |
|---|---|
| `Job` | Pro Compute ein eigener, gezielt zugewiesener Job. Scheduler, tatsächlicher Rechnername und Windows-Prozesskonto passen zusammen. Jeder Compute ist nachgewiesen. |
| `Automatic` | Freie Auswahl eines Computes durch den Scheduler. Die Eingabe 1 ergibt 1. |
| `Multi` | Acht Aufgaben liefern die Quadrate von 1 bis 8. Mindestens zwei Computes werden eingesetzt. |
| `Sweep` | Ein parametrisierter Job liefert genau die 32 Quadrate von 1 bis 32. Jeder Index ist genau einmal vorhanden. Mindestens zwei Computes tragen bei. |

Die [Jobsteuerung](../Operations/Cluster.ps1) kontrolliert `Finished`, Exitcode 0, Scheduler-Konto, Prozesskonto und Ausführungsort. Die [unabhängige Belegprüfung](../ConfigMgr/Receipt.ps1) prüft die übermittelten Daten einschließlich der Rechenergebnisse erneut. Für zwei Computes sind je vollständiger Abnahme **fünf Jobs und 43 Aufgabenausführungen** zu erwarten. Bei acht Computes sind es **elf Jobs und 49 Ausführungen**. Die Jobs prüfen den Ausführungsweg und die Zuordnung. Für Leistung, Ausfallsicherheit, MPI und Fachanwendungen sind eigene Tests erforderlich.

## 5. Neue Zertifikatsgeneration bereitstellen

### 5.1 Herkunft und Vertrauensmodell

Ein Cluster verwendet dasselbe Endzertifikat einschließlich passendem privaten Schlüssel auf sämtlichen HPC-Servern. Eine Generation besitzt eine eindeutige ID, den Windows-Thumbprint zur Bindung und den SHA-256-Wert des vollständigen DER-Zertifikats. Alle drei Werte gemeinsam freigeben. Ein übereinstimmender Betreff genügt nicht.

| Herkunft | Was beim Bereitstellen geschieht |
|---|---|
| `SelfSigned` | Das Paket importiert das Blatt und ergänzt eine öffentliche Kopie im maschinenweiten Vertrauensspeicher. Die Freigabe gilt damit für die ganze Maschine. Es gibt keinen zentralen Widerruf durch eine CA. |
| `EnterpriseCA` | Die Verwaltungsstation hat das Zertifikat von AD CS bezogen. Wurzel, Zwischenstellen sowie erreichbare Sperrinformationen sind vorab auf den Servern bereitzustellen. |
| `ExternalPfx` oder `ExternalCSR` | Die Verwaltungsstation hat eine gelieferte PFX oder eine Antwort auf den eigenen Antrag geprüft. Der Knoten übernimmt das Blatt mit Schlüssel aus dem geschützten Auftrag. Der externe Eigentümer bleibt für die spätere Entfernung zuständig. |
| `ExistingStore` | Der Eigentümer hat das genehmigte Zertifikat samt Schlüssel und Vertrauen bereits auf jedem Server installiert. Der Auftrag enthält keinen privaten Schlüssel. Das Paket prüft und erfasst den Bestand. |

Für den Regelbetrieb empfiehlt sich eine verwaltete CA mit überprüfbarem Widerruf. Bei CA-Betrieb müssen sowohl die direkt ausstellende Stelle als auch die Wurzel mit ihren freigegebenen SHA-256-Werten übereinstimmen. Bei einem Wechsel des Ausstellers während des Übergangs beide Ketten genehmigen und verteilen. Das Paket prüft die Windows-Kette mit Online-Sperrprüfung außer für die Wurzel. Ein CA-Blatt im lokalen Stammspeicher ist unzulässig.

### 5.2 Staging durchführen

1. Die Verwaltungsstation erstellt die Zielgeneration nach der [PKI-Anleitung](PKI.md). Die SAN-Liste enthält exakt den Kurznamen und den vollständigen DNS-Namen jedes Mitglieds. Ein Zertifikat für zwei Computes hat sechs DNS-Namen, eines für acht Computes hat 18.
2. Einen separaten `Stage`-Plan freigeben und gemäß Abschnitt 3 ausführen. Die Aktion ändert den Zertifikatsbestand und gegebenenfalls das Maschinenvertrauen. Sie lässt die laufenden Bindungen unberührt.
3. Pro Mitglied den Geräteerfolg und den fachlichen Beleg prüfen. Die lokale Quittung `certificate-<Generations-ID>.json` muss zur Generation, zum Knoten, zum Schlüsselcontainer und zum Vertrauensmodell passen.
4. Erst bei vollständigem Erfolg einen separaten Wechselplan auslösen. `Rotate` enthält keine erneute Verteilung des Schlüssels. Die neue Generation muss bereits auf jedem Server bereitstehen.

Die [Zertifikatsfunktionen](../Operations/Certificate.ps1) fordern ein RSA-Endzertifikat für Client- und Serverauthentifizierung. Der dauerhaft gespeicherte private Schlüssel muss ein nicht exportierbarer Maschinenschlüssel im klassischen Windows-Anbieter vom Typ 24 mit `AT_KEYEXCHANGE` sein. Die geschützte Schlüsseldatei erlaubt Vollzugriff ausschließlich für SYSTEM und lokale Administratoren. Auch extern vorinstallierte Schlüssel unterliegen diesen Regeln. Die [Knotenreferenz](NodeCert.md) nennt das vollständige Profil und die Grenzen für CNG und HSM.

## 6. Wechsel, Rückwechsel und Stilllegung

### 6.1 Geplanter Wechsel von A nach B

**Vorbedingung** ist eine gültige, einheitlich aktive Generation A. Generation B wurde bereitgestellt und bleibt länger als `MinDays` gültig. Für eine geplante Rückkehr muss auch A zum Zeitpunkt des Rückwechsels diese Anforderung erfüllen.

| Phase | Ablauf und Entscheidung |
|---|---|
| Vorprüfung | `Check` verifiziert A auf allen Mitgliedern. `Test` prüft B gegen Quittung, Schlüssel, Vertrauen und Mindestrestlaufzeit. Bei einem Fehler bleiben die Bindungen auf A. |
| Arbeitslast anhalten | Benutzerzugang für neue Arbeit sperren, Warteschlange prüfen und `Drain` auf dem Head abwarten. Die Computes müssen vollständig `Offline` sein. Laufende Aufgaben dürfen enden. Der Befehl erzwingt keinen Abbruch. |
| Computes umstellen | Je Compute prüft `Switch` den Ausgangszustand, ändert die lokalen Bindungen und speichert den Neustartmarker. MCM startet den Server neu. `Verify` prüft die neue Bootzeit, Rolle, Dienste und B. Erst danach folgt der nächste Compute. |
| Head umstellen | Der Head ändert zuerst die Clustereigenschaft `SSLThumbprint`, solange der alte lokale Client den Scheduler noch erreicht. Danach folgen die lokale 64-Bit-Bindung und eine bereits belegte 32-Bit-Bindung. Neustart und Verifikation sind zwingend. |
| Gesamtprüfung | `Check` prüft B erneut auf allen Mitgliedern. `SqlMachine` prüft den Head. Erst jetzt darf `Resume` die Computes wieder auf `Online` und `HealthState=OK` bringen. |
| Abnahme | Alle vier Jobaktionen aus Abschnitt 4.3 müssen erfolgreich enden. Erst danach Benutzerarbeit wieder zulassen. Alte Generation und Nachweise bis Ende der vereinbarten Rückfallfrist erhalten. |

Im Übergang sind zeitweise unterschiedliche Generationen auf den Maschinen gebunden. Es gibt keine Zusage unterbrechungsfreien Betriebs. Innerhalb eines Servers sind Schreibvorgänge für Registry und Scheduler ebenfalls keine gemeinsame Transaktion. Eine widersprüchliche Bindung erfordert eine eigene Entscheidung gemäß Abschnitt 8.

### 6.2 Rückwechsel von B nach A

Ist B auf allen Knoten vollständig aktiviert und soll A wieder aktiv werden, einen **neuen** Plan mit `Mode=Rollback`, `Generation=A` und `Previous=B` freigeben. Dabei die ursprünglichen IDs und Prüfsummen der beiden Generationen verwenden. Der Plan wiederholt Vorprüfung, Drain, Umschaltung mit Neustarts, SQL-Kontrolle, Resume und Jobabnahme. A muss noch auf jedem Server mit passender Quittung vorhanden sein.

Ein Rückwechsel setzt voraus, dass die Prüfung der aktiven Generation B noch funktioniert. Ein bereits abgelaufenes, widerrufenes oder kompromittiertes Zertifikat benötigt ein gesondertes Wiederherstellungsverfahren mit dem Sicherheits- und PKI-Team. Den Prüfmodus der Zertifikate auch im Störungsfall auf Stufe 2 belassen.

### 6.3 Vorgänger kontrolliert entfernen

`Retire` beendet die Möglichkeit einer einfachen Rückkehr. Den Auftrag erst nach Ende der Rückfallfrist, abgeschlossener Abnahme und ausdrücklicher Löschfreigabe erteilen. Nach einem erfolgreichen Wechsel auf B ist `Generation=B` und `Previous=A`. Nach erfolgreicher Rückkehr auf A ist die Zuordnung umgekehrt.

Die [Steuerung](../ConfigMgr/Rollout.ps1) verlangt für den separat freigegebenen Löschplan den Zusatz `-ApproveRetire`. Mit den zum Löschplan gehörenden Werten aus Abschnitt 3 lautet der vollständige Aufruf `Invoke-HpcRollout @rollout -ApproveRetire`. Der Plan prüft die aktive Generation und entfernt den Vorgänger zunächst auf den Computes und zuletzt auf dem Head. Zulässig sind ausschließlich zuvor erfasste Quellen `SelfSigned` und `EnterpriseCA`. Bei einem eigenen selbstsignierten Blatt wird auch die öffentliche Kopie in `LocalMachine\Root` entfernt. Eine Unternehmenswurzel wird nicht gelöscht. Die lokale Quittung bleibt als Eigentumsnachweis erhalten. Nach der Entfernung folgen erneute Gesundheitsprüfung, SQL-Kontrolle und Testjobs. `Retire` enthält keinen automatischen Drain und keinen Neustart.

Bei externer Herkunft dokumentiert der Eigentümer die manuelle Entfernung auf jedem Server. Die PKI entscheidet getrennt über Widerruf, Aufbewahrung und Vernichtung von Sicherungskopien. Anschließend den aktiven Bestand mit `Validate` prüfen.


## 7. Abschluss und Nachweise

### 7.1 Drei Sichten abgleichen

1. **MCM**. In der Konsole unter **Überwachung → Bereitstellungen** den Status des konkreten Geräts prüfen. Tasksequenz-ID, Bereitstellungs-ID, Gerät und ResourceID müssen zum Auftrag passen. Die Steuerung verlangt den erfolgreichen Einzelstatus.
2. **Server**. Pro Aktion entsteht ein Beleg in `<Exchange>\Evidence\<Rechner>\<Schritt-ID>.json`. Bei `Setup` und `Switch` muss die gemeldete Bootzeit in UTC-Ticks gestiegen sein. Alle übrigen Aktionen verlangen unveränderte Werte. Nur `Setup` darf zusätzlich zu 0 den Installer-Code 3010 melden. Ein angeforderter Neustart allein ist kein Bootnachweis.
3. **Steuerung**. Im Journal unter `<JournalRoot>\<Plan-ID>` dokumentiert `<Schritt-ID>.done` die bei der ersten Annahme festgestellte Prüfsumme und den Beleg. Erst `accepted.json` bestätigt die vollständige Ausführung. Ein Teilergebnis mit `Complete=False` reicht für die Betriebsfreigabe nicht aus.

Die [Belegprüfung](../ConfigMgr/Receipt.ps1) gleicht Revision, Schritt, Ziel, Generation, beide Zertifikatskennungen und die MCM-Zuordnung ab. Für `SqlMachine` sind genau sieben Datenbanken erforderlich. Bei Jobaktionen werden bereits verwendete IDs innerhalb des Plans abgewiesen. Die Integrität der Verzeichnisse ist dabei entscheidend. Eine beliebig kopierte JSON-Datei ist kein belastbarer Gerätenachweis.

### 7.2 Abnahmebericht aus dem geschützten Journal lesen

Auf der Verwaltungsstation die Variablen aus Abschnitt 3 verwenden. Der folgende Auszug ist eine Lesehilfe für den technischen Abschluss. Er löst keine weitere MCM-Aktion aus.

```powershell
$journal = Join-Path $rollout.JournalRoot $plan.Id
$accepted = Read-HpcJson (Join-Path $journal 'accepted.json')
if (!$accepted.Complete -or $accepted.Plan -cne $plan.Id -or
    $accepted.Hash -cne $hash -or
    $accepted.Confirmed -ne $plan.Steps.Count) {
    throw 'Keine vollstaendige Abnahme fuer den vorliegenden Plan'
}
$accepted | Select-Object Plan,Mode,Confirmed,Checked,JobIds
foreach ($step in $plan.Steps) {
    $file = Join-Path $journal "$($step.Id).done"
    $r = (Read-HpcJson $file).Receipt
    [pscustomobject]@{
        Node       = $r.Node
        Action     = $r.Action
        Deployment = $r.DeploymentId
        Restarted  = ($r.Boot -gt $r.BeforeBoot)
        Jobs       = $r.Jobs.Count
        Tasks      = @($r.Jobs | ForEach-Object { $_.Tasks }).Count
    }
}
```

Plan, Freigabehash, Journal, fachliche Belege und relevante MCM-Statusinformationen geschützt archivieren. Zuständige Stelle, UTC-Zeitpunkt, Ausnahmen und Entscheidung zur Freigabe festhalten. Der fachliche Nachweis enthält interne Computer- und Kontonamen. Die Aufbewahrung richtet sich nach den betrieblichen Vorgaben. Verschlüsselte Geräteaufträge können weiterhin Zugangsdaten enthalten und gehören nicht in einen allgemeinen Prüfbericht.

## 8. Fehlerbehandlung und Wiederherstellung

### 8.1 Teilerfolge zuerst einordnen

Ein Abbruch der Steuerung stoppt keinen bereits zugewiesenen Geräteauftrag. Solange der Zustand unklar ist, keine zweite Zuweisung anlegen. Den Zugang zur produktiven Warteschlange gesperrt halten. Für jeden betroffenen Rechner die letzte bestätigte Aktion, aktuelle Bindung, Bootzeit und laufende Tasksequenz erfassen.

| Journalzustand | Bedeutung und nächster Schritt |
|---|---|
| Nur `.reserved` | Die Erstellung der Tasksequenz wurde begonnen. In der Konsole nach `HPC-<Schritt-ID>` suchen. Eine unklare Anlage durch den MCM-Verantwortlichen auflösen lassen. |
| `.intent` ohne `.assignment` | Die Sequenz ist bekannt. Ob die Pflichtbereitstellung schon existiert, über die Site prüfen. Nur eine eindeutig zuordenbare aktive Bereitstellung weiter beobachten. |
| `.assignment` ohne `.done` | Bestehende Gerätezuweisung, Clientprotokolle und Beleg vergleichen. Nach einem reinen Beobachter-Timeout bei noch gültigem Plan dieselbe Steuerung mit identischen Eingaben und demselben Journal fortsetzen. |
| `.done` ohne `accepted.json` | Einzelne Schritte sind angenommen. Bei einer geplanten Pause mit `-Through` innerhalb der Gültigkeit denselben Plan ohne Begrenzung fortsetzen. Frühere Belege und Zuordnungen werden erneut geprüft. |
| `accepted.json` | Der Plan ist abgeschlossen. Eine weitere Funktionsprüfung verlangt einen eigenen `Validate`-Plan. |

Die Steuerung bindet einen offenen Vorgang über `active.json` an den freigegebenen Plan, die Site, die Paketzuordnungen und das Clusterprofil. Die lokale Sperre wirkt innerhalb dieses Journalverzeichnisses. Nur einen zuständigen Controller mit einem festen Journal verwenden. Niemals auf einen leeren Pfad ausweichen oder Belege löschen, um einen blockierten Schritt erneut zu starten.

Ein abgelaufener Plan, eine nicht auflösbare Zuweisung oder ein fehlgeschlagener bereits ausgeführter Schritt lassen sich nicht durch bloßes Wiederholen reparieren. Vor einer neuen Freigabe die frühere Bereitstellung kontrolliert beenden, alle Geräte abgleichen und den offenen Vorgang mit dem MCM-Verantwortlichen und der Änderungsfreigabe behandeln. Für unklare Abbrüche enthält das Paket keine automatische Freigabe eines Ersatzplans.

### 8.2 Lokale Diagnose ohne Änderung der Bindung

Auf dem betroffenen Server in erhöhter Windows PowerShell 5.1 x64 arbeiten. Die freigegebene Operations-Revision dem Release entnehmen. Die Abfrage der Bindungen ist für installierte HPC-Rollen bestimmt. Am Head benötigt sie Zugriff auf den Scheduler.

```powershell
$ErrorActionPreference = 'Stop'
$rev = Read-Host 'Freigegebene Operations-Revision'
if ($rev -cnotmatch '\A[a-f0-9]{64}\z') { throw 'Revision ungueltig' }
$base = Join-Path $env:ProgramFiles "HPC-Operations\$rev"
. "$base\Common.ps1"
$manifest = Confirm-HpcContent $base $rev
if ($manifest.Kind -ne 'Operations') { throw 'Falsches Paket' }
. "$base\Operations\Certificate.ps1"
$c = Read-HpcJson "$base\Cluster.json"
Assert-HpcProfile $c
$bindings = Get-HpcNodeBindings $c
$bindings.GetEnumerator() | Select-Object Key,Value
$pin = $bindings['HKLM:\SOFTWARE\Microsoft\HPC']
if ($pin -notmatch '\A[a-f0-9]{40}\z') { throw 'Keine gueltige Bindung' }
$leaf = Get-Item -LiteralPath "Cert:\LocalMachine\My\$pin"
try {
    $leaf | Select-Object Subject,Thumbprint,NotAfter,HasPrivateKey
    Get-HpcLeafSha256 $leaf
} finally { $leaf.Dispose() }
(Get-CimInstance Win32_OperatingSystem).LastBootUpTime.ToUniversalTime()
```

Alle angezeigten Thumbprints und den DER-Hash mit der Freigabe vergleichen. Bei nicht erreichbarem Scheduler lokale Werte und Dienste erfassen, die zentrale Bindung bis zur Klärung als unbekannt kennzeichnen. `HasPrivateKey=True` allein belegt weder die richtigen Schlüsselrechte noch einen erfolgreichen Dienststart.

### 8.3 Typische Störungen

| Symptom | Vorgehen |
|---|---|
| Bereitstellung wartet | Clientrichtlinien, Paketversion und verfügbare Inhalte prüfen. `PolicyAgent.log`, `CAS.log` und `ContentTransferManager.log` auswerten. `WaitingRetry` kann entstehen, wenn die Tasksequenz vor der Paketrichtlinie eintrifft. |
| Rechner neu gestartet, Verifikation fehlt | `smsts.log`, `CcmExec`, Netlogon, Domänenkanal und lokalen `<Schritt-ID>.restart`-Marker vergleichen. `Verify` erwartet die ursprüngliche Sequenz und Bereitstellung. Keine neue Tasksequenz unter anderer ID als Ersatz anlegen. |
| Worker beendet sich mit Fehler | Unter `%ProgramData%\HPC-Operations` die Datei `Hpc-<Schritt-ID>-<Phase>.failure` prüfen, sofern vorhanden. Sie nennt Datei, Zeile und Fehlertyp. Anmelderechte, effektive Gruppenrichtlinien und Aufgabenplanung prüfen. Keine Anforderungsdateien entschlüsseln oder weitergeben. |
| Blatt vorhanden, Staging unvollständig | Quittung, Thumbprint, DER-Hash, Label und Schlüsselcontainer prüfen. Bei unklarer Eigentümerschaft keine automatische Übernahme oder Löschung. Die PKI muss den Bestand abgleichen. |
| CA-Prüfung schlägt fehl | Systemzeit, Wurzel, Zwischenstellen, Ausstellerfreigabe und Sperrinformationen im ausführenden Kontext prüfen. Das Endzertifikat einer CA nicht in den Stammspeicher importieren. |
| `Drain` bleibt stehen | Laufende Arbeit identifizieren und mit dem Auftraggeber klären. Der Zustandswechsel wartet bis zu zehn Minuten. `Resume` während `Draining` ist gesperrt. Kein erzwungener Abbruch fremder Jobs. |
| Unterschiedliche Generationen auf verschiedenen Knoten | Kein `Resume` und kein pauschaler Rückwechsel. Prüfen, ob der ursprüngliche Plan noch eindeutig fortsetzbar ist. Andernfalls gemeinsam mit HPC- und PKI-Verantwortlichen je Knoten den sicheren Zielzustand festlegen und die Reparatur separat freigeben. |
| Unterschiedliche Bindungen auf demselben Knoten | Beide Zertifikate und Schlüssel erhalten. 64-Bit- und belegte 32-Bit-Werte sowie am Head die zentrale Bindung sichern. Die reguläre Umschaltung lehnt diesen Zustand ab. Keine isolierte Registry-Änderung auf Verdacht. |
| Jobs nach `Resume` fehlerhaft | Benutzerfreigabe zurückhalten. Den Scheduler kontrolliert wieder für Benutzerarbeit sperren. Über die [Jobdiagnose](Cluster.md) Job-ID, Ziel, `RunAsUser`, tatsächliche Identität und Exitcode vergleichen. |
| `Retire` teilweise abgeschlossen | Pro Mitglied die Maschinenablagen `My` und `Root`, den Schlüsselcontainer und die Quittung abgleichen. Verbliebene Objekte nur nach gesonderter Freigabe bereinigen. Ein allgemeiner Rückwechsel ist nach Teilentfernung nicht mehr gesichert. |

Nach einer manuellen Wiederherstellung müssen alle Mitglieder wieder eine eindeutige, gültige Generation verwenden. Offene Zuweisungen und Journalzustände zuerst klären. Die Rückkehr in den Benutzerbetrieb setzt die vollständige technische Prüfung einschließlich Jobabnahme voraus.

## 9. Prüfumfang des Pakets

Aus dem Quellverzeichnis `sccm` lassen sich die [lokalen Tests](../tests/Run.ps1) in einer eigenen PowerShell-7.4-Sitzung ausführen.

```powershell
pwsh -NoLogo -NoProfile -File .\tests\Run.ps1
```

Die [Zertifikatstests](../tests/NodeCert.Tests.ps1) prüfen unter anderem Profile und Signaturen. Die [Cluster-Tests](../tests/Cluster.Tests.ps1) simulieren Scheduler, Mitglieder und Aufgabenausgaben für zwei und acht Computes. Die [Belegtests](../tests/Receipt.Tests.ps1) prüfen die Übergabe aus der Laufzeitsteuerung, Bootnachweise und die Ablehnung fehlerhafter oder mehrfach verwendeter Jobdaten.

Die [Laborreferenz zur HPC-Ausführung](https://github.com/slawak/hpc-azure/blob/4a2803e5d56b68637cb98c2aa9d1be0e1fcc36d8/mcm/Hpc.md) beschreibt die zugrunde liegenden Abläufe. Der reale Nachweis für dieses Paket erfordert die Zustellung über MCM, die wirksamen Rechte, den Neustart mit fortgesetzter Tasksequenz, den Schlüsselzugriff im Dienstkontext und echte Jobs. Die Ergebnisse für beide Wechselrichtungen und die kontrollierte Entfernung gehören in die [Laborabnahme](Run10.md).
