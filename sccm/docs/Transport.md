# Geschützte Übergabe an Head und Rechenknoten

Die Verwaltungsstation erzeugt für jedes Ziel einen **eigenen signierten Auftrag**. Der Empfänger prüft vor der Entschlüsselung die Signatur und die genehmigten Identitäten. Der Ablauf muss zusätzlich Zielname, Cluster, Aktion, Zeitfenster und Auftragskennung prüfen. Ein gültiger Umschlag allein ist keine Freigabe zur Wiederholung.

## Schlüssel trennen

| Schlüssel | Private Hälfte | Anforderung |
|---|---|---|
| Code Signing | Nur auf der Signierstation für die Paketfreigabe | Authenticode für die ausgelieferten Skripte |
| Auftragssignatur | Nur beim berechtigten Betreiber auf der Verwaltungsstation | RSA ab 2.048 Bit, ausschließlich Digital Signature und EKU Document Signing (`1.3.6.1.4.1.311.10.3.12`) |
| Gerätetransport | Je ein eigener Maschinenschlüssel im Store `LocalMachine\My` des jeweiligen Servers | RSA ab 2.048 Bit, Key Encipherment, optional auch Data Encipherment, ausschließlich EKU Document Encryption (`1.3.6.1.4.1.311.80.1`) |
| HPC-Kommunikation | Auf den freigegebenen Clusterknoten | Eigenes Zertifikatsprofil gemäß [PKI](PKI.md) und [Knotenprüfung](NodeCert.md) |

Die Transport- und Signaturzertifikate dürfen keine CA-Zertifikate sein. Für jeden Zweck wird ein neues Schlüsselpaar benötigt. Im Rechenzentrum lässt das PKI-Team die Zertifikate mit diesen Nutzungen ausstellen und schützt die privaten Schlüssel durch Zugriffsrechte. Für den beaufsichtigten Pilotbetrieb eignen sich auch explizit freigegebene, selbstsignierte Transportidentitäten. Beide Seiten vergleichen den SHA-256-Wert des vollständigen DER-Zertifikats mit dem freigegebenen Inventar. Dies ist ein separates Vertrauensmodell von der Prüfung des HPC-Zertifikats.

## Vorbereitung für einen isolierten Pilotversuch

**Einmalig auf jedem HPC-Server** in einer erhöhten Windows PowerShell 5.1 ausführen. Die folgenden Beispiele benötigen vorab angelegte geschützte Verzeichnisse. Auf bestehenden Systemen zuerst nach vorhandenen Transportidentitäten suchen. Bei einem Wiederanlauf keine neuen Schlüssel erzeugen.

```powershell
$ErrorActionPreference = 'Stop'
$exportPath = "C:\HpcPrep\$env:COMPUTERNAME.cer"
$subject = "CN=Hpc-Transport-$env:COMPUTERNAME"
if ((Test-Path -LiteralPath $exportPath) -or
    (Get-ChildItem Cert:\LocalMachine\My | Where-Object Subject -eq $subject)) {
    throw 'Transportidentitaet bereits vorhanden'
}
$params = @{
    Subject = $subject
    CertStoreLocation = 'Cert:\LocalMachine\My'
    Type = 'Custom'
    KeyAlgorithm = 'RSA'
    KeyLength = 3072
    Provider = 'Microsoft Enhanced RSA and AES Cryptographic Provider'
    KeySpec = 'KeyExchange'
    KeyUsage = 'KeyEncipherment'
    KeyExportPolicy = 'NonExportable'
    HashAlgorithm = 'SHA256'
    TextExtension = @('2.5.29.37={text}1.3.6.1.4.1.311.80.1')
    NotAfter = (Get-Date).AddDays(90)
}
$device = New-SelfSignedCertificate @params
Export-Certificate -Cert $device -Type CERT -FilePath $exportPath -NoClobber
Get-FileHash -LiteralPath $exportPath -Algorithm SHA256
```

