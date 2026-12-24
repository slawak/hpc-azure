# Das HPC-Kommunikationszertifikat bereitstellen und erneuern

Für Head und sämtliche Rechenknoten gilt **eine gemeinsame Zertifikatsgeneration**. Der Betreiber bereitet sie einmal auf der Verwaltungsstation vor. Aus diesem Ergebnis entstehen getrennte, signierte und verschlüsselte Aufträge für die einzelnen Server. Erst nach erfolgreicher Prüfung auf allen Zielsystemen darf das Setup oder der Zertifikatswechsel beginnen. Die folgenden Befehle bereiten die Generation vor. Sie ändern weder die HPC-Bindung noch die Vertrauensspeicher der Knoten.

| Ausgangslage | Funktion in [Hpc.Pki.ps1](../Management/Hpc.Pki.ps1) | Herkunft im Protokoll |
|---|---|---|
| Isolierter Test mit selbstsigniertem Blatt | `New-HpcSelfSignedCertificate` | `SelfSigned` |
| AD CS mit veröffentlichter Vorlage | `Request-HpcCaCertificate` | `EnterpriseCA` |
| Externe PKI signiert einen lokalen Antrag | `New-HpcCertificateRequest` und `Complete-HpcCertificateRequest` | `ExternalCSR` |
| PKI-Team liefert ein geschütztes Schlüsselpaar | `Import-HpcExternalCertificate` | `ExternalPfx` |
| Externe Verwaltung hat den Schlüssel auf allen Servern verteilt | `Register-HpcExistingCertificate` | `ExistingStore` |

Für den Regelbetrieb empfiehlt sich eine interne CA mit verlässlicher Sperrprüfung. Bei einer extern verwalteten PKI ist ein lokal erzeugter Antrag vorzuziehen. So verlässt der private Schlüssel bei der Ausstellung die Verwaltungsstation nicht. Eine selbstsignierte Generation erfordert ausdrücklich freigegebene Zertifikatswerte und beim Wechsel die Verteilung und spätere Entfernung des bisherigen Vertrauens auf jedem Server. Für sie gibt es keinen zentralen Widerruf.

## 1. Voraussetzungen und Grenzen

* Die Verwaltungsstation ist gehärtet, gehört zur richtigen Domäne und hat das freigegebene Management-Paket installiert. Der Betreiber verwendet x64 PowerShell 7.4 oder höher mit geprüftem Skriptvertrauen und Zugang zur geschützten Installation. Für die direkte Beantragung bei AD CS benötigt sein Benutzerkonto zusätzlich die Berechtigung zum Registrieren an der CA und der verwendeten Vorlage.
* Die Rechnerkonten, Adressen und Namen im freigegebenen `Cluster.json` stimmen mit den tatsächlichen Knoten überein. Nach dem Antrag dürfen sich diese Daten bis zum Abschluss nicht ändern. Die [Transportidentitäten](Transport.md) sind getrennt eingerichtet. Niemals den gemeinsamen HPC-Schlüssel zur Auftragssignatur oder zur Geräteverschlüsselung verwenden.
* Bei CA-Zertifikaten hat das PKI-Team Wurzel und Zwischenstellen auf Verwaltungsstation und Knoten über einen eigenständig geprüften Kanal verteilt, etwa per Gruppenrichtlinie. Im Profil stehen unter `RootSha256` und `IssuerSha256` die genehmigten Hashes der Wurzel und der **direkt ausstellenden CA**. Bei einer einzigen ausstellenden Stamm-CA ist derselbe Wert in beiden Listen nötig. Jeder Wert ist ein SHA-256-Hash des vollständigen DER-Zertifikats, 64 Hexzeichen ohne Trennzeichen. Der Windows-Thumbprint mit 40 Hexzeichen dient nur der Auswahl des Zertifikats.
* Für die [Kettenprüfung](../Operations/Certificate.ps1) müssen die Sperrinformationen aller Zertifikate außer der Stamm-CA erreichbar und gültig sein. Die Erreichbarkeit von CRL- oder OCSP-Endpunkten im Maschinenkontext prüfen, auch bei Verwendung eines Proxys. Bei einem Wechsel von Aussteller oder Wurzel beide Ketten vorab genehmigen und verteilen. Die alte Kette muss während der Rückfallfrist weiter funktionieren.
* Ein lokales, verschlüsseltes Arbeitsverzeichnis vorab anlegen, hier `D:\HpcPrivate\CHG-0142`. Schreib- und Leserechte nur für die berechtigten Betreiber und das System zulassen, übergeordnete Verzeichnisse ebenfalls schützen. Keine Freigabe, Synchronisierung oder Ablage in einem Paket, Quellbaum oder Verteilpunkt. Die Skripte ersetzen keine Prüfung dieser Rechte. Für jeden Wechsel einen neuen Pfad und ein neues zufälliges Geheimnis aus dem Tresor verwenden.

