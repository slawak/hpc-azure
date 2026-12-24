# Technische Nachweise für den HPC-Client

[Durchführung und Bewertung von Lauf 09](../docs/Run09.md) · [Medienanalyse](medium.md) · [CA und Sperrlisten](trust.md) · [Terraform in der Sandbox](loopback.md)

## Was die Referenz belegt

Die [07B-Daten](../docs/experiment-logs/20261220-07/B/) stammen vom Head und den beiden Computes. Die [Auswertung](../docs/experiment-logs/20261220-07/verify.py) ergibt 14 Jobs, 90 Ausführungen, drei Neustarts und 14 zugeordnete SQL-Sitzungen. Diese Zahlen sind keine Messwerte für CL01. Für die erneute SQL-Stichprobe prüft der Controller sieben Kataloge und die Identität aller erfassten Sitzungen. Die Anzahl kann sich ändern.

## Was Lauf 08 für den Clienttest ändert

Am 21. Dezember 2026 erreichte [Lauf 08](../docs/experiment-logs/20261221-08/README.md) mit Configuration Manager im Profil McmStandard24 alle [39 Schritte und 64 abgenommenen Gerätezuweisungen](../docs/experiment-logs/20261221-08/summary.json). Die [Jobdaten](../docs/experiment-logs/20261221-08/jobs.csv) ergeben je sieben Jobs und 45 erfolgreiche Tasks unter v1 und v2. Auf CN01 liefen 27 und 25 Tasks, auf CN02 18 und 20. Damit eignet sich die Serie aus 14 Jobs und 90 Tasks erneut als Kontrolle auf dem Head. CL01 kommt als eigene Quelle mit zehn weiteren Jobs hinzu. Die Verteilung automatisch geplanter Tasks darf variieren.

Der Abschlussbericht schlägt unter der Nummer 09 einen erneuten MCM-Aufbau ohne manuelle Eingriffe vor. Dieser Branch prüft den gesonderten Auftrag für einen reinen HPC-Client mit dem direkten Installationspfad aus 07B. Die MCM-Wiederholung mit sieben VMs, 38 Neuanlagen, 17 Netzregeln und einer einheitlich freigegebenen Paketrevision bleibt ein eigener Versuch. Auch ein Rückwechsel und die endgültige Entfernung von v1 liegen außerhalb des Clienttests.

| Beobachtung in Lauf 08 (UTC) | Konsequenz für den direkten Test |
|---|---|
| 10:23. Azure Policy blockierte die NSG beim Aufbau. | Vorab Aliase und Plan prüfen. Die [Netzprüfung](../agent/access/LocalHpc.Verification.ps1) akzeptiert leere alternative Listen des Azure-Antwortformats und weist zusätzliche Adressquellen zurück. Wirksame Regeln aller sechs NICs und die Bindung von CL01 prüfen. Keine manuelle Umgehung der Policy. Die MCM-Regeln hängen von einer anderen Topologie ab. |
| 11:23. CM01 blieb nach einem VM-Befehl kurz im Zustand Updating. | [Azure.ps1](../src/Azure.ps1) wartet begrenzt auf Succeeded und prüft bei jedem GET die VM-Identität. Nur die Leseabfrage wird wiederholt. |
| 15:03 und 17:45. Eine Paketabhängigkeit und der verspätete Dienststart von CcmExec unterbrachen die Verarbeitung. | Im direkten Pfad wartet [ClientSetup.ps1](../src/guest/ClientSetup.ps1) auf den für die Benutzerprozesse benötigten Dienst seclogon. [Client.ps1](../src/Client.ps1) speichert die Neustartabsicht vor dem Aufruf. Der Controller wiederholt weder die Installation nach einem ungeklärten Beleg noch den Neustart bei unklarer Antwort. Ein echter WaitingRetry-Test gehört zur MCM-Wiederholung. |
| 17:18. SdmL kürzte den Wert von `-hasql:` am zweiten Doppelpunkt. | [Setup.ps1](../src/guest/Setup.ps1) sperrt zusätzliche Doppelpunkte in den Setup-Verbindungsargumenten. Die sieben Azure-SQL-Argumente nutzen bereits den reinen DNS-Namen. Direkte SQL-Diagnose und HPC-Setup verwenden verschiedene Parser. Die [Datenbanktests](../tests/Database.Tests.ps1) sichern die Trennung ab. |
| Rund 11½ Stunden mit Fehlerbehebung und Verlängerung. Der Entzug des alten Zugangs blieb separat zu bestätigen. | Den alten Zugriff vor einer neuen Freigabe prüfen. Der [Starter](../agent/access/Invoke-LocalHpcLab.ps1) prüft Planalter und Restzeit. Den [Abbau](../agent/Client09Expiry.md) separat vorbereiten. Keine automatische Verlängerung und keine zusätzlichen Agentenrechte. |

