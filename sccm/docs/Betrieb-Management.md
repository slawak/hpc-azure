# Betriebshandbuch · Management

**HPC Pack 2019 Update 3 · Build 6.3.8364.0 · Windows Server 2025**

Das Management-Paket steuert die Installation und den Zertifikatswechsel für einen Head und zwei bis acht Compute-Knoten. Die Verwaltungsstation bereitet das gemeinsame HPC-Zertifikat vor und erstellt für jeden Rechner geschützte Einzelaufträge. Microsoft Configuration Manager (MCM) liefert den freigegebenen Code und startet die Ausführung. Der Betreiber prüft anschließend sowohl den MCM-Gerätestatus als auch die fachlichen Ergebnisse des Clusters.

## 1. Vom Auftrag zur Betriebsfreigabe

| Phase | Zuständigkeit und Werkzeug | Verbindliches Ergebnis |
|---|---|---|
| Vorbereiten | Herausgeber, MCM-, AD-, SQL- und PKI-Verantwortliche | Geprüfte Paketquelle, freigegebene Zielgeräte und funktionierende Schlüsselübergabe |
| Veröffentlichen | MCM-Betreiber, Windows PowerShell 5.1 x64 | Drei Pakete am Verteilungspunkt, Management auf der Verwaltungsstation, abgeschlossenes Veröffentlichungsjournal |
| Zertifikat auswählen | Zertifikatsverantwortlicher, PowerShell 7.4 oder neuer, x64 | Eine gemeinsame Generation mit bestätigten öffentlichen Zertifikatswerten |
| Aufträge ausgeben | Berechtigter Signierer, PowerShell 7.4 oder neuer, x64 | Je Aktion ein verschlüsselter Auftrag, dazu der öffentliche Ablaufplan und sein SHA-256-Wert |
| Ausführung freigeben | Prüfer und MCM-Betreiber, Windows PowerShell 5.1 x64 | Unabhängig bestätigter Plan, passende Paketversionen, pro Schritt eine eindeutige Zuweisung |
| Abnehmen | HPC-Betrieb | Bestätigte Bindungen, Datenbankzugriff, richtige Jobidentitäten und Ergebnisse, gesicherte Nachweise |

Die Beispiele verwenden `OPS01` als Verwaltungsstation, `HN01` als Head, `CN01` und `CN02` als Computes sowie `CM01.hpc.test` als MCM- und Dateiserver. Sie folgen den [Cluster-](../examples/Cluster.json) und [Site-Beispielen](../examples/Site.json). Für acht Rechenknoten gibt es [Cluster-8.json](../examples/Cluster-8.json) und [Site-8.json](../examples/Site-8.json). Adressen, Geräte-IDs, Prüfsummen und Konten sind vor dem Bau durch reale, unabhängig bestätigte Werte zu ersetzen.

**Einstieg nach Aufgabe.** Für eine neue Umgebung mit Abschnitt 2 beginnen. Für die nächste Zertifikatsgeneration auf einer bereits freigegebenen Revision ab Abschnitt 4 arbeiten. Für die erneute Prüfung eines bestehenden Clusters in Abschnitt 6 die bestätigte öffentliche Generation laden und `Validate` wählen. Bei einem abgebrochenen Auftrag zuerst Abschnitt 8 lesen.

## 2. Voraussetzungen und Grenzen der Berechtigungen

### 2.1 Systeme und Konten

Die HPC-Server sind vorbereitete Domänenmitglieder mit eindeutigem DNS, synchroner Uhr, funktionierendem MCM-Client und aktiver Firewall. Der DBA übergibt eine dedizierte SQL-Server-Standardinstanz mit Windows-Authentifizierung und sieben vorbereiteten Datenbanken. Von den HPC-Knoten darf nur der Head den SQL-Port erreichen. Für die konkreten Datenbankrechte, Systemprüfungen und Netzwerkregeln gelten das [Setup-Handbuch](Betrieb-Setup.md) und die [Architektur](Design.md).

| Identität | Zweck und Mindestumfang |
|---|---|
| Herausgeber | Build aus geprüftem Quellstand signieren, neuen Paketstand einmalig bereitstellen. Quellpfad nach Freigabe gegen Änderungen schützen. |
| MCM-Betreiber | Geräte, Regeln, ausgewertete Mitgliedschaft, Status und Inhalte lesen. Pakete verteilen, Tasksequenzen erstellen und an die genehmigten Einzelsammlungen zuweisen. Für `-RequestPolicy` zusätzlich Clientbenachrichtigung zulassen. |
| Auftragssignierer | Privater Signaturschlüssel unter `CurrentUser\My`. Zugriff auf den geschützten Arbeitsbereich und die benötigten Tresoreinträge. Für AD CS zusätzlich Registrierung an CA und Vorlage. |
| `SetupUser` | Eigenes Domänenkonto, lokaler Administrator auf den HPC-Knoten, erforderliche Stapelanmeldung, HPC-Verwaltungsrechte und die vom DBA vorbereiteten Rechte. |
| `JobUser` | Eigenes Domänenkonto mit HPC-Rolle `User`. Keine lokalen Administratorrechte, SQL-Katalogrechte oder privaten Schlüssel. |
| MCM-Client | Startet die Tasksequenz als `SYSTEM`. Das zugehörige Computerkonto liest nur eigene Aufträge und schreibt eigene Nachweise. |

