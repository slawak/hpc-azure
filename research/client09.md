# Technische Nachweise für den HPC-Client

[Durchführung und Bewertung von Lauf 09](../docs/Run09.md) · [Medienanalyse](medium.md) · [CA und Sperrlisten](trust.md) · [Terraform in der Sandbox](loopback.md)

## Was die Referenz belegt

Die [07B-Daten](../docs/experiment-logs/20261220-07/B/) stammen vom Head und den beiden Computes. Die [Auswertung](../docs/experiment-logs/20261220-07/verify.py) ergibt 14 Jobs, 90 Ausführungen, drei Neustarts und 14 zugeordnete SQL-Sitzungen. Diese Zahlen sind keine Messwerte für CL01. Für die erneute SQL-Stichprobe prüft der Controller sieben Kataloge und die Identität aller erfassten Sitzungen. Die Anzahl kann sich ändern.

## Was aus dem Medium hervorgeht

Das [Microsoft-Vollmedium](https://www.microsoft.com/en-us/download/details.aspx?id=108895) enthält Setup, Chainer und Client-MSI. Die [ZIP-Datei für Build 8364](https://download.microsoft.com/download/382cfed8-60e9-49d3-b98f-56e7d7da7dca/HPCPack2019Update3-Full-v8364.zip) hat 372 Einträge. [Media.Tests.ps1](../tests/Media.Tests.ps1) prüft die SHA-256-Werte und die eingebettete Hilfe. Der Chainer kennt `-Client` und `-CertificateValidation:CheckCACN`. Die Argumentvorlage für das Clientpaket enthält `INSTALLLEVEL=100` und `CERTSECOPTION`. Die MSI-Tabelle ServiceInstall fehlt im x64-Clientpaket. Das passt zur gewünschten Rolle ohne Serverdienste.

Die MSI-Produktversion allein reicht zur Unterscheidung des Builds nicht aus. [ClientSetup.ps1](../src/guest/ClientSetup.ps1) prüft die Dateien `job.exe`, `ccppsh.dll`, `Microsoft.Hpc.Scheduler.dll` und `HpcJobManager.exe` aus dem x64-Paket. Die Prüfsummen stehen direkt in `Get-ClientBinaryHashes`. Die Chainer-Hilfe beschreibt die Schnittstelle, der Gast muss zusätzlich Signaturen, installierte Version, Rolle, Registrierung und wirksame Konfiguration prüfen. Beachte die [Konfigurationsvariablen im HPC-Änderungsprotokoll](https://github.com/Azure/hpcpack/blob/25374c26eadcbc6a206c5db89bee4aa3271a596b/CHANGELOG.md#L61).

```powershell
# Im Repository. Die externen Dateien bleiben außerhalb des Git-Verzeichnisses.
./tests/Media.Tests.ps1 -Path $zip
./tests/ClientSetup.Tests.ps1 -ClientBin $bin
# Zusätzlich auf einem vertrauenswürdigen Windows-System
./tests/Media.Tests.ps1 -Path $zip -CheckAuthenticode
```

`$zip` bezeichnet das unveränderte Vollmedium. Für `$bin` entpacke `setup/HpcClient_x64.msi` aus dem geprüften ZIP, extrahiere es in ein neues Verzeichnis und gib den Pfad zum Unterordner mit den vier Originaldateien an. Unter Linux eignet sich `msiextract -C <Ziel> <MSI>` aus msitools. Dieser Schritt führt das Setup nicht aus.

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
