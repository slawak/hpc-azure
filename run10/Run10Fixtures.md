# Lauf 10E im Hauptlabor

Der [Betreiberprozess](operator/Invoke-Run10Operator.ps1) startet den [Beobachter](Watch-Run10Evidence.ps1) außerhalb der Sandbox. Dieser lädt eine private Kopie von [Run10Fixtures.psm1](Run10Fixtures.psm1) nach SHA-256-Prüfung. Das Modul arbeitet nur im bestätigten Labor und benötigt keine zusätzlichen VMs, Datenträgerkopien, Azure-Rollen oder Lösch-Timer.

Der Betreiber benötigt den bestehenden Azure-Zugriff auf die Laborgruppe und deren verwaltete VM-Befehle. Die Gastaktionen nutzen SYSTEM, das MCM-Konto auf OPS01, das Einrichtungskonto für die Scheduler-Abfrage auf HN01 und den bestehenden lokalen DBA auf SQL01. Die vorübergehende SQL-Administratorrolle von SYSTEM muss entzogen sein. Bei jeder Aktion prüft der Beobachter die Lease, die Gruppenmarkierungen und die VM-ID. Im Gast müssen Rechnername, Domänenstatus, Laufkennung und Windows-Identität passen. Die zulässigen Kombinationen stehen in `Get-FixtureRoute`.

## Reihenfolge und Wiederherstellung

| Aufruf des Beobachters | Voraussetzung und Wirkung |
|---|---|
| `TestRun10Fixtures` | Bindet die private Beobachterkennung an Lauf, Labor, Abonnement und Zugangsende. Die Maschinen entstehen erst nach dieser Registrierung. |
| `SaveRun10Baseline` | Prüft die archivierte Abnahme 10D, die 13 Pläne und die Job-IDs erneut. Vergleicht Freigabedatei, Clusterprofil und Zertifikat E und sichert den Grundstand vor dem Update. |
| `SaveRun10Packages` | Sichert nach dem Update den Stand mit der geänderten Revision. Erst danach darf MCM die Pakete deinstallieren. |
| `RestoreRun10Packages` | Nach bestätigter Deinstallation prüft der lokale DBA alle sieben Sicherungen der zweiten Revision gegen die extern gespeicherten Prüfsummen. Er stellt nur diese sieben HPC-Datenbanken auf SQL01 wieder her. MCM installiert anschließend Revision 2 aus den signierten Quellen. |
| `TestRun10Baseline` | Nach der MCM-Wiederherstellung prüft der Beobachter Build, Paketrevision, Clusterprofil, Clientprofil, SQL-Zugriff, Bindung und einen neuen Clientjob. |
| `InvokeRun10Fixture` | Führt genau die nächste angeforderte Probe aus. Der Name, ein einmaliger Anfrageschlüssel und die absolute Frist kommen vom Beobachter. |

Vor der SQL-Sicherung hält der Treiber die laufenden HPC-Dienste auf dem Head an. Er speichert jede der sieben Datenbanken per `COPY_ONLY` mit Prüfsumme im SQL-Sicherungsverzeichnis und prüft sie mit `RESTORE VERIFYONLY`. Er startet die zuvor laufenden Dienste auch im Fehlerfall wieder und kontrolliert den Cluster. Konfigurationskopien und Zertifikatsbelege liegen lokal in `C:\Hpc08Media\Backup-<Token>`. Private Schlüssel verlassen die jeweilige Maschine nicht. Eine verlorene VM lässt sich mit diesen lokalen Sicherungen allein nicht ersetzen.

## Einzelproben

Alle Proben verwenden dieselbe Umgebung. `Isolated` bezeichnet die Trennung von Testmaterial, Kennung und Wiederherstellungsstand je Probe. Der Treiber nimmt vor den letzten sechs Proben jeweils eine Konfigurationssicherung vor. Vor der Rotation und den beiden Dienstausfällen sichert er zusätzlich die Datenbanken.