Der Export enthält **nur das öffentliche Zertifikat**. Die auf dem Server lokal ermittelte Prüfsumme über einen zweiten, authentisierten Weg dem Gerät im Inventar zuordnen. Nur die öffentliche CER-Datei auf die Verwaltungsstation kopieren. Für jedes Gerät den genehmigten Hash in `Recipients.<Computername>` eintragen. Private Schlüssel auf dem jeweiligen Server belassen. Zugriffsrechte der ausführenden Identitäten kontrollieren.

**Einmalig auf der Verwaltungsstation** als das Konto ausführen, das Aufträge signieren darf. Den Zugriff auf den privaten Schlüssel auf dieses Konto beschränken.

```powershell
$ErrorActionPreference = 'Stop'
$subject = 'CN=Hpc-Order-Signer'
if (Get-ChildItem Cert:\CurrentUser\My | Where-Object Subject -eq $subject) {
    throw 'Signierer bereits vorhanden'
}
$params = @{
    Subject = $subject
    CertStoreLocation = 'Cert:\CurrentUser\My'
    Type = 'Custom'
    KeyAlgorithm = 'RSA'
    KeyLength = 3072
    KeyUsage = 'DigitalSignature'
    KeyExportPolicy = 'NonExportable'
    HashAlgorithm = 'SHA256'
    TextExtension = @('2.5.29.37={text}1.3.6.1.4.1.311.10.3.12')
    NotAfter = (Get-Date).AddDays(90)
}
$signer = New-SelfSignedCertificate @params
$signer.Thumbprint
$sha = [Security.Cryptography.SHA256]::Create()
try { [BitConverter]::ToString($sha.ComputeHash($signer.RawData)).Replace('-','') }
finally { $sha.Dispose() }
```

Den letzten Wert im Profil unter `OrderSignerSha256` hinterlegen. Der 40-stellige Windows-Thumbprint dient der Auswahl im Store, der 64-stellige SHA-256-Wert der Freigabe. Die Freigabe der Transportidentitäten muss vor dem Paketbau abgeschlossen sein. Zertifikate und Schlüssel für diese Beispiele liegen außerhalb der Paketquelle.

## Technische Kontrolle

[Envelope.ps1](../Operations/Envelope.ps1) verwendet `HPC-Signed-1` nur für die bekannten Auftragsfelder von `Test`, `SqlMachine` und `Stage` mit `ExistingStore`. Alle vier Geheimnisfelder müssen leere Zeichenketten sein. Der Empfänger führt dieselbe Prüfung nach der Signaturkontrolle aus. Andere Aufträge, insbesondere solche mit PFX oder Anmeldedaten, erhalten `HPC-Order-1`. Dafür erstellt die Station zunächst mit `EnvelopedCms` eine Nachricht für genau einen Empfänger mit AES-256-CBC und dem RSA-Schlüsseltransport der CMS-Bibliothek. Anschließend bindet `SignedCms` den verschlüsselten Inhalt, die Formatversion und den SHA-256-Wert des Empfängers unter einer SHA-256-Signatur an den Betreiber. Der Client akzeptiert ausschließlich einen Signierer mit passendem Pin, einem gültigen Zeitraum und der passenden Nutzung. Erst nach geprüfter Signatur verarbeitet er den verschlüsselten Inhalt.

Die äußere Signatur wird im Verfahren mit direkter Zertifikatsfreigabe geprüft. Es erfolgt **keine Online-Sperrprüfung der beiden Transportidentitäten**. Bei Verdacht auf Missbrauch des Auftragsschlüssels neue und ausstehende Bereitstellungen anhalten, die kompromittierte Revision und zugehörige Aufträge sperren und den Signierer samt freigegebenem Profil austauschen. Auch bei planmäßiger Erneuerung die neuen Pins vor der ersten Nutzung kontrolliert verteilen und alte Aufträge abschließen oder sperren. Bei einem kompromittierten Geräteschlüssel auch alle dadurch zugänglichen Kennwörter und gemeinsamen HPC-Schlüssel prüfen und bei Bedarf ersetzen.

