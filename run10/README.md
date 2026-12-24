# Lauf 10 · gemeinsame Funktionsabnahme

Lauf 10 bündelt die geplanten Läufe 10 und 11. Ein Folgelauf ist nur für offene Befunde vorgesehen. Leistung, Last und Skalierung werden vor Ort geprüft. Lauf 12 entfällt.

**Stand der Implementierung.** Der Controller, die Paketbefehle und die Auswertung sind offline testbar. Die reale Windows- und Azure-Abnahme steht aus. Für den produktiven Start fehlen die standortspezifische PKI- und Wiederherstellungsanbindung sowie die tatsächlichen Medien und Schlüssel. Der Controller erwartet dafür ein geprüftes Standortmodul. Das Repository allein erzeugt noch kein vollständig lauffähiges Neun-VM-Labor. Bei fehlender Anbindung bricht der Start vor Terraform ab.

| Phase | Automatischer Ablauf | Zeitansatz |
|---|---|---:|
| 10A | Inventar, Domäne und Konten, Site H08 mit sechs verwalteten Clients, SQL-TLS und sieben leere Datenbanken. Das Standortmodul richtet Enterprise-CA, Schlüssel und Paketquellen ein. | 4–6 h |
| 10B | Drei Serverpakete veröffentlichen, A installieren, B vorbereiten und aktivieren, auf A zurückwechseln, wieder B aktivieren. Pläne 01–05. | 6–8 h |
| 10C | CL01 einmal installieren, B prüfen, externes C bereitstellen und prüfen. Pläne 06–08. | 4–6 h |
| 10D | Externe CSR-Antwort D und vorinstalliertes E prüfen, A stilllegen. Pläne 09–13. Vollständiges Clusterjournal nach WSL übertragen und unabhängig prüfen. | 4–6 h |
| 10E | Isolierte Fehler- und Wiederherstellungsproben, Export, Abbau auch nach einem Fehler. | 5–8 h |

