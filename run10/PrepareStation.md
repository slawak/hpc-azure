# OPS01 in Phase 10A vorbereiten

Die Standortfunktion `Initialize-Run10Dependencies` ruft [PrepareStation.ps1](PrepareStation.ps1) einmal auf OPS01 auf. Dafür das geladene Benutzerprofil von `HPCLAB\McmAdmin`, erhöhte Windows PowerShell 5.1 x64, die Configuration-Manager-Konsole und PowerShell 7.4 oder neuer bereitstellen. Derselbe Benutzer stellt die Aufträge in Phase 10B bis 10D aus. Der lokale Schlüsselbund und DPAPI sind an dieses Profil gebunden.

## Vorbedingungen

- Die Site H08 auf CM01 verwaltet HN01, CN01, CN02, OPS01 und CL01 als genehmigte Clients. Auf OPS01 muss das Konto die Site lesen, Gerätesammlungen und Pakete erstellen und veröffentlichen dürfen.
- Der Controller öffnet eine [eigene Paketfreigabe auf CM01](PrepareShares.md). Schreibzugriff erhält nur die Build-Identität. Der Site-Server benötigt Lesezugriff. Der Controller richtet den [Austausch](../sccm/ConfigMgr/Initialize-Exchange.ps1) unter `\\CM01.hpc.test\HPC$` gesondert ein.
- Die PKI stellt getrennte, einsatzbereite Zertifikate für Codesignatur und Dokumentsignatur in `CurrentUser\My`, die Empfängerschlüssel auf den drei Servern, die Vertrauenskette und die Enterprise-CA-Vorlage bereit. Die Skriptsignatur muss auf den Zielgeräten vertrauenswürdig sein. E ist auf den drei Servern installiert. Die Vorlage für B muss die automatische Ausstellung erlauben.
- Das Standortmodul liefert den geprüften vollständigen v8364-ZIP-Pfad und die Kennwörter als geschützte Objekte. Keine Kennwörter als Befehlszeilenargumente oder in JSON übergeben. Die Medienprüfung ist Teil beider Builds.

## Eingaben und Aufruf

Im privaten lokalen Eingabeverzeichnis liegen die öffentlichen DER-Dateien `HN01.cer`, `CN01.cer`, `CN02.cer`, das geschützte `C.pfx`, die autorisierte CSR-Anbindung `Submit-D.ps1` und `Station.json`. Die CSR-Anbindung nimmt `-RequestPath`, `-RequestSha256` und `-OutputPath` entgegen, legt die externe Antwort dort ab und liefert genau den unabhängig bestätigten SHA-256-Wert des Zertifikats.

| Feld in Station.json | Bedeutung |
|---|---|
| `RunId`, `Expires`, `ApproveRetireA` | Freigegebene 32-stellige Lauf-ID, Ende des Agentenzugangs in Unix-Sekunden und explizite Vorabfreigabe `true` für die Stilllegung von A |
| `SourceRoot` | Festgelegte UNC-Freigabe `\\CM01.hpc.test\HpcPackages$` |
| `CA`, `Template` | `CA01.hpc.test\<CA-Name>` und Kurzname der HPC-Zertifikatvorlage |
| `RootSha256`, `IssuerSha256` | Nichtleere Listen der zugelassenen Zertifikat-Hashes |
| `Recipients` | Objekt mit genau den öffentlichen Empfänger-Hashes für `HN01`, `CN01`, `CN02` |
| `CodeSigner`, `OrderSigner`, `OrderSignerSha256` | Zwei verschiedene 40-stellige Zertifikatfingerabdrücke und der SHA-256-Wert des Auftragszertifikats |
| `CFileSha256`, `CLeaf`, `CsrBridgeSha256` | SHA-256 von PFX-Datei, öffentlichem C-Zertifikat und CSR-Skript |
| `EThumbprint`, `ELeaf` | 40-stelliger Fingerabdruck und SHA-256 des vorinstallierten E-Zertifikats |

SHA-256-Werte als 64 kleine Hex-Zeichen verwenden. Den Hash von `Station.json` aus der gesicherten Freigabe des Standorts beziehen. Die folgenden Variablen werden innerhalb der lokalen Integration gesetzt.

```powershell
. 'C:\Program Files\Hpc08Agent\run10\PrepareStation.ps1'
$options = @{
    RunId = $runId
    InputDirectory = $privateInput
    InputSha256 = $approvedStationDigest
    MediaPath = $mediaPath
    SetupCredential = $setupCredential
    JobCredential = $jobCredential
    CPassword = $externalPassword
}
$prepared = Initialize-Run10Station @options
```

Der Befehl erzeugt die Server- und Clientprofile aus den freigegebenen Daten und der festen Topologie. Er prüft C, die Empfänger und Signierer, schützt die Auftragszugänge lokal mit DPAPI, signiert beide Releases und die Clientprüfungen und überprüft fünf ausgewertete Einzelsammlungen. Erst danach schreibt er `Approved.json`. Bestehende Laufverzeichnisse und Sammlungen werden nicht überschrieben. Nach einem unvollständigen Aufbau den Befund sichern und den Teillauf aufräumen.

Das Standortmodul gibt das Ergebnis an den Controller zurück. Dieser entzieht den SMB-Schreibzugriff, prüft das Clusterprofil vor dem Einrichten des Austauschs und übernimmt die [Einrichtung der Clientprüfung](PrepareClient.md) auf HN01 und CL01. Die [Veröffentlichung](Station.ps1) erfolgt in Phase 10B für die Server und 10C für CL01.
