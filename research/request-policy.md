# Welche Anträge darf die Labor-CA signieren?

[New-LabHpcRequest](../src/Certificates.ps1) erzeugt auf dem Steuerrechner bei Erstausstellung und Rotation einen PKCS#10-Antrag. Auf dem CA-Host (lokal CA01, bei vier VMs DC01) prüft [Assert-LabHpcCsr](../src/guest/RequestPolicy.ps1) das einzige erlaubte Antragsformat vor der Übergabe an AD CS. Eine Abweichung löst einen Fehler aus. Diese Prüfung gilt für den Pfad über [Issuance.ps1](../src/guest/Issuance.ps1). Wer direkt auf die CA zugreifen kann, unterliegt deren Berechtigungen und Richtlinien. Der Prüfer ist kein AD-CS-Richtlinienmodul.

## Freigegebenes Profil

Der Antrag muss genau 1.008 zusammenhängende Base64-Zeichen mit 756 DER-Bytes enthalten. Die Positionen beginnen bei null und schließen das letzte Byte ein. Die festen Hexwerte im Skript decken die Bereiche 0–60 und 317–499 ab. So kann auch Windows PowerShell 5.1 die erwartete Struktur ohne zusätzliche ASN.1-Bibliothek prüfen.

| DER-Bytes | Feld und Prüfung |
| --- | --- |
| 0–3 | Äußere Sequenz mit exakter Längenangabe |
| 4–479 | Signierte `CertificationRequestInfo` einschließlich Tag und Länge, Version 0, `CN=HN01` als PrintableString |
| 28–321 | `SubjectPublicKeyInfo` mit `rsaEncryption`, darin der öffentliche PKCS#1-Schlüssel in 52–321 |
| 61–316 | Variabler RSA-Modulus mit 2.048 Bit, höchstes Bit gesetzt, ungerade |
| 317–321 | Exponent 65.537 |
| 322–479 | Genau ein Attribut `extensionRequest` mit den vier unten genannten Erweiterungen |
| 480–499 | `sha256WithRSAEncryption` und Kopf des BIT STRING |
| 500–755 | Variable RSA-Signatur nach PKCS#1 v1.5 über die Bytes 4–479 |

Die Reihenfolge der angeforderten Erweiterungen ist verbindlich.

1. Basic Constraints, kritisch, `CA=false`.
2. Key Usage, kritisch, `digitalSignature` und `keyEncipherment`.
3. Extended Key Usage, unkritisch, TLS-Server und TLS-Client.
4. Subject Alternative Name, unkritisch, genau die DNS-Namen `HN01`, `CN01`, `CN02`, `hn01.hpc.test`, `cn01.hpc.test` und `cn02.hpc.test` in dieser Reihenfolge.

[RSA.VerifyData](https://learn.microsoft.com/en-us/dotnet/api/system.security.cryptography.rsa.verifydata?view=netframework-4.8.1) prüft die Signatur mit dem im Antrag enthaltenen Schlüssel gemäß [RFC 2986, Abschnitt 4.2](https://www.rfc-editor.org/rfc/rfc2986.html#section-4.2). Die Signatur belegt den Besitz des privaten Schlüssels beim Signieren. Identität und Berechtigung des Auftraggebers, Aktualität und Schutz gegen erneute Einreichung benötigen eigene Kontrollen. Ein bereits signierter Antrag kann kopiert werden.

Bei Erfolg liefert die Funktion nur mit `-PassThru` den Base64-kodierten öffentlichen [RSA-Schlüssel nach RFC 8017](https://www.rfc-editor.org/rfc/rfc8017.html#appendix-A.1.1). Diese Darstellung entspricht [GetPublicKey()](https://learn.microsoft.com/en-us/dotnet/api/system.security.cryptography.x509certificates.x509certificate.getpublickey?view=netframework-4.8.1) am ausgestellten RSA-Zertifikat. Der Ausstellungsablauf vergleicht die Hashwerte beider Schlüssel. Die CA kann Erweiterungen entfernen, ändern oder hinzufügen. Das ausgestellte Zertifikat muss daher zusätzlich die Profil- und Vertrauensprüfung bestehen.

## Nachvollziehen und ändern

Im Stammverzeichnis des Repos unter PowerShell 7.4 oder höher ausführen.

```powershell
pwsh -NoProfile -File ./tests/RequestPolicy.Tests.ps1
```

[Der Test](../tests/RequestPolicy.Tests.ps1) verwendet echte temporäre RSA-Schlüssel, prüft die Schlüsselzuordnung und verwirft auch gültig signierte Abweichungen bei CN, Schlüsselverwendung, EKU und DNS-Namen. Zusätzlich kippt er in jedem der 756 Bytes einzeln das niedrigste Bit. Damit prüft er, ob der Filter auch Änderungen außerhalb der signierten Daten erkennt.

Für eine unabhängige Kontrolle lässt sich der öffentliche Antrag mit OpenSSL untersuchen. Die folgende Sequenz schreibt nur den Antrag in eine temporäre Datei und entfernt sie anschließend.

```powershell
. ./src/Certificates.ps1
$rsa = [Security.Cryptography.RSA]::Create(2048)
$file = [IO.Path]::GetTempFileName()
try {
    $der = (New-LabHpcRequest -Rsa $rsa).CreateSigningRequest()
    [IO.File]::WriteAllBytes($file, $der)
    openssl req -inform DER -in $file -verify -noout -text
    openssl asn1parse -inform DER -in $file -i
} finally {
    $rsa.Dispose()
    Remove-Item -LiteralPath $file
}
```

Wenn sich Domäne, Knotenzahl, Schlüsselgröße oder die DER-Kodierung der Laufzeit ändern, bricht der Prüfer bei abweichenden Bytes ab. Vor einer Anpassung zwei Anträge mit verschiedenen Schlüsseln erzeugen, die Felder und Längen mit OpenSSL untersuchen und die unveränderlichen Bytes vergleichen. Die Konstanten, Positionsangaben in Prüfer und Tests sowie die nachgelagerte Zertifikatsprüfung gemeinsam aktualisieren. Die Tests anschließend wiederholen.

Die lokale Kontrolle unter PowerShell 7 auf Linux und OpenSSL deckt die Antragsprüfung ab. Noch offen sind die Ausführung unter Windows PowerShell 5.1, die tatsächliche Verarbeitung durch AD CS und ein vollständiger Rotationslauf mit dem HPC-Testjob.