Die [sechs MCM-Neustarts](../docs/experiment-logs/20261221-08/reboots.csv) umfassen drei durch die Tasksequenz ausgelöste Setup-Neustarts trotz Rückgabecode 0. Der direkte Ablauf behält den bedingten Setup-Neustart bei 3010 und die drei Pflichtneustarts zur Rotation. Der [Export](../src/ClientExport.ps1) verlangt für beide Generationen eine erfolgreiche Prüfung der Sitzungen auf die Identität von HN01. Die vorübergehende SQL-Server-Rolle auf SQL01 ist nur für MCM relevant. CL01 bekommt weder ein SQL-Konto noch einen privaten HPC-Schlüssel.

### Was offline geprüft werden kann

[ClientRecovery.Tests.ps1](../tests/ClientRecovery.Tests.ps1) wiederholt die Rotation nach einer verlorenen Antwort mit neu eingelesenem Journal. [ClientExport.Tests.ps1](../tests/ClientExport.Tests.ps1) prüft unter anderem die Reihenfolge der Neustarts, die SQL-Belege und verfälschte Ergebnisse. [Client09Window.Tests.ps1](../agent/tests/Client09Window.Tests.ps1) prüft die Zeitgrenzen mit synthetischen Zeitpunkten.

Der in Lauf 08 ausgelassene Paketbau lässt sich separat mit `./mcm/tests/Run.ps1 -MediaPath <Pfad-zum-geprüften-v8364-ZIP>` nachholen. Mit dem vollständigen Medium wurden der lokale Bau und die Ablehnung veränderter Paketinhalte geprüft. Die Herausgeberprüfung, die Freigabe einer durchgängigen MCM-Paketrevision und die Wiederholung der Gerätezuweisungen unter Windows bleiben eigenständige Nachweise.

## Was aus dem Medium hervorgeht

