# Lauf 10 · gemeinsame Funktionsabnahme

Lauf 10 bündelt die früheren Läufe 10 und 11. Die funktionale Abnahme verwendet einen Head und zwei Computes. Last und Skalierung bleiben der späteren Umgebung vor Ort vorbehalten. Lauf 12 entfällt.

**Umfang und Voraussetzung.** Die [Laborintegration](LabIntegration.ps1) richtet die neun VMs mit einer eigenen kurzlebigen Labor-CA ein. Unternehmens-CA, externe Aussteller und produktive Verzeichnisse sind ausgeschlossen. Vor der Bereitstellung müssen Medien, Budget, isolierte Wiederherstellungsstände und der unabhängige Prüfstand für 10E freigegeben sein. Der Treiber dieses separaten Prüfstands ist standortspezifisch. Der Simulator aus den Tests ist keine gültige Abnahme. Eine reale Windows- und Azure-Abnahme steht aus.

| Phase | Automatischer Ablauf | Zeitansatz |
|---|---|---:|
| 10A | Inventar, AD, Site H08 mit sechs verwalteten Clients, SQL-TLS und sieben leere Datenbanken. OPS01, CA01, fünf signierte Anträge einschließlich Sperrprobe, Paketbau und Anmeldeprüfung. | 4–6 h |
| 10B | Drei Serverpakete veröffentlichen, A installieren, B aktivieren, auf dasselbe A zurückwechseln, B erneut aktivieren. Pläne 01–05. | 6–8 h |
| 10C | Clientpaket einmal installieren, B prüfen, laborinternes PFX C importieren, aktivieren und prüfen. Pläne 06–08. | 4–6 h |
| 10D | CSR-Verfahren D und vorinstalliertes E samt CL01 prüfen. A kontrolliert stilllegen und alle Belege gegenprüfen. Pläne 09–13. | 4–6 h |
| 10E | 13 isolierte Fehlerproben, Originalprotokolle und Abbau. | 5–8 h |

