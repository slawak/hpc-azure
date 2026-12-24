# Betriebshandbuch · HPC Client Utilities

**HPC Pack 2019 Update 3 · Build 6.3.8364.0 · Windows Server 2025 x64**

Mit diesem Paket können Benutzer von einem separaten Domänenrechner aus Jobs an einen bestehenden HPC-Cluster senden. Microsoft Configuration Manager (MCM) installiert auf CL01 ausschließlich die Client Utilities. HN01 bleibt der Head. Nur die Compute-Knoten führen die Rechenaufgaben aus. CL01 erhält weder eine Serverrolle noch einen privaten HPC-Schlüssel oder einen SQL-Zugang.

**Der Betreiber gibt den Client in zwei Schritten frei.** Erst bestätigt er den Gerätezustand nach der Tasksequenz. Danach prüft er mit zwei normalen Domänenkonten, wer Jobs absenden darf. Am Head kontrolliert er unabhängig, was tatsächlich angekommen ist. Diese zweite Prüfung wird bei einem Zertifikatswechsel wiederholt.

## 1. Einsatzbereich und Ablauf

| Schritt | Zuständig | Ergebnis |
|---|---|---|
| 1. Ziel und Vertrauen festlegen | AD, PKI, Netzwerk, HPC | Frisches Mitglied der Domäne, geprüfter Head mit CA-Zertifikat, gültige Sperrinformationen, getrennte Konten |
| 2. Client bauen | Herausgeber | Signierte Skripte und Originalmedium für MCM, separate signierte Benutzerprüfung, drei freigegebene Hashwerte |
| 3. Verteilen | MCM-Betreiber | Genau eine Gerätesammlung, ein Paket und eine Pflichtbereitstellung mit bedingtem Neustart |
| 4. Gerät abnehmen | Windows- und MCM-Betrieb | Bestätigtes Gerät, korrekter Build, aktiver Prüfmodus und gesperrter SQL-Zugriff |
| 5. Nutzung abnehmen | Benutzer und HPC-Betrieb | Jobdaten stimmen auf CL01 und HN01 überein. Das zweite Konto wird nachweislich abgewiesen. |
| 6. Betrieb und Änderung | Serviceverantwortlicher | Belege archiviert, Haltepunkte für Rotation und Wiederherstellung festgelegt |

