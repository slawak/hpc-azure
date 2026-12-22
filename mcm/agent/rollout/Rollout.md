# Die Tasksequenzen aus der WSL-Sandbox steuern

Der Agent lässt die Site H08 auf CM01 arbeiten. Das [WSL-Modul](Client.ps1) ruft über Azure Managed Run Command den [lokalen Einstieg](Rollout.ps1) auf. Der Einstieg benötigt auf CM01 das erhöhte Konto `HPCLAB\McmAdmin` und 64-Bit-Windows-PowerShell 5.1. Die Bereitstellung selbst übernimmt der [bestehende Koordinator](../../orchestration/README.md). Die vier MCM-Clients führen die Tasksequenzen aus.

## Ablauf

| Schritt | Kontrolle |
|---|---|
| Freigaben | Der erste Aufruf erstellt die verschlüsselten SMB-Freigaben und einen separaten Eingangsordner. Wiederholungen prüfen Lauf-ID, Berechtigungen und Verzeichnisse. |
| Übergabe | Der Agent übergibt die drei gerätegebundenen Zugangsdaten als CMS-Dateien. Der [Import](../../pki/Import-CertDrop.ps1) prüft den SHA-256-Wert des jeweiligen Satzes vor dem Kopieren in die geschützten Geräteordner. Die gleiche Prüfung gilt später für die Probe und die beiden Generationen. |
| Freigabe je Schritt | Die [Reihenfolge](../../common/Plan.ps1) ist vorgegeben. Der nächste Aufruf darf nur den nächsten offenen Schritt ausführen oder den zuletzt abgeschlossenen Schritt erneut prüfen. Eine Lücke im Journal führt zum Abbruch. |
| Probe | Vor dem Wechsel zu `Issue` vergleicht WSL die drei `CheckIssued`-Belege aus dem Site-Journal mit der lokalen, noch gültigen Probe und dem CA-Fingerabdruck. Unterschiedliche Geräte, unerwartete Aussteller, ungleiche Sperrlistennummern oder eine bereits gesperrte Probe führen zum Abbruch. |
| SQL und HPC | Nach der Sperrprüfung folgt die [SQL-Initialisierung](../../Sql.md). Erst nach Entzug des temporären SQL-Rechts darf der Agent das Head-Setup freigeben. Die vollständige Jobfolge läuft unter beiden Zertifikatsgenerationen. |

Für jeden Schritt verwendet CM01 die freigegebene Revision und die vier bei der Site-Prüfung ermittelten ResourceIDs. Die Freigabe eines Folgeschritts ist an den [Gerätestatus](https://learn.microsoft.com/en-us/intune/configmgr/develop/reference/core/servers/configure/sms_classicdeploymentassetdetails-server-wmi-class) und den zugehörigen Beleg gebunden. Der Koordinator prüft bei Wiederaufnahme auch frühere Bereitstellungen erneut. Dadurch steigt der Zeitbedarf mit der Länge des Laufs.

Für den ersten neuen Schritt müssen noch mindestens 90 Minuten bis zum Ende des Agentenzugangs übrig sein. Bei weiteren neuen Schritten sind 75 Minuten erforderlich. Das sichert Zeit für die jeweilige Bereitstellung und Kontrolle. Die gesamte Laufzeit bleibt von der Site, dem Richtlinienabruf und der Antwortzeit der VMs abhängig. Der Löschtermin der Laborgruppe läuft unabhängig weiter.

## Störungen

Bei einem Abbruch zuerst auf SQL01 das temporäre SQL-Recht prüfen und bei Bedarf sofort mit `RevokeSqlInit` entziehen. Danach auf CM01 die [Hinweise zur Wiederaufnahme](../../orchestration/README.md#4-ergebnisse-und-störungen) beachten. Sobald eine Startabsicht gespeichert wurde, prüft die Site die existierende Bereitstellung. Bei fehlenden, widersprüchlichen oder abgelaufenen Zuordnungen den Zustand abgleichen. Keine Belege löschen und kein neues Paket über eine freigegebene Revision kopieren.

Unter `C:\ProgramData\HpcMcm08\Inbox` liegen die Laufkennung sowie die drei Übergabeordner `Access`, `Probe` und `Issue`. Die Dateien bleiben für den Wiederanlauf in der geschützten Labor-VM. Diesen Ordner weder über SMB freigeben noch mit dem vertraulichen `Ledger` weitergeben. Den Abbau der Laborgruppe kontrollieren.

## Auswertung

Der [Export auf CM01](../../Results.md) prüft das vollständige Journal und erstellt ausschließlich `summary.json`, `jobs.csv` und `reboots.csv`. Azure begrenzt die Ausgabe im [Status eines Run Commands](https://learn.microsoft.com/en-us/azure/virtual-machines/windows/run-command-managed) auf die letzten 4 KB. Der Agent liest deshalb pro Aufruf höchstens 1.350 komprimierte Bytes. Lauf-ID, Revision, Exportkennung, Dateiname und Offset binden jedes Teilstück an die jeweilige Datei.

WSL prüft die Länge und den SHA-256-Wert der entpackten Dateien und gleicht die Job-, Aufgaben- und Neustartzahlen ab. Erst dann verschiebt WSL den vollständigen Satz an den neuen Zielpfad. Die Prüfsummen erkennen Übertragungsfehler. Sie setzen einen vertrauenswürdigen CM01 voraus. Der [Offline-Test](../../tests/McmRollout.Tests.ps1) simuliert den Remote-Aufruf und die Site-Bereitstellung. Er nutzt den echten Export mit synthetischen Belegen und prüft auch den Abbruch bei manipulierten oder unvollständigen Daten.