Die Paketvorgaben sind enger als allgemeine [Hinweise von Microsoft zur Vorbereitung von HPC Pack](https://learn.microsoft.com/powershell/high-performance-computing/step-1-prepare-for-your-deployment?view=hpc19-ps). Die CA muss das **ausgestellte** Zertifikat mit folgenden Eigenschaften zurückgeben.

| Feld | Verpflichtendes Profil |
|---|---|
| Subject | Nur `CN=<Head>` oder `CN=<Head>.<Domäne>` |
| SAN | Exakt je ein DNS-Kurzname und FQDN von Head und allen Computes. Bei 1+2 sind das sechs Namen, bei 1+8 achtzehn. Keine IP, Wildcards, Duplikate oder zusätzlichen SAN-Typen. |
| Schlüssel und Signatur | RSA 2048, 3072 oder 4096 Bit, RSA PKCS#1 v1.5 mit SHA-256, SHA-384 oder SHA-512. Die lokale Erzeugung verwendet RSA 2048 und SHA-256. |
| Basic Constraints | Explizit `CA=false` ohne Pfadlänge. Keine CA-Schlüssel anfordern oder importieren. |
| Key Usage | Genau Digital Signature und Key Encipherment (`0xA0`) |
| Extended Key Usage | Genau Server Authentication (`1.3.6.1.5.5.7.3.1`) und Client Authentication (`1.3.6.1.5.5.7.3.2`) |
| Gültigkeit | Bereits gültig und länger als `MinDays` bis zum Ablauf. Zeitreserve für Verteilung und Prüfung vorsehen. |
| Erweiterungen | Keine doppelten OIDs, keine zusätzlichen kritischen Erweiterungen |

Für eine AD-CS-Vorlage mit vom Antragsteller angegebenen Namen und Client-Authentifizierung ist eine enge Berechtigungsvergabe besonders wichtig. Nur einer dedizierten Betreibergruppe die Registrierung erlauben, keine allgemeine Registrierung oder automatische Ausstellung an Domänenmitglieder zulassen. Die CA-Verantwortlichen prüfen die Namen und die Identität des Antragstellers vor der Freigabe. Die lokale Profilprüfung schützt die HPC-Installation, sie kann Missbrauch einer zu breit freigegebenen Vorlage gegenüber anderen Diensten nicht verhindern.

## 2. Freigegebene Revision laden

Die Revision stammt aus `Management.Revision` der unabhängig bestätigten Freigabe. Das Beispiel prüft die installierten Paketdateien und lädt die Funktionen in dieselbe PowerShell-Sitzung. Beispielpfade und CA-Namen anpassen.

```powershell
$ErrorActionPreference = 'Stop'
$revision = Read-Host 'Freigegebene Management-Revision'
if ($revision -cnotmatch '\A[a-f0-9]{64}\z') { throw 'Revision ungueltig' }
$base = Join-Path $env:ProgramFiles "HPC-Certificate-Management\$revision"
. "$base\Common.ps1"
$manifest = Confirm-HpcContent $base $revision
if ($manifest.Kind -cne 'Management') { throw 'Falsches Paket' }
$cluster = Read-HpcJson "$base\Cluster.json"
Assert-HpcProfile $cluster
if ($cluster.Management -ine $env:COMPUTERNAME) { throw 'Falsche Station' }
. "$base\Management\Hpc.Pki.ps1"
$work = 'D:\HpcPrivate\CHG-0142'
$generation = $null
```

Anschließend **genau einen** der folgenden Wege wählen. Bei einem Fehler anhalten, die Ursache klären und keine ältere Arbeitsvariable weiterverwenden.

## 3. Generation vorbereiten

### A. Selbstsigniertes Zertifikat

```powershell
$generation = New-HpcSelfSignedCertificate -Cluster $cluster -ValidityDays 90
```

Das Zertifikat beginnt mit fünf Minuten Zeittoleranz in der Vergangenheit. Die eigene Signatur wird geprüft. Jede Ausführung erzeugt einen neuen Schlüssel und eine eigene ID. Deshalb den Befehl für einen Cluster nur einmal je Wechsel ausführen.

### B. AD CS mit direkter Übermittlung

Das Beispiel verwendet die Microsoft-Systemanwendung [certreq](https://learn.microsoft.com/windows-server/administration/windows-commands/certreq_1). Die Vorlage wird mit ihrem internen Namen angegeben. CA und Vorlage vorab durch die PKI-Verantwortlichen bestätigen lassen. Die Vorlage muss auf der gewählten Enterprise-CA veröffentlicht sein.

```powershell
$ad = @{
    Cluster         = $cluster
    CA              = 'ca01.example.org\Site CA'
    RequestPath     = "$work\hpc.req"
    CertificatePath = "$work\hpc.cer"
}
$keySecret = Read-Host 'Antragsschluessel aus dem Tresor' -AsSecureString
try {
    $generation = Request-HpcCaCertificate @ad -Template HPCTLS -KeyPassword $keySecret
} finally {
    $keySecret.Dispose()
}
```

Bei direkter Ausstellung weiter mit Abschnitt 4. Bei manueller Genehmigung beendet sich die Funktion ohne Generation. Die Antragsnummer aus der Ausgabe oder der CA-Konsole mit dem PKI-Team verifizieren. `hpc.req.submitted` schützt vor doppelter Übermittlung und bindet CA-Name und Antragshash. Die Datei auch bei unklarem Ausgang nach einem Timeout aufbewahren. Vor jeder weiteren Aktion den Status auf der CA klären.

Nach Genehmigung dieselbe Variablenbelegung für `$ad`, dieselben Antragsdateien und dasselbe Geheimnis verwenden. Die 12 durch die bestätigte Antragsnummer ersetzen. Falls der frühere Versuch eine Ausgabedatei hinterlassen hat, diese für die Diagnose sichern und `$ad.CertificatePath` auf einen frischen Dateinamen setzen.

```powershell
$keySecret = Read-Host 'Bisheriger Antragsschluessel aus dem Tresor' -AsSecureString
try {
    $generation = Request-HpcCaCertificate @ad -RetrieveId 12 -KeyPassword $keySecret
} finally {
    $keySecret.Dispose()
}
```

### C. Antrag lokal erzeugen und externe CA-Antwort einlesen

Für die beiden Schritte kann jeweils eine eigene Sitzung verwendet werden. Dazu Abschnitt 2 erneut ausführen und denselben Arbeitsordner verwenden.

```powershell
$keySecret = Read-Host 'Antragsschluessel aus dem Tresor' -AsSecureString
try {
    $request = New-HpcCertificateRequest -Cluster $cluster `
        -RequestPath "$work\hpc.req" -KeyPassword $keySecret
    $request.RequestSha256
} finally {
    $keySecret.Dispose()
}
```

Nur `hpc.req` (PKCS#10, DER) an die CA übermitteln. `hpc.req.pk8` enthält den privaten Schlüssel in verschlüsseltem PKCS#8-Format mit AES-256-CBC und PBKDF2-SHA256 mit 300.000 Iterationen. Das zufällige Passwort muss mindestens 20 Zeichen lang sein. Passwort und Schlüssel getrennt verwahren. Diese Antragsdateien entstehen ebenfalls bei Weg B.

Das PKI-Team liefert das öffentliche Blatt als einzelnes DER- oder PEM-Zertifikat ohne weiteren Inhalt. Den genehmigten SHA-256-Wert des DER-Blatts über einen zweiten authentisierten Weg beziehen. Das Hashen einer PEM-Datei oder eines PFX liefert einen anderen Wert.

```powershell
$reply = @{
    Cluster            = $cluster
    RequestPath        = "$work\hpc.req"
    CertificatePath    = "$work\hpc.cer"
    ExpectedLeafSha256 = Read-Host 'Bestaetigter SHA-256 des ausgestellten Blatts'
}
$keySecret = Read-Host 'Bisheriger Antragsschluessel aus dem Tresor' -AsSecureString
try {
    $generation = Complete-HpcCertificateRequest @reply -KeyPassword $keySecret
} finally {
    $keySecret.Dispose()
}
```

Optional `-ChainPath "$work\issuers.p7b"` für ein DER-PKCS#7 mit ausschließlich öffentlichen CA-Zertifikaten angeben. Es ergänzt nur die lokale Kettensuche und erteilt kein Vertrauen. Die Knoten brauchen die Kette weiterhin eigenständig. Das Skript rekonstruiert den Antrag aus Schlüssel und Inventar und prüft anschließend die Zuordnung zum ausgestellten Blatt. Bei verlorenem Schlüssel ist ein neuer Antrag nötig.

### D. Externes PFX oder P12 importieren

Nur eine authentisch bezogene Datei verwenden. Das Format verlangt einen Passwortschutz mit Integritätsprüfung und genau einen verschlüsselten privaten Schlüssel mit passendem Blatt. Zusätzliche öffentliche CA-Zertifikate im PFX werden verworfen. Unverschlüsselte Schlüssel, weitere Endzertifikate oder mehrere Schlüssel führen zum Abbruch. Die Eingabedateien dürfen jeweils höchstens 1 MiB groß sein.

```powershell
$import = @{
    Cluster            = $cluster
    Path               = "$work\hpc.p12"
    Trust              = 'CA'
    ExpectedLeafSha256 = Read-Host 'Unabhaengig freigegebener SHA-256 des Blatts'
}
$secret = Read-Host 'Importpasswort aus dem Tresor' -AsSecureString
try {
    $generation = Import-HpcExternalCertificate @import -Password $secret
} finally {
    $secret.Dispose()
}
```

Für ein freigegebenes selbstsigniertes Blatt `Trust = 'SelfSigned'` wählen. Ein fehlgeschlagener CA-Nachweis darf nicht durch Umstellen des Vertrauensmodus umgangen werden. Beim Import bleibt das ursprüngliche PFX unverändert. Für die Verteilung erstellt der Betreiberprozess im Speicher ein neues PFX mit zufälligem Passwort, dem geprüften Blatt und dem bestätigten Schlüssel. Eine vom Lieferanten vorgegebene Provider-Zuordnung wird dabei verworfen.

### E. Bereits auf jedem Knoten vorhandenes Zertifikat

```powershell
$existing = @{
    Cluster    = $cluster
    Thumbprint = Read-Host 'Windows-Thumbprint'
    LeafSha256 = Read-Host 'Unabhaengig freigegebener SHA-256 des Blatts'
    Trust      = 'CA'
}
$generation = Register-HpcExistingCertificate @existing
```

Hier enthält die Generation ausschließlich öffentliche Metadaten. Die Verwaltungsstation hat damit noch keinen Nachweis über die tatsächliche Installation. Auf allen Knoten müssen Blatt, passender privater Schlüssel, unterstützter Anbieter, Berechtigungen und Vertrauen vorliegen. Für `SelfSigned` muss der lokale Vertrauenseintrag ebenfalls bereits bestehen. Die Kontrolle findet beim Bereitstellen auf jedem Knoten statt.

## 4. Übergabe, Rückfall und Aufbewahrung

```powershell
if (!$generation) { throw 'Keine Generation vorhanden' }
$public = Get-HpcPublicGeneration $cluster $generation
$public | Format-List
```

1. Name, ID, Herkunft, Vertrauensmodus und beide Zertifikatswerte kontrollieren. Für die Wechseldokumentation ausschließlich `$public` verwenden. Bei externer Beschaffung vorab durch die PKI bestätigen lassen, dass für den Wechsel ein neues Schlüsselpaar verwendet wurde. Ein anderer Thumbprint belegt das allein nicht.
2. In derselben Sitzung `$generation` für alle [geschützten Aufträge](Transport.md) des Bereitstellungsschritts verwenden. Die Originalvariable enthält normalerweise das PFX und sein Passwort. Niemals mit `Format-List *`, JSON, CLIXML oder als Skriptargument ausgeben. Die Standardanzeige blendet die Felder lediglich aus.
3. Sobald die Aufträge erstellt sind, in einem `finally`-Block aufräumen. Für einen Wiederanlauf genehmigte Aufträge und Metadaten gemäß Betriebsvorgabe verwenden. Jeder erneute Erzeugungs- oder Importaufruf vergibt eine neue ID.

Das folgende Beispiel bereitet **nur den ersten Schritt einer Rotation** vor. Der Betreiber hat den SHA-256-Wert der Release-Datei unabhängig bestätigt und die Ordner für Plan und Empfängerzertifikate geschützt. Der private Signaturschlüssel steht unter seinem Benutzerkonto bereit. Für die Erstinstallation den zusammenhängenden Modus `Install` mit den erforderlichen Konten verwenden, da dieser die Bereitstellung bereits enthält.

```powershell
try {
    . "$base\Management\Orders.ps1"
    $release = Read-HpcJson 'D:\HpcApproved\Release.json'
    if ($release.Management.Revision -cne $revision -or $release.Id -cne $manifest.Id) {
        throw 'Falsche Freigabe'
    }
    $signerId = Read-Host 'Windows-Thumbprint der Auftragssignatur'
    if ($signerId -notmatch '\A[0-9a-f]{40}\z') { throw 'Thumbprint ungueltig' }
    $orders = @{
        Cluster            = $cluster
        Release            = $release
        Mode               = 'Stage'
        Generation         = $generation
        Directory          = 'D:\HpcPrivate\Plans'
        RecipientDirectory = 'D:\HpcApproved\Devices'
        Signer             = Get-Item -LiteralPath "Cert:\CurrentUser\My\$signerId"
    }
    $stage = New-HpcOrders @orders
    $stage | Format-List
} finally {
    Clear-HpcGenerationSecret -Generation $generation
    $generation = $null
}
```

`Clear-HpcGenerationSecret` überschreibt den PFX-Puffer und gibt das sichere Passwortobjekt frei. Die Laufzeit garantiert keine sofortige Löschung aller vorübergehenden Zeichenketten. Den Betreiberprozess anschließend schließen. Antragsdateien, externe PFX-Dateien und Tresoreinträge nach dem freigegebenen Sicherungs- und Löschkonzept behandeln. Das Skript erzeugt kein Wiederherstellungsarchiv.

[New-HpcOrders](../Management/Orders.ps1) legt die verschlüsselten Aufträge und den öffentlichen Plan ab. Die [ConfigMgr-Steuerung](Provider.md) übernimmt die Ausführung nach Freigabe. Für einen anschließenden Plan mit `Mode = 'Rotate'` ist die öffentliche Generation aus dem bestätigten Stage-Plan das Ziel. Als `Previous` dient die aktuell gebundene Generation. Bei einem regulären Rückwechsel nach abgeschlossener Rotation die Rollen für `Rollback` umkehren. Bei einer teilweise ausgeführten Umschaltung zunächst den Ist-Zustand je Knoten aufnehmen.

Vor dem Wechsel müssen alle Server dieselbe neue Generation samt funktionierendem Schlüssel bestätigen. Bei Abweichungen abbrechen, die bisherige Generation erhalten und die Ursache beheben. Nach der Umschaltung Dienste, Knoten und reale Jobausführung prüfen. Während der vereinbarten Rückfallfrist bleiben bisheriger Schlüssel und Vertrauenskette nutzbar. Bei Kompromittierung den alten Schlüssel sperren und den Notfallprozess auslösen. Extern verwaltete Generationen der Wege C, D und E räumt ausschließlich die zuständige Schlüsselverwaltung auf. Details stehen in der [Knotenprüfung](NodeCert.md) und im [Clusterbetrieb](Cluster.md).

## 5. Prüfumfang vor der Freigabe

[Die PKI-Tests](../tests/Pki.Tests.ps1) erzeugen echte RSA-Schlüssel, signierte Anträge und Zertifikate für einen Head und acht Computes. Sie prüfen unter anderem das Importformat, falsche Pins, Antragswechsel, die Zuordnung des Schlüssels und doppelte Einreichungen. Die Test-CA ist nur im Prozess vertrauenswürdig. Die Tests ersetzen den nativen CA-Aufruf und die Online-Sperrprüfung. Sie ändern keine Windows-Vertrauensspeicher.

Für die Windows-Abnahme zusätzlich die echte Vorlage, direkte oder genehmigungspflichtige Ausstellung, erreichbare und gesperrte Ketten, die Schlüsselnutzung unter den Dienstidentitäten sowie mindestens eine vollständige Rotation mit Jobnachweis kontrollieren. Eine Labor-CA mit abweichenden Erweiterungen oder ausschließlich lokal erreichbarer Sperrliste belegt die Eignung der produktiven CA-Konfiguration noch nicht.