Die Verwaltungsstation benötigt die passende [MCM-Konsole samt PowerShell-Modul](https://learn.microsoft.com/powershell/sccm/overview). Die lokale Installation und die Journale sind für SYSTEM und lokale Administratoren geschützt. Die Beispiele benötigen daher eine erhöhte Sitzung auf der administrativ isolierten Station. Diese lokale Berechtigung erteilt keine MCM-Rechte. Die [rollenbasierte Verwaltung](https://learn.microsoft.com/intune/configmgr/core/understand/fundamentals-of-role-based-administration) auf die betroffenen Objekte begrenzen. Änderungen der Gerätesammlungen einer getrennten Rolle zuweisen. Die Freigabe durch eine zweite Person organisatorisch und mit getrennten Zugriffsrechten absichern. Das Skript kann die Unabhängigkeit einer eingegebenen Prüfsumme nicht feststellen.

### 2.2 Ablage und Schlüssel

| Ort im Beispiel | Inhalt und Zugriff |
|---|---|
| `\\CM01.hpc.test\HPCSource$\Release-001` | `Release.json` und die drei Paketordner. Computerkonto des Site-Servers und MCM-Betreiber lesen. Nur der Herausgeber veröffentlicht. |
| `D:\HpcApproved` | Geschützte Kopie von `Site.json`, bestätigte öffentliche Generationen und Geräteidentitäten unter `Devices\<Kurzname>.cer`. Änderungen nur durch die Freigabestelle. |
| `D:\HpcPrivate` | Verschlüsselter lokaler Arbeitsbereich mit neuen Unterordnern `CHG-0142` und `Plans`. Nur die jeweiligen Betreiber und SYSTEM. Keine Synchronisierung. |
| `D:\HpcPublication` und `D:\HpcState` | Getrennte lokale Journale für Veröffentlichung und Ausführung. Unter vertrauenswürdig verwalteter Wurzel durch die Steuerung anlegen lassen. |
| `\\CM01.hpc.test\HPC$` | Verschlüsselter SMB-Austausch. Operatorgruppe schreibt und liest `Orders` und liest `Evidence`. Jedes Computerkonto erhält nur Zugriff auf seinen Unterordner. |

Der **Codesignierer** bestätigt die ausgelieferten Skripte. Seine Kette und der Herausgeber müssen vorab auf den Clients vertrauenswürdig sein. Der **Auftragssignierer** benötigt ein eigenes RSA-Zertifikat mit Digital Signature und ausschließlich Document Signing. Der SHA-256-Wert des DER-Zertifikats steht in `OrderSignerSha256`. Jeder Server erhält einen eigenen privaten RSA-Schlüssel unter `LocalMachine\My` mit Key Encipherment und ausschließlich Document Encryption. Zu jedem Eintrag in `Recipients` gehört genau eine öffentliche CER-Datei. Transportzertifikate benötigen mindestens 2.048 Bit. Ihre Freigabe erfolgt über die exakten Hashes ohne Online-Sperrprüfung. Bei einem Schlüsselvorfall Aufträge und Bereitstellungen anhalten und den betroffenen Pin durch eine neue genehmigte Revision ersetzen.

Der gemeinsame **HPC-Kommunikationsschlüssel** wird getrennt davon verwaltet. Nur dieser Schlüssel wird mit den nachfolgend beschriebenen Zertifikatswegen gewechselt. Ein Wechsel der Auftragssignatur oder einer Geräteidentität ist eine eigene Änderung.

Für eine neue Austauschfreigabe kann der Dateiserveradministrator auf dem tatsächlichen Domänen-Mitgliedsserver das optionale [Einrichtungsskript](../ConfigMgr/Initialize-Exchange.ps1) aus dem geprüften Verzeichnis `sccm` verwenden. Eine bestehende Freigabe zuerst anhand der [Rechtematrix und Transportprobe](Transport.md) kontrollieren. TCP 445 zur Freigabe und eine tatsächlich verschlüsselte SMB-Verbindung unter den ausführenden Identitäten nachweisen.

```powershell
# Windows PowerShell 5.1 x64 auf CM01, nur bei neuer Freigabe
$exchange = @{
    ClusterPath   = 'D:\Freigabe\Cluster.json'
    OperatorGroup = 'HPCLAB\HpcOperators'
    Path          = 'D:\HpcExchange'
}
.\ConfigMgr\Initialize-Exchange.ps1 @exchange -CheckOnly
# Erst nach Pruefung von Server, Pfad, Gruppen und Computerkonten
.\ConfigMgr\Initialize-Exchange.ps1 @exchange -Apply
```

## 3. MCM vorbereiten und Management installieren

### 3.1 Zielgeräte in der Konsole freigeben

1. Unter **Bestand und Kompatibilität → Geräte** jeden Client einschließlich OPS01 einzeln suchen. Domäne, Name, ResourceID, Clientstatus und Site-Zuordnung prüfen. Doppelte und veraltete Geräte vorab klären.
2. Unter **Gerätesammlungen** je Gerät eine [eigene Sammlung mit genau einer direkten Regel](https://learn.microsoft.com/en-us/intune/configmgr/core/clients/manage/collections/create-collections) anlegen. Eine eng begrenzte übergeordnete Sammlung verwenden. Keine Abfrage-, Einschluss- oder Ausschlussregel hinzufügen. Nach der Auswertung genau ein Mitglied und die genehmigte CollectionID bestätigen.
3. Unter **Verwaltung** die Zuordnung zu Standortgrenzen, Management Point und dem einen vorgesehenen Verteilungspunkt prüfen. Für den entfernten SMS Provider müssen die [Konsolenverbindungen](https://learn.microsoft.com/intune/configmgr/core/plan-design/hierarchy/ports) und der CIM-Zugriff über WSMan funktionieren. Der Provider liest `root\SMS\site_<Code>`.
4. Die realen Werte in `Site.json` dokumentieren. Jede Geräte-ID und Sammlungs-ID darf nur einmal vorkommen. Während des Wartungsfensters Änderungen an Quellen, Sammlungen und Tasksequenzen sperren. Später hinzugefügte Rechner könnten eine bereits aktive Pflichtbereitstellung erhalten.

Vor der ersten Veröffentlichung in **Windows PowerShell 5.1 x64** auf OPS01 vom lokalen Dateisystem aus arbeiten. Die vertrauenswürdig geprüfte Kopie des Verzeichnisses `sccm` enthält die Steuerung für die Erstinstallation. In diesem Schritt wird die Site nur gelesen.

```powershell
$ErrorActionPreference = 'Stop'
. .\ConfigMgr\Publish.ps1
$site = Read-HpcJson 'D:\HpcApproved\Site.json'
Connect-HpcSite -Site $site
Push-Location -Path ($site.SiteCode + ':\')
try {
    foreach ($node in $site.Devices.PSObject.Properties.Name) {
        Assert-HpcTarget -Site $site -Node $node
        Write-Output "Geprueft $node"
    }
} finally { Pop-Location }
```

### 3.2 Paketstand veröffentlichen

Der Herausgeber übergibt das vollständige Ergebnis von [Build.ps1](../Build.ps1) unter dem neuen UNC-Pfad. Den beim Bau ermittelten SHA-256-Wert von `Release.json` über den freigegebenen Änderungsvorgang bestätigen lassen. Die Datei enthält die Release-ID, den Cluster, die Buildnummer und die drei Revisionen. Ein Paketstand ist nach der Freigabe unveränderlich.

**Der nächste Befehl erzeugt drei MCM-Pakete und startet sofort die Pflichtbereitstellung für OPS01.** Der Auftrag installiert nur die Verwaltungswerkzeuge. Ausreichende Clientcache-Kapazität, ein offenes Wartungsfenster und freigegebene Skriptvertrauenskette voraussetzen.

```powershell
$pub = @{
    Site           = $site
    SourceRoot     = '\\CM01.hpc.test\HPCSource$\Release-001'
    ReleaseSha256  = (Read-Host 'Freigegebener Release-Hash').Trim().ToLowerInvariant()
    Journal        = 'D:\HpcPublication\Release-001.json'
    TimeoutMinutes = 60
}
$null = Publish-HpcRelease @pub
$packages = Read-HpcJson $pub.Journal
$packages.Management | Format-List Id,Revision,SourcePath,SourceVersion
```

[Publish-HpcRelease](../ConfigMgr/Publish.ps1) prüft den Paketinhalt und die Zuordnung der Geräte. In der Konsole unter **Softwarebibliothek → Anwendungsverwaltung → Pakete** die Paket-IDs für Management, Operations und Setup prüfen. Unter **Überwachung → Verteilungsstatus → Inhaltsstatus** die [erfolgreiche Verteilung](https://learn.microsoft.com/en-us/intune/configmgr/core/servers/deploy/configure/monitor-content-you-have-distributed) der richtigen Quellversion am vorgesehenen Verteilungspunkt bestätigen. Unter **Überwachung → Bereitstellungen** muss die Tasksequenz `HPC-MGMT-<Release-ID>` ausschließlich auf OPS01 erfolgreich sein. [Install-Tools.ps1](../Install-Tools.ps1) installiert den Inhalt unter `%ProgramFiles%\HPC-Certificate-Management\<Revision>`.

Die fertige Journaldatei enthält **direkt die drei Paketobjekte** mit ID, Revision, Quellpfad und Quellversion. Sie wird als `$packages` geladen. Weder `$packages.Packages` noch eine Datei mit der Endung `.intent.json` ist der richtige Übergabewert. `Release.json` bleibt separat und wird als `$release` geladen. Den bestätigten SHA-256-Wert der fertigen Journaldatei für die Übergabe an den Betreiber dokumentieren.

```powershell
Get-HpcDigest $pub.Journal
```

## 4. Geprüfte Revision in jeder Sitzung laden

Den folgenden Block **in beiden PowerShell-Versionen** jeweils am Anfang der Sitzung ausführen. In einer neuen Sitzung bestehen keine Variablen aus früheren Schritten. Die Eingaben stammen aus dem unabhängig freigegebenen Vorgang. Der Prüfwert der Journaldatei ist eine zusätzliche betriebliche Kontrolle. Der installierte Skriptordner ist durch die vorherige MCM-Installation, seine ACL und das eingerichtete Skriptvertrauen abgesichert.

```powershell
$ErrorActionPreference = 'Stop'
$root = '\\CM01.hpc.test\HPCSource$\Release-001'
$releaseFile = "$root\Release.json"
$journal = 'D:\HpcPublication\Release-001.json'
$approved = (Read-Host 'Freigegebener Release-Hash').Trim().ToLowerInvariant()
$journalHash = (Read-Host 'Bestaetigter Journal-Hash').Trim().ToLowerInvariant()
if ((Get-FileHash -LiteralPath $releaseFile -Algorithm SHA256).Hash -ine $approved) {
    throw 'Freigabe nicht bestaetigt'
}
if ((Get-FileHash -LiteralPath $journal -Algorithm SHA256).Hash -ine $journalHash) {
    throw 'Journal nicht bestaetigt'
}
$meta = Get-Content -LiteralPath $releaseFile -Raw -Encoding UTF8 | ConvertFrom-Json
$revision = $meta.Management.Revision
if ($revision -cnotmatch '\A[a-f0-9]{64}\z') { throw 'Revision ungueltig' }
$base = Join-Path $env:ProgramFiles "HPC-Certificate-Management\$revision"
. "$base\Common.ps1"
$manifest = Confirm-HpcContent $base $revision
$release = Read-HpcJson $releaseFile
$packages = Read-HpcJson $journal
$site = Read-HpcJson 'D:\HpcApproved\Site.json'
$c = Read-HpcJson "$base\Cluster.json"
Assert-HpcProfile $c
if ($manifest.Kind -cne 'Management' -or $manifest.Id -cne $release.Id -or
    $release.Build -cne '6.3.8364.0' -or $c.Name -cne $release.Cluster -or
    $c.Management -ine $env:COMPUTERNAME -or
    $manifest.Operations -cne $release.Operations.Revision) {
    throw 'Falsche Station oder Freigabe'
}
foreach ($kind in 'Management','Setup','Operations') {
    if ($packages.$kind.Revision -cne $release.$kind.Revision -or
        $packages.$kind.SourcePath -ine "$root\$kind") {
        throw "Abweichendes Paket $kind"
    }
}
```

## 5. Eine gemeinsame Zertifikatsgeneration vorbereiten

Jetzt in **PowerShell 7.4 oder neuer** nach Abschnitt 4 die PKI- und Auftragsfunktionen laden. Für eine Erstinstallation oder die Vorbereitung eines Wechsels genau einen der fünf nachfolgenden Wege verwenden. Die Generation gilt für alle Clusterknoten. Bei einem Fehler den Ablauf stoppen und keine frühere Arbeitsvariable übernehmen.

```powershell
. "$base\Management\Hpc.Pki.ps1"
. "$base\Management\Orders.ps1"
$cluster = $c
$work = 'D:\HpcPrivate\CHG-0142'
$generation = $null
```

Das Zertifikat hat als Subject ausschließlich den Head-Kurznamen oder dessen FQDN im CN. Die SAN-Liste enthält exakt beide Namen jedes Zielservers. Das ergibt sechs DNS-Namen bei zwei und achtzehn bei acht Computes. Erwartet werden RSA mit 2.048, 3.072 oder 4.096 Bit, eine RSA-PKCS#1-v1.5-Signatur mit SHA-256, SHA-384 oder SHA-512, `CA=false`, Digital Signature und Key Encipherment sowie genau Server- und Clientauthentifizierung. Die verbleibende Gültigkeit muss `MinDays` überschreiten.

Bei einer CA müssen Stammzertifikat und Zwischenstellen auf Verwaltungsstation und Knoten über einen getrennt autorisierten Weg verteilt sein. `RootSha256` und `IssuerSha256` bestätigen die Wurzel und die direkt ausstellende CA. Sperrlisten oder OCSP müssen auch unter SYSTEM erreichbar sein. Bei einem CA-Wechsel beide Ketten vorab genehmigen und während der Rückfallfrist erhalten. Eine selbstsignierte Generation erfordert auf jedem Knoten eine ausdrückliche Vertrauensentscheidung. Sie besitzt keine zentrale Sperrprüfung.

Bei einer AD-CS-Vorlage mit frei vorgegebenen Namen und Clientauthentifizierung die Registrierung auf einen eng kontrollierten Betreiberkreis beschränken. Die PKI-Verantwortlichen müssen die Identität und alle beantragten Namen vor Freigabe prüfen. [Hpc.Pki.ps1](../Management/Hpc.Pki.ps1) prüft das HPC-Profil. Fehlende Zugriffsbeschränkungen einer CA-Vorlage kann die lokale Prüfung nicht ausgleichen.

### 5.1 Selbstsigniertes Zertifikat

```powershell
$generation = New-HpcSelfSignedCertificate -Cluster $cluster -ValidityDays 90
```

Das Zertifikat beginnt mit fünf Minuten Zeittoleranz in der Vergangenheit. Die eigene Signatur wird geprüft. Jede Ausführung erzeugt einen neuen Schlüssel und eine eigene ID. Deshalb den Befehl für einen Cluster nur einmal je Wechsel ausführen.

### 5.2 AD CS mit direkter Übermittlung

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

Bei direkter Ausstellung weiter mit Abschnitt 6. Bei manueller Genehmigung beendet sich die Funktion ohne Generation. Die Antragsnummer aus der Ausgabe oder der CA-Konsole mit dem PKI-Team verifizieren. `hpc.req.submitted` schützt vor doppelter Übermittlung und bindet CA-Name und Antragshash. Die Datei auch bei unklarem Ausgang nach einem Timeout aufbewahren. Vor jeder weiteren Aktion den Status auf der CA klären.

Nach Genehmigung dieselbe Variablenbelegung für `$ad`, dieselben Antragsdateien und dasselbe Geheimnis verwenden. Die 12 durch die bestätigte Antragsnummer ersetzen. Falls der frühere Versuch eine Ausgabedatei hinterlassen hat, diese für die Diagnose sichern und `$ad.CertificatePath` auf einen frischen Dateinamen setzen.

```powershell
$keySecret = Read-Host 'Bisheriger Antragsschluessel aus dem Tresor' -AsSecureString
try {
    $generation = Request-HpcCaCertificate @ad -RetrieveId 12 -KeyPassword $keySecret
} finally {
    $keySecret.Dispose()
}
```

### 5.3 Antrag lokal erzeugen und externe CA-Antwort einlesen

Für die beiden Schritte kann jeweils eine eigene Sitzung verwendet werden. Dazu die Abschnitte 4 und 5 bis zur Auswahl des Zertifikatswegs erneut ausführen und denselben Arbeitsordner verwenden.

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

Nur `hpc.req` (PKCS#10, DER) an die CA übermitteln. `hpc.req.pk8` enthält den privaten Schlüssel in verschlüsseltem PKCS#8-Format mit AES-256-CBC und PBKDF2-SHA256 mit 300.000 Iterationen. Das zufällige Passwort muss mindestens 20 Zeichen lang sein. Passwort und Schlüssel getrennt verwahren. Diese Antragsdateien entstehen ebenfalls bei Abschnitt 5.2.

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

### 5.4 Externes PFX oder P12 importieren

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

### 5.5 Bereits auf jedem Knoten vorhandenes Zertifikat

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

## 6. Aufträge erstellen und den Plan freigeben

### 6.1 Ziel und bisherige Generation eindeutig festlegen

Der [Ablaufplan](../ConfigMgr/Plan.ps1) legt die Reihenfolge fest. `Generation` bezeichnet das gewünschte Ergebnis, `Previous` die andere Generation. Für die Erstausgabe und die Vorbereitung einer Rotation werden die eben erstellten Schlüssel benötigt. Alle übrigen Vorgänge verwenden nur bereits bestätigte öffentliche Metadaten.

| Modus | Ziel | Bisherige Generation | Wirkung |
|---|---|---|---|
| `Install` | Neu aus Abschnitt 5 | Keine | Bereitstellung, Installation, Clusterkonfiguration, Aufnahme und Abnahme |
| `Stage` | Neu aus Abschnitt 5 | Keine | Betriebsskripte und neue Generation auf allen Knoten vorbereiten. Bestehende Bindungen bleiben aktiv. |
| `Rotate` | Erfolgreich vorbereitet | Aktuell gebunden | Voraussetzungen prüfen, Wartung einleiten, Computes und zuletzt Head umstellen und abnehmen |
| `Validate` | Aktuell gebunden | Keine | Bindungen, SQL-Zugriff und echte Jobs prüfen |
| `Rollback` | Weiter verfügbare frühere Generation | Derzeit auf allen Knoten gebunden | Kontrollierter Rückwechsel mit erneuter Prüfung und Neustarts |
| `Retire` | Weiterhin aktiv | Auszumustern | Alte paketverwaltete Generation nach gesonderter Freigabe entfernen und erneut prüfen |

**Für Install oder Stage** die Sitzung aus Abschnitt 5 beibehalten. Das Beispiel erstellt eine Erstinstallation. Für einen späteren Wechsel hier ausschließlich `Stage` einsetzen und erst nach vollständiger Abnahme mit `Rotate` fortfahren.

```powershell
if (!$generation) { throw 'Keine Generation vorhanden' }
$public = Get-HpcPublicGeneration $c $generation
$public | Format-List
$mode = 'Install'
$target = $generation
$previous = $null
```

Nur die Werte aus `$public` im Änderungsvorgang festhalten. Die vollständige Variable `$generation` enthält regelmäßig das PFX und das zugehörige Passwort. Niemals ausgeben, exportieren oder in ein Transkript schreiben. Der erneute Aufruf einer Erzeugungs- oder Importfunktion erstellt eine neue Generations-ID.

**Für alle weiteren Modi** in einer frischen PowerShell-7-Sitzung Abschnitt 4 und den ersten Ladeblock in Abschnitt 5 ausführen. Die abgeschlossenen Pläne liefern unter `D:\HpcState\<Plan-ID>\accepted.json` die bestätigten öffentlichen Metadaten. Für die aktuelle Bindung den letzten freigegebenen aktiven Zustand heranziehen. Ein abgeschlossener `Stage`-Plan belegt nur die Vorbereitung.

```powershell
function Read-ConfirmedGeneration([string]$Purpose) {
    $id = Read-Host "Bestaetigte Plan-ID fuer $Purpose"
    if ($id -cnotmatch '\A[a-f0-9]{32}\z') { throw 'Plan-ID ungueltig' }
    $record = Read-HpcJson "D:\HpcState\$id\accepted.json"
    $approvedHash = (Read-Host 'Freigegebener Hash des damaligen Plans').Trim()
    if (!$record.Complete -or $record.Plan -cne $id -or
        $record.Hash -ine $approvedHash) { throw 'Abschluss nicht belegt' }
    Get-HpcPublicGeneration $c $record.Generation
}
$current = Read-ConfirmedGeneration 'aktive Bindung'
$mode = 'Rotate'
$previous = $current
$target = Read-ConfirmedGeneration 'bereits vorbereitete neue Generation'
```

Der letzte Block zeigt die Rotation. Die angezeigten Zertifikatswerte mit den bestätigten aktiven und vorbereiteten Bindungen der Knoten abgleichen. Für die folgenden Alternativen nur die Funktion und die Zeile `$current = …` ausführen. Dann **einen** der folgenden Abschnitte wählen. Bei gemischten Bindungen oder kompromittiertem früherem Schlüssel ist ein regulärer Rückwechsel gesperrt.

```powershell
# Alternative A. Validieren
$mode = 'Validate'
$target = $current
$previous = $null
```

```powershell
# Alternative B. Auf die fruehere, weiterhin verfuegbare Generation wechseln
$mode = 'Rollback'
$target = Read-ConfirmedGeneration 'fruehere Bindung'
$previous = $current
```

```powershell
# Alternative C. Nach Ende der Rueckfallfrist und separater Genehmigung
$mode = 'Retire'
$target = $current
$previous = Read-ConfirmedGeneration 'auszumusternde Generation'
```

Nur `SelfSigned` und `EnterpriseCA` dürfen durch `Retire` bereinigt werden. Für `ExternalCSR`, `ExternalPfx` und `ExistingStore` übernimmt die zuständige Schlüsselverwaltung die Ausmusterung. Das Löschen eines lokalen Schlüssels ersetzt keinen Widerruf durch die CA.

### 6.2 In derselben PowerShell-7-Sitzung ausgeben

Vor dem Aufruf die Zielwerte gegen den genehmigten Änderungsvorgang prüfen. Das Fenster läuft ab Planerstellung. Für Prüfung, Richtlinienabruf, Wartungsfenster, Neustarts und Jobs ausreichend Zeit einplanen. Zulässig sind eine bis 24 Stunden. Das Beispiel verwendet acht Stunden. `Stage` benötigt keine Domänenkennwörter. Alle übrigen Modi benötigen beide Anmeldedaten, weil sie Abnahmejobs enthalten.

```powershell
$issued = $null
$argsOrder = @{}
try {
    $signerId = Read-Host 'Windows-Thumbprint der Auftragssignatur'
    if ($signerId -notmatch '\A[a-f0-9]{40}\z') { throw 'Thumbprint ungueltig' }
    $argsOrder = @{
        Cluster            = $c
        Release            = $release
        Mode               = $mode
        Generation         = $target
        Previous           = $previous
        Signer             = Get-Item -LiteralPath "Cert:\CurrentUser\My\$signerId"
        Directory          = 'D:\HpcPrivate\Plans'
        RecipientDirectory = 'D:\HpcApproved\Devices'
        Hours              = 8
    }
    if ($mode -ne 'Stage') {
        $argsOrder.SetupCredential = Get-Credential -UserName $c.SetupUser -Message 'Setup'
        $argsOrder.JobCredential = Get-Credential -UserName $c.JobUser -Message 'Job'
    }
    $issued = New-HpcOrders @argsOrder
} finally {
    if ($generation) { Clear-HpcGenerationSecret -Generation $generation }
    foreach ($key in 'SetupCredential','JobCredential') {
        if ($argsOrder[$key]) { $argsOrder[$key].Password.Dispose() }
    }
    if ($argsOrder['Signer']) { $argsOrder['Signer'].Dispose() }
    $argsOrder.Clear()
    $generation = $null
    $target = $null
}
if (!$issued) { throw 'Kein Plan zur Freigabe' }
$issued | Format-List PlanPath,PlanSha256,Mode,Steps
```

[New-HpcOrders](../Management/Orders.ps1) prüft Empfänger und Signierer und schreibt jede Datei mit einer neuen ID. Nur `Stage` enthält bei einem neuen Schlüssel ein PFX samt Transportpasswort. `Stage`, `Test` und `SqlMachine` erhalten kein Setup-Kennwort. Das Jobkennwort wird ausschließlich an die vier Jobaktionen des Heads übergeben. Die [CMS-Verarbeitung](../Operations/Envelope.ps1) verschlüsselt den Auftrag und signiert anschließend das Ziel und den verschlüsselten Inhalt. Die MCM-Befehlszeile enthält keine dieser Anmeldedaten.

Der öffentliche Plan entsteht zuletzt. Bei einem Fehler können bereits verschlüsselte Dateien auf der Freigabe liegen. Ohne abschließend geprüften Plan keine Bereitstellung starten. Übrig gebliebene Aufträge durch den Dateiserverbetrieb erfassen und geschützt entfernen lassen. Die ursprünglichen PFX-Dateien, `.pk8`-Dateien und Tresoreinträge nach der vereinbarten Aufbewahrungsregel behandeln. Danach den Ausstellerprozess beenden. Im Prozess können temporär Klartextzeichenketten verbleiben.

### 6.3 Unabhängige Prüfung

Der Prüfer öffnet die Plandatei aus dem geschützten Verzeichnis. Den zu bestätigenden Hash aus der Ausgabe des Ausstellers über einen getrennten Weg abgleichen. Nur nach Sichtprüfung von Cluster, Revision, Modus, Zeitfenster, bisheriger und gewünschter Generation, Zielnamen, Aktionen sowie Neustarts den Planpfad und den **exakten Plan-Hash** im Vorgang freigeben. Änderungen erfordern eine neue Ausgabe. Die Journale und der Plan dürfen nach der Freigabe nicht umformatiert werden.

```powershell
# Nur lesen. Fuer die unabhaengige Pruefung nach Abschnitt 4.
$reviewPath = Read-Host 'Vollstaendiger Pfad des vorgeschlagenen Plans'
$reviewHash = Get-HpcDigest $reviewPath
$review = Read-HpcJson $reviewPath
if ($reviewHash -cne (Get-HpcDigest $reviewPath)) { throw 'Datei geaendert' }
$review | Format-List Id,Cluster,ReleaseId,Mode,Generation,Previous
[DateTimeOffset]::FromUnixTimeSeconds($review.Expires).UtcDateTime
$review.Steps | Format-Table Node,Action,Kind,Reboot,Id
$reviewHash
```

## 7. Freigegebenen Plan mit MCM ausführen

Auf OPS01 in einer neuen **Windows PowerShell 5.1 x64** Abschnitt 4 wiederholen. Die folgende Vorabansicht liest den genehmigten Plan und vergleicht jeden Schritt mit der aus dem Profil errechneten Reihenfolge. Die erste Prüfung startet keine Bereitstellung.

```powershell
. "$base\ConfigMgr\Rollout.ps1"
$path = Read-Host 'Vollstaendiger Pfad des freigegebenen Plans'
$hash = (Read-Host 'Unabhaengig bestaetigter Plan-Hash').Trim().ToLowerInvariant()
$plan = Read-HpcApprovedPlan $c $release $path $hash
Assert-HpcPlanTime $plan
$plan | Format-List Id,Cluster,ReleaseId,Mode,Generation,Previous
[DateTimeOffset]::FromUnixTimeSeconds($plan.Expires).UtcDateTime
$plan.Steps | Format-Table Node,Action,Kind,Reboot,Id
```

Für eine vollständige Ausführung von `Install`, `Stage`, `Rotate`, `Rollback` oder `Validate` genügt der folgende Aufruf. Bei einer Installation mit geplanter Zwischenkontrolle die anschließend beschriebene Variante **anstelle dieses Aufrufs** wählen.

```powershell
$run = @{
    Site        = $site
    Cluster     = $c
    Release     = $release
    Packages    = $packages
    PlanPath    = $path
    PlanSha256  = $hash
    JournalRoot = 'D:\HpcState'
}
$result = Invoke-HpcRollout @run
$result | Format-List Plan,Mode,Confirmed,Complete,Generation,JobIds
```

**Variante mit Zwischenkontrolle.** Nur die Definition von `$run` übernehmen. In einem Installationsplan für HN01, CN01 und CN02 umfasst `-Through 3` genau die drei vorbereitenden Schritte. Bei acht Computes gilt dafür `-Through 9`. Die Zahl bezeichnet den letzten einzuschließenden Schritt, gezählt ab eins. Bei einer anderen Planart vorher die Liste lesen. Ein Plan, der insgesamt drei Schritte hat, ist nach `-Through 3` vollständig abgeschlossen.

```powershell
if ($plan.Mode -ne 'Install' -or $c.Computes.Count -ne 2) {
    throw 'Beispiel gilt nur fuer Installation mit zwei Computes'
}
$partial = Invoke-HpcRollout @run -Through 3
if ($partial.Complete -or $partial.Confirmed -ne 3) { throw 'Zwischenstand pruefen' }
# Nach Kontrolle der drei Belege und vor Ablauf des Plans fortsetzen
$result = Invoke-HpcRollout @run
```

Der zweite Aufruf prüft die vorhandenen Zuweisungen und Belege erneut und setzt den identischen Plan fort. Optional fordert `-RequestPolicy` während des Wartens die Maschinenrichtlinie an. Mit `-TimeoutMinutes` lässt sich die Beobachtungszeit pro Schritt zwischen einer und 240 Minuten einstellen. Standard sind 90 Minuten. Ein längeres Beobachtungsfenster verlängert die Auftragsgültigkeit nicht.

Für `Retire` ist zusätzlich eine ausdrückliche Bestätigung erforderlich. Erst nach dokumentierter Abnahme, Ende der Rückfallfrist und separater Genehmigung mit dem zugehörigen Plan ausführen.

```powershell
if ($plan.Mode -ne 'Retire') { throw 'Ausmusterungsplan erforderlich' }
$result = Invoke-HpcRollout @run -ApproveRetire
```

### 7.1 Ablauf in der Konsole verfolgen

[Invoke-HpcRollout](../ConfigMgr/Rollout.ps1) bindet den Plan an Site, Pakete und Cluster. Pro Gerät und Aktion entsteht eine [Tasksequenz](https://learn.microsoft.com/en-us/intune/configmgr/osd/deploy-use/manage-task-sequences-to-automate-tasks) `HPC-<Operations-ID>`. In der MCM-Konsole unter **Softwarebibliothek → Betriebssysteme → Tasksequenzen** die referenzierte Paket-ID und das Ziel prüfen. Unter **Überwachung → Bereitstellungen** den Status für die konkrete Geräte-ID und die zugehörige Deployment-ID beobachten. Keine parallele Zuweisung über den Assistenten erstellen.

- **Installation.** `Stage` installiert die Betriebsskripte und bereitet die Generation vor. Dann folgen Setup und Konfiguration des Heads sowie Setup der Computes. Für jedes Setup führt MCM die Phasen `Execute`, nativer Neustart und `Verify` aus. Nach den Knotenprüfungen folgen SQL-Prüfung unter SYSTEM, Aufnahme der Computes und Jobs.
- **Rotation und Rückwechsel.** Vorher die Annahme produktiver Aufträge organisatorisch sperren und die Warteschlange prüfen. Die Steuerung prüft die aktive sowie die vorbereitete Generation auf allen Knoten. `Drain` lässt laufende Aufgaben auslaufen. Danach wechselt `Switch` einzeln die Computes und zuletzt den Head einschließlich Neustart. Erst nach den Bindungs- und SQL-Prüfungen folgen `Resume` und die Jobs. `Drain` sperrt die Jobannahme am Head nicht.
- **Validierung und Ausmusterung.** Beide enden mit realen Jobs. Bei der Ausmusterung wird die aktive Bindung vor der Entfernung und erneut danach geprüft. Für die Sicherheitsbedingungen auf den Knoten gilt das [Operations-Handbuch](Betrieb-Operations.md).

### 7.2 Betrieb freigeben

Erst `Complete = True` und eine passende `accepted.json` verwenden. Eine erfolgreiche Veröffentlichung der Verwaltungswerkzeuge, ein abgeschlossener `Stage`-Plan oder die MCM-Statusanzeige allein belegen keine erfolgreiche HPC-Installation. Die [Belegprüfung](../ConfigMgr/Receipt.ps1) vergleicht unter anderem Knoten, Aktion, Revision, Generation, Rückgabecode, Deployment, Tasksequenz und erforderliche Bootzeitänderungen. Für `SqlMachine` sind sieben Datenbanken im Maschinenkontext nachzuweisen.

Für die Jobabnahme werden je Compute ein gezielter Job sowie ein automatisch platzierter Job, ein Job mit acht Aufgaben und ein Parametersweep mit 32 Aufgaben erwartet. Die Ausführung muss unter dem vorgesehenen Jobkonto erfolgen. Die beiden Mehrfachtests müssen mindestens zwei Computes nutzen. Bei zwei Computes sind somit fünf eindeutige Job-IDs zu erwarten, bei acht Computes elf. Die ursprüngliche Auftragsannahme erst nach fachlicher Bewertung und Prüfung der Warteschlange freigeben.

```powershell
if (!$result.Complete) { throw 'Plan noch offen' }
$state = Join-Path $run.JournalRoot $plan.Id
$accepted = Read-HpcJson "$state\accepted.json"
if ($accepted.Plan -cne $plan.Id -or $accepted.Hash -cne $hash -or
    $accepted.Confirmed -ne $plan.Steps.Count) { throw 'Abschluss unvollstaendig' }
$accepted | Format-List Plan,Hash,Mode,Confirmed,Complete,Generation,JobIds,Checked
```

Den Vorgang mit Freigabe, Paket- und Planwerten, Gerätestatus, fachlichen Belegen, Job-IDs, Prüfzeit und der bewerteten aktiven Generation abschließen. Status und Belege unabhängig archivieren. Ein kompromittierter Zielrechner könnte eigene Dateien auf der Austauschfreigabe manipulieren.

## 8. Fehler, Wiederaufnahme und Nachweisgrenzen

| Beobachtung | Vorgehen |
|---|---|
| Veröffentlichung abgebrochen | Nebenakten des Veröffentlichungsjournals prüfen. Nur `.reserved.json` bedeutet, dass Teilobjekte entstanden sein können. Bei vorhandener `.intent.json` und eindeutig bestehender Zuweisung mit identischen Parametern `Publish-HpcRelease @pub -Resume` beobachten. Die ursprüngliche Frist bleibt bestehen. |
| Richtlinie oder Inhalt fehlt | Im MCM-Inhaltsstatus Ziel-DP und Quellversion prüfen. Auf dem Client `PolicyAgent.log`, `CAS.log` und `ContentTransferManager.log` auswerten. Auf die vorhandene Zuweisung warten. |
| Beobachtungszeit überschritten | Aktive Bereitstellung und Restlaufzeit prüfen. Bei unverändertem, gültigem Plan und eindeutigem Zustand denselben Aufruf mit identischem Journalpfad wiederholen. Keine neue Ausgabe erzwingen. |
| Nach Neustart fehlt die Bestätigung | `smsts.log`, Bootzeit, Dienststart von `CcmExec` und lokalen Neustartmarker prüfen. Ein erneuter Beobachtungsaufruf startet kein zweites Setup und erzeugt keine getrennte Verify-Zuweisung. Einen fehlgeschlagenen Schritt gesondert klären. |
| Gemischte Zertifikatsbindungen | Produktionsfreigabe zurückhalten. Auf jedem Knoten Bindung, Schlüsselzugriff, Dienste und Bootstatus dokumentieren. Keinen gewöhnlichen Rollback-Plan gegen unterschiedliche Ausgangszustände starten. Wiederherstellung mit dem HPC- und PKI-Team entscheiden. |
| Plan abgelaufen, Zuweisung unklar oder Beleg verändert | Keine weitere Aktion freigeben. Auf der Site laufende und bereits empfangene Richtlinien ermitteln. Journal, lokales Ergebnis und MCM-Status sichern. Den tatsächlichen Zustand vor einem neuen genehmigten Vorgang abgleichen. |

Unter `D:\HpcState` sperrt `rollout.lock` gleichzeitige Zugriffe. `active.json` bindet die Eingaben. Im Planordner belegen `.reserved`, `.intent`, `.assignment` und `.done` die vier Schritte von Reservierung bis Annahme. Keine dieser Dateien löschen, um einen Start zu erzwingen. Aktive Pflichtbereitstellungen vor Wiederverwendung einer Sammlung kontrolliert entfernen lassen.

Die [Offline-Tests](../tests/Run.ps1) prüfen die Planlogik, echte Zertifikate, CMS und simulierte Site-Reaktionen. Das Zusammenspiel der realen Komponenten erfordert die [Windows-Abnahme](Run10.md). Die [Laborbelege](https://github.com/slawak/hpc-azure/commit/e02dbaeb4457cb4e7565b4204555f689af8103be) dokumentieren die Grundlage der Steuerung.

Weitere Details liefern [PKI](PKI.md), [Übergabe](Transport.md), [MCM](Provider.md), [Cluster](Cluster.md) und die [Microsoft-Protokollübersicht](https://learn.microsoft.com/intune/configmgr/core/plan-design/hierarchy/log-files).