Das [Microsoft-Vollmedium](https://www.microsoft.com/en-us/download/details.aspx?id=108895) enthält Setup, Chainer und Client-MSI. Die [ZIP-Datei für Build 8364](https://download.microsoft.com/download/382cfed8-60e9-49d3-b98f-56e7d7da7dca/HPCPack2019Update3-Full-v8364.zip) hat 372 Einträge. [Media.Tests.ps1](../tests/Media.Tests.ps1) prüft die SHA-256-Werte und die eingebettete Hilfe. Der Chainer kennt `-Client` und `-CertificateValidation:CheckCACN`. Die Argumentvorlage für das Clientpaket enthält `INSTALLLEVEL=100` und `CERTSECOPTION`. Die MSI-Tabelle ServiceInstall fehlt im x64-Clientpaket. Das passt zur gewünschten Rolle ohne Serverdienste.

Die [MSI- und Patchanalyse](versions-8363-8364.md) trennt den Buildnachweis von der Erkennung einer Vollinstallation. [ClientSetup.ps1](../src/guest/ClientSetup.ps1) prüft `HpcClientVersion.dll`, `HpcCommon.dll` und `Microsoft.Hpc.Scheduler.Session.dll`. Für die Vollinstallation kommen `job.exe`, `ccppsh.dll`, `Microsoft.Hpc.Scheduler.dll` und `HpcJobManager.exe` hinzu. [Main.ps1](../src/guest/Main.ps1) enthält die SHA-256-Werte je Rolle in `Get-HpcBuildHashes` und `Get-HpcFullInstallHashes`.

Die Chainer-Hilfe beschreibt die Schnittstelle, der Gast muss zusätzlich Signaturen, installierte Version, Rolle, Registrierung und wirksame Konfiguration prüfen. Beachte die [Konfigurationsvariablen im HPC-Änderungsprotokoll](https://github.com/Azure/hpcpack/blob/25374c26eadcbc6a206c5db89bee4aa3271a596b/CHANGELOG.md#L61).

```powershell
# Im Repository. Die externen Dateien bleiben außerhalb des Git-Verzeichnisses.
./tests/Media.Tests.ps1 -Path $zip
./tests/ClientSetup.Tests.ps1 -ClientBin $bin
# Zusätzlich auf einem vertrauenswürdigen Windows-System
./tests/Media.Tests.ps1 -Path $zip -CheckAuthenticode
```

`$zip` bezeichnet das unveränderte Vollmedium. Für `$bin` entpacke `setup/HpcClient_x64.msi` aus dem geprüften ZIP, extrahiere es in ein neues Verzeichnis und gib den Pfad zum Unterordner mit den sieben Originaldateien an. Unter Linux eignet sich `msiextract -C <Ziel> <MSI>` aus msitools. Dieser Schritt führt das Setup nicht aus.

## Welche Annahmen der erste Azure-Lauf prüfen muss

| Thema | Quelle und Grenze der Aussage |
|---|---|
| Benutzerprozess | [Managed Run Command](https://learn.microsoft.com/en-us/azure/virtual-machines/windows/run-command-managed) unterstützt RunAs. Auf CL01 müssen Secondary Logon, Zugriff auf das Skript, ein beständiges Benutzerprofil, `CurrentUser\My` und LocalApplicationData mit einem normalen Domänenkonto funktionieren. |
| Zugangsdaten | [Submit-HpcJob](https://learn.microsoft.com/en-us/powershell/module/hpcpack2019/submit-hpcjob?view=hpc19-ps) erhält ein PSCredential für denselben Benutzer. Das RunAs-Kennwort läuft über das vorgesehene ARM-Feld. Ein separat verschlüsselter CMS-Umschlag schützt den Skriptparameter. Der Betreiber muss den VM-Agenten und Azure als Vertrauensgrenze berücksichtigen. |
| Rollen | [Add-HpcMember](https://learn.microsoft.com/en-us/powershell/module/hpcpack2019/add-hpcmember?view=hpc19-ps), Gruppen des AD-Sicherheitstokens und die ACL der Default-Vorlage werden kontrolliert. Der entscheidende Nachweis sind eine echte Autorisierungsablehnung und erfolgreiche Aufträge. Ein beliebiger Fehler ist dafür unzureichend. |
| Job und Tasks | Die mitgelieferte `CCPPSH.dll-Help.xml` und die öffentlichen Typen in `ccppsh.dll` ergänzen [New-HpcJob](https://learn.microsoft.com/en-us/powershell/module/hpcpack2019/new-hpcjob?view=hpc19-ps), [Add-HpcTask](https://learn.microsoft.com/en-us/powershell/module/hpcpack2019/add-hpctask?view=hpc19-ps), [Get-HpcJob](https://learn.microsoft.com/en-us/powershell/module/hpcpack2019/get-hpcjob?view=hpc19-ps) und [Get-HpcTask](https://learn.microsoft.com/en-us/powershell/module/hpcpack2019/get-hpctask?view=hpc19-ps). Prüfe auf dem echten Scheduler auch die Ausgabe des parametrischen Jobs und die Darstellung von Identitäten. |
| Netz | Der [Netzwerk-Anhang](https://learn.microsoft.com/en-us/powershell/high-performance-computing/appendix-1-hpc-cluster-networking?view=hpc19-ps) und Endpunkte im Clientmedium liefern Kandidaten. Der Test erfordert ein zum Prozess passendes ausgehendes TCP-Ereignis. 5802 ist im Clientmaterial enthalten. Für die Standortfreigabe alle tatsächlich erforderlichen Ports und zusätzliche Datenpfade gesondert messen. |
| Audit | [auditpol](https://learn.microsoft.com/en-us/windows-server/administration/windows-commands/auditpol-set) schaltet die Erfolgskontrolle für WFP-Verbindungen zeitweise ein. [Ereignis 5156](https://learn.microsoft.com/en-us/previous-versions/windows/it-pro/windows-10/security/threat-protection/auditing/event-5156) muss die sendende PowerShell und die erwarteten IP-Adressen zeigen. Bei einem anderen Prozess oder fehlender Protokollierung endet die Prüfung ohne Freigabe. |
| TLS und Sperrung | Der erste Benutzeraufruf muss die fehlende Stamm-CA eindeutig melden. Die separate Wegwerfprobe prüft den Windows-Kettenaufbau vor und nach der Sperrung. Die erfolgreiche HPC-Abfrage mit aktiver CA und die Prüfung der öffentlichen Blätter sind getrennte Beobachtungen. Eine Sperrung des produktiven Serverblatts oder ein TLS-Mitschnitt ist damit nicht belegt. |

Der [Offline-Export](../src/ClientExport.ps1) gleicht lokale Daten auf Konsistenz ab. Ein Administrator mit Kontrolle über die Gäste oder den Arbeitsbereich kann diese Daten verändern. Für eine unabhängige Standortabnahme gehören geschützte Ereignisweiterleitung, getrennte Betreiberrollen, Unternehmens-PKI und der Test der tatsächlichen Fachanwendung zum weiteren Prüfprogramm.