Die maximale Auftragsgröße beträgt 480 KiB im Klartext und 1 MiB für den gesamten Base64-Umschlag. Bei Dateiübertragung unverändert als ASCII ohne BOM und ohne zusätzliche Zeilenumbrüche schreiben. Individuelle Zugriffsrechte und verschlüsseltes SMB bleiben erforderlich. Kein PFX, kein Passwort und kein unverschlüsselter Auftrag gehört in die ConfigMgr-Quelle, die Befehlszeile, ein Protokoll oder eine Tasksequenzvariable. Während der Verarbeitung existieren vorübergehend Klartextwerte im Prozessspeicher. Die verwaltete Laufzeit garantiert keine sofortige Löschung aller Zeichenketten.

## Abnahme vor dem ersten echten Auftrag

Der folgende Test prüft die Übertragung und den Schlüsselzugriff zwischen den beiden PowerShell-Versionen ohne Kennwörter oder PFX. Die gültigen, signierten Paketverzeichnisse enthalten jeweils `Cluster.json` und `Operations\Envelope.ps1`. Die Paketrevision vor dem Test mit dem extern freigegebenen Wert vergleichen. Der Test nutzt ein separates Verzeichnis `C:\HpcPrep` und darf keine Auftragsdateien in die produktive Warteschlange schreiben.

Auf der Verwaltungsstation in PowerShell 7.4 oder neuer im Verzeichnis des Management-Pakets ausführen. `$operatorThumbprint` aus der Freigabe und `$node` aus dem Inventar einsetzen. Das Verzeichnis `C:\HpcPrep\Recipients` enthält die öffentlichen Geräteidentitäten unter dem jeweiligen kurzen Rechnernamen.

```powershell
$ErrorActionPreference = 'Stop'
. .\Operations\Envelope.ps1
$cluster = Get-Content .\Cluster.json -Raw -Encoding UTF8 | ConvertFrom-Json
$node = $cluster.Head
$operatorThumbprint = '<Windows-Thumbprint der Auftragssignatur>'
$signer = Get-Item -LiteralPath "Cert:\CurrentUser\My\$operatorThumbprint"
if ((Get-HpcEnvelopeSha256 $signer) -ne $cluster.OrderSignerSha256) {
    throw 'Unerwarteter Signierer'
}
$recipient = Get-HpcTransportCertificate -Path "C:\HpcPrep\Recipients\$node.cer" -Sha256 $cluster.Recipients.$node
$probe = @{Node=$node; Test='Transport'; Challenge=[guid]::NewGuid().ToString('N')}
$token = Protect-HpcOrder -Order $probe -Recipient $recipient -Signer $signer
[IO.File]::WriteAllText("C:\HpcPrep\$node.probe",$token,[Text.Encoding]::ASCII)
$probe.Challenge
```

Nur die Datei `<Computername>.probe` in das Kontrollverzeichnis des Zielservers übertragen. Den ausgegebenen Prüfwert unabhängig davon für den Vergleich aufbewahren. Auf dem Ziel unter der tatsächlichen Ausführungsidentität des Clients in Windows PowerShell 5.1 im Verzeichnis des Operations-Pakets prüfen.

```powershell
$ErrorActionPreference = 'Stop'
. .\Operations\Envelope.ps1
$cluster = Get-Content .\Cluster.json -Raw -Encoding UTF8 | ConvertFrom-Json
$node = $env:COMPUTERNAME
$device = Find-HpcTransportCertificate -Sha256 $cluster.Recipients.$node
$token = [IO.File]::ReadAllText("C:\HpcPrep\$node.probe",[Text.Encoding]::ASCII)
$probe = Unprotect-HpcOrder -Envelope $token -SignerSha256 $cluster.OrderSignerSha256 -Recipient $device
if ($probe.Node -ne $node -or $probe.Test -cne 'Transport') { throw 'Falsche Probe' }
$probe.Challenge
```