| Name für `InvokeRun10Fixture` | Beobachtung |
|---|---|
| `BadPfx` | OPS01 prüft das freigegebene PFX zuerst mit korrektem Kennwort und anschließend mit falschem Kennwort im flüchtigen Schlüsselspeicher. Nur der spezifische Kennwortfehler ohne Import zählt. |
| `WrongSan` | CN01 verwirft eine SAN-Erweiterung mit CN03. Die aktiven Bindungen bleiben gleich. |
| `Revoked` | CL01 prüft das öffentliche Testzertifikat von CA01 online gegen die festgeschriebene Laborwurzel. Nur der eindeutige Sperrstatus zählt. |
| `NoKey` | Die Knotenprüfung verwirft eine öffentliche Kopie des aktiven Zertifikats ohne privaten Schlüssel. |
| `Tampered` | Die Integritätsprüfung sperrt eine gezielt veränderte Kopie des installierten Operations-Pakets vor der Ausführung. |
| `Unauthorized` | Der Standardbenutzer auf CL01 erhält einen eindeutigen Scheduler-Fehler. HN01 prüft unabhängig, dass kein zugehöriger Job existiert. |
| `Controller` | Ein OPS01-Prozess endet nach der MCM-Zuweisung und vor Speicherung der Deployment-ID. Der Folgeprozess findet genau diese eine Zuweisung wieder und prüft die Installation auf CN02. |
| `SlowClient` | Während einer weiteren Zuweisung ruht CcmExec auf CN02. Nach dem Wiederanlauf muss dieselbe Zuweisung erfolgreich sein. |
| `Rotation` | OPS01 unterbricht den signierten Rollback E nach D nach dem ersten Compute-Wechsel. Ein neuer Prozess setzt denselben Plan fort. Ein zweiter signierter Betriebsplan aktiviert E erneut. Alle drei Bindungen und der Cluster müssen stimmen. |
| `DamagedSetup` | CN02 sichert unter der Auftragssperre eine signierte Worker-Datei, entfernt sie, prüft die Erkennung und stellt die Datei wieder her. Danach folgen Paket- und Funktionsprüfung. |
| `HeadDown` | Der Treiber stoppt die HPC-Dienste auf HN01, bestätigt den Ausfall und startet die zuvor laufenden Dienste wieder. Ein neuer Clientjob muss erfolgreich sein. |
| `SqlDown` | SQL01 stoppt die Standardinstanz und prüft, dass der Listener ausgefallen ist. Nach dem Neustart müssen sieben Datenbanken online sein und ein neuer Clientjob muss erfolgreich sein. |

Die beiden Ausfallproben betreffen die Anwendungsdienste. Ein Ausfall des Azure-Hosts, der VM oder des Agenten gehört nicht zum Prüfumfang. Die zusätzlichen Aufträge und Neustarts aus 10E zählen getrennt von den regulären 65 Jobs und 21 Neustarts.

## Aufsicht bei einer Unterbrechung

Im privaten Betreiberverzeichnis `fixtures-<RunId>` stehen die unveränderlichen Anforderungen, Antworten, Sicherungshashes und Ergebnisse. Eine offene `.pending`-Datei kennzeichnet eine unbestätigte Änderung. Der Treiber verweigert blindes Wiederholen. Die Aufsicht gleicht in diesem Fall die letzte `.intent.json` mit dem entsprechenden verwalteten Befehl `hpc-10-<Nonce>`, den Gastdiensten und gegebenenfalls dem MCM- oder Betriebsjournal ab. Die Dateien bleiben privat. Bei unklarer Wiederherstellung ist die Probe offen. Die Aufsicht kann den Lauf kontrolliert beenden und bei gescheitertem Agentenabbau den dokumentierten manuellen Notabbau ausführen.

Der [Offline-Test](../tests/Run10Fixtures.Tests.ps1) ersetzt die Azure-Übertragung und die Hardware durch Testdaten. Die tatsächliche Ausführung von Windows-Diensten, SQL-Restore, MCM und HPC-Befehlen ist Teil der Laborabnahme.
