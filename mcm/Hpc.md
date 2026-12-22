# HPC auf den drei Clusterknoten

[Run 08](README.md) · [Plan](common/Plan.ps1) · [Ausführung im Gast](guest/Hpc.ps1) · [Bezugslauf 07B](../docs/experiment-logs/20261220-07/README.md)

Configuration Manager verteilt das geprüfte [Vollmedium 6.3.8364.0](https://www.microsoft.com/en-us/download/details.aspx?id=108895) an die Zielgeräte. Der Client startet für jeden HPC-Schritt eine befristete lokale Aufgabe unter dem erhöhten Domänenkonto `HPCLAB\hpcsetup` aus. Das Konto braucht lokale Administratorrechte und das Recht zur Anmeldung als Stapelverarbeitungsauftrag auf den drei HPC-Maschinen. Die GPO darf diese Anmeldung nicht verweigern. Die unabhängige Jobidentität `HPCLAB\hpcjob` erhält die HPC-Rolle User. Die Installation benötigt kein SQL-Kennwort.

## Was aus Run 07 weiterverwendet wird

| Schritt | Aufruf und Nachweis |
|---|---|
| Medien | [Setup.ps1](../src/guest/Setup.ps1) prüft den SHA-256-Wert des ZIP-Archivs, Microsoft-Signaturen und den Hash von `setup.exe`. Der MCM-Adapter übernimmt die lokale Paketkopie und blockiert die Downloadfunktion. Auch [SQL01](guest/Sql.ps1) nutzt diese Prüfung. |
| Setup | Zuerst HN01, danach CN01 und CN02 einzeln. Der Head prüft unmittelbar vor dem Start die sieben leeren Datenbanken. Nur der Head erhält die sieben SQL-Parameter. Auf den Computes bleibt das Ziel HN01. Die Zertifikatsprüfung wird in beiden Registrierungsansichten auf Stufe 2 gesetzt. |
| Neustart | Setup akzeptiert 0 und 3010. Die Tasksequenz startet nach jeder Installation und nach jedem Bindungswechsel neu. Der nächste Schritt vergleicht den Bootzeitpunkt mit dem lokalen Beleg für genau diesen Lauf, Schritt, Host und Fingerabdruck. |
| Health und Check | [Main.ps1](../src/guest/Main.ps1) prüft Domäne, DNS, Rollenbinärdatei, Firewall, Dienste und Zertifikatsprüfung. Ein lokaler Adapter testet auf den Computes, dass TCP 1433 auf SQL01 nicht erreichbar ist. [Certificates.ps1](../src/guest/Certificates.ps1) prüft die aktiven Bindungen, den privaten Schlüssel, seine ACL und den Vertrauenspfad. |
| Configure und Join | [Cluster.ps1](../src/guest/Cluster.ps1) richtet das Enterprise-Netz ein, hält den Head für Nutzerjobs offline, sperrt die Wiederverwendung von Jobanmeldedaten und registriert ausschließlich CN01 und CN02. |
| Rotation | Der Head setzt beide Computes offline. Erst CN01, dann CN02, dann HN01 wechseln die Bindung. Nach den Neustarts folgen erneute lokale Prüfungen, die SQL-Prüfung am Head, die Freigabe der Computes und zwei gezielte Jobs. Auch der Rückwechsel verwendet diese Reihenfolge. |
| Stilllegung | Nur im optionalen Schritt `Retire` bei aktivem v2. Bei einer Migration von selbstsigniertem v1 prüft der Adapter zuerst die CA-Bindung von v2 und entfernt dann ausschließlich das alte Laborzertifikat einschließlich seines lokalen Vertrauensankers und Schlüssels. |

Ein Neustart nach Setup mit Code 0 ist eine bewusste zusätzliche Prüfung im MCM-Labor. Der Gast startet Windows nie selbst. Ein mehrfacher Aufruf von `Execute` mit identischer Schritt-ID bricht ab. Ein neuer Setup-Schritt bei vorhandenem Installationsbeleg prüft den tatsächlichen Zustand, bevor er eine bestehende Installation akzeptiert. Ein abweichender Build, ein anderer Fingerabdruck oder ein unvollständiger Beleg blockiert die Wiederholung. Bei einem Abbruch das MCM-Protokoll `smsts.log`, die lokalen Setup-Protokolle und den letzten Beleg unter `%ProgramData%\Hpc8364Lab` auf dem betroffenen Gerät abgleichen. Keine Belege löschen, um einen zweiten Installerstart zu erzwingen.

## Abnahme auf dem Head

Der Standardplan erwartet 14 abgeschlossene Jobs mit insgesamt 90 erfolgreich geprüften Task-Ausführungen. Die zusätzlichen Wiederholungen bei Rückwechsel oder Stilllegung kommen dazu.

| Zeitpunkt | Jobs | Task-Ausführungen |
|---|---:|---:|
| Nach dem Beitritt unter v1 | 2 | 2 |
| Unabhängige Nachprüfung unter v1 | 2 | 2 |
| Automatische Auswahl, acht Aufgaben, Parameterlauf unter v1 | 3 | 41 |
| Nach dem Wechsel auf v2 | 2 | 2 |
| Unabhängige Nachprüfung unter v2 | 2 | 2 |
| Automatische Auswahl, acht Aufgaben, Parameterlauf unter v2 | 3 | 41 |

Die [Jobprüfungen](../src/guest/Cluster.ps1) vergleichen Scheduler-Zuordnung, tatsächlichen Rechnernamen und Windows-Prozesskonto. Die Rechenjobs prüfen jede Eingabe auf Eindeutigkeit und jedes Quadrat auf Korrektheit. Die größeren Jobs müssen beide Computes nutzen. Die MCM-Variante sperrt bereits nachgewiesene Job-IDs für alle weiteren Prüfpunkte desselben Laufs.

## Testgrenzen

`pwsh -NoProfile -File ./mcm/tests/Hpc.Tests.ps1` prüft die Schnittstellen, das Verhalten bei Abbrüchen und die Übergabe an den bisherigen Installer mit Testdoubles. Der simulierte Plan mit Rückwechsel und Stilllegung prüft drei Installerstarts, neun Bindungswechsel, zwölf Bootnachweise und 20 Job-IDs. Die [Medienprüfung](../tests/Media.Tests.ps1) und die [Cluster-Tests](../tests/Cluster.Tests.ps1) ergänzen diese Tests. Ein echter Windows-Test muss insbesondere die erhöhten Rechte, die Paketzustellung, die Fortsetzung der Tasksequenz nach einem Neustart und die Dienste während gemischter Zertifikatsbindungen nachweisen.

Der Plan akzeptiert ausschließlich die frische Installation mit dem [geprüften 8364-Vollmedium](../research/medium.md). Eine Aktualisierung von 8363 mit KB5134825 erfordert einen getrennten Versuch mit verifizierten Parametern, Rollenreihenfolge und Wiederherstellungstest. Ein vorhandener 8363-Knoten wird von dieser Neuinstallation abgewiesen.