Für jeden Rechenknoten mit `$node = $cluster.Computes[0]` und den weiteren Indizes wiederholen. Die Abnahme erfordert identische Prüfwerte auf beiden Seiten, keine Dialoge und eine Ablehnung derselben Datei auf jedem fremden Gerät. Dafür bei einem zweiten Gerät dessen eigenen privaten Schlüssel und die unveränderte fremde Probe verwenden. Eingaben und Umschläge nicht protokollieren. Prüfdateien anschließend löschen. Danach den vollständigen Ablauf separat über Configuration Manager testen, einschließlich Ablaufzeit und Wiederholungsschutz.

## Optionale SMB-Freigabe

Die [Auftragssteuerung](../Management/Orders.ps1) legt die signierten Umschläge im privaten lokalen Planverzeichnis ab. Der Controller veröffentlicht jeden einzeln als `Orders\<Knoten>\<ID>.cms`. Für direkte Befehle enthält `Orders\<Knoten>\command.json` die ID, den Zielknoten, die Paketrevision und den Hash des aktuellen Umschlags. Der Empfänger verwendet dafür ausschließlich den fest vorgegebenen Pfad. Jede Aktion erfordert einen gültigen, für das Gerät verschlüsselten und signierten Auftrag. Ein Neustart des Controllers ändert weder die Frist noch die ID. Der Server liest als SYSTEM über sein Computerkonto und schreibt nach `Evidence\<Knoten>\<ID>.json`. Bei Installationen kommt der Status der MCM-Zuweisung hinzu. Die Freigabe getrennt von den Paketquellen betreiben.

Der Empfänger speichert den Beleg zuerst lokal. Erst nach vollständigem Schreiben auf der Freigabe erzeugt er die Abschlussdatei mit der Endung `.complete`. Sie enthält die achtstellige Bytezahl, ein Leerzeichen und den SHA-256-Wert. Bei einer unterbrochenen Übertragung nutzt der Empfänger für dieselben lokalen Bytes einen freien Pfad mit Endung `.json.1` bis `.json.7` und jeweils eigener Abschlussdatei. Ein Fragment bestätigt keine Ausführung. Der Empfänger führt den Auftrag für die erneute Übertragung nicht nochmals aus. Bei ausgeschöpften Versuchen bleiben die Originaldateien für die Diagnose erhalten. Management und Operations gemeinsam aktualisieren, da der Empfänger und der Prüfer dasselbe Format voraussetzen.

| Pfad | Computer des Zielknotens | Andere Clustercomputer | Operatorgruppe |
|---|---|---|---|
| Wurzel sowie `Orders` und `Evidence` | Durchqueren | Durchqueren | Lesen und auflisten |
| `Orders\<Knoten>` | Bekannte Dateien lesen | Kein Zugriff | Dateien erstellen, schreiben und lesen |
| `Evidence\<Knoten>` | Dateien erstellen und schreiben, Metadaten für die Existenzprüfung lesen, keine Inhaltsleserechte | Kein Zugriff | Dateien lesen |

### Voraussetzungen und Einrichtung

[Initialize-Exchange.ps1](../ConfigMgr/Initialize-Exchange.ps1) ist eine einmalige, optionale Infrastrukturmaßnahme außerhalb der Pakete. Das Skript benötigt die zugehörige [Common.ps1](../Common.ps1) in der übergeordneten Ebene. Es ändert keine AD-Objekte, vorhandenen Freigaben oder globalen SMB-Einstellungen.

