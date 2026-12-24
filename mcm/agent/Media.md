# Installationsmedien für Lauf 08 und Lauf 10

## Freigabe für Lauf 10

Der [Betreiberprozess für Lauf 10](../../run10/README.md) nimmt ein privates Verzeichnis als Quelle. Dieses darf auf einer eingebundenen Freigabe liegen. Die MCM-Tasksequenz benötigt weder Download noch Zugriff auf den Blobcontainer.

1. Die vier Verzeichnisse aus Variante B mit den für das isolierte Labor freigegebenen Medien für **SQL Server 2022 Evaluation** und **Configuration Manager 2509 Evaluation** vorbereiten. Die Versions- und Lizenzbedingungen vorab klären. Der Verweis auf SQL Standard im Abschnitt zu Lauf 08 gilt dort für das ältere Profil.
2. Mit [New-McmArchives.ps1](New-McmArchives.ps1) die Archive und die Datei `blobs.json` ohne URLs erzeugen. Ihre SHA-256-Prüfsumme unabhängig festhalten. Keine extern signierten Skripte und keine Schlüssel hinzufügen.
3. Das [HPC-Originalmedium](../../research/medium.md) als `Hpc.zip` und die [Microsoft-MSI für PowerShell 7.4.13 x64](https://github.com/PowerShell/PowerShell/releases/tag/v7.4.13) als `Tools.msi` neben die vier ZIPs legen. Beide Prüfsummen sind vorgegeben.
4. Im WSL-Betreiberterminal die [Vorprüfung](../../run10/README.md#vorprüfung-und-separater-start) ausführen. Für die spätere Bereitstellung einen privaten Container mit den in Variante B beschriebenen Betreiberrechten verwenden. CM01, SQL01, OPS01 und CA01 benötigen HTTPS zum Blob-Endpunkt.

[Media.ps1 im Betreiberbereich](../../run10/operator/Media.ps1) lädt die sechs geprüften Dateien beim Start unter einem neuen Präfix hoch. Die befristeten Lese-URLs gelten für je ein Objekt. Der Agent übergibt sie ausschließlich verschlüsselt an die Ziel-VM. 10A prüft den ZIP- und Baumhash der vier Site-Archive. SQL01 und OPS01 kontrollieren das unveränderte HPC-Archiv. CA01 und OPS01 kontrollieren bei Bedarf Hash und Herstellersignatur des PowerShell-Installers. Ein direkter Download vom Hersteller während der Tasksequenz ist ausgeschlossen.

Die Quelle bleibt nach Abschluss unverändert. Die Bereinigung löscht nur selbst hochgeladene Objekte mit passendem ETag. Gelöschte oder aufbewahrte Versionen unterliegen den Richtlinien des Speicherkontos. Das Ablaufdatum der SAS bleibt unabhängig vom Laufende.

Die folgenden Abschnitte beschreiben den bisherigen Lauf 08 und die gemeinsamen Schritte für den Medienaufbau.

## Variante A · Evaluierung direkt auf den Labor-VMs

Nach den Sandbox-Tests und vor der Lease genau einen Medienweg wählen. Diese Variante benötigt weder eine Windows-Signierstation noch einen Storage Account. Die Registrierung erfolgt im WSL-Betreiberterminal. Die VMs laden die Dateien während der Phase `Site`. Die WSL-Netzfreigaben bleiben unverändert.

Vorher die Bedingungen für [SQL Server 2022 Evaluation](https://www.microsoft.com/en-us/evalcenter/download-sql-server-2022) und [Configuration Manager 2509 Evaluation](https://www.microsoft.com/en-us/evalcenter/download-microsoft-endpoint-configuration-manager) sowie die übrigen Komponenten prüfen und die erforderlichen Registrierungen abschließen. Für die primäre Site führt Microsoft [Standard und Enterprise](https://learn.microsoft.com/en-us/intune/configmgr/core/plan-design/configs/support-for-sql-server-versions) auf. Der Versuch mit Evaluation dient nur dem Labortest. Er kann bereits an der Site-Prüfung scheitern.

Nur nach Freigabe aller Lizenzbedingungen, der temporären SQL01-Administratorrolle für SYSTEM und des temporären Signierers ausführen.

```powershell
./mcm/agent/Register-McmMedia.ps1 -VmEvaluation -ApproveCm01Signer -AcceptLicenseTerms -ApproveTemporarySqlAdmin
```

Danach mit der [Lease](../infra/README.md) und dem [Zugriff](access/Access.md) fortfahren. Keine zweite Medienfreigabe anlegen.

- [Online.ps1](Online.ps1) legt die sieben Download-Adressen und SHA-256-Werte fest. CM01 und SQL01 beziehen das englische ISO für SQL Server 2022 direkt von Microsoft. Der bisherige Downloader blieb in Lauf 08 bei einem Versionsdialog hängen. Den im Versuch ermittelten ISO-Hash vor Freigabe unabhängig prüfen. Beide VMs prüfen den Hash vor dem Einbinden und die Microsoft-Signatur von setup.exe vor dem Kopieren. Die entpackten SQL-Bäume müssen übereinstimmen. SQL01 lädt zusätzlich [SqlServer 22.4.5.1](https://www.powershellgallery.com/packages/SqlServer/22.4.5.1).
- CM01 bezieht die Site-Baseline, [7zr](https://www.7-zip.org/download.html), [ADK und WinPE](https://learn.microsoft.com/en-us/windows-hardware/get-started/adk-install) und [ODBC 18.6.2.1](https://learn.microsoft.com/en-us/sql/connect/odbc/windows/release-notes-odbc-sql-server-windows). Die Microsoft-Werkzeuge erzeugen die Layouts und holen die [Site-Voraussetzungen](https://learn.microsoft.com/en-us/intune/configmgr/core/servers/deploy/install/setup-downloader). Für diese nachgeladenen Inhalte wird der Verzeichnis-Hash beim ersten erfolgreichen Abruf ermittelt und vor der Installation überprüft. Für vorab unabhängig geprüfte Verzeichnis-Hashes Variante B verwenden.
- CM01 erzeugt ein nicht exportierbares, selbstsigniertes Codesignaturzertifikat nur für diesen Versuch, signiert die 14 Paketskripte, entfernt den privaten Schlüssel und meldet das öffentliche Zertifikat und die Datei-Hashes zurück. Die fünf Mitglieder vertrauen dem öffentlichen Zertifikat im lokalen Stamm- und Herausgeberspeicher. Die Signatur bleibt eine Laborprüfung innerhalb derselben Verwaltungsgrenze. Der HPC-Download und die HPC-Zertifikate von CA01 bleiben getrennt.
- Bei Hashänderungen, unvollständiger Bereitstellung oder unklarem Signierstatus anhalten. Die privaten Journale erhalten. Die [Offline-Prüfung](../tests/McmOnline.Tests.ps1) simuliert Gastantworten. Die reale Windows-Installation, Signaturprüfung und Laufzeit bleiben live zu prüfen.

## Variante B · Vorbereitete Archive und externe Signatur

Der Betreiber prüft vier Medienverzeichnisse, erstellt daraus vier ZIP-Dateien und signiert die Skripte des HPC-Pakets. Er lädt die Archive in einen privaten Azure-Blobcontainer hoch. Jede Datei bekommt einen eigenen, befristeten Leselink. Vor `Prepare` legt der Betreiber die Links, Prüfsummen, Skripte und Freigaben in der [WSL-Sandbox](sandbox/Sandbox.md) ab. Der Agent braucht keine Rolle am Speicherkonto.

Die Beispiele laufen in PowerShell 7.4 oder neuer aus dem Stamm der geprüften Betreiberkopie. Auf der Windows-Signierstation und in WSL denselben geprüften Git-Stand verwenden. Medien, Schlüssel und Freigabedateien außerhalb beider Arbeitskopien halten. Die Agentensitzung erst nach der Freigabe starten.

## 1. Auf Windows die vier Quellverzeichnisse vorbereiten

In einem privaten Ordner wie `D:\HPC08\Input` vollständige, entpackte Installationsquellen bereitstellen. Herkunft, Herstellersignaturen, Versionen, Aktualisierungen und [Nutzungsrechte](https://learn.microsoft.com/intune/configmgr/core/understand/product-and-licensing-faq) für beide SQL-Instanzen und die Ablage in Azure prüfen. Der Hash schützt vor Änderungen ab der Freigabe. Die Auswahl der richtigen Quellen bleibt beim Betreiber.

| Ordner unter `Input` | Erforderlicher Inhalt | Ziel |
|---|---|---|
| `Sql` | [SQL Server 2022](https://learn.microsoft.com/intune/configmgr/core/plan-design/configs/support-for-sql-server-versions) Standard x64 mit `setup.exe` direkt im Ordner | CM01 und SQL01 |
| `SqlModule` | Genau ein Versionsordner des geprüften [SqlServer-Moduls](https://learn.microsoft.com/sql/powershell/download-sql-server-ps-module) der Reihe 22, etwa `22.x.y\SqlServer.psd1` und alle Moduldateien. Beim Kopieren aus `Save-Module` direkt den Versionsordner übernehmen. Eine zusätzliche Ebene `SqlServer` verhindert die Installation. | SQL01 |
| `Site` | Vollständiges [Configuration-Manager-Basismedium](https://www.microsoft.com/en-us/evalcenter/download-microsoft-endpoint-configuration-manager) für die Evaluierung mit `SMSSETUP\BIN\X64\setup.exe`. Die Dateien des [Setup Downloaders](https://learn.microsoft.com/intune/configmgr/core/servers/deploy/install/setup-downloader) genau dieser Version liegen unter `Site\Prereqs`. | CM01 |
| `Prerequisites` | Vollständige [Offline-Layouts](https://learn.microsoft.com/windows-hardware/get-started/adk-offline-install) mit `ADK\adksetup.exe` und `WinPE\adkwinpesetup.exe` gemäß [ADK-Matrix](https://learn.microsoft.com/intune/configmgr/core/plan-design/configs/support-for-windows-adk). Dazu `msodbcsql.msi` x64 in der vom [Skript](../site/Site.ConfigurationManager.ps1) geprüften Version 18.6.2.1. | CM01 |

`Site\Prereqs` und `Prerequisites` erfüllen verschiedene Aufgaben. Die erste Ablage gehört zum MCM-Setup. Aus der zweiten installiert CM01 ADK, WinPE und den ODBC-Treiber. Bei signierten Paketen muss sich das gesamte SqlServer-Modul auf SQL01 unter `AllSigned` ohne Rückfrage laden lassen. Microsoft-Signaturen und Herausgebervertrauen vorab in einem Testsystem mit derselben Richtlinie prüfen. Für das [DBA-Skript](../guest/Sql.ps1) wird nach Hash- und Signaturprüfung bei Bedarf der konkrete Microsoft-Herausgeber im aktuellen Benutzerkontext für die Ausführung hinzugefügt und im Abschlussblock wieder entfernt. Bestehende Einträge bleiben erhalten.

Keine Verknüpfungen, Kennwörter, privaten Schlüssel oder Dateien aus anderen Läufen einfügen. Pro ZIP akzeptiert der [Gast](Guest.ps1) maximal 24 GiB. CM01 braucht nach der Bereitstellung noch 100 GiB freien Platz auf `C:`.

Das HPC-Vollmedium 8364 lädt CM01 separat von `download.microsoft.com` mit [fest vorgegebener SHA-256-Prüfsumme](../../research/medium.md). Die MCM-Clients erhalten ihre Dateien aus der neuen Site. Für diese beiden Quellen werden keine weiteren SAS benötigt.

```powershell
$ErrorActionPreference = 'Stop'
$source = 'D:\HPC08\Input'
$output = 'D:\HPC08\Out'    # Darf noch nicht existieren
./mcm/agent/New-McmArchives.ps1 -InputDirectory $source -OutputDirectory $output
Get-FileHash -LiteralPath "$output\blobs.json" -Algorithm SHA256
```

[New-McmArchives.ps1](New-McmArchives.ps1) erzeugt `Sql.zip`, `SqlModule.zip`, `Site.zip`, `Prerequisites.zip` und `blobs.json`. Für jedes Archiv enthält die JSON-Datei `Sha256` für die ZIP-Bytes, `TreeSha256` für [Dateinamen und Inhalte](../site/Site.Common.ps1) sowie ein leeres `Uri`. Den Hash der JSON-Datei für die Gegenprüfung in WSL getrennt sichern.

## 2. Die Paketskripte auf Windows signieren

Ein gültiges [Authenticode-Zertifikat](https://learn.microsoft.com/powershell/module/microsoft.powershell.security/set-authenticodesignature) mit privatem Schlüssel unter `Cert:\CurrentUser\My` verwenden. Es muss noch mindestens einen Tag gültig sein, ausschließlich die EKU für Codesignatur besitzen und darf kein CA-Zertifikat sein. Die Kette muss auf der Signierstation und auf CM01, SQL01, HN01, CN01 und CN02 vertrauenswürdig sein. Eine interne CA auf diesen fünf frischen VMs vorab als vertrauenswürdig einzurichten ist Aufgabe des Betreibers. Für die isolierte Laborvariante siehe `-TrustLabSigner` unten.

```powershell
Get-ChildItem Cert:\CurrentUser\My -CodeSigningCert |
    Select-Object Subject, Thumbprint, NotAfter, HasPrivateKey
$thumb = (Read-Host 'Geprüfter Fingerabdruck des Codesignaturzertifikats').Trim()
$bundle = ./mcm/agent/New-McmSignedScripts.ps1 -Thumbprint $thumb -OutputPath "$output\signed.json"
$bundle.Hash
```

[New-McmSignedScripts.ps1](New-McmSignedScripts.ps1) signiert die [PowerShell-Dateien des Pakets](../common/Content.ps1) und prüft jede Signatur. `signed.json` enthält die signierten Skripte und das öffentliche Zertifikat. Den SHA-256-Wert des Bündels über einen zweiten vertrauenswürdigen Weg an die WSL-Bedienperson übergeben. Der private Schlüssel bleibt auf der Signierstation. Dieses Zertifikat dient weder der Azure-Anmeldung noch der HPC-Kommunikation.

## 3. In WSL die Archive hochladen

Zuerst die [Sandbox und den Provider-Mirror](sandbox/Sandbox.md) einrichten. Die folgenden Befehle im normalen Betreiberterminal ausführen. `/mnt/d/HPC08/Out` steht für die geschützte Übergabe von Windows. Das Original bleibt frei von SAS. Die Arbeitskopie von `blobs.json` mit den Links gehört auf das private Linux-Dateisystem außerhalb von Git und der Sandbox. Transkripte, Befehlsverfolgung und Debug-Ausgaben abschalten.

Ein separates, vom Betreiber verwaltetes Speicherkonto in Azure Public mit einem vorhandenen Container ohne anonymen Zugriff verwenden. Die [Storage-Rollen](https://learn.microsoft.com/azure/role-based-access-control/built-in-roles/storage) bleiben beim Betreiber. Für das Beispiel genügen `Storage Blob Data Contributor` am Mediencontainer und `Storage Blob Delegator` am Speicherkonto. Bei getrennten Zuständigkeiten reicht der ausstellenden Person zusätzlich zur Delegation Lesezugriff auf die Blobs.

CM01 und SQL01 müssen den Blob-Endpunkt per HTTPS direkt erreichen können. Eine SAS überwindet keine Netzwerksperre. CM01 braucht außerdem Zugriff auf den Microsoft-Download. Der Gast folgt keinen Umleitungen. Das Speicherkonto liegt außerhalb der automatischen Laborlöschung. Kosten und Aufbewahrung separat einplanen.

```powershell
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
az account show --query '{Abo:id,Mandant:tenantId}' -o table
$storage = Read-Host 'Geprüftes Speicherkonto'
$container = Read-Host 'Privater Mediencontainer'
$drop = '/mnt/d/HPC08/Out'
$prefix = 'h08-' + [guid]::NewGuid().ToString('N')
$private = "$HOME/.local/state/$prefix"
New-Item -ItemType Directory -Path $private -ErrorAction Stop | Out-Null
chmod 700 -- $private
$inputJson = "$private/blobs.json"
$scriptJson = "$private/signed.json"
Copy-Item -LiteralPath "$drop/blobs.json" -Destination $inputJson
Copy-Item -LiteralPath "$drop/signed.json" -Destination $scriptJson
chmod 600 -- $inputJson $scriptJson
$expected = (Read-Host 'SHA-256 von blobs.json vor Ergänzung der Links').Trim()
$bundleHash = (Read-Host 'SHA-256 von signed.json aus der Signierstation').Trim()
if ((Get-FileHash $inputJson).Hash -ne $expected -or (Get-FileHash $scriptJson).Hash -ne $bundleHash) {
    throw 'Übertragene Dateien prüfen.'
}
$blobs = Get-Content -LiteralPath $inputJson -Raw | ConvertFrom-Json -AsHashtable
$names = 'Sql','SqlModule','Site','Prerequisites'
foreach ($name in $names) {
    $file = "$drop/$name.zip"
    if ((Get-FileHash -LiteralPath $file).Hash -ne $blobs[$name].Sha256) {
        throw "Archiv geändert: $name"
    }
    az storage blob upload --account-name $storage --container-name $container `
        --name "$prefix/$name.zip" --file $file --auth-mode login --overwrite false `
        --only-show-errors --no-progress --output none
}
```

## 4. Je ZIP einen eigenen Leselink ausstellen

Die [benutzerdelegierte SAS](https://learn.microsoft.com/azure/storage/blobs/storage-blob-user-delegation-sas-create-cli) kurz vor dem Lauf ausstellen. Das Beispiel lässt neun Stunden für eine anschließend gestartete achtstündige Lease. Die Gültigkeit an die tatsächliche Dauer anpassen. Bei Registrierung muss mindestens eine Stunde übrig sein. `Prepare` verlangt Gültigkeit bis zum Ende des Agentenzugriffs. Mehr als zwölf Stunden Restlaufzeit lehnt [Media.ps1](Media.ps1) ab.

```powershell
$expiry = [datetime]::UtcNow.AddHours(9).ToString("yyyy-MM-dd'T'HH:mm'Z'")
foreach ($name in $names) {
    $uri = az storage blob generate-sas --account-name $storage --container-name $container `
        --name "$prefix/$name.zip" --as-user --auth-mode login --permissions r --https-only `
        --expiry $expiry --full-uri --only-show-errors --output tsv
    $base = "https://$storage.blob.core.windows.net/$container/$prefix/$name.zip?"
    if (!$uri -or !$uri.StartsWith($base,[StringComparison]::Ordinal)) {
        throw "Unerwartete Blob-URL für $name."
    }
    $blobs[$name].Uri = $uri
}
$blobs | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $inputJson -Encoding utf8NoBOM
chmod 600 -- $inputJson
Remove-Variable uri,blobs
```

[`--full-uri`](https://learn.microsoft.com/cli/azure/storage/blob#az-storage-blob-generate-sas) liefert die vollständige URL. Jeder Link erlaubt ausschließlich das Lesen eines einzelnen Blobs über HTTPS. Wer den Link kopiert, kann ihn innerhalb der Gültigkeit und Netzwerkgrenzen verwenden. URLs weder in die Konsole schreiben noch an Git, Chat oder CI übergeben. Änderungen vor der Registrierung nur an der privaten Kopie vornehmen. Bei Zeitüberschreitung alle vier Links neu erzeugen.

## 5. Vor der Agentenfreigabe registrieren

Die Schalter im Beispiel setzen voraus, dass die Lizenzbedingungen akzeptiert wurden und die temporäre SQL-Administration genehmigt ist. Während `SqlInit` erhält `NT AUTHORITY\SYSTEM` auf SQL01 kurzzeitig `sysadmin`. Damit können andere lokale SYSTEM-Prozesse die Instanz ebenfalls verwalten. Ausschließlich die frische, isolierte [Laborinstanz](../Sql.md) einsetzen.

```powershell
$approval = @{
    BlobsPath                = $inputJson
    SignedScriptsPath        = $scriptJson
    SignedScriptsSha256      = $bundleHash
    AcceptLicenseTerms       = $true
    ApproveTemporarySqlAdmin = $true
}
./mcm/agent/Register-McmMedia.ps1 @approval
```

[Register-McmMedia.ps1](Register-McmMedia.ps1) schreibt einmalig `handoff/media.json` mit Modus `0600`. Die Prüfung kontrolliert Struktur, Laufzeit und Skriptinhalt lokal. Download, Zugriff über das Gastnetz und die tatsächliche Authenticode-Prüfung erfolgen später. Nun die [Lease anlegen und den Zugriff vorbereiten](access/Access.md). `Prepare` bindet die Übergabe per SHA-256 an diesen Versuch. Die Datei während des Laufs unverändert lassen.

### Optionen vor der Registrierung festlegen

| Schalter | Wirkung |
|---|---|
| `-TrustLabSigner` | Nur für ein eigenes, selbstsigniertes Codesignaturzertifikat des isolierten Labors. Auf der Signierstation muss die Signatur bereits gültig sein. Die fünf Zielsysteme vertrauen dem öffentlichen Zertifikat zusätzlich zu `TrustedPublisher` als lokalem Vertrauensanker unter `Root`. Den Schlüssel entsprechend schützen. |
| `-AllowUnsignedLabScripts` | Separater Test ohne Signaturprüfung der Paketskripte. Die beiden `SignedScripts`-Parameter und `-TrustLabSigner` weglassen. In den WSL-Beispielen entfällt die Übertragung und Prüfung von `signed.json`. Dieser Lauf belegt keine signierte Verteilung. |
| `-SelfSignedV1` | Start mit selbstsigniertem HPC-Zertifikat und Wechsel zu CA-signiertem v2. Standardmäßig stammen beide Generationen von CA01. |
| `-ExerciseRollback` | Nach dem Wechsel auf v2 zusätzlich zu v1 und anschließend wieder zu v2 wechseln. Mehr Laufzeit einplanen. |
| `-Retire` | Nach den Tests die alten lokalen Schlüssel entfernen und v2 erneut prüfen. Die Rückkehr zu v1 wird damit eingeschränkt. Die CA sperrt das alte Betriebszertifikat dadurch nicht. |

Bei Abbruch den Entzug der SQL-Rechte prüfen und bei Bedarf über den [Starter](Invoke-McmAgent.ps1) mit `-Action RevokeSqlInit -ConfirmLab <LabId>` nachholen. Nach der Abnahme [Agentenzugriff entziehen und Labor abbauen](access/Access.md). `Revoke` löscht die bestätigte Medienübergabe. Kopierte Links bleiben bis zum Ablauf nutzbar, solange die Blobs erreichbar sind. Die vier Dateien unter dem eigens erzeugten Präfix und die private WSL-Kopie gemäß der vereinbarten Aufbewahrung entfernen.
