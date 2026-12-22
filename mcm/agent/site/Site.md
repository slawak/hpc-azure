# Site H08 ohne interaktive Anmeldung aufbauen

Im Profil `hpc-mcm` führt der [Gastadapter](Site.ps1) die [bestehenden Installationsphasen](../../site/Initialize-Site.ps1) mit Azure Managed Run Command unter fest vorgegebenen Windows-Konten aus. Eine Bastion-Verbindung ist für diesen Ablauf entbehrlich. Der Betreiber gibt die Medien, Nutzungsrechte und die zeitweise SQL-Berechtigung vor dem Test frei. Die HPC-Verteilung beginnt erst nach erfolgreicher Prüfung aller vier Configuration-Manager-Clients.

## Medien und Identitäten

Für die [Evaluierung mit direkten VM-Downloads](../Media.md) die separate Freigabe anwenden. Die folgenden Vorgaben zur privaten Ablage gelten für die Archivvariante.

Im [Medienverzeichnis](../../site/README.md) für [New-McmArchives.ps1](../New-McmArchives.ps1) vier Ordner vorbereiten. `Sql` enthält das entpackte SQL-Server-2022-Medium. `Prerequisites` enthält ADK, WinPE und den ODBC-Treiber. `Site` enthält die Configuration-Manager-Baseline und die dazugehörigen Dateien aus Setup Downloader. Unter `SqlModule` muss genau **ein** freigegebenes Versionsverzeichnis mit dem kompletten SqlServer-Modul der Reihe 22 liegen, etwa `SqlModule\22.4.5.1\SqlServer.psd1` und die zugehörigen Binärdateien. Die [Microsoft-Installationshinweise](https://learn.microsoft.com/sql/powershell/download-sql-server-ps-module) und die Kompatibilität der Medien vorab prüfen.

| Host | Identität | Schritte |
|---|---|---|
| CM01 | `HPCLAB\McmAdmin` | SQL für die Site, Voraussetzungen, primäre Site, Boundary Group, Management Point, Distribution Point und Geräteprüfung |
| SQL01 | `SQL01\hpclabadmin` | SqlServer-Modul für alle Benutzer, eigene SQL-Instanz für HPC, TLS und befristete SQL-Berechtigung |
| HN01 | LocalSystem | Öffentliches SQL-Zertifikat prüfen und installieren |
| SQL01, HN01, CN01, CN02 | LocalSystem | MCM-Client über die jeweilige Computeridentität beziehen und installieren |

Bei der Archivvariante laden die Agentenskripte ausschließlich die freigegebenen Medien aus der privaten Ablage. `Get-SiteMediaHash` prüft Namen und Inhalte der entpackten Bäume. Der Adapter akzeptiert nur eine unveränderte Modulkopie in `C:\Program Files\WindowsPowerShell\Modules\SqlServer`. Eine vorab vorhandene fremde SQL-Instanz, Site oder Clientinstallation führt zum Abbruch. Freigegebene SQL-Updates und die benötigten Laufzeitbibliotheken müssen Teil des vorbereiteten Aufbaus sein. Der Adapter führt kein automatisches SQL-Upgrade aus.

## Vertrauen und Verteilung

- SQL01 erzeugt wie im manuellen Labor ein eigenes TLS-Serverzertifikat. [Remote.ps1](../Remote.ps1) überträgt das öffentliche DER-Zertifikat und dessen SHA-256-Wert an HN01. Vor dem Import werden unter anderem Format, Namen, Gültigkeit und Serververwendung geprüft. Dies setzt vertrauenswürdige Azure-Zuordnungen und Gäste voraus. Der Hash kommt über denselben Transport. Die unabhängige Prüfung durch einen DBA bleibt für die Freigabe im Unternehmen sinnvoll.
- Auf CM01 prüft die Site die Einrichtung von Enhanced HTTP. Der Adapter wartet bis zu 38 Minuten auf Site-Rollen und Bindung. Der Clientordner erhält den [öffentlichen Siteschlüssel](https://learn.microsoft.com/intune/configmgr/core/plan-design/security/configure-security). Die Freigabe `\\CM01.hpc.test\Hpc08Client$` verlangt SMB-Verschlüsselung und gewährt ausschließlich den vier Computerkonten Lesezugriff.
- Die Clients prüfen den Hash des gesamten Baums einschließlich des Siteschlüssels vor der lokalen Ausführung. Installer und Windows-Dienste werden über die gemeinsamen Site-Skripte geprüft. Nach der Registrierung muss jedes Gerät eine eindeutige, genehmigte ResourceID besitzen. Die Phase `Validate` entfernt die temporäre SMB-Freigabe. Die späteren MCM-Pakete und verschlüsselten Übergaben verwenden [eigene Freigaben](../../orchestration/README.md).

## Neustart oder Abbruch

Vor Installationen schreibt der Adapter einen Eintrag unter `C:\ProgramData\Hpc08AgentSite`. Der Eintrag bindet Host, Phase und Medienprüfsummen. Ein ausstehender Windows-Neustart sowie die geprüften Installer-Rückgabecodes einschließlich [CCMSetup-Code 7](https://learn.microsoft.com/intune/configmgr/core/clients/deploy/about-client-installation-properties) führen zur Rückmeldung an den Controller. Nur dieser startet die VM neu. Bei einem Neustart nach einer Installation muss der Bootzeitpunkt wechseln und die erwartete Komponente vorhanden sein. Das Setup wird bei unklarem Zwischenstand gesperrt.

Bei `starting` ohne Abschluss, unvollständigem Journal oder nicht mehr passender Installation die lokalen Protokolle prüfen. Dazu zählen `ConfigMgrPrereq.log`, `ConfigMgrSetup.log`, `mpcontrol.log`, `ccmsetup.log` und `LocationServices.log`. Keine Marker löschen oder Installer blind wiederholen. Die geschützte Laborgruppe bei unklarem Zustand nach der Beweissicherung abbauen.

## SQL-Berechtigung absichern

Unmittelbar vor `05-sql` prüft SQL01, ob LocalSystem bereits SQL-Administrator ist. Ein vorhandener Zugriff oder eine ausstehende Berechtigung blockiert die erneute Freigabe. Vor dem Grant erzeugt der Adapter die Aufgabe `Hpc08-RevokeSqlInit` im lokalen Aufgabenplaner und prüft Zielzeit, Kontext und Aktion. Der [Aufgabenplaner](https://learn.microsoft.com/powershell/module/scheduledtasks/new-scheduledtasksettingsset) startet sie nach 65 Minuten und holt einen verpassten Termin mit `StartWhenAvailable` nach. Bei einem Fehler sind drei Wiederholungen im Abstand von zwei Minuten vorgesehen.

Die Aufgabe verwendet LocalSystem, die lokale SQL01-Standardinstanz und einen festen [SQL-Befehl zum Entzug der Mitgliedschaft](https://learn.microsoft.com/sql/t-sql/statements/alter-server-role-transact-sql). Sie enthält weder ein Kennwort noch einen Pfad zu einem externen Skript. Eine neue SQL-Verbindung prüft den Entzug. Diese Reserve setzt einen funktionierenden Gast, den Aufgabenplaner und einen erreichbaren SQL-Dienst voraus. Eine minutengenaue Abschaltung oder die Beendigung bereits offener SQL-Sitzungen ist damit nicht garantiert.

Die [SQL-Tasksequenz](../../guest/Sql.ps1) entzieht die Rolle bereits am Ende der Initialisierung. Zusätzlich führt der Controller `RevokeSqlInit` auf SQL01 mit dem lokalen DBA aus. Erst ein bestätigter Entzug erlaubt das Entfernen der Aufgabe. Bei Abbruch oder Ausfall diesen Entzug unmittelbar kontrollieren und nötigenfalls den [lokalen DBA-Schritt](../../site/README.md#4-zeitlich-begrenzte-sql-freigabe) ausführen. Bis zur Bestätigung keine weiteren HPC-Installationen freigeben.

## Prüfgrenze

[Die Offline-Tests](../../tests/McmSite.Tests.ps1) prüfen die Zuordnung der Identitäten, echte Testzertifikate, Dateihashes, die simulierte Freigabe, Neustartbelege und die Reihenfolge der SQL-Sicherung. Der erste Windows-Lauf muss insbesondere die signierten Installer, die Hardwareanforderungen, Site- und Clientregistrierung, den verschlüsselten Dateitransfer, den Aufgabenplaner und den tatsächlichen SQL-Rechteentzug bestätigen.
