# AD CS im Testforest – Ausgabe, Wiederaufnahme und Sperrung

[Issuance.ps1](../src/guest/Issuance.ps1) läuft lokal als SYSTEM auf dem CA-Host (lokal CA01, bei vier VMs DC01). Die [CA-Einrichtung](authority.md) prüft die Rolle des Rechners, Laborkennung, CA-Konfiguration und den erwarteten Fingerabdruck der Stamm-CA. Wer SYSTEM oder den Azure-Ausführungskanal auf dem CA-Host kontrolliert, kann diese Schutzmaßnahmen umgehen. Der Aufbau eignet sich ausschließlich für das isolierte Labor.

## Antrag und Freigabe

1. Der Operator erzeugt einen RSA-Schlüssel und eine signierte PKCS#10-Anforderung. Der CA-Host erhält nur den öffentlichen Antrag. [RequestPolicy.ps1](../src/guest/RequestPolicy.ps1) prüft die Signatur und das [festgelegte Profil](request-policy.md) vor jedem Ausstellungsversuch. Ein abweichender Antrag erreicht die CA nicht.
2. Unter `C:\ProgramData\Hpc8364Lab\authority` verwaltet das Skript für `probe`, `v1` und `v2` je eine Datei `issue-<Generation>.json`. Die Dateien erben die Rechte für SYSTEM und Administratoren. Eine exklusive Dateisperre serialisiert die Vorgänge. Die Einträge enthalten Laborkennung, CA-Pin, SHA-256-Prüfsummen des Antrags und des öffentlichen Schlüssels, Status und später Request-ID, Seriennummer und Fingerabdruck. Der Schlüssel muss sich je Generation ändern.
3. [ICertRequest.Submit](https://learn.microsoft.com/en-us/windows/win32/api/certcli/nf-certcli-icertrequest-submit) erwartet hier Base64-PKCS#10 ohne zusätzliche Attribute. Nur die Antwort `CR_DISP_UNDER_SUBMISSION` (5) mit positiver ID ist zulässig. Selbst eine sofortige Ausgabe stoppt den Ablauf. In diesem Fall müssen die CA-Policy und ein eventuell bereits ausgestelltes Zertifikat untersucht werden.
4. Eine [ICertView-Abfrage](https://learn.microsoft.com/en-us/windows/win32/api/certview/nf-certview-icertview-setrestriction) beschränkt die Ergebnismenge auf genau diese `Request.RequestID`. Das Skript vergleicht den SHA-256-Wert des DER aus `Request.RawRequest` mit dem lokalen Eintrag. Die [MS-CSRA-Spezifikation](https://learn.microsoft.com/en-us/openspecs/windows_protocols/ms-csra/07e92aa5-b7d4-446a-b5b8-cfe775993388) beschreibt die Spalten. Fehlende, mehrdeutige oder veränderte Einträge brechen den Vorgang ab.
5. [RetrievePending](https://learn.microsoft.com/en-us/windows/win32/api/certcli/nf-certcli-icertrequest-retrievepending) ermittelt den Zustand der ID. Nur ein noch wartender Antrag im lokalen Status `pending` darf über [ResubmitRequest](https://learn.microsoft.com/en-us/windows/win32/api/certadm/nf-certadm-icertadmin-resubmitrequest) freigegeben werden. Für die Rückgabe muss AD CS den Status `CR_DISP_ISSUED` (3) liefern. Der CA-Host prüft Aussteller-DN, Root-Pin, CN, Endzertifikat, Schlüsselbindung und CA-Status. Bei Wiederholung müssen zusätzlich Fingerabdruck und Seriennummer übereinstimmen. Die [Prüfung des ausgestellten Zertifikats](certificates.md) vor der Verteilung bleibt erforderlich.

## Verhalten bei Unterbrechungen

| Lokaler Status | Sichere Fortsetzung |
|---|---|
| `submitting` | Es fehlt eine zweifelsfreie ID. Das Skript sendet keinen zweiten Antrag. Die CA lokal auf ausstehende und bereits ausgestellte Anträge prüfen. Im Wegwerflabor bei unklarem Zustand neu aufbauen. Keinesfalls pauschal ausstehende Anträge genehmigen oder das Journal löschen. |
| `pending` | Denselben signierten Antrag erneut verwenden. War die Freigabe schon erfolgreich, wird das Zertifikat anhand derselben ID abgeholt. |
| `issued` | Derselbe Antrag liefert dasselbe noch gültige Zertifikat. Ein anderer Antrag für diese Generation wird abgelehnt. |
| `revoking` oder `revoked` | Ausgabe gesperrt. Den Sperrvorgang mit demselben Fingerabdruck wiederholen. AD CS wird erneut geprüft und die vollständige Sperrliste neu veröffentlicht. |

## Sperrung nach dem Wechsel

Nur die Probe und die abgelöste Generation `v1` sind als Sperrziele vorgesehen. Die Entscheidung, ob die Umstellung des Clusters erfolgreich abgeschlossen wurde, fällt im übergeordneten Ablauf. Der CA-Host prüft den Fingerabdruck gegen den lokalen Eintrag und liest `RawCertificate` über dieselbe Request-ID. Die Seriennummer stammt direkt aus diesem Zertifikat. Die externe Eingabe kann keine freie Seriennummer vorgeben.

[IsValidCertificate](https://learn.microsoft.com/en-us/windows/win32/api/certadm/nf-certadm-icertadmin-isvalidcertificate) ermittelt den CA-Status. Bei `CA_DISP_VALID` (3) sperrt [RevokeCertificate](https://learn.microsoft.com/en-us/windows/win32/api/certadm/nf-certadm-icertadmin-revokecertificate) mit Grund `superseded` (4), sofort wirksam (OLE-Datum 0). Anschließend sind `CA_DISP_REVOKED` (2) und [GetRevocationReason](https://learn.microsoft.com/en-us/windows/win32/api/certadm/nf-certadm-icertadmin-getrevocationreason) gleich 4 erforderlich. Ein abweichender Sperrgrund wird nicht überschrieben. Die [CA-Funktion](../src/guest/Authority.ps1) veröffentlicht und überprüft die neue Basis-CRL. Ihre Verteilung und die Prüfung auf allen drei HPC-Rechnern sind eigene Schritte. Eine erfolgreiche CA-Antwort belegt weder die Übernahme der neuen Liste in jeden Cache noch eine Sperrprüfung durch HPC Pack selbst.

## Prüfgrenze

`pwsh -NoProfile -File ./tests/Issuance.Tests.ps1` verwendet echte RSA-Schlüssel, signierte Anträge, X.509-Zertifikate und temporäre Journaldateien. Die [Tests](../tests/Issuance.Tests.ps1) simulieren COM und CRL-Veröffentlichung. Sie decken unter anderem falsche Pins, vertauschte oder mehrdeutige CA-Datensätze, verlorene Antworten, eine unerwartete Sofortausgabe, Schlüsselwiederverwendung, falsche Sperrziele und Wiederholung nach einem CRL-Fehler ab.

Auf Windows Server 2025 verbleiben als Abnahmepunkte die tatsächliche COM-Bindung unter Windows PowerShell 5.1, die Rechte von SYSTEM, der bytegleiche Roh-Antrag in der CA-Datenbank sowie der Sperrnachweis auf sämtlichen Knoten. Die numerischen Werte folgen den Microsoft-SDK-Headern [CertCli.h](https://github.com/microsoft/win32metadata/blob/main/generation/WinSDK/RecompiledIdlHeaders/um/CertCli.h), [CertView.h](https://github.com/microsoft/win32metadata/blob/main/generation/WinSDK/RecompiledIdlHeaders/um/CertView.h) und [CertAdm.h](https://github.com/microsoft/win32metadata/blob/main/generation/WinSDK/RecompiledIdlHeaders/um/CertAdm.h).
