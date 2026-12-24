# Die Configuration-Manager-Site für HPC vorbereiten

Der [Provider](../ConfigMgr/Provider.ps1) veröffentlicht drei klassische Pakete auf **einem** Verteilungspunkt (DP). Der Koordinator erstellt je Softwareinstallation und Gerät eine eigene benutzerdefinierte Tasksequenz und genau eine Pflichtbereitstellung. Die Zielgruppe besteht aus einem vorher genehmigten Client. Ein weiterer Rechner in der Sammlung stoppt die Freigabe.

Dieses Dokument beschreibt die Site-Seite. Für den regulären Betrieb den [Gesamtablauf](../README.md) verwenden. Direkte Aufrufe von `Start-HpcAssignment` würden das Journal und die fachlichen Freigaben des Koordinators umgehen.

## 1. Berechtigungen und Vorbereitung

1. Auf dem Verwaltungsrechner die [passende Konsole und das ConfigurationManager-Modul](https://learn.microsoft.com/powershell/sccm/overview) installieren. Den Koordinator unter Windows PowerShell 5.1 in einem 64-Bit-Prozess ausführen. Für die Beispiele befinden sich Provider, Management Point, DP und Quelle in einer vertrauenswürdigen DNS-Umgebung. Der Verwaltungsrechner kann ein separates System sein.
2. In [rollenbasierter Verwaltung](https://learn.microsoft.com/intune/configmgr/core/understand/fundamentals-of-role-based-administration) nur die benötigten Sammlungen, Pakete, Tasksequenzen und Verteilungspunkte freigeben. Der Betreiber braucht Lesezugriff auf Geräte, Regeln, ausgewertete Mitgliedschaften, Pakete, Bereitstellungen und Status, außerdem Rechte zum Erstellen und Veröffentlichen von Paketen, zum Erstellen und Ändern der Tasksequenzen und zum Bereitstellen an genau diese Sammlungen. Bei Clientbenachrichtigungen auch das entsprechende Recht vergeben. Ein anderer Administrator verantwortet Sammlungsänderungen. Die effektiven Sicht- und Schreibrechte mit dem tatsächlichen Betriebskonto positiv und negativ testen.
3. Der Koordinator liest den SMS Provider über `root\SMS\site_<Code>`. Bei einem entfernten Provider verwendet `Get-CimInstance -ComputerName` WSMan. Erreichbarkeit, Kerberos, Namensauflösung und Namespace-Berechtigungen vorab prüfen. Das Modul braucht daneben die normalen [Verbindungen einer Konsole zum SMS Provider](https://learn.microsoft.com/intune/configmgr/core/plan-design/hierarchy/ports). Provider und DP jeweils als FQDN eintragen. Im laufenden Prozess keine fremden PSDrives mit demselben Sitecode dulden.
4. Eine neue, versionsgebundene UNC-Quelle anlegen. Unterhalb des Wurzelverzeichnisses stehen `Operations`, `Setup` und `Management` mit je einer `Manifest.json`. Das Computerkonto des Site-Servers und das Betreiberkonto erhalten Lesezugriff auf Freigabe und NTFS. Nur ein getrennter Herausgeber darf die Quelle schreiben. Nach Veröffentlichung unverändert lassen. Keine PFX-Datei, PIN, privaten Schlüssel, Kontokennwörter oder Zugriffstoken an den DP liefern.
5. Die Signaturkette und den freigegebenen Codeherausgeber vor der ersten Ausführung auf den Clients im Maschinenkontext vertrauenswürdig einrichten. Zertifikat für Codesignatur und HPC-Kommunikationszertifikat haben getrennte Rollen. Auf allen Zielsystemen die Richtlinien für Skriptausführung und Anwendungskontrolle, die Clientzuordnung, den Management Point, die Boundary Group und den lokalen DP prüfen. Cache und freier Speicher müssen für alle Inhalte der jeweiligen Tasksequenz reichen.

## 2. Ziele unabhängig freigeben

Für jedes Ziel einschließlich des Rechners für die Verwaltungswerkzeuge eine eigene **Gerätesammlung** mit genau einer direkten Regel anlegen und auswerten lassen. Eine eng begrenzte übergeordnete Sammlung wählen. Keine Abfrage-, Einschluss- oder Ausschlussregeln. In der Konsole Name, Domäne, ResourceID, CollectionID und tatsächliche Mitgliedschaft vergleichen. Die Beispiele [Site.json](../examples/Site.json) und [Site-8.json](../examples/Site-8.json) zeigen die Zuordnung für zwei bzw. acht Compute-Knoten. Die Muster-IDs durch echte Werte ersetzen. Die geprüfte Konfiguration vor Änderungen durch Clients schützen.

```powershell
# Im Verzeichnis sccm unter Windows PowerShell 5.1, nur lesender Vorabtest.
$ErrorActionPreference = 'Stop'
. .\ConfigMgr\Publish.ps1
$site = Read-HpcJson 'C:\HpcAdmin\Site.json'
Connect-HpcSite -Site $site
Push-Location -Path ($site.SiteCode + ':\')
try {
    foreach ($node in $site.Devices.PSObject.Properties.Name) {
        Assert-HpcTarget -Site $site -Node $node
        Write-Host "Geprueft: $node"
    }
}
finally { Pop-Location }
```

`Assert-HpcTarget` ruft [Get-CMDevice](https://learn.microsoft.com/powershell/module/configurationmanager/get-cmdevice) mit der genehmigten CollectionID auf und gleicht die Clientinformationen mit `SMS_R_System` ab. Damit entfällt die Standardabfrage auf „Alle Systeme“. Bei falscher Domäne, gesperrtem oder veraltetem Client, mehrfacher Verwendung derselben ID oder abweichender Mitgliedschaft bricht die Prüfung ab. Eingebaute `SMS…`-Sammlungen und IDs anderer Sites sind ausgeschlossen. Bei Neuaufnahme eines Rechners in Configuration Manager die IDs neu prüfen und ausdrücklich freigeben.

**Restrisiko** Eine Pflichtbereitstellung kann später hinzukommende Mitglieder erreichen. Die Kontrolle vor und nach der Zuweisung ist keine Sperre auf der Site. Änderungen an Sammlungen, Tasksequenzen, Paketquellen und Bereitstellungen während des Fensters organisatorisch und per RBAC verhindern. Bei unerwarteter Erweiterung sofort die Bereitstellung auf der Site deaktivieren und bereits empfangene Richtlinien und laufende Clients prüfen.

## 3. Pakete veröffentlichen und Verwaltungswerkzeuge installieren

Die erste Veröffentlichung läuft von einer vertrauenswürdigen Kopie der Steuerung. Sie kann daher auch starten, wenn der Verwaltungsrechner die Werkzeuge noch nicht installiert hat. Den signierten Build aus [Build.ps1](../Build.ps1) vollständig unter einem neuen UNC-Verzeichnis bereitstellen. Auf der obersten Ebene liegen `Release.json` und die drei Paketordner. Die beim Build erhaltene `ReleaseSha256` unabhängig vom Verteilungspfad prüfen und freigeben. Ein neu berechneter Hash aus derselben Freigabe bietet diese Sicherheit nicht.

Der Aufruf erzeugt Site-Objekte und **startet unmittelbar eine Pflichtbereitstellung** an den in `Cluster.json` festgelegten Verwaltungsrechner. Im Beispiel ist das OPS01. Die HPC-Knoten erhalten in diesem Schritt noch keine Aufträge.

```powershell
# Nach erfolgreichem Lesetest im selben Prozess. Den Pfad und die Freigabe anpassen.
$params = @{
    Site          = $site
    SourceRoot    = '\\CM01.hpc.test\HPCSource$\Release-001'
    ReleaseSha256 = (Read-Host 'Freigegebener SHA-256 von Release.json').Trim().ToLowerInvariant()
    Journal       = 'C:\HpcAdmin\Publication\Release-001.json'
    TimeoutMinutes = 60
}
$packages = Publish-HpcRelease @params
$packages.Management
```

[Publish-HpcRelease](../ConfigMgr/Publish.ps1) prüft alle Dateien gegen die freigegebenen Manifeste. Zusätzliche Dateien, unterschiedliche Clusterprofile, falsche Paketabhängigkeiten und abweichende Zielinventare stoppen die Veröffentlichung vor dem ersten Schreibzugriff auf die Site. Danach werden alle drei Pakete verteilt. Eine separate Tasksequenz startet `Install-Tools.ps1` mit der Management-Revision. Der Client prüft den Zielrechner, die Domäne und den Inhalt und installiert die Steuerung unter `%ProgramFiles%\HPC-Certificate-Management\<Revision>`. Der Erfolg dieses Schritts wird über den Gerätestatus und den Rückgabecode der Tasksequenz festgestellt. Die Installation erzeugt keinen HPC-Jobbeleg.

Den lokalen Journalordner unter einem vertrauenswürdigen Elternverzeichnis neu anlegen lassen. Die ACL erlaubt nur SYSTEM und lokale Administratoren. Die JSON-Datei entsteht ausschließlich nach bestätigtem Erfolg innerhalb der Frist. Für die spätere Steuerung lädt `$packages = Read-HpcJson $params.Journal` die drei Objekte `Setup`, `Operations` und `Management` mit jeweils `Id`, `Revision`, `SourcePath` und `SourceVersion`. Die Dateien daneben dokumentieren die Zwischenstände.

| Suffix am Journalpfad | Bedeutung | Nach einem Abbruch |
|---|---|---|
| `.reserved.json` | Site, DP, Quelle, Freigabe und Ziele vor dem ersten Schreibzugriff reserviert | Fehlt die Startabsicht, Paketobjekte und Tasksequenzen manuell abgleichen. |
| `.intent.json` | Tasksequenz und Ablaufzeit vor der einmaligen Zuweisung gesichert | Existiert die richtige Zuweisung bereits, mit denselben Parametern `$packages = Publish-HpcRelease @params -Resume` beobachten. |
| `.assignment.json` | Eindeutige Deployment-ID ermittelt | Bei geänderter ID oder abgelaufener Frist anhalten. Die Wiederaufnahme verlängert die Frist nicht. |

Nur bei entsprechendem Benachrichtigungsrecht `-RequestPolicy` ergänzen. Die Steuerung fordert bei einer fehlenden Statuszeile oder Status 4 höchstens einmal je Minute innerhalb der laufenden Beobachtung die Maschinenrichtlinie an. Bei Status 2 wartet sie. Vor einer Benachrichtigung und nach Erfolg prüft sie DP-Version und Manifest erneut. Sie startet weder den Pflichtzeitplan noch eine neue Zuweisung. Bei unterbrochener Verbindung zuerst die Konsole prüfen. Die Nebenakten weder löschen noch an einen anderen Ort kopieren, um einen zweiten Start zu erzwingen.

## 4. Was der Provider ausführt

| Zeitpunkt | Prüfung und Wirkung |
|---|---|
| Paketfreigabe | `Publish-HpcPackages` prüft die drei Manifest-Hashes vor dem ersten Schreibzugriff. Die erwarteten SHA-256-Werte stammen aus der freigegebenen Release-Information. Jede Revision bekommt [ein eigenes Paket](https://learn.microsoft.com/powershell/module/configurationmanager/new-cmpackage). Gleiche Namen stoppen den Vorgang. |
| Verteilung | Die drei Verteilungen starten auf denselben DP. Der Provider wartet insgesamt bis zu 15 Minuten auf [State 0 am richtigen DP](https://learn.microsoft.com/intune/configmgr/develop/reference/core/servers/configure/sms_packagestatusdistpointssummarizer-server-wmi-class) mit positiver, übereinstimmender Quellversion. `Test-HpcDistribution` prüft Quelle, Manifest, Revision und gespeicherte Version erneut. Das prüft Metadaten und Manifest. Die Dateiprüfung im Paket bleibt erforderlich. |
| Tasksequenz | Pro ausführbarem Schritt ein [PowerShell-Schritt aus einem Paket](https://learn.microsoft.com/powershell/module/configurationmanager/new-cmtssteprunpowershellscript) unter SYSTEM mit `AllSigned`, 45 Minuten Zeitlimit und ausschließlich Erfolgscode 0. Die Richtlinie enthält nur Skriptname, Revision und gegebenenfalls Operations-ID und Phase. Der Steuerprozess verwendet keine Benutzeranmeldung im TS-Schritt. |
| Installation der HPC-Rolle | `Execute` sichert den Zustand. Ein akzeptierter Installer-Code wie 3010 wird im Gast eingeordnet. Der [native Neustart](https://learn.microsoft.com/powershell/module/configurationmanager/new-cmtsstepreboot) startet die installierte Windows-Instanz. `Verify` prüft dieselbe Revision, denselben Vorgang und den Bootnachweis. Der Bootmarker gilt nur für die ursprüngliche Tasksequenz und Bereitstellung. |
| Zuweisung | [Pflichtbereitstellung](https://learn.microsoft.com/powershell/module/configurationmanager/new-cmtasksequencedeployment) für Clients mit sofortiger Anforderung, vollständigem lokalem Download, ohne Fallback, Internet oder manuelle Wiederholung im Software Center. Keine Ausnahme vom Wartungsfenster. `DeadlineDateTime` gibt den Ablaufzeitpunkt in UTC an. Bereits begonnene Schritte können darüber hinauslaufen. |
| Abschluss | `Get-HpcAssignment` wartet bis zu 60 Sekunden auf genau eine `SMS_Advertisement`-Zeile. `Get-HpcAssignmentState` bindet [den Gerätestatus](https://learn.microsoft.com/intune/configmgr/develop/reference/core/servers/configure/sms_classicdeploymentassetdetails-server-wmi-class) an Deployment, Tasksequenz, Sammlung, Gerätename und ResourceID. Fehlender Status und 4 ergeben `Unknown`, 2 ergibt `InProgress`. Nur 1 bedeutet `Success`. Status 5, ungültige Werte sowie doppelte oder fremde Zeilen stoppen den Ablauf. Bei einem bereits bestätigten Schritt stoppt auch der Verlust des Erfolgsstatus. Fachliche Nachweise wertet der Koordinator separat aus. |

## 5. Störungen sicher eingrenzen

- **Paket nicht bereit.** Paket-ID, Pfad, Versionsnummer, DP und Status kontrollieren. `distmgr.log` und `SMSProv.log` prüfen. Nach einem Abbruch zwischen dem Anlegen der Pakete und dem Speichern des Journals alle bereits angelegten Objekte inventarisieren. Weder automatisch löschen noch über denselben Namen übernehmen.
- **WaitingRetry oder WaitingContent.** Die Tasksequenzrichtlinie kann vor der referenzierten Paketrichtlinie eintreffen. In `PolicyAgent.log`, `CAS.log` und `ContentTransferManager.log` die Richtlinien und den Download kontrollieren. Unter derselben Zuweisung auf die Clientauswertung warten. Erst nach Abgleich beider Richtlinien, der IDs und eines inaktiven TS-Prozesses den bestehenden Zeitplan durch einen Administrator prüfen lassen. Keine weitere Bereitstellung erzeugen.
- **Neustart erfolgt, Verify fehlgeschlagen.** In `smsts.log`, Installerprotokoll und lokalem Bootmarker prüfen, ob Setup erfolgreich war und Windows tatsächlich neu gestartet hat. `CcmExec` kann verzögert starten. Bei noch laufender Tasksequenz die Fortsetzung durch den Client abwarten. Bei endgültigem Fehler den Zustand archivieren und zur manuellen Wiederherstellung eskalieren. Der Koordinator vergibt keinen neuen Verify-Auftrag für einen vorhandenen Bootmarker. Kein erneutes Setup und kein zweiter Neustart auf Verdacht.
- **Zuordnung unklar.** Bei Startabsicht ohne eindeutiges Advertisement, geändertem Empfänger oder Widerspruch zwischen Gerätestatus und Beleg anhalten. Der Abgleich bleibt lesend. `NeverRerunDeployedProgram` verhindert keine zweite, neu angelegte Zuweisung. Deshalb müssen Journal und Betriebskonto geschützt sein.

[Protokollübersicht von Microsoft](https://learn.microsoft.com/intune/configmgr/core/plan-design/hierarchy/log-files) · [Beobachtungen im Labor zu Richtlinien und verzögertem Clientstart](https://github.com/slawak/hpc-azure/blob/2717840293c8cf4de9f604dc09ad84215ee70a24/docs/experiment-logs/20261221-08/README.md) · [Zugehörige Provider-Aufrufe](https://github.com/slawak/hpc-azure/blob/2717840293c8cf4de9f604dc09ad84215ee70a24/mcm/orchestration/Provider.ps1)

## 6. Abnahme im nächsten Laborlauf

`pwsh -NoProfile -File ./sccm/tests/Provider.Tests.ps1` prüft den [Provider offline](../tests/Provider.Tests.ps1) mit simulierten Cmdlets, lokalen Testpaketen, echten Hashprüfungen, künstlichen Statusdaten und einer unterbrochenen Veröffentlichung. Auf Windows müssen die installierte Modulversion, die effektiven Berechtigungen, SMB, tatsächliche DP-Zustellung, der 64-Bit-Kontext auf dem Client und die Fortsetzung nach einem Neustart noch belegt werden.

Für Lauf 10 zuerst den lesenden Vorabtest mit dem eingeschränkten Betreiberkonto protokollieren. An einem isolierten Testziel zusätzlich eine unzulässige Regel eintragen und die erwartete Ablehnung **vor jeder Zuweisung** nachweisen. Erst nach Rückbau und erneuter Auswertung beginnen. Für die drei Pakete IDs, Revisionen und DP-Versionen sichern. Je Ziel Tasksequenz-ID, Deployment-ID, ResourceID, Start, Ablauf, letzten Status, Bootzeit und fachlichen Beleg abgleichen. Nach dem Test die Pflichtbereitstellungen vor der Wiederverwendung einer Sammlung entfernen und die freigegebenen Belege geschützt archivieren.

