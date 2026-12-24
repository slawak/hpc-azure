# Lauf 10 · gemeinsame Funktionsabnahme

Lauf 10 bündelt die funktionalen Prüfungen im selben Labor. Erst nach bestandener Abnahme darf der geprüfte Stand in main. Lauf 11 ist nur bei offenen Befunden und nach separater Freigabe vorgesehen. Lauf 12 entfällt. Leistung, Last und Skalierung bleiben vor Ort.

**Die Veröffentlichung des RC startet kein Labor.** Der [Betreiberprozess](operator/Invoke-Run10Operator.ps1) trennt Vorprüfung und Start. Aufsicht bis zur bestätigten Bereinigung sicherstellen. **Es gibt keinen unabhängigen Lösch-Timer.** Die feste Lease begrenzt den Zugang. Verbliebene Azure-Ressourcen verursachen danach weiterhin Kosten. Einen eigenen Test des Agentenausfalls gibt es nicht.

## Freigegebener Umfang

| Punkte | Entscheidung |
|---|---|
| 01–04 | Bestehendes Visual-Studio-Abonnement, Sweden Central, Ausgabenlimit unverändert, nur Schätzung. Kein Zugriff auf Abrechnung oder Restguthaben. |
| 05–07a | DC01, CA01, CM01, SQL01, OPS01, CL01, HN01, CN01, CN02. 28 vCPUs und höchstens 30 gleichzeitig. Eine Umgebung. Aufbau und Abbau durch die Sandbox. Bei Ausfall manueller Notabbau. |
| 08–09 | Vorbereitete Quellen im Verzeichnis, etwa einer eingebundenen Freigabe. Private Blob-Kopien je Lauf mit befristetem Lesezugriff. Die VMs prüfen die Dateien vor der MCM-Tasksequenz. |
| 10–15 | SQL Server 2022 Evaluation, Configuration Manager 2509 Evaluation, Windows Server 2025 Datacenter mit fester Image-Version. HPC Pack 2019 Update 3, 6.3.8364.0. Temporäre Codesignatur auf OPS01. Manuell ausgelöster [RC aus dem geprüften PR](../docs/Releases.md). |
| 16–21 | Nur CA01 im Labor. Keine Unternehmens-CA und keine externe CA. Fünf Verfahren, Rollback und Stilllegung. Signierte PowerShell-Kommandos für den Betrieb. MCM verwaltet Installation, Paketupdate und Deinstallation. |
| 22–23 | Zwei signierte Paketrevisionen bei identischem HPC-Build. Update, Deinstallation, Wiederherstellung und Verifikation aller vier Pakete nach gesicherter regulärer Abnahme. |
| 24–28 | Bestehendes WSL-Profil, gesonderter Betreiberprozess, separate Startfreigabe. Keine Rechteerweiterung. Temporäre SQL-Administration zur Ersteinrichtung mit Entzug und Kontrolle auch im Fehlerfall. |
| 29–32 | Wiederanlauf nach Zustandsabgleich. Reversible Reparaturen mit belegtem Ausgangszustand. Korrekturen getrennt versionieren, prüfen und signieren. Original-RC erhalten. Bei Blockade extern entscheiden. |
| 33–38 | [Zwölf einzeln ansteuerbare Proben](Run10Fixtures.md) nach 10D, Sicherungen im Hauptlabor, keine zweite Umgebung. |
| 39–41 | Terraform Destroy, gezielte Bereinigung nachgewiesener Reste, Aufsicht für Unklarheiten. Betreiber widerruft Zugang und entfernt eigene Medienkopien, Rollen, Richtlinien und leere Laborgruppe. |
| 42–45 | Export nach jeder Phase, unabhängige Prüfung, bereinigter Bericht je Version im PR. Alle Pflichtprüfungen müssen belegt sein. |

## Zeitschranken und Schätzung

