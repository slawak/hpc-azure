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

**Nur die Ausführungsparameter vorbereiten.** Dieser Block erzeugt keine Zuweisung. `D:\HpcState` ist ein Beispiel für ein geschütztes lokales Journalverzeichnis. Dieses Verzeichnis für denselben Vorgang beibehalten. Für einen Rückwechsel nach diesem Block mit Abschnitt 6.2 fortfahren.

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
```

**Vollständige Live-Ausführung.** Dieser Befehl erzeugt echte MCM-Zuweisungen und führt den Plan ohne geplante Zwischenkontrollen aus. Nur mit freigegebenem Plan im vorgesehenen Betriebsfenster ausführen. Bei einem Rückwechsel stattdessen die kontrollierten Schritte in Abschnitt 6.2 verwenden. Die gesonderte Freigabe zur Stilllegung steht in Abschnitt 6.3.

```powershell
Invoke-HpcRollout @rollout
```

Für eine bewusst begrenzte Ausführung kann der Betreiber **anstelle des letzten Befehls** `Invoke-HpcRollout @rollout -Through 3` verwenden. Bei einem separaten `Stage`-Plan für einen Head und zwei Computes umfasst das alle drei Geräte. Bei einer Rotation derselben Größe sind die ersten drei Schritte nur die Prüfung des aktiven Bestands. Die Nummer immer aus dem konkreten Plan ableiten. Keine geplante Pause zwischen der ersten Umschaltung und dem Abschluss aller Knoten vorsehen. `-RequestPolicy` ist optional und fordert den Richtlinienabruf an. Der [MCM-Provider](Provider.md) prüft unabhängig davon den Gerätestatus.


### 3.3 Vom Plan zur konkreten MCM-Tasksequenz

Jede Zeile in `$plan.Steps` bezeichnet genau eine Aktion auf einem Gerät. Für jede Zeile erzeugt [Rollout.ps1](../ConfigMgr/Rollout.ps1) eine eigene Tasksequenz namens `HPC-<Schritt-ID>` und eine Pflichtbereitstellung an die genehmigte Ein-Gerät-Sammlung. Der Anzeigename enthält die 32-stellige Schritt-ID. Die Site vergibt die Tasksequenz-ID und die Bereitstellungs-ID separat. Erst nach positivem Gerätestatus und geprüftem fachlichem Beleg weist die Steuerung die nächste Zeile zu.

| Aktion im Plan | Schritte innerhalb der Tasksequenz | Letzte Erfolgskontrolle |
|---|---|---|
| `Stage` | `Install tools` ruft `Install-Tools.ps1` auf. `Execute` startet `Invoke-Step.ps1` mit der Phase `Execute`. | Lokale Revision und Zertifikatsquittung stimmen. Die Bindung bleibt bestehen. |
| `Switch` | `Execute` über `Invoke-Step.ps1`, nativer MCM-Schritt `Restart Windows`, dann dasselbe Skript mit `-Phase Verify`. | Geänderte Bootzeit und aktive Zielbindung sind bestätigt. Erst jetzt entsteht der Gerätebeleg. |
| `Check`, `Test`, `Drain`, `SqlMachine`, `Resume`, `Retire` und die vier Jobaktionen | Jeweils nur `Execute` über `Invoke-Step.ps1`. Die Aktion steht im signierten Geräteauftrag. | Der Beleg muss zur jeweiligen Aktion passen. Die Bootzeit darf sich während der Aktion nicht ändern. |

Alle hier aufgeführten Aktionen beziehen das Paket Operations. [Provider.ps1](../ConfigMgr/Provider.ps1) setzt für Skriptschritte `AllSigned`, 45 Minuten Zeitlimit und ausschließlich Rückgabecode 0. Der Client lädt vor Beginn die erforderlichen Inhalte lokal. Die Bereitstellung verbietet die automatische Wiederholung. `Verify` gehört zur ursprünglich zugewiesenen Sequenz. Eine manuell erzeugte zweite Sequenz kann den ersten Neustart nicht bestätigen.

Die folgende Ansicht erzeugt vor der Zuweisung aus den Daten von Abschnitt 3.1 die erwarteten Schrittfolgen. Die Spalte `Nr` ist der Wert für `-Through`. Die angezeigten Namen dienen dem Abgleich mit der Konsole.

```powershell
$nr = 0
foreach ($step in $plan.Steps) {
    $nr++
    $parts = @(Get-HpcSequenceSteps $step $packages)
    [pscustomobject]@{
        Nr       = $nr
        Ziel     = $step.Node
        Aktion   = $step.Action
        Sequenz  = "HPC-$($step.Id)"
        Schritte = $parts.Name -join ' > '
    }
}
```

### 3.4 Schrittfolgen und sichere Haltepunkte

Die Nummerierung beginnt in **jedem Plan** bei eins. Die Spalten zählen Geräteaktionen, auch wenn eine Tasksequenz intern drei Schritte enthält. Die Reihenfolge der Computes folgt `Computes` im freigegebenen Profil. Für `Rotate` und `Rollback` gilt dieselbe Tabelle. Ausgangs- und Zielgeneration hängen von der Wechselrichtung ab.

| Aktion und Ziel | 1 Head + 2 Computes | 1 Head + 8 Computes |
|---|---|---|
| `Check` der Ausgangsbindung, Head vor Computes | 1–3 | 1–9 |
| `Test` der vorbereiteten Zielgeneration, Head vor Computes | 4–6 | 10–18 |
| `Drain` am Head | 7 | 19 |
| `Switch` je Compute, jeweils einschließlich Neustart und Verifikation | 8–9 | 20–27 |
| `Switch` am Head, einschließlich Neustart und Verifikation | 10 | 28 |
| `Check` der Zielbindung, Head vor Computes | 11–13 | 29–37 |
| `SqlMachine` am Head | 14 | 38 |
| `Resume` am Head | 15 | 39 |
| `Job`, `Automatic`, `Multi`, `Sweep` am Head | 16–19 | 40–43 |

**Vor Drain anhalten** mit `-Through 6` oder `-Through 18`. Zu diesem Zeitpunkt sind beide Zertifikatsprüfungen auf jedem Mitglied abgeschlossen. Bei Bedarf folgt eine zweite Kontrolle **vor Resume** mit `-Through 14` oder `-Through 38`. Die Computes bleiben dann offline, alle Bindungen und die SQL-Maschinenprobe sind bereits geprüft. Die konkreten Zahlen vor jedem Aufruf mit der erzeugten Planansicht vergleichen.

| Separater Plan | 1 Head + 2 Computes | 1 Head + 8 Computes |
|---|---|---|
| `Stage` | 1–3 bereitstellen, Head zuerst | 1–9 bereitstellen, Head zuerst |
| `Validate` | 1–3 Check, 4 SqlMachine, 5–8 Jobs | 1–9 Check, 10 SqlMachine, 11–14 Jobs |
| `Retire` | 1–3 Check, 4–6 entfernen, 7–9 Check, 10 SqlMachine, 11–14 Jobs | 1–9 Check, 10–18 entfernen, 19–27 Check, 28 SqlMachine, 29–32 Jobs |

Für `Retire` liegt die letzte geplante Kontrolle vor der ersten Löschung bei Schritt 3 bzw. 9. Auch für diesen begrenzten Aufruf ist `-ApproveRetire` erforderlich. Der Controller führt bei jedem weiteren Aufruf die Prüfung der bestehenden Zuordnungen und Belege ab Schritt 1 durch. Er sendet bereits zugewiesene Geräteaufträge nicht noch einmal. Ein kleinerer Wert von `-Through` macht keinen ausgeführten Schritt rückgängig und stoppt keine bereits zugestellte Richtlinie. Bis zur Abnahme sämtliche Auftragsdateien, Belege und Zuweisungen unverändert verfügbar halten.


## 4. Regelbetrieb und technische Freigabe

### 4.1 Erstaufnahme der Knoten

Bei `Install` prüft der Head nach der Installation die Netzwerkkarte über die freigegebene IP-Adresse. `Configure` wählt bei fehlender Topologie das Enterprise-Netz mit Firewall. Es belässt den Head für Benutzerjobs auf `Offline` und entfernt Zusatzrollen. Das ist der gewünschte Zustand für den SQL-berechtigten Head. Scheduler und Management bleiben aktiv. Das Skript hinterlegt das Installationskonto, wenn dieses noch fehlt, deaktiviert die Wiederverwendung von Jobanmeldedaten und prüft die direkte HPC-Rolle des Jobkontos.

Nach der Installation der Computes prüft `Join` das vollständige Scheduler-Inventar. Ein zusätzlicher Rechner, eine falsche Domäne oder abweichende Adressen blockieren die Freigabe. Bei leerer HPC-Managementadresse muss ein eindeutiger DNS-Eintrag den vollständigen Namen bestätigen. Unzugewiesene Rechner erhalten eine neue Compute-Vorlage ohne Betriebssystemabbild. Bereits zugeordnete Knoten behalten ihre zulässige Vorlage. Die zulässigen Zustände und Vorlagennamen beschreibt die [Clusterreferenz](Cluster.md).

### 4.2 Regelprüfung eines bestehenden Clusters

`Validate` eignet sich zur Abnahme nach Wartungsarbeiten und für wiederkehrende Funktionsprüfungen. Der Plan setzt ein bereits einheitlich aktives Zertifikat und betriebsbereite Computes voraus. Er verändert keine Bindung und startet keinen Server neu. Er erzeugt echte Jobs und benötigt freie Rechenkapazität. Zeitpunkt und Wiederholungsintervall mit dem Fachbetrieb vereinbaren.

| Kontrolle | Erwarteter Befund |
|---|---|
| Jedes Mitglied | Richtige AD-Domäne und Serverrolle, eindeutige Namensauflösung, alle Firewallprofile aktiv und keine ausgenommenen Schnittstellen. |
| HPC-Installation | Alle [drei Dateien der jeweiligen Rolle](Betrieb-Setup.md) stimmen in Version `6.3.8364.0`, SHA-256 und Microsoft-Signatur mit dem Vollmedium überein. Auf dem Head laufen `HpcScheduler` und `HpcManagement`, auf Computes `HpcNodeManager`. Keine lokale Instanz `MSSQL$COMPUTECLUSTER` und kein TCP-Listener auf 9093. |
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

### Freigabe für angebundene HPC-Clients

Für einen separaten [Client](Betrieb-Client.md) die aktuelle Verbindung, die berechtigten Jobs und die eindeutige Ablehnung des zweiten Kontos am Head protokollieren. Erst dann den nächsten Wechsel starten. Vorher künftige öffentliche Vertrauenskette und Sperrlisten auf dem Client prüfen. Private Schlüssel und Operations-Aufträge bleiben auf den Clusterknoten. Nach Wechsel und Rückwechsel TLS-Partner und Jobserie erneut prüfen. Eine ungeklärte Ablehnung sperrt den nächsten Wechsel. Der Betreiber kontrolliert diesen Halt außerhalb des Clusterplans.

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

**Geltungsbereich.** Der folgende Ablauf führt einen bereits erfolgreich von A auf B umgestellten Cluster auf A zurück. Er verwendet denselben Release-Stand und die ursprüngliche Generation A. Er deinstalliert keine HPC-Rolle, stellt keine Datenbank wieder her und wechselt keine Skriptrevision. Auch das erneute Importieren derselben PFX-Datei erzeugt eine andere Generations-ID und ersetzt die frühere Quittung nicht. Für ein abgebrochenes Umschalten zuerst Abschnitt 8.4 verwenden.

**Schritt 1 – Rückkehr freigeben.** Das HPC-Team sperrt neue Benutzerarbeit und kontrolliert laufende und wartende Jobs. Der MCM-Verantwortliche bestätigt den letzten erfolgreich abgeschlossenen Wechsel auf B und schließt offene Ausführungen aus. Das PKI-Team vergleicht die beiden öffentlichen Zertifikatsidentitäten mit dem Änderungsauftrag. A muss über das Wartungsfenster hinaus die geforderte Mindestrestlaufzeit erfüllen. Weder ein entfernter Schlüssel noch ein Sperrvermerk lassen sich durch das Zurücksetzen des Thumbprints beheben. Das Wartungsfenster muss den erneuten Neustart **jedes** Servers abdecken.

**Schritt 2 – Die Richtung aus dem ursprünglichen Wechsel ableiten.** In PowerShell 7.4 oder neuer die geprüfte Management-Revision gemäß Abschnitt 4 im [Handbuch Management](Betrieb-Management.md) laden. Den folgenden Leseblock später auch in der Windows-PowerShell-Sitzung des MCM-Betreibers ausführen. Pfad und ursprünglichen Freigabehash aus dem geschützten Archiv beziehen. Der frühere Plan dient nur als Nachweis und darf inzwischen zeitlich abgelaufen sein.

```powershell
$ErrorActionPreference = 'Stop'
. "$base\ConfigMgr\Rollout.ps1"
$stateRoot = 'D:\HpcState'
if (Test-Path -LiteralPath "$stateRoot\active.json") {
    throw 'Offenen Vorgang zuerst mit dem MCM-Team klaeren'
}
$oldPath = Read-Host 'Archivierter Rotate-Plan A nach B'
$oldHash = (Read-Host 'Damals freigegebener Plan-Hash').Trim().ToLowerInvariant()
$rotation = Read-HpcApprovedPlan $c $release $oldPath $oldHash
$savedPath = [IO.Path]::Combine($stateRoot,$rotation.Id,'accepted.json')
$record = Read-HpcJson $savedPath
if ($rotation.Mode -cne 'Rotate' -or !$record.Complete -or
    $record.Mode -cne 'Rotate' -or $record.Plan -cne $rotation.Id -or
    $record.Hash -cne $oldHash -or
    $record.Confirmed -ne $rotation.Steps.Count) {
    throw 'Urspruenglicher Wechsel nicht vollstaendig nachgewiesen'
}
$fromB = Get-HpcPublicGeneration $c $rotation.Generation
$toA = Get-HpcPublicGeneration $c $rotation.Previous
foreach ($key in 'Id','Thumbprint','LeafSha256','Source','Trust') {
    if ($record.Generation.$key -cne $fromB.$key) {
        throw 'Abschluss passt nicht zur Ausgangsgeneration B'
    }
}
$fromB | Format-List Id,Thumbprint,LeafSha256,Trust,Source
$toA   | Format-List Id,Thumbprint,LeafSha256,Trust,Source
```

Ein alter Abnahmebeleg dokumentiert den damaligen Stand. Er sagt nichts über spätere Änderungen aus. Prüfen, ob seitdem ein weiterer Wechsel, eine Ausmusterung oder eine manuelle Reparatur stattgefunden hat. Vor der Freigabe die aktuellen Bindungen aus Abschnitt 8.2 und den Schlüsselbestand auf allen Geräten mit den angezeigten Werten vergleichen. Wenn inzwischen eine andere Release-Version im Einsatz ist, müssen beide Generationen und die Vertrauenskette unter der aktuellen Richtlinie neu bewertet werden. Den archivierten Plan dabei unverändert lassen.

**Schritt 3 – Einen neuen Rückwechsel beauftragen.** In derselben PowerShell-7-Sitzung die Rollen genau einmal vertauschen. Die Vorschau erzeugt noch keine Dateien. Den Vorschauplan und dessen zufällige IDs nicht als Ausführungsplan verwenden.

```powershell
. "$base\Management\Orders.ps1"
$generation = $null
$mode = 'Rollback'
$target = $toA
$previous = $fromB
$preview = New-HpcPlan $c $release $mode $target $previous
$preview.Steps | Select-Object Node,Action,Reboot,
    @{Name='Zertifikat';Expression={$_.Generation.Thumbprint}}