Der [Laborbericht](https://github.com/slawak/hpc-azure/blob/fdf0097f2dd1716642852295bc6e8ed489f76986/docs/experiment-logs/20261222-09/README.md) belegt die direkte Installation per PowerShell mit Rückgabecode 0. Unter einem normalen Konto gelangen zwei gezielte Jobs auf CN01 und CN02 und ein automatisch zugeteilter Job. Alle drei wurden auf dem Head und dem Client geprüft. Beim zweiten Konto entstand kein Job. Der Schedulerfehler ließ die Ursache offen. Die Rotation unterblieb.

Für eine Freigabe am Standort fehlen damit noch die reale MCM-Verteilung dieses Pakets, die eindeutige Ablehnung, die vollständige Jobserie und die Wiederholung nach einem CA-Wechsel. Abschnitt 8 beschreibt die Abnahme. Ein produktiver Desktop, ein bestehender HPC-Client und eine Aktualisierung per Patch sind jeweils eigene Testszenarien.

## 2. Rechner, Vertrauen und Netz vorbereiten

### 2.1 Rollen trennen

1. Einen frischen, gepatchten x64-Rechner mit funktionierendem MCM-Client, genügend Cache und freiem Platz für das entpackte Vollmedium bereitstellen. Domänenbeitritt, DNS und Zeitsynchronisation abschließen. Vorherige Installationen und ausstehende Neustarts ausschließen.
2. CL01 außerhalb der HPC-Knotenlisten belassen. Das Paket akzeptiert die Windows-Domänenrollen 1 und 3. Belegt wurde ein Mitgliedsserver mit Rolle 3. Lokale HPC-Serverdienste oder eine SQL-Engine schließen das Gerät aus.
3. Das MCM-Konto auf die freigegebene Sammlung, den Verteilungspunkt und die erforderlichen Paket-, Sequenz- und Bereitstellungsrechte beschränken. Die Benutzertests benötigen keine MCM-Rechte. Die Konsole benötigt eine vertrauenswürdige Kopie von `sccm/`. Auf CL01 sind Management, Operations und die Auftragsfreigabe entbehrlich.
4. Für den Positivtest ein dediziertes Domänenkonto mit der HPC-Rolle `User` vorsehen. Für den Negativtest ein zweites Konto ohne wirksame HPC-Rolle verwenden. Beide dürfen sich regulär auf CL01 anmelden. Keines gehört in die lokalen Administratoren. Die lokale Administratorgruppe wird auch bei eingeschränktem Token abgewiesen.

### 2.2 Vertrauenskette herstellen

Der Head benötigt eine gültige CA-Kette und das passende Namensprofil für die verwendeten Head-Namen. Die PKI verteilt öffentliche Stamm- und Zwischenzertifikate nach Standortvorgabe, beispielsweise per GPO. CL01 benötigt die Sperrinformationen seiner Kette. Bei einer isolierten PKI die Aktualisierung der signierten Sperrlisten vor Ablauf sicherstellen.

`RootSha256` enthält die Hashwerte der vollständigen DER-Zertifikate. Alle angegebenen Wurzeln müssen in `LocalMachine\Root` vorhanden und als öffentliche CA-Zertifikate gültig sein. Den Sollwert aus einer unabhängigen Freigabe der PKI übernehmen. Den folgenden Abgleich auf CL01 mit einer bekannten öffentlichen DER-Datei ausführen.

```powershell
$wanted = (Get-FileHash C:\Freigabe\Root.cer -Algorithm SHA256).Hash
$sha = [Security.Cryptography.SHA256]::Create()
try {
    Get-ChildItem Cert:\LocalMachine\Root | Where-Object {
        [BitConverter]::ToString($sha.ComputeHash($_.RawData)).Replace('-','') -eq $wanted
    } | Select-Object Subject,Thumbprint,NotAfter,HasPrivateKey
} finally {
    $sha.Dispose()
}
```

Ein leerer Treffer, ein abgelaufenes Zertifikat oder `HasPrivateKey=True` blockiert die Installation. Das Paket verändert den Vertrauensspeicher nicht. Ein Stammzertifikat im Speicher beweist für sich allein weder die tatsächlich präsentierte Kette noch deren Sperrstatus. Bei der Abnahme den TLS-Partner der HPC-Verbindung und dessen Blattwert mit dem freigegebenen Stand auf HN01 vergleichen. Eine allgemeine HTTPS-Abfrage auf einem anderen Dienst reicht dafür nicht.

Selbstsignierte HPC-Blätter gehören nicht in dieses Clientprofil. Das Installationsprogramm verwendet `CheckCACN`. Die PKI darf über AD CS oder eine externe CA betrieben werden. Ein direkt als vertrauenswürdig eingetragenes Head-Blatt oder ein zugehöriger privater Schlüssel auf CL01 ist ein Abbruchgrund. Für das getrennte Serververfahren siehe [Management](Betrieb-Management.md).

### 2.3 Firewall und Gegenproben

Alle drei Firewallprofile müssen aktiv bleiben. Ausgenommene Schnittstellen sind unzulässig. Nur die benötigten Ziele und Richtungen zulassen. Die vollständige Infrastrukturmatrix steht in [Setup, Abschnitt 3](Betrieb-Setup.md).

| Richtung | Zielports und Prüfung |
|---|---|
| CL01 zu Domänendiensten | DNS, Kerberos, LDAP und Zeit sowie RPC und SMB für AD und Gruppenrichtlinien gemäß Standortmatrix. Namen und sicheren Kanal mit `Test-ComputerSecureChannel` prüfen. |
| CL01 zu MCM | Management- und Verteilungspunkt über TCP 443 oder den eingerichteten Site-Port, bei HTTP typischerweise 80. Clientbenachrichtigung je nach Site über TCP 10123. |
| CL01 zur PKI | Nur die veröffentlichten AIA-, CRL- und gegebenenfalls OCSP-Endpunkte. Ein Zugriff auf den privaten CA-Schlüssel oder die Zertifizierungsstelle zur Ausstellung ist unnötig. |
| CL01 zu HN01 | Im Versuch standen TCP 443, 5800, 5801, 5802, 5969 und 5999 zur Prüfung. Für drei erfolgreiche Übermittlungen zeigten Windows-Ereignisse 5156 TCP 5999. Weitere Funktionen separat messen. |
| CL01 zu Computes und SQL | Keine direkte Freigabe. Die definierte SQL-Adresse muss auflösbar sein. Eine TCP-Probe zum SQL-Port muss in einen Timeout laufen. Gleichzeitig die Erreichbarkeit von HN01 aus bestätigen. |
| Eingehend auf CL01 | Keine HPC-Serverregel öffnen. Die Geräteprüfung blockiert lokale TCP-Listener auf 5800, 5801, 5802, 5969, 5999 und 9093. |

Die drei beobachteten Verbindungen belegen keine allgemeine Portliste für alle HPC-Funktionen. Für jede freigegebene Anwendung Quelle, Prozess, Ziel, Port und UTC-Zeit im Testfenster festhalten. Überwachungsrichtlinien anschließend auf den genehmigten Zustand zurücksetzen. Die [Netzwerkbeobachtung im Labor](https://github.com/slawak/hpc-azure/blob/fdf0097f2dd1716642852295bc6e8ed489f76986/src/guest/ClientNetwork.ps1) zeigt die Zuordnung zu den Jobs.

## 3. Eigenständiges Paket erstellen

### 3.1 Zwei Profile ausfüllen

Außerhalb des Quellbaums Kopien von [Client.json](../examples/Client.json) und [Site-Client.json](../examples/Site-Client.json) anlegen. Alle Adressen, Hashwerte und MCM-IDs der Vorlagen sind Beispiele. Für jedes Ziel einen eigenen Stand erstellen. Der Build ist an den konkreten Client gebunden.

| Datei und Feld | Inhalt |
|---|---|
| Client · `Name`, `Domain`, `NetBios` | Clusterkennung, DNS-Domäne und NetBIOS-Domäne, im Beispiel HPC8364, hpc.test und HPCLAB |
| Client · `Client`, `ClientAddress` | Kurzname und feste IPv4-Adresse von CL01 |
| Client · `Head`, `HeadAddress` | Kurzname und feste IPv4-Adresse des Heads. Kurzname und FQDN müssen jeweils genau diese eine Adresse ergeben. |
| Client · `SqlServer`, `SqlAddress`, `SqlPort` | SQL-FQDN, eindeutige IPv4-Adresse und numerischer TCP-Port ausschließlich für die Sperrprobe |
| Client · `RootSha256` | JSON-Array aller aktuell vorausgesetzten CA-Wurzeln, je 64 Hexadezimalzeichen |
| Site · `SiteCode`, `NetbiosDomain` | Dreistelliger Site-Code und gleiche NetBIOS-Domäne wie im Clientprofil |
| Site · `Provider`, `DistributionPoint` | Vollständige DNS-Namen des SMS Providers und des Verteilungspunkts |
| Site · `Devices.CL01` | Genau ein Gerät mit numerischer `ResourceId` und eigener `CollectionId`. Eine direkte Regel, keine Abfrage, kein Ein- oder Ausschluss weiterer Sammlungen. |

### 3.2 Prüfen und signieren

Alle folgenden Build-Befehle beginnen im freigegebenen Verzeichnis `sccm/`. Für die Vorprüfung genügen das Profil und die Skripte. Mit `-MediaPath` prüft [Build.ps1](../Build.ps1) zusätzlich den fest hinterlegten Hash des [Microsoft-Vollmediums](https://www.microsoft.com/en-us/download/details.aspx?id=108895).

```powershell
$build = @{
    ClientPath = 'D:\Freigabe\Client.json'
    MediaPath  = 'D:\Media\HPCPack2019Update3-Full-v8364.zip'
}
.\Build.ps1 @build -CheckOnly
```

Erwartet werden nur `Client` und `MediaChecked=True`. Auf der isolierten Windows-Signierstation das freigegebene Codesignaturzertifikat mit privatem Schlüssel in `CurrentUser\My` verwenden. Eine genehmigte Zeitstempelstelle kann über `-TimeStampServer` ergänzt werden. Das Ausgabeverzeichnis muss neu sein.

```powershell
$build.SigningThumbprint = (Read-Host 'Codesignatur, 40 Hex-Zeichen').Trim()
$build.OutputDirectory = 'D:\Release\CL01-001'
$release = .\Build.ps1 @build
$release | Format-List Id,Path,ReleaseSha256,UserCheckSha256,ProfileSha256
```

| Ergebnis | Freigabe und Verwendung |
|---|---|
| `Release.json` und `Client\` | Unverändert in den geschützten UNC-Quellordner kopieren. `ReleaseSha256` bindet die Veröffentlichung an die freigegebene Revision. Nur der Unterordner Client ist MCM-Paketinhalt. |
| `UserCheck\` | Separat schreibgeschützt auf CL01 und für den geprüften Head-Zugriff bereitstellen. `UserCheckSha256` ist der Hash von `UserCheck\Manifest.json`. Das Verzeichnis enthält kein Installationsmedium. |
| `Client.json` | Beide Kopien sind bytegleich. `ProfileSha256` über einen getrennten Freigabekanal mitgeben. |

Herausgeber, Release-ID und die drei freigegebenen Werte im Änderungsauftrag dokumentieren. Alle Skripte vor Ausführung auf erwarteten Unterzeichner und gültige Signatur prüfen. Die Signaturkette und den Herausgeber auf den Zielsystemen freigeben. Änderungen durch Benutzer am Prüfverzeichnis ausschließen. Die Prüfsummen aus einem fremden Download sind keine unabhängige Freigabe.

## 4. MCM-Verteilung und Tasksequenz

### 4.1 Inhalt und Ziel vorab prüfen

Eine neue Windows PowerShell 5.1 x64 mit installierter MCM-Konsole öffnen. Die folgenden Befehle aus der vertrauenswürdigen Verwaltungskopie von `sccm/` ausführen. `-CheckOnly` prüft Dateien, Profil und Zuordnung ohne Zugriff auf den SMS Provider. Für die tatsächliche Mitgliedschaft zusätzlich die Konsole prüfen. Die Paket-ID in der Vorschau ist ein Platzhalter.

```powershell
$ErrorActionPreference = 'Stop'
. .\ConfigMgr\Client.ps1
$params = @{
    Site          = Read-HpcJson 'D:\Freigabe\Site-Client.json'
    SourceRoot    = '\\CM01.hpc.test\HPCSource$\CL01-001'
    ReleaseSha256 = (Read-Host 'Freigegebener Release-Hash').Trim().ToLowerInvariant()
}
$checked = Publish-HpcClient @params -CheckOnly
$checked | Format-List *
$preview = [pscustomobject]@{Id='H1012345'; Revision=$checked.Revision}
Get-HpcClientSequenceSteps $preview | Format-Table Kind,Name,Arguments
```

Name, Domäne, Clientstatus, Ressourcen-ID und effektive Mitgliedschaft am Wartungstag erneut kontrollieren. Die Sammlung während des Einsatzes gegen Änderungen schützen. Der Site-Server benötigt Lesezugriff auf die statische Quelle. Schreibrechte bleiben beim Herausgeber. Für die Konsolenverbindung und die getrennten Berechtigungen siehe [Management, Abschnitt 3](Betrieb-Management.md).

### 4.2 Pflichtbereitstellung starten

**Der nächste Block verändert die Site und weist CL01 das Paket zu.** Nur im genehmigten Zeitfenster starten. Das lokale Journal liegt in einem geschützten Verzeichnis. `-RequestPolicy` fordert zusätzlich die Richtlinie an.

```powershell
$params.Journal = 'D:\HpcState\CL01-001.json'
$result = Publish-HpcClient @params -TimeoutMinutes 90 -RequestPolicy
$result | Format-List Node,ReleaseId,Revision,PackageId,SourceVersion,
    CollectionId,ResourceId,SequenceId,DeploymentId,SiteSuccess
```

[Publish-HpcClient](../ConfigMgr/Client.ps1) prüft das Gerät, legt das Paket an und kontrolliert die Verteilung der Quellversion. Es entsteht die Sequenz `HPC-CL-<Release-ID>`. Die Schritte laufen im vollständigen Betriebssystem unter SYSTEM. Die PowerShell-Schritte verwenden `AllSigned`. Es gibt keine Benutzerkennwörter in der Sequenz.

| Schritt | Ausführung und Erfolgskriterium |
|---|---|
| 1 · Execute | [Invoke-Client.ps1](../Invoke-Client.ps1) prüft Revision, Ziel, Domäne und Netz. [Install.ps1](../Client/Install.ps1) startet das geprüfte Setup einmalig. Bei 0 setzt der Schritt `HpcClientReboot=No`, bei 3010 `Yes`. Andere Codes stoppen die Sequenz. |
| 2 · Restart Windows | Nur bei `Yes` greift der native MCM-Neustart ins installierte Windows. Nach 0 wird dieser Schritt übersprungen. |
| 3 · Verify | Auf beiden Pfaden obligatorisch in derselben Zuweisung. Der Bootzeitpunkt muss bei 0 gleich bleiben und bei 3010 steigen. Die erneute System- und Installationsprüfung erzeugt den lokalen Abschlussbeleg. |

Der belegte Installeraufruf lautet `setup.exe -Unattend -Client -CertificateValidation:CheckCACN`. Er dient hier zur Überprüfung der Paketlogik. Ein manueller Start neben der Sequenz würde die Zustandskontrollen umgehen. Das unveränderte Vollmedium bleibt im Paket. Die Rollenwahl erfolgt über `-Client`.

Die [Provider-Implementierung](../ConfigMgr/Provider.ps1) kombiniert die [Bedingung auf eine Sequenzvariable](https://learn.microsoft.com/powershell/module/configurationmanager/new-cmtsstepconditionvariable) mit dem [nativen Neustart](https://learn.microsoft.com/powershell/module/configurationmanager/new-cmtsstepreboot). Ein zusätzlicher Auftrag für Verify ist unzulässig.

## 5. Geräteabnahme und Protokolle

Der MCM-Betreiber gleicht den endgültigen Site-Status mit dem lokalen Beleg ab. Der Windows-Betreiber liest die Dateien auf CL01 mit administrativen Rechten. Die normale Benutzerprüfung hat keinen Schreibzugriff auf diese Daten.

```powershell
$state = Join-Path $env:ProgramData 'HPC-Client'
$r = Get-Content "$state\accepted.json" -Raw -ErrorAction Stop | ConvertFrom-Json
$r | Format-List Node,Cluster,Revision,SequenceId,DeploymentId,Code,
    BeforeBoot,Boot,Build,Validation,SqlProbe,VerifiedUtc
Get-Service CcmExec
Get-NetFirewallProfile -PolicyStore ActiveStore |
    Select-Object Name,Enabled,DisabledInterfaceAliases
```

| Prüfpunkt | Sollzustand |
|---|---|
| Herkunft | Node, Revision, SequenceId und DeploymentId entsprechen dem abgeschlossenen Site-Journal. ResourceId und CollectionId stimmen mit dem freigegebenen Gerät überein. |
| Installer und Boot | `execute.json` dokumentiert den Auftrag. `client-install.json` enthält den Installationsstand. Der Code und die beiden UTC-Zeitwerte in Ticks folgen der Neustartregel in Abschnitt 4. |
| Gerätezustand | Build `6.3.8364.0`, Validation `2`, SqlProbe `Timeout`, keine Serverdienste, keine lokale SQL-Engine, keine unerwarteten Listener |
| Registrierung | `HKLM\SOFTWARE\Microsoft\HPC` meldet `CertificateValidationType` als DWORD 2 in beiden Registry-Ansichten. Keine Serverbindung. `InstalledRole` kann beim Client fehlen. |
| Werkzeuge | Sieben Dateien mit korrekter Dateiversion, SHA-256 und Microsoft-Signatur. Fünf HPC-Cmdlets müssen aus der geprüften `ccppsh.dll` stammen. |

Die [Dateireferenz](../Client/Install.ps1) umfasst `HpcClientVersion.dll`, `HpcCommon.dll`, `Microsoft.Hpc.Scheduler.Session.dll`, `job.exe`, `ccppsh.dll`, `Microsoft.Hpc.Scheduler.dll` und `HpcJobManager.exe`. Die MSI-Anzeige allein ist unzureichend. Die Prüfliste gilt für das Vollmedium 8364. Ein geänderter Patchstand erfordert neue Vergleichsdaten.

Die SQL-Probe wartet fünf Sekunden. Eine sofortige Verbindungsablehnung bleibt mehrdeutig. Prüfen Sie parallel am Head und mit dem DBA, ob derselbe SQL-Endpunkt aktiv und der Zugang auf autorisierte Systeme beschränkt ist. Der Beleg auf CL01 ist lokal geschützt. Für den revisionssicheren Nachweis Beleg, Site-Status und Servergegenprobe unabhängig sichern.

## 6. Benutzerrechte und Jobabnahme

### 6.1 Rollen am Head kontrollieren

Der HPC-Verantwortliche lädt auf HN01 in einer frischen Windows PowerShell 5.1 x64 das installierte Modul aus dem **Maschinenpfad**. Ein älterer Prozess kann noch eine falsche oder leere Umgebungsvariable enthalten. Das folgende Beispiel setzt die genehmigten Namen aus der Vorlage voraus.

```powershell
$ErrorActionPreference = 'Stop'
$homeHpc = [Environment]::GetEnvironmentVariable('CCP_HOME','Machine')
Import-Module (Join-Path $homeHpc 'Bin\ccppsh.dll')
Get-HpcMember -Scheduler HN01 | Select-Object Name,Role
Get-HpcJobTemplateAcl -Scheduler HN01 -Name Default | Select-Object Sddl
Get-HpcClusterProperty -Scheduler HN01 -Parameter -Name DisableCredentialReuse
```

Die Wiederverwendung von Anmeldedaten muss deaktiviert sein, also Wert 1 oder True. Die AD-Verantwortlichen vergleichen die SIDs beider Benutzer und aller wirksamen Gruppen einschließlich Primärgruppe mit den HPC-Mitgliedern und der ACL von `Default`. Dabei verschachtelte Gruppen und allgemeine Principals wie „Authentifizierte Benutzer“ berücksichtigen. Keine allgemeinen Rechte an der Vorlage ändern, um den Test zu bestehen.

Nur bei fehlender Mitgliedschaft und separat genehmigter Rollenzuweisung führt der HPC-Verantwortliche den folgenden Befehl für das positive Testkonto aus. Vorzustand und SID festhalten. Das Negativkonto bleibt ohne direkte oder geerbte HPC-Rolle.

```powershell
Add-HpcMember -Scheduler HN01 -Name 'HPCLAB\hpcsubmit' -Role User
Get-HpcMember -Scheduler HN01 | Select-Object Name,Role
```

### 6.2 Verbindung als normaler Benutzer

Auf CL01 wirklich als `HPCLAB\hpcsubmit` anmelden. In einer frischen, nicht erhöhten Windows PowerShell 5.1 x64 ohne Profil den schreibgeschützten Ordner UserCheck öffnen. Den Einstiegspunkt vor dem ersten Aufruf mit der freigegebenen Signatur und der lokalen Richtlinie `AllSigned` absichern. Bei unbekanntem Herausgeber anhalten. Den Benutzer nie durch SYSTEM, ein Administratorkonto oder einen entfernten Prozess mit unklarer Anmeldesitzung ersetzen.

```powershell
$ErrorActionPreference = 'Stop'
Set-Location C:\Freigabe\UserCheck
$auth = @{
    Account       = 'HPCLAB\hpcsubmit'
    KitSha256     = (Read-Host 'Hash des UserCheck-Manifests').Trim().ToLowerInvariant()
    ProfileSha256 = (Read-Host 'Profil-Hash').Trim().ToLowerInvariant()
}
.\Client\Test-ClientAccess.ps1 @auth -Mode Connect
```

Erwartet werden `Outcome=Connected`, der richtige Head und das aktuelle Konto. [Test-ClientAccess.ps1](../Client/Test-ClientAccess.ps1) prüft vor der Nutzung das Manifest, die Hilfsskripte, den öffentlichen Profilwert sowie im Benutzerkontext erneut die Installation und die Vertrauensstellung. Bei leerem Bestand kontrolliert es zusätzlich die Scheduler-Verbindung über COM. Nur die exakte Meldung `Cannot find any job.` von `Get-HpcJob` wird wie eine leere Liste behandelt. Ein Fehler bei Anmeldung, Netzwerk oder TLS ist kein Negativnachweis.

### 6.3 Testjobs einreichen und rücklesen

Für jede Einreichung eine neue Kennung erzeugen und **vor dem Aufruf** mit UTC-Zeit, Konto, Ziel und aktiver Zertifikatsgeneration im geschützten Änderungsprotokoll festhalten. Der Name lautet `HpcClient-<Kennung>`. Der erste Block bereitet einen gezielten Job vor.

```powershell
$job = @{
    Token     = [guid]::NewGuid().ToString('N')
    Scenario  = 'Pinned'
    Target    = 'CN01'
    Computes  = @('CN01','CN02')
}
$job.Token
```

Nach Protokollierung den Job genau einmal abschicken. Der Dialog fragt nach den Anmeldedaten des angemeldeten Benutzers. Kennwörter weder als Textparameter noch in MCM, CSV oder Protokollen ablegen.

```powershell
$report = .\Client\Test-ClientAccess.ps1 @auth @job -Mode Submit
$report | ConvertTo-Json -Depth 6
```

| Szenario | Parameter pro Aufruf | Erwartetes Ergebnis |
|---|---|---|
| Pinned | Je ein eigener Job mit `Target` pro Compute, zuerst CN01 und dann CN02 | Je eine Task, nur auf dem angeforderten Knoten |
| Automatic | `Scenario='Automatic'`, Schlüssel `Target` weglassen | Eine Task auf einem freigegebenen Compute |
| Multi | `Scenario='Multi'`, ohne `Target` | Acht Tasks auf genau zwei verschiedenen Computes |
| Sweep | `Scenario='Sweep'`, ohne `Target` | 32 Einzelergebnisse auf genau zwei Computes. Einen gegebenenfalls vorhandenen Sammeldatensatz nicht mitzählen. |

Immer die vollständige Compute-Liste übergeben. Jedes Ergebnis muss den richtigen Benutzer, Eingangswert, dessen Quadrat, die Zuordnung zur Kennung und Exitcode 0 liefern. Die [Auswertung](../Client/Access.ps1) prüft außerdem Jobbesitzer, Ausführungsbenutzer, Vorlage, Ergebnisstatus und Wiederholungen. Bei 1+2 ergeben sich fünf Jobs mit 43 Tasks je Generation. Bei 1+8 sind es elf Jobs mit 49 Tasks.

**Bei verlorener Antwort keinen neuen Job starten.** Mit demselben Konto, derselben Kennung und identischem Szenario erneut lesen. Nach einer Sitzungsunterbrechung `$auth` und `$job` mit den protokollierten Werten rekonstruieren. Dabei keine neue Kennung erzeugen.

```powershell
$report = .\Client\Test-ClientAccess.ps1 @auth @job -Mode ReadJob
$report | ConvertTo-Json -Depth 6
```

Die lokale Reservierung unter `%LOCALAPPDATA%\HPC-ClientProbes\<Kennung>.json` verhindert versehentliche Wiederholung im selben Profil. Der Benutzer kann eigene Dateien verändern. Für die Abnahme entscheidet die unabhängige Rücklesung auf HN01.

### 6.4 Ergebnis am Head unabhängig bestätigen

Auf dem Head in der Sitzung aus Abschnitt 6.1 eine unabhängig geprüfte, schreibgeschützte Kopie von UserCheck verwenden. Vor dem Laden die Signaturen aller Skripte und den genehmigten Hash von `Common.ps1` anhand des geprüften Manifests kontrollieren. Die folgenden Werte für das erste Beispiel aus dem Auftrag und der Clientantwort übernehmen.

```powershell
Set-Location C:\Freigabe\UserCheck
$kitHash = (Read-Host 'Freigegebener UserCheck-Hash').Trim().ToLowerInvariant()
. .\Common.ps1
$manifest = Confirm-HpcContent (Get-Location).Path $kitHash
if ($manifest.Kind -cne 'UserCheck') { throw 'Falsches Prüfverzeichnis' }
. .\Client\Profile.ps1
. .\Client\Access.ps1
$p = Read-HpcJson (Resolve-Path .\Client.json).Path
Assert-HpcClientProfile $p
$lookup = @{
    Profile    = $p
    Account    = 'HPCLAB\hpcsubmit'
    Token      = (Read-Host 'Kennung im Auftrag').Trim()
    ExpectedId = [int](Read-Host 'Job-ID auf CL01')
    Scenario   = 'Pinned'
    Computes   = @('CN01','CN02')
    Target     = 'CN01'
}
if ($lookup.ExpectedId -lt 1) { throw 'Job-ID fehlt' }
Get-HpcClientJobReport @lookup | ConvertTo-Json -Depth 6
```

Für jeden Job Head, Name, Job-ID, Owner, RunAsUser, SubmittedUtc, Status, Szenario und alle nach Eingabewert sortierten Einzelergebnisse vergleichen. Fehlende, mehrdeutige oder noch laufende Jobs verhindern den Abschluss. Eine erfolgreiche Abfrage eines anderen Jobs genügt nicht.

### 6.5 Fehlende Berechtigung belegen

In einer getrennten normalen Anmeldung auf CL01 mit dem gültigen Konto `HPCLAB\hpcdeny` arbeiten. In derselben Weise wie in Abschnitt 6.2 die Signaturen und Hashwerte prüfen. Die Kennung vor dem Aufruf an den Prüfer auf dem Head übergeben. Nur in einem kontrollierten Testfenster arbeiten. Bei falscher Rechtevergabe kann tatsächlich ein Job mit `hostname.exe` entstehen.

```powershell
Set-Location C:\Freigabe\UserCheck
$negative = @{
    Account       = 'HPCLAB\hpcdeny'
    KitSha256     = (Read-Host 'UserCheck-Hash').Trim().ToLowerInvariant()
    ProfileSha256 = (Read-Host 'Profil-Hash').Trim().ToLowerInvariant()
    Token         = [guid]::NewGuid().ToString('N')
}
$negative.Token
```

Nach Übergabe der Kennung einmalig mit korrektem Kennwort prüfen.

```powershell
.\Client\Test-ClientAccess.ps1 @negative -Mode ExpectDenied
```

Nur eine typisierte SchedulerException mit Code `-2147220981` oder `-2147220967` ergibt `DeniedPendingHeadReview`. Der Prüfer dokumentiert Phase und Code. Eine allgemeine FaultException, eine Zeitüberschreitung oder ein Text wie „Zugriff verweigert“ bleibt ungeklärt. Ein falsches Kennwort würde die Authentifizierung testen.

Am Head mit einem Konto mit Sicht auf alle Jobs die übergebene Kennung in allen Zuständen einschließlich `Configuring` kontrollieren. Die Abfrage muss erfolgreich sein und die bekannten positiven Jobs enthalten. Bei einer Beschränkung der Ergebnismenge das gesamte Testfenster zusätzlich über die Administrationskonsole prüfen.

```powershell
$denyToken = (Read-Host 'Kennung des Negativtests').Trim()
if ($denyToken -cnotmatch '^[0-9a-f]{32}$') { throw 'Kennung prüfen' }
$all = @(Get-HpcJob -Scheduler HN01 -State All -ErrorAction Stop)
if (!$all.Count) { throw 'Keine Referenzjobs sichtbar' }
$all | Select-Object Id,Name,Owner,State
if ($all | Where-Object Name -eq "HpcClient-$denyToken") {
    throw 'Unerwarteter Job des Negativkontos'
}
```

**Erst die Kombination aus eindeutiger Ablehnung, geprüften Rollen und fehlendem Auftrag am Head erfüllt die Bedingung.** Wenn ein Job existiert, die Jobannahme für das betroffene Konto absichern, Zustand und Ursache sichern und den HPC-Verantwortlichen zur kontrollierten Behandlung hinzuziehen. Bis zur Klärung weder freigeben noch rotieren.

## 7. Fehlerbehandlung, Wiederanlauf und Rollback

### 7.1 Verteilung unterbrochen

Zuerst den ursprünglichen Stand sichern. Im MCM-Monitoring die Sequenz, die Deployment-ID und den Geräteverlauf abgleichen. Am Site-Server `SMSProv.log` und `distmgr.log`, auf CL01 `smsts.log`, `CAS.log` und `ContentTransferManager.log` auswerten. UTC-Zeiten, Versionsstände und die Phase des Abbruchs festhalten. Die folgenden Suffixe stehen hinter dem gewählten Journalnamen.

| Letzter Beleg | Vorgehen |
|---|---|
| `.reserved.json` | Die Veröffentlichung ist reserviert. Es können bereits Paket und Sequenz existieren. Nach Release-ID suchen und Verteilung prüfen. Keinen weiteren Auftrag erzeugen. |
| `.intent.json` | Sequenz und Ablaufzeit stehen fest. Prüfen, ob die Site eine eindeutige Zuweisung an genau diese Sammlung angenommen hat. Bei unbekannter Antwort niemals erneut zuweisen. |
| `.assignment.json` | Identität der Zuweisung abgleichen. Innerhalb des ursprünglichen Zeitfensters kann die Beobachtung fortgesetzt werden. |
| Endgültiges Journal mit `SiteSuccess=True` | Gerät und Benutzer separat gemäß Abschnitten 5 und 6 prüfen. Bei fehlendem Beleg keine Freigabe und keine zweite Installation. |

Nur bei bestehender eindeutiger Bereitstellung und noch fehlendem Abschlussjournal die ursprünglichen Parameter einschließlich Journal aus Abschnitt 4 wiederherstellen und die Beobachtung fortsetzen. `-Resume` erstellt keine Ersatzsequenz und verlängert die Frist nicht.

```powershell
$result = Publish-HpcClient @params -Resume
$result | Format-List Node,SequenceId,DeploymentId,SiteSuccess
```

### 7.2 Gerät oder Benutzerprüfung gescheitert

| Befund | Entscheidung und Wiederherstellung |
|---|---|
| `WrongClientAssignment` oder fremder Build | Weitere Verteilung sperren. Domain, ResourceId, Mitgliedschaft, Revision und heruntergeladene Dateien gegen Quelle und Manifest abgleichen. |
| `ClientSqlReachable`, `ClientSqlInconclusive` oder `ClientFirewall` | Netzregeln, DNS und aktiven SQL-Dienst mit dem DBA prüfen. Keine temporäre SQL-Anmeldung oder pauschale Firewallöffnung einrichten. |
| `client-install.json` mit Code −1 | Setup könnte begonnen haben. Installerprotokoll und Gerät sichern. Kein automatischer Wiederholungsversuch. |
| `ClientBootMismatch`, `CcmExecTimeout` oder `DomainChannelTimeout` | Startzeit, Sequenzvariable, MCM-Fortsetzung, Netlogon und DNS prüfen. Nach 3010 wartet Verify bis zu fünf Minuten auf CcmExec und prüft den Domänenkanal bis zu 24-mal. |
| `ClientAlreadyAccepted` oder `ReviewClientState` | Alten Beleg und aktive Zuweisung abgleichen. Marker, Journal und Sperrdatei unverändert lassen. Eine neue Sequenz darf einen begonnenen Vorgang nicht übernehmen. |
| TLS-Fehler, leere Warteschlange oder fehlendes Dienstticket | Tatsächlichen TLS-Partner, Kette, Sperrstatus, DNS, Uhrzeit und angemeldete Identität prüfen. Neue lokale Anmeldung verwenden. Niemals den Validierungsmodus reduzieren. |
| Unklarer Jobstatus oder fehlende Berechtigungsentscheidung | Unter der ursprünglichen Kennung lesen. Head-Abfrage und Schedulerereignisse sichern. Eine neue Einreichung kann einen zweiten Job erzeugen. |

### 7.3 Rollback und Zertifikatswechsel

**Clientinstallation rückgängig machen.** Zuweisung im Rahmen der Änderung außer Betrieb nehmen und laufende Ausführungen prüfen. Vorhandene Aufträge und Ergebnisse sichern. Bei unklarem Installationsstand CL01 aus einem freigegebenen sauberen Zustand wiederherstellen oder neu bereitstellen. Domänenkanal, MCM-Identität und Sammlung neu bestätigen. Erst danach mit neuer Freigabe beginnen. Das Paket enthält keine automatische Deinstallation. Ein Rückwechsel der Serverzertifikate entfernt keine Clientsoftware.

**Testzugang zurücknehmen.** Nach Abschluss alle offenen Jobs abgleichen. Nur wenn die Rolle ausschließlich für diesen Versuch neu vergeben wurde, die direkte Zuweisung durch den HPC-Verantwortlichen entfernen und die Mitgliedschaft erneut lesen. Bestehende Rechte und gemeinsame Gruppen unverändert lassen.

```powershell
Remove-HpcMember -Scheduler HN01 -Name 'HPCLAB\hpcsubmit' -Role User -Confirm
Get-HpcMember -Scheduler HN01 | Select-Object Name,Role
```

**Zertifikate wechseln.** Vor dem Wechsel neue öffentliche Ketten und Sperrinformationen verteilen und die vollständige Abnahme mit der aktuellen Generation abschließen. Für einen Wurzelwechsel beide Wurzeln vorab in der freigegebenen Prüfkonfiguration berücksichtigen. Sind neue Profilwerte erforderlich, einen unabhängig signierten Prüfstand mit eigener Freigabe erstellen. Den vorhandenen Client dabei nicht erneut installieren. Die bisherige Paketrevision und den neuen Prüfstand getrennt protokollieren.

Die Bindung wechselt auf den Servern gemäß [Operations, Abschnitt 6](Betrieb-Operations.md). Auf CL01 anschließend den tatsächlich verwendeten TLS-Partner, die Sperrprüfung und die komplette Jobserie erneuern. Bei einer Störung nur nach Freigabe zur noch gültigen, vertrauenswürdigen und nicht kompromittierten Vorgängergeneration zurückkehren. Ein Rückwechsel auf ein selbstsigniertes Blatt erfüllt die CA-Voraussetzung des Clients nicht. Öffentliche Wurzeln erst nach Prüfung aller Abhängigkeiten über die PKI ausmustern.

## 8. Übergabe und Nachweisgrenze

Für jede Generation getrennt Release-ID, Commit, genehmigte Hashwerte, Site-Journal, geschützten Gerätebeleg, Zeitpunkt, öffentlichen Blattwert, Kette, Sperrstatus, Netzbelege und die übereinstimmenden Jobberichte archivieren. Die Rollenprüfung, die eindeutige Ablehnung und der Gegenbeleg am Head gehören zum selben Vorgang. Kennwörter, private Schlüssel und unverarbeitete Zugangsdaten aus dem Nachweis entfernen.

Der [Abnahmeplan](Run10.md) ordnet die Prüfung zwischen zwei CA-Generationen ein. Die [Offline-Tests](../tests/Run.ps1) prüfen Ablauflogik mit simulierten Abhängigkeiten. Die [direkte Clientinstallation](https://github.com/slawak/hpc-azure/blob/fdf0097f2dd1716642852295bc6e8ed489f76986/src/guest/ClientSetup.ps1) und die [Jobprüfung im Labor](https://github.com/slawak/hpc-azure/blob/fdf0097f2dd1716642852295bc6e8ed489f76986/src/guest/ClientJobs.ps1) liefern die technische Referenz. Die Standortfreigabe erfordert die tatsächlichen Ergebnisse der signierten MCM-Verteilung und der getrennten Benutzerprüfungen.