Ziel sind 36 Stunden ab Lease-Beginn. 48 Stunden ohne Verlängerung sind fest. Die Medienfreigabe umfasst die ersten zehn Stunden. Die erste Übergabe braucht mindestens acht und der Einstieg in 10A mindestens sechs Stunden Restdeckung. Für einen neuen 90-Minuten-Schritt bleiben mindestens 210 Minuten bis zum Ende des Agentenzugangs erforderlich. Ab 45 h 45 min endet die fachliche Arbeit, der Zugang endet nach 47 h 45 min. Nach Abschluss früher abbauen. Die Aufsicht behält ihren eigenen Zugang. Dienstzugriff und tatsächliche Ressourcenlöschung getrennt kontrollieren.

Die frühere [VM-Schätzung für Sweden Central](https://azure.microsoft.com/pricing/calculator/) ist ein Planungsbeispiel. Die beiden angenommenen Stundensätze gelten für alle neun VMs zusammen. Welche Konditionen tatsächlich gelten, ist offen. Die Schätzung wird weder abgefragt noch als Startbedingung eingesetzt.

| Rechenbeispiel in USD | 36 h | 48 h |
|---|---:|---:|
| VM-Annahme Dev/Test mit 1,398 USD/h | 50,33 | 67,10 |
| VM-Annahme Windows mit 2,686 USD/h | 96,70 | 128,93 |
| Grober Zuschlag für Datenträger, NAT, IP, private Medien und Datenverkehr mit angenommenen 0,40 USD/h | 14,40 | 19,20 |
| Gesamt mit diesem Zuschlag | 64,73–111,10 | 86,30–148,13 |

Für 10E sind keine zusätzlichen VMs kalkuliert. Die Sicherungen nutzen den Laborbestand. Der Zuschlag ist ein Planungswert, keine Preiszusage. Längere Aufbewahrung, ein gescheiterter Abbau oder geänderte Preise verändern den Betrag.

## Vorbereitung auf dem Betreiberrechner

1. [Geprüften RC](../docs/Releases.md) einschließlich `SOURCE.json`, `SHA256SUMS` und `hpc-azure.zip` bereitstellen, Prüfsummen und Commit unabhängig abgleichen. Nur das vollständige Archiv in einen frischen Ordner auspacken. Das kleinere Paketarchiv genügt für den Laboraufbau nicht.
2. [Sandbox und Provider-Mirror](../mcm/agent/sandbox/Sandbox.md) einrichten. Für den beaufsichtigten Lauf das geprüfte Projektprofil `hpc-mcm` als Standard nutzen. Vorher Codex-Zugang für `codex exec`, Netzwerk und dauerhaften Betrieb ohne Ruhezustand prüfen. Keine zusätzlichen privilegierten Werkzeuge oder Konnektoren für das Agentenkonto freigeben. Getrenntes Betreiberterminal mit Azure CLI anmelden. [Betreiberrechte und Leseprobe](../mcm/agent/access/Access.md#lauf-10) vorbereiten.
3. [Medienverzeichnis](../mcm/agent/Media.md) und privaten Container in einem vorhandenen Speicherkonto bereitstellen. Zugriffsrechte für Upload, Benutzerdelegation und Löschung eigener Kopien vorab klären. Der Agent erhält nur die befristeten Lese-URLs. Die Quelle bleibt erhalten.
4. Vor `-ConfirmCompatibility` die Kombination aus Windows, MCM, ADK, SQL und HPC tatsächlich prüfen und die Prüfergebnisse separat archivieren. Die Evaluation-Edition von SQL für die MCM-Site bleibt ein offener Hersteller- und Installationspunkt. Die [Microsoft-Matrix](https://learn.microsoft.com/intune/configmgr/core/plan-design/configs/support-for-sql-server-versions) und die [Lizenz- und Medienhinweise](../mcm/agent/Media.md) heranziehen. Die Schalter dokumentieren eine Betreiberbestätigung. Sie erbringen keinen Kompatibilitätsnachweis und schließen keinen Vertrag.

## Vorprüfung und separater Start

Die Beispiele verwenden private lokale Variablen. `$mediaHash` ist der unabhängig ermittelte SHA-256 von `blobs.json`. `$rc` ist der Ordner mit dem geprüften ZIP und dessen Manifest. Für einen sauberen Git-Checkout statt eines Archivs `-SourceManifest` weglassen. Die Vorprüfung schreibt nur lokal, prüft Sandbox und Mock-Provider, Medien, privaten Container, Region, Quoten und Image. Sie legt keine Azure-Ressourcen an.

```powershell
$op = './run10/operator/Invoke-Run10Operator.ps1'
$check = @{
    SubscriptionId = $subscription
    TenantId = $tenant
    Commit = $approvedCommit
    SourceManifest = "$rc/SOURCE.json"
    Directory = $mediaDirectory
    ManifestSha256 = $mediaHash
    Storage = $storage
    Container = $container
    AcceptLicenseTerms = $true
    ConfirmCompatibility = $true
    ConfirmSupervision = $true
}
$ready = & $op -Action Preflight @check
$ready | Format-List
```

Erst mit diesem gesonderten Befehl genehmigt der Betreiber Upload, Lease, Bereitstellung, Prüfungen und den anschließenden Abbau. Das Terminal offen lassen. Die Vorprüfung liefert die lokale Freigabekennung `Ticket`. Bei geändertem Stand erneut vorprüfen.

```powershell
& $op -Action Start -ConfirmTicket $ready.Ticket
```

Der Prozess bindet die Bildversion an den Lauf, erstellt den Zugang, führt das Audit aus und startet Beobachter und Sandbox. Die [Einzelbefehle zur Einrichtung und zum Entzug](../mcm/agent/access/Access.md#lauf-10) bleiben separat verfügbar. Weder Supervisor noch Agent können die Lease verlängern.

## Aufsicht und Wiederanlauf

```powershell
& $op -Action Status
```

Die Ausgabe enthält die Labor-ID. Wenn kein sicherer Fortschritt möglich ist, erscheint zusätzlich die Blockade mit der Frist als UTC-Unixzeit. In einem zweiten Betreiberterminal **genau eine** Entscheidung für diese Blockade treffen.

| Befehl | Wirkung |
|---|---|
| `& $op -Action Retry -ConfirmLab $labId` | Erneute Prüfung desselben Laufstands. Die Identität des Beobachters und alle früheren Belege müssen passen. |
| `& $op -Action Wait -ConfirmLab $labId -Reason $grund` | Nur im zwingenden Ausnahmefall begründet länger warten, maximal bis 45 h 45 min. |
| `& $op -Action Stop -ConfirmLab $labId` | Blockierten Lauf beenden und Abbau durch den Agenten einleiten. |

Der [Supervisor](operator/Supervisor.ps1) bewertet Änderungen am Journal und startet die Steuerung nach nachgewiesenem Fortschritt erneut. Ohne Fortschritt kann ein eigener Codex-Durchgang in der bestehenden Sandbox den Zustand prüfen, sichere Korrekturen vorbereiten und unabhängige Prüfungen fortsetzen. Er bekommt keinen Zugriff auf Betreiberjournal oder Betreiberkonto. [Reparaturen](Recovery.ps1) separat dokumentieren. Unklare Zuweisungen und destruktive Proben werden nicht blind wiederholt. Ein fehlgeschlagener Beobachter erfordert eine Abklärung. Regulär nach zwei Stunden ohne Antwort den Abbau einleiten. Die Arbeitsfrist gilt auch während einer Reparatur. Fällt der WSL-Rechner selbst aus, gibt es keinen automatischen Neustart aus Azure.

### Manueller Notabbau

Bei Ausfall des Supervisors zuerst verifizieren, dass kein Terraform- oder Agentenprozess mehr arbeitet. Den Laborbezug in `Status` und im Betreiberjournal mit der Azure-Gruppe abgleichen. Bereits exportierte Belege schützen. **Emergency** widerruft den Zugang und entfernt die eindeutig geprüfte Laborgruppe einschließlich ihrer Ressourcen. Diesen Befehl nur manuell bei bestätigtem Notfall ausführen.

```powershell
& $op -Action Emergency -ConfirmLab $labId
```

Für eine bereits leere Gruppe oder eine unterbrochene Abschlussbereinigung genügt `& $op -Action Cleanup -ConfirmLab $labId`. Bei einem abgebrochenen Upload vor Gruppenanlage die Kopien mit `-Action Cleanup -ConfirmTicket $ready.Ticket` bereinigen. Unklare Ressourcen oder geänderte Medien bleiben zur manuellen Prüfung stehen. Den Endzustand des tatsächlichen Abonnements und der Gruppen prüfen. Die lokale Vorprüfung ersetzt keinen realen Azure-Test.

## Abnahmematrix

| Phase | Pflichtumfang |
|---|---|
| 10A | Inventar, isolierte Domäne, eigene Labor-CA, Site H08, sechs verwaltete Clients, SQL-TLS und sieben leere Datenbanken. Signierer und vier Pakete auf OPS01. |
| 10B | A selbstsigniert installieren, B von CA01 aktivieren, auf A zurückrollen und B erneut aktivieren. Pläne 01–05. |
| 10C | Client installieren, B prüfen, laborinternes PFX C importieren, aktivieren und prüfen. Pläne 06–08. |
| 10D | CSR D mit Antwort von CA01 und vorinstalliertes E samt CL01 prüfen. A kontrolliert stilllegen. Pläne 09–13. |
| 10E | Sicherung, Paketupdate, Deinstallation, Datenwiederherstellung, erneute Installation und Funktionsnachweis. Danach zwölf Fehlerproben, Wiederherstellung und Abschlussprüfung. |

[Reguläre Abnahme](../sccm/docs/Run10.md) bis 10D mit 164 Belegen, 21 Neustarts, neun SQL-Maschinenprüfungen, 45 Clusterjobs und 20 Clientjobs, insgesamt 559 Tasks. Die 32 zusätzlichen Paketzuteilungen und Wiederherstellungstests in 10E werden separat gezählt. [PowerShell-Aufträge](../sccm/docs/Transport.md) sind immer signiert. Nur vertrauliche oder unbekannte Auftragsinhalte werden zusätzlich für den jeweiligen Empfänger verschlüsselt.

Nach jedem Plan bleibt ein lokaler Wiederanlaufstand. Nach jeder Phase kopiert der [Beobachter](Watch-Run10Evidence.ps1) den vollständigen Belegsatz in den privaten Betreiberbereich, prüft die Kopie und bestätigt den Hash. Die Belege einer laufenden Phase können bei Ausfall verloren gehen. Zur unabhängigen Nachprüfung im Betreiberterminal die Kennung aus `launch.json` verwenden.

```powershell
$archive = "$HOME/.local/state/hpc-azure-mcm-operator/evidence-$runId"
./run10/Confirm-Run10Evidence.ps1 -Results "$archive/phases" -Archive $archive -RunId $runId -Through 10E
```

Jede Änderung verlangt neue Tests für alle betroffenen und abhängigen Schritte. Frühere Belege nur mit dokumentierter Begründung zur Unabhängigkeit übernehmen. Im PR je Commit und Revision Soll, Ist, Fehler, Eingriff, Wiederholungen, verbleibende Befunde und tatsächlichen Abbau ausweisen. Keine Rohprotokolle, Schlüssel, URLs mit SAS, Zugangsdaten, internen Kennungen oder Speicherabbilder veröffentlichen. Fehlende Pflichtbelege verhindern die Abnahme. Ein erfolgreicher CI-Lauf bestätigt ausschließlich die Offline-Prüfungen.