Das Planungsziel beträgt 36 Stunden mit Abbau. Der [zeitgebundene Zugang](../mcm/agent/access/Access.md#lauf-10) endet nach 47 Stunden und 45 Minuten. Die letzte Arbeitsfrist liegt zwei Stunden davor. Ein neuer 90-Minuten-Schritt braucht mindestens 210 Minuten Restzugang. Das zehnstündige Medienfenster muss beim Start von 10A noch sechs Stunden abdecken. Die unabhängige Löschung wird nach 48 Stunden fällig. Azure kann bis zum Abschluss länger brauchen. Der Agent kann weder den Timer ändern noch den Zugang verlängern.

Vor der Freigabe den Gesamtstundensatz für die neun VMs mit 28 vCPUs einschließlich Datenträgern und Netzwerk prüfen. Der Zugang setzt die Deckung von 48,5 Stunden zuzüglich 10 Prozent Reserve voraus. Den zusätzlichen Prüfstand separat kalkulieren. Die Rechnung verwendet die bestätigten Eingaben und liest keine Abrechnung aus Azure.

## Vor dem Start

1. [Geprüfte Quellen](../docs/Releases.md) auspacken. [Sandbox und Provider](../mcm/agent/sandbox/Sandbox.md) einrichten. [Medien](../mcm/agent/Media.md) ausdrücklich mit `-Run10 -ApproveOps01Signer` registrieren. Die Blob-Variante verlangt zusätzlich das vollständige freigegebene v8364-ZIP für SQL01 und OPS01.
2. In einem Betreiberterminal den [Zugang bis einschließlich Audit](../mcm/agent/access/Access.md#lauf-10) vorbereiten. Nur die geprüfte Fassung der Laborintegration über den freigegebenen SHA-256-Wert bestätigen. Alternativ nimmt `-ModulePath` einen eigens geprüften Adapter außerhalb des Arbeitsbaums an.
3. Den unabhängigen Beobachter mit dem privaten, vorab geprüften Treiber starten. Das Terminal bis zum Ende von 10E aktiv halten. Die beiden Hashes stammen aus der jeweiligen Freigabe.

```powershell
./run10/Register-Run10Integration.ps1 -ModuleSha256 $approvedDigest `
    -ConfirmLab $issued.LabId -RetireSelfSignedA -IsolatedFailureTests -DestroyOnExit
./run10/Watch-Run10Evidence.ps1 -FixtureModule $privateFixtureModule `
    -FixtureSha256 $approvedFixtureDigest -ConfirmLab $issued.LabId
```

Nach der Bereitschaftsmeldung im schreibgeschützten Übergabeverzeichnis den Agenten mit den Variablen aus der Sandbox-Anleitung starten.

```powershell
codex sandbox -C $agentRepo -P hpc-mcm -- @run -Action Check
codex sandbox -C $agentRepo -P hpc-mcm -- @run -Action Run10 -ConfirmLab $issued.LabId
```

## Standortanbindung

Die [Laborintegration](LabIntegration.ps1) wird als `Run10.psm1` mit Bindung an Lauf, Labor und Prüfsumme veröffentlicht. `Test-Run10Dependencies` kontrolliert vor Plan und Apply die Quellen und die unabhängige Bereitschaft. `Initialize-Run10Dependencies` nutzt ausschließlich festgelegte Gastaktionen. [LabGuest.ps1](LabGuest.ps1) prüft den Microsoft-Installer von PowerShell 7 auf CA01 und OPS01, setzt die passende Site-Konsole über CM01 auf und erzeugt auf OPS01 getrennte lokale Schlüssel für Code, Auftrag und verschlüsselte Übergabe. Das Labor benötigt Zugriff auf den [freigegebenen PowerShell-Installer](https://github.com/PowerShell/PowerShell/releases/tag/v7.4.13) und den [Konsoleninstaller](https://learn.microsoft.com/en-us/intune/configmgr/core/servers/deploy/install/install-consoles) der eigenen Site.

[CA01 und OPS01](PrepareStation.md) prüfen die Anträge, das ausgestellte Profil und die neue Sperrliste. Die Zertifikate B bis E stammen von derselben Laborwurzel. Nur das zusätzliche Testzertifikat wird widerrufen. CL01, OPS01, HN01 und beide Computes prüfen gültige und widerrufene Zertifikate sowie den falschen Namen. Der Controller bindet die Blätter an die bei 10A erfassten Werte. Die [Paketquelle](PrepareShares.md) wird nach dem Build schreibgeschützt. Die [Clientprüfung](PrepareClient.md) kontrolliert die geplante Anmeldung und später das auf CL01 beobachtete Zertifikat. Richtlinien, die die Stapelanmeldung verbieten, werden nicht aufgehoben.

### Getrennter Prüfstand für 10E

Der [Beobachter](Watch-Run10Evidence.ps1) läuft außerhalb der Sandbox. Er lädt ausschließlich das vorab per SHA-256 genehmigte private PowerShell-Modul. Aus dem Arbeitsverzeichnis akzeptiert er je Phase oder Probe eine Datei mit den vier Feldern `RunId`, `Name`, `Token` und `Digest` in fester Reihenfolge der Proben. Der Agent kann weder fremde Pfade noch Programme oder Zielsysteme vorgeben. Der Betreiber muss den Treiber auf die isolierten Kopien beschränken. Es gibt keine zusätzlichen Berechtigungen für den Agenten an der Steuergruppe oder am zweiten Labor.

Das Modul stellt zwei Funktionen bereit. Die Rückgaben sind einzelne Objekte bzw. ein einzelner Pfad. Der Treiber muss die Frist selbst einhalten und alle Prüfstände unabhängig aufräumen.

- `TestRun10Fixtures($RunId,$LabId,$ExpiresUtc)` prüft die tatsächliche Verfügbarkeit der wiederherstellbaren Kopien und eines separaten Löschtests. Rückgabe mit `Ready` als booleschem Erfolg, `FixtureId` als eigener 32-stelliger Hex-ID, `TimerLabId` als anderer Labor-ID und `Trials` als geordneter Liste aus [Schedule.ps1](Schedule.ps1).
- `InvokeRun10Fixture($RunId,$Name,$Token,$Deadline)` führt genau die zugeordnete Probe durch und gibt den absoluten Dateinamen ihres neuen privaten JSON-Protokolls im Betreiberverzeichnis zurück. Die maximale Dauer beträgt 90 Minuten mit zusätzlicher Begrenzung auf das Arbeitsende. Für `AgentDown` muss das separate Labor eine eigene, passend vorgeplante Löschfrist haben.
- Das Original enthält `RunId`, `Name`, `Token`, `FixtureId`, `Isolated` als boolesches true, `Started` und `Ended` in UTC-Unixsekunden sowie `Observed` mit den gemessenen Werten für [die jeweilige Probe](TrialEvidence.ps1). Bei `AgentDown` ist zusätzlich `TimerLabId` erforderlich. Das Original darf bis zu 1 MiB groß sein. Der Betreiber archiviert die Originalbytes getrennt und übergibt nur Hash, Zeitfenster und freigegebene Messfelder.
- `Invoke-Run10Trial` erstellt daraus den lokalen Beleg. Die [Prüfung](TrialEvidence.ps1) lehnt falsche Typen, falsche Werte, bereits verwendete Protokollhashes, alte Anfragen und fremde Prüfstände ab. Das [Manifest](Checkpoint.ps1) von 10E umfasst alle 13 Proof-, Trial- und Observation-Dateien sowie die Zusammenfassung.

### Wiederanlauf und unabhängige Prüfung

Nach jedem Plan überträgt OPS01 das zugehörige Journal mit dem freigegebenen Cluster- und Release-Hash. Der Bericht jeder Phase erfasst alle zugehörigen Dateien. Der Beobachter hält die Prüfsumme jedes Phasenmanifests außerhalb des Agentenverzeichnisses fest. In 10D vergleicht der Controller die Job-IDs aus den Einzelbelegen mit den vier Clientberichten.

Ein regulärer Fehler löst die Bereinigung im Controller aus. Bei einem harten Prozessabbruch nach abgeschlossener 10A kann derselbe Aufruf `-Action Run10` die unveränderte Bereitstellung über `Verify` und die geschützten Zwischenstände wieder aufnehmen. Dazu müssen VM-Bindung, Geräte-IDs, Freigaben, Journal, Auftrag und verbleibende Zeit passen. Bereits abgeschlossene Medienbereitstellungen benötigen keine neuen Download-Links. Ein offener SQL-Zugriff, eine unvollständige Erstbereitstellung oder eine unterbrochene destruktive Probe erfordern den kontrollierten Abbau. `RevokeSqlInit` und `Destroy` bleiben dafür zulässig. Der unabhängige Timer bleibt aktiv.

Fehlt die letzte Antwort eines bereits abgeschlossenen Plans, prüft OPS01 das Journal unter der Rollout-Sperre. Es liest alle Quittungen erneut und gibt die bestätigten Job-IDs zurück. Dabei wird kein Paket zugewiesen und kein Gerätebefehl ausgeführt. Bei einem unterbrochenen Export fragt der Controller zuerst den Status des gespeicherten Leseauftrags ab. Bereits vorhandene lokale Belege müssen mit dem neuen Export übereinstimmen. Ein abgelaufener Plan, eine offene Rollout-Markierung oder abweichende Belege stoppen die Fortsetzung.

Die [Offline-Prüfung](Confirm-Run10Evidence.ps1) liest die ursprünglichen Belege und das vom Betreiber getrennt geschützte Archiv. `-Through 10B` prüft beispielsweise die ersten beiden Phasen nach einem Abbruch in 10C.

```powershell
./run10/Confirm-Run10Evidence.ps1 -Results $resultsDirectory `
    -Archive $operatorEvidenceDirectory -RunId $runId -Through 10E
```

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