```

Jetzt mit genau diesen Variablen gemäß Abschnitt 6.2 des [Management-Handbuchs](Betrieb-Management.md) die signierten Aufträge über `New-HpcOrders` ausgeben. Der Aufrufer benötigt den Auftragssignierer, die öffentlichen Empfängerzertifikate sowie die Setup- und Jobanmeldedaten. Es wird kein PFX übertragen. Die prüfende Stelle bestätigt gemäß Abschnitt 6.3 die **neue** Plandatei mit neuem Hash und eigenem Zeitfenster. Sie muss im Kopf des Rollback-Plans `Generation=A` und `Previous=B` sehen. Die erste Gruppe `Check` prüft B, die folgenden `Test`-Aktionen prüfen A.

**Schritt 4 – Zuerst nur die Vorprüfung zuweisen.** In Windows PowerShell 5.1 x64 als MCM-Betreiber die geprüfte Management-Revision und den Leseblock aus Schritt 2 laden. Dann in Abschnitt 3.1 den **neuen** Rückwechselplan mit seinem freigegebenen Hash prüfen. Aus Abschnitt 3.2 nur die Definition von `$rollout` übernehmen. Den dortigen vollständigen Aufruf auslassen. Die folgende Prüfung vergleicht beide Richtungen mit dem archivierten Plan.

```powershell
if ($plan.Mode -cne 'Rollback' -or $rollout.JournalRoot -ine $stateRoot) {
    throw 'Anderer Modus oder Journalpfad'
}
foreach ($key in 'Id','Thumbprint','LeafSha256','Source','Trust') {
    if ($plan.Generation.$key -cne $toA.$key -or
        $plan.Previous.$key -cne $fromB.$key) {
        throw 'Falsche Richtung oder andere Generation'
    }
}
$beforeDrain = 2 * (1 + $c.Computes.Count)
if ($plan.Steps[$beforeDrain].Action -cne 'Drain') {
    throw 'Unerwartete Schrittfolge'
}
$preflight = Invoke-HpcRollout @rollout -Through $beforeDrain
if ($preflight.Complete -or $preflight.Confirmed -ne $beforeDrain) {
    throw 'Vorpruefung nicht eindeutig abgeschlossen'
}
$preflight | Format-List Plan,Mode,Confirmed,Complete
```

Bei zwei Computes muss `Confirmed=6` erscheinen, bei acht Computes `Confirmed=18`. `Complete=False` ist hier beabsichtigt. Die nächste, noch nicht zugewiesene Zeile ist `Drain`. Der Prüfwert in `$preflight.Generation` bezeichnet das **Ziel** A. Aktiv ist weiterhin B. Bei fehlgeschlagener Vorprüfung den offenen Plan gemäß Abschnitt 8 behandeln. Die Prüfung umfasst keine automatische Rücknahme dieses Plans.

**Schritt 5 – Wechsel und Neustarts freigeben.** Erst nach Prüfung dieser Belege, des verbleibenden Zeitfensters und der Warteschlange bis einschließlich `SqlMachine` fortfahren. Der Aufruf setzt die Computes offline und führt die vollständige Umschaltung auf A durch. Der Head wechselt zuletzt. Die erneute Benutzerfreigabe bleibt zurückgestellt.

```powershell
$beforeResume = 4 * (1 + $c.Computes.Count) + 2
if ($plan.Steps[$beforeResume].Action -cne 'Resume') {
    throw 'Unerwartete Schrittfolge'
}
$switched = Invoke-HpcRollout @rollout -Through $beforeResume
if ($switched.Complete -or $switched.Confirmed -ne $beforeResume) {
    throw 'Umschaltung nicht eindeutig abgeschlossen'
}
$switched | Format-List Plan,Confirmed,Complete,Generation
```

Bei 1+2 muss die Bestätigung bis Schritt 14 vorliegen, bei 1+8 bis Schritt 38. Zu jeder Umschaltung müssen die geänderte Bootzeit und die Zielgeneration A passen. Nach den anschließenden `Check`-Aktionen auf allen Mitgliedern muss die Maschinenprobe sieben Datenbanken bestätigen. Bei Widersprüchen keine weiteren Zuweisungen freigeben.

**Schritt 6 – Computes und Testjobs freigeben.** Die Benutzerannahme weiterhin geschlossen halten und sicherstellen, dass keine fremden Jobs auf freie Ressourcen warten. Den identischen Auftrag ohne Begrenzung abschließen.

```powershell
$final = Invoke-HpcRollout @rollout
if (!$final.Complete -or $final.Confirmed -ne $plan.Steps.Count -or
    $final.Generation.Id -cne $toA.Id -or
    $final.JobIds.Count -ne ($c.Computes.Count + 3)) {
    throw 'Rueckwechsel noch nicht abgenommen'
}
$final | Format-List Plan,Mode,Generation,Confirmed,JobIds,Checked
```

Erst nach Prüfung von `accepted.json` und der drei Sichten in Abschnitt 7 die Benutzerarbeit freigeben. Es müssen 19 bzw. 43 Geräteaktionen und die Ergebnisse aus Abschnitt 4.3 vorliegen. Generation B bleibt lokal erhalten. Über ihre weitere Verwendung, einen Widerruf oder die spätere Ausmusterung entscheidet das PKI-Team mit dem Betrieb in einem separaten Vorgang.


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
| Rechner neu gestartet, Verifikation fehlt | `smsts.log`, `CcmExec`, Netlogon, Domänenkanal und lokalen `<Schritt-ID>.restart`-Marker vergleichen. `Verify` verlangt die ursprünglichen Marker `<ID>.Execute` und `<ID>.restart`. Fehlercodes siehe [Setup, Abschnitt 8.4](Betrieb-Setup.md). Keine neue Tasksequenz unter anderer ID als Ersatz anlegen. |
| Worker beendet sich mit Fehler | Unter `%ProgramData%\HPC-Operations` die Datei `Hpc-<Schritt-ID>-<Phase>.failure` prüfen, sofern vorhanden. Sie nennt Datei, Zeile und Fehlertyp. Anmelderechte, effektive Gruppenrichtlinien und Aufgabenplanung prüfen. Keine Anforderungsdateien entschlüsseln oder weitergeben. |
| Blatt vorhanden, Staging unvollständig | Quittung, Thumbprint, DER-Hash, Label und Schlüsselcontainer prüfen. Bei unklarer Eigentümerschaft keine automatische Übernahme oder Löschung. Die PKI muss den Bestand abgleichen. |
| CA-Prüfung schlägt fehl | Systemzeit, Wurzel, Zwischenstellen, Ausstellerfreigabe und Sperrinformationen im ausführenden Kontext prüfen. Das Endzertifikat einer CA nicht in den Stammspeicher importieren. |
| `Drain` bleibt stehen | Laufende Arbeit identifizieren und mit dem Auftraggeber klären. Der Zustandswechsel wartet bis zu zehn Minuten. `Resume` während `Draining` ist gesperrt. Kein erzwungener Abbruch fremder Jobs. |
| Unterschiedliche Generationen auf verschiedenen Knoten | Kein `Resume` und kein pauschaler Rückwechsel. Prüfen, ob der ursprüngliche Plan noch eindeutig fortsetzbar ist. Andernfalls gemeinsam mit HPC- und PKI-Verantwortlichen je Knoten den sicheren Zielzustand festlegen und die Reparatur separat freigeben. |
| Unterschiedliche Bindungen auf demselben Knoten | Beide Zertifikate und Schlüssel erhalten. 64-Bit- und belegte 32-Bit-Werte sowie am Head die zentrale Bindung sichern. Die reguläre Umschaltung lehnt diesen Zustand ab. Keine isolierte Registry-Änderung auf Verdacht. |
| Jobs nach `Resume` fehlerhaft | Benutzerfreigabe zurückhalten. Den Scheduler kontrolliert wieder für Benutzerarbeit sperren. Über die [Jobdiagnose](Cluster.md) Job-ID, Ziel, `RunAsUser`, tatsächliche Identität und Exitcode vergleichen. |
| `Retire` teilweise abgeschlossen | Pro Mitglied die Maschinenablagen `My` und `Root`, den Schlüsselcontainer und die Quittung abgleichen. Verbliebene Objekte nur nach gesonderter Freigabe bereinigen. Ein allgemeiner Rückwechsel ist nach Teilentfernung nicht mehr gesichert. |

Nach einer manuellen Wiederherstellung müssen alle Mitglieder wieder eine eindeutige, gültige Generation verwenden. Offene Zuweisungen und Journalzustände zuerst klären. Die Rückkehr in den Benutzerbetrieb setzt die vollständige technische Prüfung einschließlich Jobabnahme voraus.

### 8.4 Recovery nach einem unterbrochenen Wechsel

**Zuerst den Zustand sichern.** Die Freigabe für Benutzerarbeit bleibt gesperrt. Der MCM-Betreiber ermittelt die zuletzt zugewiesene Schritt-ID und prüft auf der Site, ob der Client noch ausführt, wartet oder einen endgültigen Fehler gemeldet hat. Der HPC-Betrieb dokumentiert je Knoten den tatsächlichen Scheduler-Zustand, die aktiven Thumbprints, die lokale Bootzeit und die verfügbaren Schlüssel. Das PKI-Team bestätigt Gültigkeit und Vertrauensstatus beider Generationen. Der Datenbankbetrieb bewertet die SQL-Prüfungen des Heads. Bei einem Sicherheitsverdacht entscheidet zusätzlich die zuständige Sicherheitsstelle über die weitere Verwendung beider Schlüssel.

**Fall A – Nur die Beobachtung ist ausgefallen.** Die ursprüngliche Zuweisung ist eindeutig, die Site bestätigt keinen endgültigen Fehler und der Plan ist noch gültig. Sind Client, Richtlinie und die unveränderten Auftragsdaten verfügbar, die originale Tasksequenz abschließen lassen. Anschließend den identischen Rollout mit demselben Journal fortsetzen. Für die isolierte Kontrolle nur bis zur zuletzt bereits zugewiesenen Zeile gehen. Die folgende Abfrage verlangt den zugehörigen Eintrag `.assignment` und gleicht ihn mit `.intent` ab. Bei fehlender Zuordnung zuerst den Provider und Abschnitt 8.1 prüfen.

```powershell
$entry = Read-Host 'Nummer der bereits zugewiesenen Aktion'
$number = [int]$entry
if ($number -lt 1 -or $number -gt $plan.Steps.Count) {
    throw 'Ungueltige Nummer'
}
$item = $plan.Steps[$number - 1]
$dir = Join-Path $rollout.JournalRoot $plan.Id
$intent = Read-HpcJson (Join-Path $dir "$($item.Id).intent")
$assigned = Read-HpcJson (Join-Path $dir "$($item.Id).assignment")
if ($intent.Id -cne $item.Id -or $intent.Node -cne $item.Node -or
    $assigned.Sequence -cne $intent.Sequence) {
    throw 'Ungeklaerte Zuordnung'
}
$item | Format-List Node,Id,Action,Reboot
$assigned | Format-List Sequence,Deployment
```

Mit der Anzeige aus **Überwachung → Bereitstellungen** vergleichen. Für jede frühere Zeile müssen die vollständigen Journaleinträge und ursprünglichen Zuweisungen intakt sein. Nur dann mit `Invoke-HpcRollout @rollout -Through $number` den Status bis zu dieser Stelle erneut prüfen. Der Befehl kann bei fehlender Startabsicht neue Zuweisungen auslösen. Er ist deshalb kein reiner Lesebefehl. Für `Retire` bleibt zusätzlich `-ApproveRetire` erforderlich. Bei einem regulären, geplanten Halt gemäß Abschnitt 3.4 direkt mit dem nächsten genehmigten Haltepunkt fortfahren.

**Fall B – Die Aktion ist fehlgeschlagen oder ihre Wirkung ist unklar.** Auf dem Ziel die Dateinamen unter `%ProgramData%\HPC-Operations` mit `smsts.log` abgleichen. Nur der vollständige Beleg samt passendem Providerstatus erlaubt die Annahme.

| Fund auf dem Server | Aussage und Entscheidung |
|---|---|
| Keine Datei `<ID>.Execute` | Die lokale Phase ist nicht nachgewiesen. Zuweisung, Richtlinie, Cache und Signatur prüfen. Bei `Stage` kann der vorgelagerte Schritt `Install tools` bereits ausgeführt sein. |
| `<ID>.Execute` vorhanden, keine Abschlussdatei | Die Phase wurde beansprucht. Sie kann vor, während oder nach einer Änderung unterbrochen worden sein. Livezustand und Worker-Protokoll abgleichen. Kein zweiter Start. |
| `<ID>.restart` | `Switch` hat den Vorzustand der Bootzeit gespeichert. Die Bindung kann bereits geändert sein. Die native Fortsetzung derselben Tasksequenz beobachten. |
| `<ID>.Verify` ohne `<ID>.json` | Die Verifikation wurde begonnen. Sie ist nicht erneut unter derselben ID ausführbar. Dienste, Bootzeit und Bindungen vor einer gesonderten Reparatur prüfen. |
| `<ID>.json` nur lokal | Ein lokales Ergebnis liegt vor. Übertragung, ACLs und MCM-Endstatus abgleichen. Keinen Ersatzbeleg auf der Freigabe erzeugen und keine Quittung nachtragen. |

Bei einem gescheiterten Wechsel von A nach B entscheidet der erreichte Zustand über die Wiederherstellung. Bei einem unterbrochenen Rückwechsel sind A und B in dieser Tabelle zu vertauschen.

| Erreichter Zustand | Nächster sicherer Schritt |
|---|---|
| `Check` oder `Test` scheitert vor Drain | Bindungen auf A nachweisen. Laufzeit, Schlüssel, Quittungen, DNS und Vertrauen prüfen. Der abgelehnte Wechsel benötigt keinen Gegenwechsel. Eine Fortsetzung der Benutzerarbeit setzt eine gesonderte Bewertung des intakten Ausgangszustands voraus. |
| `Drain` scheitert, noch kein Switch | Warteschlange und Zustände aller Computes erfassen. Bereits offline gesetzte Mitglieder berücksichtigen. Laufende Arbeit auslaufen lassen. Solange ein Compute `Draining` meldet, keine Wiederaufnahme erzwingen. |
| CN01 läuft mit B, CN02 und Head mit A | Computes offline halten. Erfolgreich verifizierte Schritte und den ausstehenden Schritt vergleichen. Bei reinem Beobachtungsverlust Fall A anwenden. Bei endgültigem Fehler gemeinsam ein einheitliches Wiederherstellungsziel festlegen. Ein allgemeiner Rollback-Plan fordert überall B und scheitert hier. |
| Alle Computes auf B, Head noch auf A | Head auf unerledigte Neustartphase, SQL-Zugriff und Scheduler-Erreichbarkeit prüfen. Nur die ursprüngliche eindeutige Fortsetzung darf den bereits zugewiesenen Schritt abschließen. Sonst Eskalation vor jeder weiteren Änderung. |
| Head meldet unterschiedliche lokale und zentrale Werte | Umstellung kann nach der Änderung der Clustereigenschaft abgebrochen sein. Beide Schlüssel erhalten, lokale Registry-Werte und Scheduler-Sicht getrennt sichern. Die zentrale Sicht bei Nichterreichbarkeit als unbekannt führen. Reparatur mit HPC-Spezialisten separat planen. |
| Alle auf B, aber `Check` oder `SqlMachine` fehlgeschlagen | Computes offline halten. Dienstzustände und beide SQL-Identitäten abgleichen. SQL- oder Dienstfehler zuerst behandeln. Eine einheitliche Bindung allein belegt keine vollständige Abnahme. |
| `Resume` teilweise erfolgt oder Jobprüfung gescheitert | Den produktiven Zugang geschlossen halten. Bereits online befindliche Geräte und laufende Jobs erfassen. Betriebszustand unter Kontrolle des HPC-Teams stabilisieren. Eine offene fehlgeschlagene Zuweisung kann kein neuer Rollback-Plan verdrängen. |
| A durch `Retire` ganz oder teilweise entfernt | Die Quittung enthält keinen privaten Schlüssel. Sie kann A nicht wiederherstellen. B erhalten und prüfen. Fehlt eine belastbare Wiederherstellungsoption, einen neuen, gesondert genehmigten Zertifikatswechsel auf eine sichere Generation vorbereiten. |

Wenn die Scheduler-Abfrage in Abschnitt 8.2 fehlschlägt, können die lokalen Bindungen in Windows PowerShell 5.1 x64 weiterhin **lesend** erfasst werden. Ein fehlender 32-Bit-Wert ist nur dann unauffällig, wenn diese Ansicht zuvor ebenfalls nicht belegt war. Die Abfrage ersetzt keinen Nachweis der zentralen Clustereigenschaft.

```powershell
$ErrorActionPreference = 'Stop'
foreach ($keyPath in 'HKLM:\SOFTWARE\Microsoft\HPC',
                     'HKLM:\SOFTWARE\WOW6432Node\Microsoft\HPC') {
    $present = Test-Path -LiteralPath $keyPath
    $value = $null
    if ($present) {
        $value = (Get-Item -LiteralPath $keyPath).GetValue('SSLThumbprint')
    }
    [pscustomobject]@{
        Rechner = $env:COMPUTERNAME
        Pfad = $keyPath
        Vorhanden = $present
        SSLThumbprint = $value
    }
}
Get-Service -Name 'Hpc*' | Select-Object Name,Status
(Get-CimInstance Win32_OperatingSystem).LastBootUpTime.ToUniversalTime()
```

**Fall C – Keine reguläre Fortsetzung möglich.** Das betrifft insbesondere abgelaufene Aufträge, endgültige Fehler, beschädigte Journale und widersprüchliche Bindungen. Die MCM-Verantwortlichen müssen weitere Ausführung der alten Bereitstellung ausschließen und bereits empfangene Richtlinien auf dem Client berücksichtigen. Der Änderungsverantwortliche dokumentiert die nachgewiesenen Auswirkungen und lässt eine konkrete Reparatur oder eine konsistente Wiederherstellung genehmigen. Bei unklarer Bindung oder fehlendem Schlüssel den HPC- und PKI-Support hinzuziehen. Die Standortverfahren für gesicherte Schlüssel, Systemzustände und SQL-Daten müssen zueinander passen. Eine isolierte Rücksicherung eines einzigen Rechners kann den Widerspruch vergrößern.

**Grenze des Pakets.** Es gibt keinen Befehl zum Abbrechen und Freigeben eines gescheiterten Plans. Ein zurückgebliebenes `active.json` sperrt auch einen neuen `Validate`- oder `Rollback`-Plan. Selbst wenn `accepted.json` bereits geschrieben wurde, kann ein Abbruch vor dem Entfernen von `active.json` eine Klärung erfordern. Die Paketverantwortlichen müssen den betroffenen Journalzustand gesondert untersuchen und das weitere Verfahren freigeben. Bis zur Klärung weder Journaldateien löschen oder bearbeiten noch auf einen anderen Journalpfad wechseln.

**Rückkehr in den Betrieb.** Nach einer gesonderten Reparatur müssen alle Mitglieder dieselbe freigegebene Generation nachweisen. Die Computes müssen unter gesperrtem Benutzerzugang wieder betriebsbereit sein. Nach Klärung der früheren Zuweisungen und Auflösung des offenen Vorgangs durch das zuständige Team einen neuen `Validate`-Plan mit SQL- und Jobabnahme durchführen. Erst danach die Benutzerarbeit freigeben. Eine Wiederherstellung im Störungsfall und ein planmäßiger Rückwechsel sind getrennt zu protokollieren.


## 9. Prüfumfang des Pakets

Aus dem Quellverzeichnis `sccm` lassen sich die [lokalen Tests](../tests/Run.ps1) in einer eigenen PowerShell-7.4-Sitzung ausführen.

```powershell
pwsh -NoLogo -NoProfile -File .\tests\Run.ps1
```

Die [Zertifikatstests](../tests/NodeCert.Tests.ps1) prüfen unter anderem Profile und Signaturen. Die [Cluster-Tests](../tests/Cluster.Tests.ps1) simulieren Scheduler, Mitglieder und Aufgabenausgaben für zwei und acht Computes. Die [Belegtests](../tests/Receipt.Tests.ps1) prüfen die Übergabe aus der Laufzeitsteuerung, Bootnachweise und die Ablehnung fehlerhafter oder mehrfach verwendeter Jobdaten.

Die [Ergebnisse im MCM-Labor](https://github.com/slawak/hpc-azure/blob/2717840293c8cf4de9f604dc09ad84215ee70a24/docs/experiment-logs/20261221-08/jobs.csv) zeigen vor und nach dem Wechsel auf ein neues CA-Zertifikat je sieben Jobs und 45 Tasks. Das Labor prüfte die gezielten Jobs pro Generation zweimal. In diesem Paket sind es bei zwei Computes je Abnahme fünf Jobs und 43 Tasks einschließlich einer Runde gezielter Jobs. Die [Kontrollpunkte](https://github.com/slawak/hpc-azure/blob/2717840293c8cf4de9f604dc09ad84215ee70a24/docs/experiment-logs/20261221-08/checkpoints.md) belegen den Wechsel beider Computes und des Heads einschließlich SQL-Zugriff unter dem Computerkonto. Rückwechsel, externe Zertifikate und Ausmusterung müssen mit dem signierten Paket gesondert nach dem [Abnahmeplan](Run10.md) nachgewiesen werden.
