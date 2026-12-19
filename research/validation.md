# Prüfung von CA und Zertifikatsnamen in Build 6.3.8364

Der [Gastcode](../src/guest/Main.ps1) setzt nach einem bestätigten Setup-Ergebnis 0 oder 3010 auf allen drei HPC-VMs `HKLM\SOFTWARE\Microsoft\HPC\CertificateValidationType` als `REG_DWORD` auf **2**. Er öffnet dafür beide [Windows-Registrierungsansichten](https://learn.microsoft.com/dotnet/api/microsoft.win32.registrykey.openbasekey) getrennt. Die 64-Bit-Installation muss bereits vorhanden sein. Eine fehlende 32-Bit-Ansicht wird beim Einrichten ergänzt. Der Schritt liest beide Werte zurück. `Health` liest ausschließlich und scheitert bei Abweichung, fehlendem Wert oder falschem Typ.

## Belege aus dem Vollmedium

Das [Microsoft-Vollmedium](https://www.microsoft.com/en-us/download/details.aspx?id=108895) wurde [statisch geprüft](medium.md). Die folgenden Befunde stammen aus dem Verzeichnis `setup`. Für die MSI-Tabellen genügt ein lesender Export mit `msiinfo export <Datei> <Tabelle>`.

| Quelle | Befund |
|---|---|
| `HpcSetupChainer.exe`, .NET-Metadaten `CertificateValidationOption` | `SkipCACNCheck = 0`, `SkipCNCheck = 1`, `CheckCACN = 2`. Die Hilfe nennt den Parameter `-CertificateValidation` explizit für `-Client`. |
| `HpcCompute_x64.msi` und `HpcClient_x64.msi`, Tabellen `Property` und `Registry` | `CERTSECOPTION` hat den Standardwert `#1`. Beide registrieren `CertificateValidationType` über `[CERTSECOPTION]`. Die [MSI-Syntax](https://learn.microsoft.com/windows/win32/msi/registry-table) kennzeichnet damit eine Ganzzahl. |
| `Component` und `FeatureComponents` | `SecurityOptionRegistry32` und `SecurityOptionRegistry64` gehören zu `StandaloneCN` bzw. `Programmability`. Der jeweils tatsächlich installierte Funktionsumfang und die Parameter des Chainers entscheiden über die wirksamen Werte. Eine pauschale Aussage zum Endzustand jeder Rolle lässt sich daraus nicht ableiten. |

Microsoft beschreibt den [Verzicht auf Namens- und CA-Prüfung bei 1 bzw. 0](https://github.com/Azure/hpcpack/blob/25374c26eadcbc6a206c5db89bee4aa3271a596b/CHANGELOG.md#L190-L203) und die [Übersteuerung durch Umgebungsvariablen](https://github.com/Azure/hpcpack/blob/25374c26eadcbc6a206c5db89bee4aa3271a596b/CHANGELOG.md#L61-L65). Das Labor bricht ab, wenn `CCP_CONFIG_CertificateValidationType` maschinenweit, beim ausführenden Benutzer oder im aktuellen Prozess gesetzt ist. Andere Benutzerprofile und bereits laufende Prozesse sind damit nicht vollständig erfasst.

## Grenzen des Nachweises

Ein isolierter PowerShell-Test mit simulierten Registry-Schlüsseln prüfte beide erfolgreichen Setup-Codes, einen Fehlercode, die Schreibfreiheit von `Health`, abweichende Werte, falschen Datentyp, eine fehlende Ansicht und eine Umgebungsvariable. Auf Windows Server 2025 bleibt zu prüfen, ob alle Dienste nach dem Neustart das [vorgesehene Zertifikat](certificates.md) verwenden und Verbindungen mit falschem Namen oder fehlendem Vertrauen tatsächlich ablehnen. Bei Namensfehlern zuerst den verwendeten DNS-Namen und die SANs prüfen. Die Validierung muss eingeschaltet bleiben.
