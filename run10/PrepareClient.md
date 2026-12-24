# Lauf 10A · Benutzerprüfungen für CL01 und HN01 vorbereiten

Der [Controller](Provision.ps1) ruft über die feste Gastaktion `Run10PrepareClient` den Helfer [PrepareClient.ps1](PrepareClient.ps1) nach der Veröffentlichung durch [PrepareStation.ps1](PrepareStation.ps1) und der Versiegelung der Paketquelle auf CM01 auf. Der Aufruf erfolgt je einmal lokal auf CL01 und HN01 unter SYSTEM in Windows PowerShell 5.1 x64. Die Rechner sind bereits Domänenmitglieder. HPC und der MCM-Client müssen für diesen Schritt noch nicht installiert sein.

## Eingaben und Berechtigungen

- `$policy.SourceRoot` enthält den unveränderten Freigabepfad der Verwaltungsstation, beispielsweise `\\CM01.hpc.test\HpcPackages$`. Der Rechnername oder eine weitere Verzeichnisebene lassen sich beim Aufruf nicht überschreiben.
- `$prepared.ClientApprovalSha256` stammt aus dem geschützten Ergebnis von OPS01. Der Controller gibt diesen Wert zusammen mit der ursprünglichen Lauf-ID an beide Ziele weiter. Der Wert muss unabhängig vom SMB-Inhalt vorliegen.
- Die Computerkonten `CL01$` und `HN01$` benötigen Lesezugriff auf `<RunId>\Probes` sowie `<RunId>\Client\UserCheck`. Das Skript liest zehn feste Dateien. Für die Wurzel der Freigabe und die übrigen Paketordner verlangt es keine Auflistung.
- Die Domäne stellt die Code-Signaturkette und den Herausgeber im Maschinenzertifikatsspeicher der vertrauenswürdigen Herausgeber bereit. Für die Prüfkonten müssen Stapelanmeldungen auf dem jeweiligen Ziel zulässig sein. Beide Konten auf CL01 sind gewöhnliche Benutzer ohne Administrationsrechte.
- Der Controller verschlüsselt die Eingaben für das jeweilige Zielgerät. `Install-Run10Probes` entschlüsselt sie lokal und übergibt die Anmeldedaten im Prozess als `PSCredential`. Klartextkennwörter und Exportdateien gehören weder in Run-Command-Quelltext noch in die Paketquelle, die Befehlszeile oder die Ergebnisse. Das lokale Skript stammt aus dem geprüften Laufzeitbestand.

## Die beiden lokalen Aufrufe

Die folgenden Beispiele zeigen die automatisch ausgeführten Aufrufe für die Prüfung der Schnittstelle. Für den regulären Laborlauf sind keine zusätzlichen Aufrufe nötig. Die gemeinsamen Eingaben gelten auf beiden Rechnern. Die Variablen werden in jeder SYSTEM-Sitzung separat bereitgestellt.

```powershell
$common = @{
    RunId = $policy.RunId
    SourceRoot = $policy.SourceRoot
    ClientApprovalSha256 = $prepared.ClientApprovalSha256
}
```

Auf CL01 werden ausschließlich `HPCLAB\hpcsubmit` und `HPCLAB\hpcdenied` übergeben.

```powershell
$result = & .\run10\PrepareClient.ps1 @common -SubmitCredential $submit -DeniedCredential $denied
```

Auf HN01 erhält das Skript ausschließlich `HPCLAB\hpcsetup` für die spätere Gegenprüfung am Scheduler.

```powershell
$result = & .\run10\PrepareClient.ps1 @common -VerifyCredential $verify
```

Der Controller prüft jedes Ergebnis vor Beginn von Phase 10B.

```powershell
if (!$result.ready -or $result.Node -cne $env:COMPUTERNAME -or
    $result.RunId -cne $policy.RunId -or
    $result.ApprovalSha256 -ine $prepared.ClientApprovalSha256) {
    throw 'Client preparation incomplete'
}
```

## Was lokal entsteht

Das Skript prüft den freigegebenen Herausgeber im Windows-Zertifikatsspeicher, die Signaturen beider Hilfsprogramme und aller fünf Kit-Skripte, das Manifest und die SHA-256-Werte einschließlich Clientprofil. Es legt unter `C:\Hpc10` ein geschütztes Zwischenverzeichnis an. Bei bereits vorhandenem Basisverzeichnis müssen Eigentümer und Berechtigungen exakt der vorgesehenen Konfiguration entsprechen.

Die Testkonten erhalten Leserechte auf das Kit und die Hilfsprogramme. Das Unterverzeichnis `Private` erhält eine eigene geschützte ACL nur für SYSTEM. Das Skript exportiert dort die Anmeldedaten mit Windows-DPAPI und prüft das erneute Laden sowie die tatsächliche Stapelanmeldung jedes Kontos durch einen kurzlebigen `whoami.exe`-Task. Erst nach allen Prüfungen benennt es das Verzeichnis nach `C:\Hpc10\<RunId>` um.

Ein vorhandenes Ziel oder eine fehlgeschlagene Kontrolle stoppt die Vorbereitung. Bei Abbruch können geschützte Zwischenstände auf dem Gast verbleiben. Diese Verzeichnisse sind vom Export ausgeschlossen und werden beim Laborabbau zusammen mit dem Gast entfernt. Der Helfer erteilt keine HPC-Rollen. [ClientTransport.ps1](ClientTransport.ps1) prüft und erteilt die Benutzerrolle für das Positivkonto auf HN01 unmittelbar vor der ersten Clientprüfung unter B.

## Abnahme und Wiederanlauf

HN01 liest die transitiven Gruppen beider Testkonten auf DC01, löst die HPC-Mitglieder zu SIDs auf und prüft die ACL der Vorlage `Default`. Eine indirekte HPC-Rolle eines Testkontos blockiert den Lauf. Eine Berechtigung auf der Vorlage allein belegt keine HPC-Mitgliedschaft. Für die Negativprobe sind eine eindeutige Ablehnung des Schedulers und die unabhängige Kontrolle auf HN01 erforderlich.

CL01 prüft unter dem Positivkonto die tatsächlich im Prozess beobachtete TLS-Gegenstelle der Scheduler-Verbindung. Der Client verlangt die sechs DNS-Namen des Labors, den freigegebenen Fingerabdruck, die unmittelbar ausstellende Laborwurzel sowie eine erfolgreiche Online-Sperrprüfung. Der Head gleicht den Blatt-Hash mit seiner aktiven Bindung ab. Der Controller vergleicht den Clientbeleg mit dem Plan und dem Beleg aus HN01. Fehlt im Prozess der TLS-Beleg, bleibt die Runde offen.

Nach einem Verbindungsverlust darf nur dieselbe Kombination aus Lauf, Rolle, Generation und Zertifikat fortgesetzt werden. Der Transport liest den Stand eines vorhandenen Tasks vor einer Fortsetzung. Bei einer laufenden Aufgabe wartet er auf das Ergebnis. Für ein bereits begonnenes Szenario prüft der Benutzerprozess den gespeicherten Auftrag und sucht mit `ReadJob` nach dem eindeutigen Namen. Eine unklare Negativprobe erfordert eine gesonderte Auswertung.
