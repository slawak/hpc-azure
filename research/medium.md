# Statische Prüfung des Vollmediums 6.3.8364

**Stand 18.12.2026** · [Microsoft Download Center, ID 108895](https://www.microsoft.com/en-us/download/details.aspx?id=108895) · [Original-ZIP von Microsoft](https://download.microsoft.com/download/382cfed8-60e9-49d3-b98f-56e7d7da7dca/HPCPack2019Update3-Full-v8364.zip)

**Ergebnis.** Die Hilfe im tatsächlichen Installer enthält die sieben SQL-Verbindungsparameter für einen einzelnen Head. Die mitgelieferte Konfiguration registriert den von Microsoft beschriebenen SQL-Authentifizierungsprovider. Ob der unbeaufsichtigte Erstaufbau mit verwalteter Identität ohne Dialog, ohne unnötige Rechte und ohne lokalen Datenbank-Fallback gelingt, bleibt ein Abnahmepunkt für Windows Server 2025 in Azure.

## Bezugsnachweis und Reproduktion

Die Microsoft-Downloadseite listet das Vollmedium `HPCPack2019Update3-Full-v8364.zip` für Neuinstallationen und ein separates Update `KB5134825_x64.exe`. Geprüft wurde das Vollmedium. Das Repository enthält weder das Archiv noch Microsoft-Programmdateien. Der Abruf erfolgte über HTTPS in Teilstücken mit Status 206, geprüften Bytebereichen und einheitlichem ETag. `sha256sum` und Python `hashlib` lieferten dasselbe Ergebnis. Die CRC-Prüfung aller Einträge per `zipfile.ZipFile.testzip()` meldete keinen Fehler.

| Merkmal | Ergebnis |
|---|---|
| Paketgröße | 1.302.621.666 Byte |
| ZIP-Einträge einschließlich Verzeichnissen | 372 |
| SHA-256 des ZIP | `30d5949c3994812d93aeff7dd518f5fb421e9baf1a375f0cdd901831b32fe04f` |
| SHA-256 von `setup.exe` | `92b9fb2714f4ff914957e237178511c01fc7dbb93d4b864f7599efd7db9bcc98` |
| SHA-256 von `setup/HpcSetupChainer.exe` | `8302c5f9b53e24820c7b2049847f8d2a17ed2d659256d98ed292c5f9820c781b` |

Alle Hashwerte wurden am bezogenen Original selbst ermittelt. Auf der geprüften Downloadseite war kein separat veröffentlichter Microsoft-Prüfwert erkennbar. Ein HTTP-ETag belegt keine Echtheit. Bei Abweichung die Installation stoppen, Quelle und Signaturen neu prüfen und eine Änderung des Referenzwerts unabhängig begutachten. Kein automatisches Aktualisieren bei einem Downloadfehler.

Mit einem lokal gespeicherten Vollmedium vom Repository-Stamm aus prüfen. Der [Medientest](../tests/Media.Tests.ps1) enthält die vollständige Hashliste für sieben Komponenten und führt keinen Inhalt des ZIP aus.

```powershell
$zip = './HPCPack2019Update3-Full-v8364.zip'
Get-FileHash -LiteralPath $zip -Algorithm SHA256
pwsh -NoProfile -File ./tests/Media.Tests.ps1 -Path $zip

# Optional unter Windows mit aktueller Vertrauenskette und erreichbaren Sperrlisten
pwsh -NoProfile -File ./tests/Media.Tests.ps1 -Path $zip -CheckAuthenticode
```

Der erste Testlauf bestand mit PowerShell 7.6.9 unter Linux. Auch die Negativtests funktionierten. Ein gekürzter Download scheiterte an der Größe und eine gleich große Datei mit falschem Inhalt am SHA-256, jeweils mit Exitcode 1. Ohne `-Path` meldet das Skript ausdrücklich `SKIP`. Der Windows-Pfad mit [Get-AuthenticodeSignature](https://learn.microsoft.com/en-us/powershell/module/microsoft.powershell.security/get-authenticodesignature?view=powershell-5.1) und nativer Dateiversionsprüfung wurde hier nicht ausgeführt. Er schreibt ausschließlich die sieben ausgewählten Dateien in ein temporäres Verzeichnis und räumt danach auf. Die im [Installationsskript](../src/guest/Setup.ps1) eingebauten Prüfungen bleiben erforderlich.

## Signaturen und Vertrauenskette

[osslsigncode 2.9](https://github.com/mtrojnar/osslsigncode) prüfte die beiden EXE-Dateien, die drei MSI-Pakete `HpcClient_x64`, `HpcCompute_x64`, `HpcServer_x64` und die beiden Skripte `CreateHpcCertificate.ps1` und `SetupHpcDatabase.ps1`. Alle sieben Prüfungen endeten mit gültiger Signatur von Microsoft Corporation, bestätigtem Zeitstempel und erfolgreichen Prüfungen der beiden angegebenen Sperrlisten. Referenz für die Vertrauensanker ist das [Microsoft PKI Repository](https://www.microsoft.com/pkiops/docs/repository.htm).

| Prüfung | Kette | Manuell über HTTPS geladene Sperrliste |
|---|---|---|
| Herausgeber | Microsoft Code Signing PCA 2024 → [Microsoft Root Certificate Authority 2011](https://www.microsoft.com/pki/certs/MicRooCerAut2011_2011_03_22.crt) | [Code Signing PCA 2024](https://www.microsoft.com/pkiops/crl/Microsoft%20Code%20Signing%20PCA%202024.crl) |
| Zeitstempel | Microsoft Time-Stamp PCA 2010 → [Microsoft Root Certificate Authority 2010](https://www.microsoft.com/pki/certs/MicRooCerAut_2010-06-23.crt) | [Time-Stamp PCA 2010](<https://www.microsoft.com/pkiops/crl/Microsoft%20Time-Stamp%20PCA%202010(1).crl>) |

Die PEM-Dateien für die Vertrauensanker und Sperrlisten wurden lokal bereitgestellt. `-ignore-cdp` unterband den automatischen Abruf aus den eingebetteten Verteilpunkten. Die expliziten CRL-Prüfungen blieben aktiv. Mit den lokalen Dateinamen der Prüfung lässt sich der Aufruf für eine der sieben Dateien wie folgt wiederholen.

```sh
osslsigncode verify -CAfile root.pem -TSA-CAfile tsas.pem \
  -CRLfile sign.pem -TSA-CRLfile stamp10crl.pem -ignore-cdp -in setup.exe
```

**Warnung bei einem Zeitstempel.** Für `CreateHpcCertificate.ps1` meldete das Werkzeug bei der CRL-Verarbeitung eine ignorierte Zertifikatsablaufwarnung. Der Zeitstempel lag am 29.10.2026 um 21:35:26 UTC. Das Zertifikat des Zeitstempeldienstes lief am 13.11.2026 ab. Die endgültige Zeitstempel- und Signaturprüfung war erfolgreich. Bei abweichendem Windows-Vertrauensurteil abbrechen und die Kette untersuchen. Für die übrigen ZIP-Einträge gab es keine individuelle Signaturfreigabe.

## Versionsfallen und Installationsparameter

Die Auswertung umfasste lesenden Zugriff auf PE-Versionsfelder, eingebettete UTF-16LE-Hilfetexte, MSI-Tabellen sowie XML-, SQL- und Skriptdateien. `msiinfo export` und `msiextract` aus [msitools](https://gitlab.gnome.org/GNOME/msitools) erlaubten die Prüfung ohne Programmstart. Kein Bestandteil des HPC-Pakets wurde ausgeführt oder dekompiliert.

| Fundstelle im Medium oder in der MSI-Nutzlast | Befund | Konsequenz für die Abnahme |
|---|---|---|
| `setup.exe` | `FileVersion 6.3.8364.0` | Vor dem Start prüfen. |
| `setup/HpcServer_x64.msi` sowie `setup/HpcClient_x64.msi` und `setup/HpcWebComponents.msi`, Tabelle `Property` | `ProductVersion 6.3.8328.0` | Eine alleinige Prüfung der MSI-Version würde den Build falsch einordnen. |
| `setup/HpcCompute_x64.msi`, Tabelle `Property` | Compact ComputeNode, `6.3.8364.0` | Die reguläre Compute-Rolle ist auch als Feature `ComputeNode` des Server-MSI sichtbar. |
| `Bin/HpcScheduler.exe`, `Bin/HpcNodeManager.exe`, `HpcServerVersion.dll`, `HpcClientVersion.dll`, `CCPPSH.dll` | Dateiversion `6.3.8364.0` | Für die Vollinstallation auch die [rollenbezogenen DLLs](versions-8363-8364.md) und die laufenden Dienste prüfen. Dienst-EXEs allein belegen keinen Patchstand. |
| `PowerShell/Microsoft.Hpc/Microsoft.Hpc.psd1` | Modulversion `6.0.0.0`, RootModule `CCPPSH.dll` | Für Build-Checks die Binärdatei verwenden. Lokale Cmdlet-Hilfe liegt in `Bin/CCPPSH.dll-Help.xml`. |

Der eingebettete Einzel-Head-Hilfetext in `setup/HpcSetupChainer.exe` beschreibt `-Unattend -HeadNode` mit `-SSLThumbprint` und den folgenden Verbindungen. Die Compute-Variante verwendet `-ComputeNode:<head>` und `-SSLThumbprint`. Den privaten Schlüssel daher bereits vor Setup geschützt in den passenden Computerspeicher importieren. PFX-Kennwörter in der Prozessbefehlszeile vermeiden.

| Schalter | Katalog im Microsoft-DBA-Skript |
|---|---|
| `-MgmtDbConStr` | `HPCManagement` |
| `-SchdDbConStr` | `HPCScheduler` |
| `-RptDbConStr` | `HPCReporting` |
| `-DiagDbConStr` | `HPCDiagnostics` |
| `-MonDbConStr` | `HPCMonitoring` |
| `-HAStorageDbConStr` | `HPCHAStorage` |
| `-HAWitnessDbConStr` | `HPCHAWitness` |

Die Microsoft-DSC-Beispiele für [Head](https://github.com/Azure/hpcpack-template/blob/dea762e0b8150a2fcf9788a8226a48e74f9cd366/SharedResources/Src/InstallPrimaryHeadNode/xHpcPack/DSCResources/MSFT_xHpcHeadNodeInstall/MSFT_xHpcHeadNodeInstall.psm1#L127-L181) und [Compute](https://github.com/Azure/hpcpack-template/blob/dea762e0b8150a2fcf9788a8226a48e74f9cd366/SharedResources/Src/InstallHpcNode/xHpcPack/DSCResources/MSFT_xHpcNodeInstall/MSFT_xHpcNodeInstall.psm1#L98-L130) ergänzen die Hilfe für `-Quiet`. Die Einzel-Head-Zeile führt `-ClusterName` nicht auf. Dieser Parameter erscheint in den HA-Varianten. Für den einfachen Aufbau die minimalen Parameter wählen. Nach einem Fehler die lokalen `HPCSetupLogs` unter `%windir%\Temp` geschützt auswerten. Vor Weitergabe Verbindungsdaten und Identifikatoren entfernen. Bei bereits befüllten Datenbanken vor jedem erneuten Lauf abbrechen und die Ursache untersuchen.

## SQL-Berechtigungen und Grenzen der Beispiele

- `setup/SetupHpcDatabase.ps1`, Zeilen 14–58, erwartet für die DBA-Vorbereitung `sysadmin`, den Server, einen Domänenbenutzer und die Liste der Head-Computerkonten. Standardmäßig entstehen sieben Datenbanken. `-LegacyHaMode` lässt die letzten beiden weg. Die Zeilen 61–87 vergeben Rechte für Setup und Computerkonten sowie optional die Berichtsgruppe. Die Deklaration von `SupportsShouldProcess` und `-Force` enthält im ausführenden Code keinen expliziten Aufruf von `ShouldProcess()` und keine Abfrage von `$Force`. Eine Schutzwirkung von `-WhatIf` darf daher nicht vorausgesetzt werden.
- `CreateHpcDatabase.sql` arbeitet mit Datenbankdateipfaden. `AddDbUserForHpcSetupUser.sql` und `AddDbUserForHpcService.sql` erstellen Windows-Logins, löschen gegebenenfalls gleichnamige Datenbankbenutzer und erzeugen sie erneut. Sie vergeben `db_datareader`, `db_datawriter`, `db_ddladmin`, `EXECUTE` und `VIEW DEFINITION`, bei Setup zusätzlich `ALTER`. `DefineErrorMessages.sql` nutzt `sp_addmessage`. Diese instanzbezogenen Schritte eignen sich für den [separaten SQL-Server-Pfad](https://learn.microsoft.com/en-us/powershell/high-performance-computing/step-1-prepare-the-remote-database-servers?view=hpc19-ps). Für Azure SQL Database muss die Bereitstellung je Katalog und Identität erfolgen. Eine dauerhafte `sysadmin`-Berechtigung für HPC-Dienste lässt sich daraus nicht ableiten.
- `setup/HpcSetupChainer.exe.config`, Zeilen 6–10, ordnet `Active Directory Interactive` dem `Microsoft.Azure.Services.AppAuthentication.SqlAppAuthenticationProvider` zu. Derselbe Provider ist in mehreren Dienstkonfigurationen vorhanden. Der Installer enthält außerdem eine Vorlage mit `UID=AnyString`. Die [Microsoft-Anleitung für eine benutzerseitig zugewiesene Identität](https://learn.microsoft.com/en-us/powershell/high-performance-computing/modify-hpcpack-sqlauth-usermanaged-identity?view=hpc19-ps) beschreibt die Umstellung mit der Client-ID als `User ID`. Die Schreibweise ist HPC-spezifisch. Der Provider in einem beliebigen anderen SQL-Client kann bei demselben Text eine interaktive Anmeldung verlangen.
- Zur Abnahme in Azure jede Verbindung unter der vorgesehenen Identität testen. Im Erstlauf muss Setup ohne angemeldeten Benutzer fertig werden. Danach in allen sieben Zielkatalogen das erwartete Schema und die effektive Identität nachweisen, temporäre Rechte entziehen, neu starten und einen Job ausführen. Die statisch gelesene Konfiguration bestätigt weder die tatsächliche Identitätsauswahl noch die minimal erforderlichen Rechte.

## Zertifikatserzeugung und Wechsel

`setup/CreateHpcCertificate.ps1` verlangt in Zeilen 12–25 unter anderem Pfad und `SecureString`-Kennwort. Zeilen 27–59 wählen den Microsoft Enhanced RSA and AES Cryptographic Provider, KeySpec 1, 2048 Bit, exportierbaren Schlüssel im Benutzerkontext, `DigitalSignature` und `KeyEncipherment` sowie Client- und Server-EKU. Zeilen 61–88 erzeugen mit SHA-256 ein selbstsigniertes Zertifikat für fünf Jahre, exportieren eine PFX-Datei und entfernen das Zertifikat aus `CurrentUser\My`.

Das Beispiel setzt weder `KeyAgreement` noch `KeyCertSign`. Beim Abgleich mit [Microsofts Voraussetzungen, Abschnitt 1.8](https://learn.microsoft.com/en-us/powershell/high-performance-computing/step-1-prepare-for-your-deployment?view=hpc19-ps) müssen Zertifikatsprofil, lokales Vertrauen, Schlüsselzugriff der Dienste und Zielstore jeweils gesondert geprüft werden. Keine CA-Schlüssel an Clusterknoten verteilen. Das Beispiel übernimmt weder sicheren Transport noch Rotation oder Entzug. Den Wechsel anhand der [Änderungen für zwei Zertifikate](https://github.com/Azure/hpcpack/blob/25374c26eadcbc6a206c5db89bee4aa3271a596b/CHANGELOG.md#L15-L33) und der [Anleitung zur Zertifikatsverwaltung](https://learn.microsoft.com/en-us/powershell/high-performance-computing/manage-hpc-pack-certificates?view=hpc19-ps) mit einem neuen Schlüsselpaar und kontrollierter Überschneidung erproben. Den alten Schlüssel erst nach erfolgreicher Kommunikation und einem Job auf beiden Compute-Knoten ausmustern.
