# OPS01 in Phase 10A vorbereiten

Die Standortfunktion `Initialize-Run10Dependencies` ruft [PrepareStation.ps1](PrepareStation.ps1) einmal auf OPS01 auf. Dafür das geladene Benutzerprofil von `HPCLAB\McmAdmin`, erhöhte Windows PowerShell 5.1 x64, die Configuration-Manager-Konsole und PowerShell 7.4 oder neuer bereitstellen. Derselbe Benutzer stellt die Aufträge in Phase 10B bis 10E aus. Der lokale Schlüsselbund und DPAPI sind an dieses Profil gebunden.

## Vorbedingungen

- Die Site H08 auf CM01 verwaltet HN01, CN01, CN02, OPS01 und CL01 als genehmigte Clients. Auf OPS01 muss das Konto die Site lesen, Gerätesammlungen und Pakete erstellen, veröffentlichen und die vier eigenen Pakete aktualisieren dürfen.
- Der Controller öffnet eine [eigene Paketfreigabe auf CM01](PrepareShares.md). Schreibzugriff erhält nur die Build-Identität. Der Site-Server benötigt Lesezugriff. Der Controller richtet den [Austausch](../sccm/ConfigMgr/Initialize-Exchange.ps1) unter `\\CM01.hpc.test\HPC$` gesondert ein.
- OPS01 erzeugt getrennte Identitäten für die Code- und Dokumentsignatur in `CurrentUser\My`. Auf HN01, CN01 und CN02 liegt je ein nicht exportierbarer CMS-Empfängerschlüssel. Die [Laborintegration](LabIntegration.ps1) verteilt nur die öffentlichen Signaturzertifikate.
- Das Standortmodul liefert den geprüften vollständigen v8364-ZIP-Pfad und die Kennwörter als geschützte Objekte. Keine Kennwörter als Befehlszeilenargumente oder in JSON übergeben. Die Medienprüfung ist Teil aller vier Builds. Für die Vollmedienkopien der zwei Server- und Clientrevisionen auf CM01 ausreichend Platz für mindestens vier ZIPs zu je 1.302.621.666 Byte vorsehen. Der Verteilungspunkt, die MCM-Caches und der lokale Extraktionsordner benötigen zusätzlichen Speicher.

## Isolierte Labor-CA

[LabPki.ps1](LabPki.ps1) koordiniert die VMs in 10A. CA01 bleibt in der Arbeitsgruppe. Die eigenständige [Labor-CA](LabCaEngine.ps1) verwendet .NET unter PowerShell 7 und einen nicht exportierbaren Windows-Maschinenschlüssel. Die Lauf-ID gehört zum Namen der Wurzel. Weder Unternehmensvorlagen noch externe Aussteller oder Webregistrierung sind vorgesehen.

1. OPS01 erzeugt fünf getrennte Schlüssel und signierte PKCS#10-Anträge. An CA01 gehen ausschließlich die öffentlichen Anträge. Die [Richtlinie](../src/guest/RequestPolicy.ps1) prüft Aufbau, Besitznachweis und alle Erweiterungen einschließlich der sechs DNS-Namen.
2. CA01 speichert den Antrag je Generation. Erst ein eigener Freigabebefehl für genau diesen Lauf, diese Wurzel, diesen Slot und diesen SHA-256-Wert führt zur Ausstellung. Bei einem identischen erneuten Abruf erhält der Controller dasselbe Ergebnis.
3. CA01 widerruft ausschließlich das zusätzliche Prüfzertifikat. Ein statischer IIS-Standort liefert die für drei Tage gültige signierte Sperrliste über `http://10.77.0.5/<Lauf-ID>.crl` aus. Die [Netzregeln](../mcm/infra/security.tf) begrenzen den Zugriff auf OPS01, die drei Clusterknoten und CL01.
4. Alle fünf Maschinen vergleichen den Hash der Sperrliste, müssen B online akzeptieren, die Probe mit genau dem Status `Revoked` ablehnen und einen falschen Zielnamen erkennen. `LabPki.json` belegt die Prüfungen pro Maschine. Ein unerreichbarer Verteilungspunkt zählt als Fehler.
5. [OPS01](LabEnrollment.ps1) erzeugt für C ein geschütztes PFX. Für D bleiben Antrag, verschlüsselter privater Schlüssel und öffentliche Antwort getrennt. Für E signiert OPS01 je Gerät einen individuell verschlüsselten Übergabeauftrag. [Die Empfänger](LabTrust.ps1) installieren E vor dem Paketlauf und prüfen den lokalen Schlüssel mit denselben Regeln wie die Betriebswerkzeuge. CL01 erhält ausschließlich öffentliches CA-Vertrauen.