Planung 23–34 Stunden, Ziel 36 Stunden mit Abbau. Die [Lease und der unabhängige Timer](../mcm/agent/access/Access.md#lauf-10) sind auf 48 Stunden festgelegt. Die Löschung kann bei Azure länger dauern. Der Controller prüft die verbleibende Zeit und die Kostenschätzung vor jeder Phase und hält mindestens zwei Stunden vor dem Zugangsende für den Abbau frei. Es gibt keine automatische Nachbewilligung. Der Kostenvergleich verwendet die bestätigte Stundenrate, keine Live-Abrechnung. Der volle 48-Stunden-Zeitraum einschließlich Reserve muss vorab gedeckt sein.

## Vor dem Start

1. Die [geprüfte Version](../docs/Releases.md) auspacken. [Sandbox und Provider](../mcm/agent/sandbox/Sandbox.md) einrichten. Für den Betrieb die veröffentlichten, schreibgeschützten Quellen benutzen. Die Paketmedien werden separat geprüft.
2. Die [Standortanbindung](#standortanbindung) vorbereiten. Insbesondere müssen die Wiederherstellung und die unabhängige Ausfallprobe vor dem Start verfügbar sein. Keine private Datei im Git-Arbeitsbereich ablegen.
3. Im Betreiberterminal [Lauf 10 bis einschließlich Audit](../mcm/agent/access/Access.md#lauf-10) ausführen. Die folgenden Befehle verwenden die dabei erzeugten Variablen. Der Betreiber genehmigt ausschließlich den Rückbau des selbstsignierten A, die isolierten Proben und den Abbau dieses Labors. Den SHA-256-Wert des geprüften Standortmoduls getrennt beziehen.

```powershell
./run10/Register-Run10Integration.ps1 -ModulePath $privateModule -ModuleSha256 $approvedDigest `
    -ConfirmLab $issued.LabId -RetireSelfSignedA -IsolatedFailureTests -DestroyOnExit
codex sandbox -C $agentRepo -P hpc-mcm -- @run -Action Check
codex sandbox -C $agentRepo -P hpc-mcm -- @run -Action Run10 -ConfirmLab $issued.LabId
```

Der [Controller](Controller.ps1) startet mit einer leeren Laborgruppe. Der einzige Aufruf steuert alle fünf Phasen. Der Ausführungszeitpunkt jedes Plans bestimmt dessen Gültigkeit. Die Ausgabe aller Aufträge im Voraus ist ausgeschlossen. Die Laufzeit pro Plan beträgt zwei bis sechs Stunden. Die Sandbox kann den Löschtermin und die Rollen nicht ändern. Der Agent startet weder eine zweite Zuweisung noch einen weiteren Installer bei ungewissem Gastzustand. Ein Fehler beendet die Abnahme und startet die Bereinigung. Bei einem harten Prozessabbruch bleibt der unabhängige Timer zuständig. Ein Neustart des gesamten Controllers auf einem belegten Arbeitsbereich ist gesperrt.

## Standortanbindung

Das eigene Modul `Run10.psm1` ist **vertrauenswürdiger Betreiber-Code** und läuft mit den Rechten des Agenten. Es hat Zugriff auf die Laboranmeldedaten. Es wird aus der schreibgeschützten Übergabe mit Bindung an Labor, Lauf und SHA-256 geladen. Es braucht keine Graph-Rechte und darf kein produktives System ansprechen. Die WSL-Sandbox erreicht nur ARM und Entra. Gastaktionen erfolgen über die VM-Verwaltung im genehmigten Labor. Die Registrierung führt das Modul nicht aus. Drei exportierte Funktionen sind erforderlich.

| Funktion | Verpflichtung |
|---|---|
| `Test-Run10Dependencies -Manifest $Manifest -Paths $Paths` | Vor Plan und Apply die genehmigten Quellen, Zeitfenster, externe PKI und isolierten Testmöglichkeiten prüfen. Bei Erfolg genau ein Objekt mit booleschem `ready=$true` zurückgeben. |
| `Initialize-Run10Dependencies -Context $Context` | Nach Aufbau der Domäne, Site und Datenbanken die Windows-Vorbedingungen unten herstellen. Das Ergebnis von [Initialize-Run10Station](PrepareStation.md) mit `ready`, `RunId`, `ApprovalSha256`, `ClusterSha256` und `ClientApprovalSha256` zurückgeben. |
| `Invoke-Run10Trial -Context $Context -Name $Name` | Die bezeichnete Probe auf einem isolierten, wiederherstellbaren Stand ausführen und ihre bereinigten Originalbelege außerhalb der VMs sichern. Genau ein Objekt mit `ready=$true`, `Isolated=$true`, `RunId`, `Name`, `Outcome` und `EvidenceSha256` zurückgeben. Das Ergebnis muss der jeweiligen Beobachtung entsprechen. |

Für die zweite Funktion gelten folgende Übergabepunkte.

- CA01 wird als Domänenmitglied bereitgestellt. AD CS, die eingeschränkte automatische Vorlage für B, veröffentlichte Sperrlisten und die Zertifikate für Empfänger, Codesignatur und Aufträge muss die Standortintegration bereitstellen. Externes PFX C, CA-Antwort D und das auf den drei Rechnern vorinstallierte E bleiben getrennte Verfahren. Der Agent erhält keine Rechte zur Änderung einer produktiven CA.
- Auf OPS01 die PowerShell-7-Laufzeit und die MCM-Konsole einrichten. Die [Vorbereitung](PrepareStation.md) benötigt die unter `C:\Program Files\Hpc08Agent` abgelegten Quellen, das geprüfte Medium und die Eingaben des Standorts. Der Controller öffnet die feste Paketquelle `\\CM01.hpc.test\HpcPackages$` vor dem Aufruf des Standortmoduls. OPS01 fragt CM01 über DCOM ab. Die zusätzlichen Firewallregeln für RPC und WMI auf CM01 sind auf OPS01 und das Domänenprofil begrenzt.
- Vor der Rückgabe müssen die Herausgeber auf den Zielrechnern als vertrauenswürdig eingerichtet und die Stapelanmeldung für die Prüfkonten auf den jeweiligen Testrechnern erlaubt sein.

Der [Controller](Provision.ps1) übernimmt den Schreibentzug nach dem Build auch bei einem Fehler. Er richtet nach erfolgreichem Build den [geschützten Austausch](PrepareShares.md) ein und prüft auf CL01 und HN01 die [Benutzeranmeldung und die signierten Skripte](PrepareClient.md). Diese Schritte im Standortmodul nicht wiederholen. Die Anmeldedaten werden für jeden Gast separat mit dessen bei der Domänenaufnahme geprüftem Zertifikat verschlüsselt. HN01 vergleicht die Berichte mit dem Scheduler und prüft das Fehlen eines Jobs beim abgewiesenen Konto.

### Belege der Fehlerproben

Für jeden Aufruf von `Invoke-Run10Trial` legt das Standortmodul eine neue UTF-8-Datei `Proof-<Name>.json` unter `$Context.Results` ab. Nur der Eigentümer hat Zugriff. Die maximale Größe beträgt 8192 Byte. `EvidenceSha256` muss dem SHA-256 der Datei in kleinen Hex-Zeichen entsprechen. Das [Prüfskript](TrialEvidence.ps1) vergleicht die tatsächlichen Messwerte je Probe, einschließlich Datentyp und Anzahl der Felder. Die Originalprotokolle verbleiben am getrennten geschützten Speicherort des Betreibers.

| Feld | Inhalt |
|---|---|
| `Name` und `RunId` | Zugewiesene Probe und Lauf-ID |
| `FixtureId` | Separate 32-stellige Hex-ID des isolierten Prüfstands |
| `LogSha256` | SHA-256 des gesicherten Originalprotokolls in kleinen Hex-Zeichen |
| `Observed` | Aus dem Originalprotokoll ermittelte Werte gemäß `Get-Run10Observation`. Beispielsweise verlangt `Controller` die bestätigte Unterbrechung, genau eine Zuweisung und die erfolgreiche Verifikation. |

## Abnahme und Fehlerproben

Der [Prüfplan](../sccm/docs/Run10.md) spezifiziert Zertifikate und Gerätebelege. Der Controller vergleicht jede Ausgabe mit dem erwarteten Schritt und dem freigegebenen Hash. Installation und Verteilung der Werkzeuge laufen über MCM. Zur Laufzeit verarbeiten die Knoten signierte, verschlüsselte Einzelaufträge. Die drei Erstbereitstellungen der Betriebswerkzeuge erzeugen zusätzlich je eine direkte Stage-Quittung. Daher stehen sechs MCM-Zuweisungen und 161 direkte Kommandos für 164 Planbelege. Die Installation auf OPS01 und CL01 kommt separat hinzu.

| Prüfung | Soll |
|---|---:|
| Clusterpläne / Generationen | 13 / 5 |
| Belege / Neustarts / SQL-Maschinenprüfungen | 164 / 21 / 9 |
| Clusterjobs / Tasks | 45 / 387 |
| Clientjobs / Tasks bei B, C, D und E | 20 / 172 |
| Gesamt | 65 Jobs / 559 Tasks |

Die [Fehlerfälle](Schedule.ps1) beginnen erst nach erfolgreicher Prüfung des vollständigen Archivs. Fehlerhafte Eingaben verwenden ausschließlich Testmaterial. Für Unterbrechungen ist eine isolierte Kopie oder ein überprüfter Wiederherstellungspunkt erforderlich. Die Probe AgentDown muss die Löschung eines **separaten** Probelabors belegen. Den aktiven Controller zu beenden oder seinen Timer zu verschieben würde die Abnahme verhindern. Für diese Probe keine zusätzliche Berechtigung an der Steuergruppe vergeben.

| Probe | Beobachtung |
|---|---|
| BadPfx, WrongSan, Revoked, NoKey | Import, Bindung, Kette oder Wechsel werden gezielt verweigert. |
| Tampered, Unauthorized | Geändertes Paket wird gesperrt. Abgewiesener Benutzer hinterlässt keinen Job. |
| Controller, SlowClient | Eine Zuweisung bleibt erhalten, die Verifikation gelingt nach Wiederanlauf. |
| Rotation, DamagedSetup | Konsistente Bindungen und überprüfte Installation nach Wiederherstellung. |
| HeadDown, SqlDown, AgentDown | Head und SQL werden wiederhergestellt. Der unabhängige Timer löscht das isolierte Probelabor. |

Die privaten Ergebnisse liegen unter `~/.local/state/hpc-azure-mcm/work/results-10`. Pro Phase bleiben ein eigener Bericht und Dateihashes erhalten. Das Archiv 10D enthält nur öffentliche Pläne und Belege. Das lokale Dateisystem schützt gegen andere Benutzer, der ausführende Agent kann seine eigenen Dateien weiterhin verändern. Für unabhängige Revision die Belege und Prüfsummen gesondert sichern. Nur `destroyed.json` bestätigt den geprüften leeren Terraform-Bestand. Abschließend den [Zugang entziehen und die Steuergruppe aufräumen](../mcm/agent/access/Access.md#lauf-10). Das ist Betreiberarbeit außerhalb der Agentenrolle.