1. Im geprüften Profil `Exchange` auf den echten FQDN eines Domänen-Mitgliedsservers setzen, etwa `\\cm01.hpc.test\HPC$`. Keinen Domain Controller, HPC-Knoten, Alias oder DFS-Namen verwenden. Die Freigabe muss neu sein.
2. Ein lokales, festes NTFS-Laufwerk mit vertrauenswürdig verwalteter Wurzel wählen. Unter dieser Wurzel einen noch freien Namen reservieren. Keine weiteren Freigaben oder Netzlaufwerke für diesen Pfad verwenden. Freien Platz und Quoten beobachten.
3. Eine eigene AD-Sicherheitsgruppe für die Personen anlegen, die Aufträge ausgeben und Belege lesen. Die Gruppe darf keine Computer, Sammelgruppen oder Dienstkonten aus dem HPC-Betrieb enthalten. Verschachtelte Mitgliedschaften und lokale Administratorrechte gesondert prüfen. Das Skript kontrolliert den Gruppentyp und die Identitäten der aktivierten Computerkonten. Es prüft keine verschachtelten Berechtigungen.
4. SMB 3 und serverseitig `RejectUnencryptedAccess = True` voraussetzen. TCP 445 vom Verwaltungsrechner und den HPC-Knoten zum Dateiserver freigeben. Namensauflösung, Domänenanmeldung und Kerberos im Vorfeld testen. Keine Anmeldedaten im Skript hinterlegen.
5. Das geprüfte Skript in einer erhöhten 64-Bit-Windows-PowerShell 5.1 auf dem Dateiserver aus dem Verzeichnis `sccm` starten. Profilpfad, Gruppe und Ziel anpassen.

```powershell
$ErrorActionPreference = 'Stop'
$config = @{
    ClusterPath = 'D:\Freigabe\Cluster.json'
    OperatorGroup = 'HPCLAB\HpcOperators'
    Path = 'D:\HpcExchange'
}
.\ConfigMgr\Initialize-Exchange.ps1 @config -CheckOnly
```

Ziel, Anzahl der Verzeichnisse und Konten prüfen. Erst nach dieser Kontrolle die Anlage ausdrücklich auslösen.

```powershell
.\ConfigMgr\Initialize-Exchange.ps1 @config -Apply
Get-SmbShare -Name 'HPC$' | Select-Object Name,Path,EncryptData,CachingMode,FolderEnumerationMode
Get-SmbShareAccess -Name 'HPC$'
(Get-Acl -LiteralPath 'D:\HpcExchange\Evidence\CN01').Access
```

Ohne `-Apply` ist der Aufruf lesend. Bei der Anlage erhalten nur lokale Administratoren und SYSTEM Vollzugriff auf NTFS. Die SMB-Freigabe gibt Administratoren Vollzugriff und den angegebenen Operatoren und Computern Änderungsrechte. Erst die geschützten NTFS-Regeln je Verzeichnis begrenzen diese Rechte entsprechend der Tabelle. Dateiersteller erhalten über `OWNER RIGHTS` keine implizite Berechtigung zum Ändern der DACL. Die Freigabe verwendet Datenverschlüsselung, deaktiviertes Offline-Caching und zugriffsbasierte Auflistung. Die Skriptprüfung liest die ACLs und die SMB-Konfiguration nach dem Anlegen zurück.

Bei einem Abbruch keine Wiederholung auf denselben Pfaden erzwingen. Es können leere Ordner oder eine Freigabe zurückbleiben. Zugang bis zur Prüfung sperren, den Zustand mit dem Plan abgleichen und nur eindeutig zugeordnete Ressourcen nach Freigabe manuell entfernen. Das Skript löscht keine Inhalte.

### Funktionsprüfung und Grenzen

Vor dem Einsatz mit harmlosen Testdateien unter den tatsächlichen Identitäten alle Zellen der Tabelle prüfen. Die Operatorgruppe muss eine Probe ablegen und wieder lesen können. Der zugehörige Client muss die Probe öffnen und einen Beleg anlegen können. Lesen des Beleginhalts durch den Client, Schreiben eines Auftrags durch den Client, Zugriff durch fremde Knoten sowie Änderungen an Belegen durch die Operatorgruppe müssen fehlschlagen. Auf dem Client nach einer Übertragung über `Get-SmbConnection` die tatsächlich verwendete Identität und Verschlüsselung prüfen. Anschließend die Testdateien als Dateiserveradministrator entfernen.