## Eingaben und Aufruf

Im privaten lokalen Verzeichnis `C:\Hpc08Media\LabInput` liegen die öffentlichen DER-Dateien `HN01.cer`, `CN01.cer`, `CN02.cer`, die laborinternen Antworten, die geschützten Schlüsseldateien und `Station.json`. Alle Kennwörter für die lokalen Zertifikatsdateien sind mit DPAPI an das Profil des ausstellenden Benutzers gebunden. Die privaten Dateien verbleiben bis zum Abbau auf OPS01.

| Feld in Station.json | Bedeutung |
|---|---|
| `RunId`, `Expires`, `ApproveRetireA` | Freigegebene 32-stellige Lauf-ID, Ende des Agentenzugangs in Unix-Sekunden und explizite Vorabfreigabe `true` für die Stilllegung von A |
| `SourceRoot` | Festgelegte UNC-Freigabe `\\CM01.hpc.test\HpcPackages$` |
| `DeviceIds` | Die sechs durch H08 bestätigten ResourceIDs. Vor dem Anlegen der fünf Sammlungen muss jede Ziel-ID unverändert sein. SQL01 ist kein Paketziel. |
| `RootSha256`, `IssuerSha256` | Zwei Listen mit je demselben einzigen SHA-256-Wert der Laufwurzel |
| `Recipients` | Objekt mit genau den öffentlichen Empfänger-Hashes für `HN01`, `CN01`, `CN02` |
| `CodeSigner`, `OrderSigner`, `OrderSignerSha256` | Zwei verschiedene 40-stellige Zertifikatfingerabdrücke und der SHA-256-Wert des Auftragszertifikats |
| `BLeaf`, `CLeaf`, `DLeaf`, `CFileSha256` | SHA-256 der drei öffentlichen Blätter sowie der geschützten C-Datei |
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
}
$prepared = Initialize-Run10Station @options
```

Der Befehl erzeugt die Server- und Clientprofile aus den freigegebenen Daten und der festen Topologie. Er prüft C, die Empfänger und Signierer, schützt die Auftragszugänge lokal mit DPAPI, signiert beide Revisionen der Server- und Clientpakete samt Release-Freigaben und die Clientprüfungen und überprüft fünf ausgewertete Einzelsammlungen. Erst danach schreibt er `Approved.json`. Bestehende Laufverzeichnisse und Sammlungen werden nicht überschrieben. Nach einem unvollständigen Aufbau den Befund sichern und den Teillauf aufräumen.

Das Standortmodul gibt das Ergebnis an den Controller zurück. Dieser entzieht den SMB-Schreibzugriff, prüft das Clusterprofil vor dem Einrichten des Austauschs und übernimmt die [Einrichtung der Clientprüfung](PrepareClient.md) auf HN01 und CL01. Die [Veröffentlichung](Station.ps1) erfolgt in Phase 10B für die Server und 10C für CL01.

Die Veröffentlichung des Clients erzeugt `ClientPublication.json`. Das Paketprofil `Client.json` bleibt unverändert. Bei einem erneuten Aufruf vergleicht OPS01 die vorherigen Belege mit der Freigabe und dem tatsächlichen MCM-Status.


Die [zweite Revision](../sccm/docs/Run10.md#10e--paketupdate-deinstallation-und-wiederherstellung) liegt unter `ServerR2` und `ClientR2` auf der versiegelten Freigabe. OPS01 bindet sie mit ihren SHA-256-Werten an `Approved.json`. Erst nach der Sicherung von 10D darf die Station die zweite Revision veröffentlichen. Die Datei `PublishR2.json` enthält dieselben vier Paket-IDs mit höheren Quellversionen. Die ursprünglichen Journale bleiben unverändert.