Die ACLs schützen keine Belege vor einem kompromittierten Absender. Das Schreiben mit `CreateNew` verhindert ein versehentliches Überschreiben durch den vorgesehenen Client. Ein berechtigter Schreiber kann eigene Belege weiterhin manipulieren. Deshalb Belege mit dem Plan und dem unabhängigen [ConfigMgr-Status](../ConfigMgr/Receipt.ps1) abgleichen, wichtige Ergebnisse unabhängig archivieren und abgelaufene Aufträge sowie Belege mit einer eigenen administrativen Aufbewahrungsregel entfernen.

[Exchange.Tests.ps1](../tests/Exchange.Tests.ps1) prüft den Verzeichnis- und Rechteplan sowie unzulässige Ziele offline. Unter Windows erzeugt der Test zusätzlich Zugriffsbeschreibungen im Speicher. Wirksame Rechte, AD-Auflösung und SMB-Verschlüsselung erfordern einen echten Windows-Test.

Microsoft erläutert [New-SmbShare](https://learn.microsoft.com/en-us/powershell/module/smbshare/new-smbshare?view=windowsserver2025-ps), [SMB-Sicherheit](https://learn.microsoft.com/en-us/windows-server/storage/file-server/smb-security), [NTFS-Rechte](https://learn.microsoft.com/en-us/dotnet/api/system.security.accesscontrol.filesystemrights) und die [Sonderrolle von OWNER RIGHTS](https://learn.microsoft.com/en-us/windows-server/identity/ad-ds/manage/understand-security-identifiers).

## Offline-Test und Quellen

Vom Verzeichnis `sccm` aus führt `pwsh -NoProfile -File ./tests/Envelope.Tests.ps1` den [Offline-Test](../tests/Envelope.Tests.ps1) mit temporären RSA-Schlüsseln und echter CMS-Verarbeitung aus. Er prüft unter anderem die vertrauliche Übertragung verschachtelter Daten, falsche Identitäten, unzulässige Zertifikate, Größenlimits und eine beschädigte Signatur. Der Zugriff auf den Windows-Zertifikatsspeicher, die Schlüsselberechtigungen und die Kompatibilität der beiden PowerShell-Versionen bleiben Teil der Windows-Abnahme.

- Microsoft dokumentiert [New-SelfSignedCertificate](https://learn.microsoft.com/en-us/powershell/module/pki/new-selfsignedcertificate?view=windowsserver2025-ps), [Export-Certificate](https://learn.microsoft.com/en-us/powershell/module/pki/export-certificate?view=windowsserver2025-ps), die [OID für Dokumentensignaturen](https://learn.microsoft.com/de-de/windows/win32/api/certenroll/nn-certenroll-ix509extensionenhancedkeyusage) und die [Dokumentverschlüsselungs-EKU](https://learn.microsoft.com/en-us/powershell/module/microsoft.powershell.security/protect-cmsmessage?view=powershell-7.5).
- Die API-Referenz erklärt [EnvelopedCms](https://learn.microsoft.com/en-us/dotnet/api/system.security.cryptography.pkcs.envelopedcms), [Entschlüsselung mit Empfänger und Zertifikatssammlung](https://learn.microsoft.com/en-us/dotnet/api/system.security.cryptography.pkcs.envelopedcms.decrypt?view=netframework-4.8.1) und den Unterschied zwischen Signatur- und Kettenprüfung bei [SignedCms.CheckSignature](https://learn.microsoft.com/en-us/dotnet/api/system.security.cryptography.pkcs.signedcms.checksignature).
