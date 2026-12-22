# H08 als isolierte Configuration-Manager-Site einrichten

Für den [automatisierten Site-Aufbau ohne Bastion](../agent/site/Site.md) die [Medienfreigabe](../agent/Media.md) verwenden. Die folgenden Anweisungen beschreiben den manuellen Betrieb.

Der Betreiber führt die folgenden Phasen **vor** den Tasksequenzen aus. Es gibt keinen Client Push, keine Erweiterung des AD-Schemas und keinen Zugriff auf eine produktive Site. Das Labor nutzt die [Evaluierung von Configuration Manager Current Branch](https://www.microsoft.com/en-us/evalcenter/download-microsoft-endpoint-configuration-manager), die eigene Site-Datenbank `CM_H08` auf CM01 und eine leere SQL-Instanz auf SQL01. Die sieben HPC-Datenbanken entstehen später ausschließlich in der SQL01-Tasksequenz.

## 1. Zugang und Medien

Nach dem Domänenbeitritt und einem Neustart von [CM01 und SQL01](../bootstrap/Join.ps1) lokal mit erhöhter 64-Bit-Windows-PowerShell 5.1 arbeiten. CM01 benötigt `HPCLAB\McmAdmin`, SQL01 den lokalen `SQL01\hpclabadmin` als separaten Wiederherstellungs-DBA. Auf den HPC-Knoten reicht der jeweilige lokale Administrator für die Clientinstallation. Keine Domänenadministratoren und keine Zugangsdaten in Skripten oder Tasksequenzpaketen verwenden.

Das [Infrastrukturmodul](../infra/bastion.tf) unterstützt optional kostenpflichtiges Azure Bastion Standard mit `enable_bastion=true`. Der [native Windows-Client](https://learn.microsoft.com/azure/bastion/vm-upload-download-native) erlaubt die Dateiübertragung. Auf dem vertrauenswürdigen Betreibergerät aus dem Terraform-Verzeichnis für jeden der fünf Domänenmitglieder einzeln ausführen, sofern dieser Zugangsweg gewählt wurde.

```powershell
$lab = terraform output -json lab | ConvertFrom-Json
$node = 'CM01'
$vmId = az vm show --subscription $lab.subscription_id --resource-group $lab.resource_group --name $lab.vm_names.$node --query id -o tsv
if ($LASTEXITCODE -ne 0 -or !$vmId) { throw 'VM lookup failed.' }
az network bastion rdp --subscription $lab.subscription_id --name "bas-$($lab.lab_id)" --resource-group $lab.resource_group --target-resource-id $vmId
```

Zugang auf ein Testgerät begrenzen. Nur den überprüften Skriptordner `mcm/site`, die nachstehend benannten Dateien und freigegebene Medien übertragen. State, Geheimnisse, Agentenanmeldungen und andere Laufverzeichnisse bleiben auf dem Betreibergerät. Ohne Bastion ist ein eigener, bereits abgesicherter Verwaltungsweg nötig.

Lokal einen **neuen**, nur für Administratoren und SYSTEM beschreibbaren Ordner anlegen. Bei einem vorhandenen Ordner zuerst Besitzer, ACL und Inhalt prüfen. Das Skriptverzeichnis separat unter `C:\Program Files\Hpc08SiteScripts` ablegen.

```powershell
if (Test-Path C:\Hpc08Media) { throw 'Check existing staging area first.' }
New-Item -ItemType Directory -Path C:\Hpc08Media | Out-Null
icacls.exe C:\Hpc08Media /inheritance:r /grant:r '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-544:(OI)(CI)F'
if ($LASTEXITCODE) { throw 'ACL failed.' }
```

| Ziel | Verzeichnis unter `C:\Hpc08Media` | Freigegebener Inhalt |
|---|---|---|
| CM01 und SQL01 | `Sql` | Entpacktes [SQL Server 2022](https://learn.microsoft.com/en-us/intune/configmgr/core/plan-design/configs/support-for-sql-server-versions) Standard x64 Medium mit `setup.exe`. Je Instanz Lizenz klären. Die [SQL-Rechte für MCM](https://learn.microsoft.com/en-us/intune/configmgr/core/understand/product-and-licensing-faq) decken die HPC-Instanz nicht ab. |
| CM01 | `Prerequisites` | Vollständige [Offline-Layouts](https://learn.microsoft.com/windows-hardware/get-started/adk-offline-install) mit `ADK\adksetup.exe` und `WinPE\adkwinpesetup.exe`, passend zur [ADK-Matrix](https://learn.microsoft.com/en-us/intune/configmgr/core/plan-design/configs/support-for-windows-adk), z. B. 10.1.26100.9457. Zusätzlich `msodbcsql.msi` x64 18.6.2.1 gemäß [Voraussetzungen](https://learn.microsoft.com/en-us/intune/configmgr/core/servers/deploy/install/list-of-prerequisite-checks). |
| CM01 | `Site` | Vollständige [Baseline](https://learn.microsoft.com/en-us/intune/configmgr/core/servers/manage/updates), z. B. 2509 Eval, mit `SMSSETUP\BIN\X64\setup.exe` und den mit Setup Downloader für genau diese Baseline vorbereiteten Dateien unter `Prereqs`. Kein CD.Latest und keine Produktschlüssel in der Antwortdatei. |
| SQL01 | Außerhalb des Medienbaums | Freigegebenes [SqlServer-Modul](https://learn.microsoft.com/sql/powershell/download-sql-server-ps-module) in Version 22.x für alle Benutzer unter `C:\Program Files\WindowsPowerShell\Modules`. Für den späteren Aufruf durch SYSTEM muss `Invoke-Sqlcmd` verfügbar sein. |

Auf dem vertrauenswürdigen Quellgerät vor der Übertragung die Herstellerquellen, Signaturen, Versionen und Aktualisierungen prüfen. Dann für jedes komplette Unterverzeichnis die Freigabe ermitteln, beispielsweise mit `. .\Site.Common.ps1` und `Get-SiteMediaHash D:\Freigabe\Sql`. Die resultierenden 64-stelligen SHA-256-Werte auf einem zweiten vertrauenswürdigen Weg übergeben. Die Beispiele verwenden dafür lokale Variablen wie `$sqlHash`. Das Hashverfahren erfasst Ordnerinhalte samt relativer Dateinamen. Es ersetzt keine Herkunftsprüfung.

## 2. SQL Server und TLS

Die folgenden Befehle im geschützten Skriptverzeichnis auf den angegebenen Rechnern ausführen. Alle Installationsaufrufe setzen vorab geprüfte und akzeptierte Lizenzbedingungen voraus. Die SQL-Basisinstallation verwendet Windows-Authentifizierung und die feste Standardinstanz. Sie setzt ein englisches Windows-Image mit 512- oder 4096-Byte-[Sektoren](https://learn.microsoft.com/en-us/troubleshoot/sql/azure-sql/sql-installation-fails-sector-size-error-azure-vm) auf C voraus.

```powershell
# CM01 und SQL01
.\Initialize-Site.ps1 -Phase Sql -MediaSha256 $sqlHash -AcceptLicenseTerms
```

Vor der nächsten Phase die freigegebenen SQL-Updates und die Visual-C++-Laufzeit auf beiden Hosts prüfen und bei Bedarf installieren. Setup lädt keine CUs nach. Bei ausstehendem Neustart neu starten und dieselbe Phase zur Prüfung wiederholen.

```powershell
# Auf SQL01
.\Initialize-Site.ps1 -Phase SqlTls
```

Die Laborvariante erzeugt ein eigenes, sieben Tage gültiges TLS-Zertifikat mit nicht exportierbarem Schlüssel. Die Phase bindet es an den Dienst, aktiviert Verschlüsselung, startet den Dienst neu und prüft TCP mit Zertifikatsprüfung. Nur die **öffentliche** Datei `C:\ProgramData\Hpc08Site\SQL01.cer` nach `C:\Hpc08Media\SQL01.cer` auf HN01 übertragen. Den ausgegebenen SHA-256-Wert unabhängig vergleichen.

```powershell
# Auf HN01
.\Initialize-Site.ps1 -Phase PinSqlTls -SqlCertificateSha256 $verifiedSqlPin
```

Alternativ auf SQL01 mit `-Phase SqlTls -SqlThumbprint $storeThumbprint` ein bereits provisioniertes [SQL-Serverzertifikat](https://learn.microsoft.com/sql/database-engine/configure-windows/configure-sql-server-encryption) verwenden. Erwartet werden CN `SQL01.hpc.test`, genau die beiden DNS-Namen `SQL01.hpc.test` und `SQL01`, Server Authentication, ein CSP-Schlüssel für Key Exchange und eine vorab auf SQL01 und HN01 vertrauenswürdige Kette. Dann entfällt `PinSqlTls`. Die HPC-Kommunikationszertifikate und der MCM-Vertrauensanker bleiben getrennt.

## 3. Site und Clients

```powershell
# Auf CM01. Nach Installationen mit Neustartanforderung anhalten und neu starten.
.\Initialize-Site.ps1 -Phase Prerequisites -MediaSha256 $prereqHash -AcceptLicenseTerms
.\Initialize-Site.ps1 -Phase Site -MediaSha256 $siteHash -AcceptLicenseTerms

# Eine neue PowerShell öffnen, sobald SMS_EXECUTIVE, MP und DP bereit sind.
.\Initialize-Site.ps1 -Phase Boundary
```

[Site.Common.ps1](Site.Common.ps1) enthält die [unbeaufsichtigte Antwortdatei](https://learn.microsoft.com/en-us/intune/configmgr/core/servers/deploy/install/command-line-script-file) mit `ProductID=Eval`, lokalem SMS Provider, MP, DP und Konsole. Die neue, leere CM01-Instanz verwendet für neue Datenbanken Kompatibilitätsstufe 150. Die [Site-Konfiguration](Site.ConfigurationManager.ps1) aktiviert [Enhanced HTTP](https://learn.microsoft.com/en-us/intune/configmgr/core/plan-design/hierarchy/enhanced-http) und weist den Bereich 10.77.0.7 bis 10.77.0.12 der lokalen Site zu. Das Labor nutzt kein durchgängiges PKI-HTTPS. Die Ausstellung des IIS-Rollenzertifikats kann bis zu 30 Minuten dauern. Bei fehlender Bindung `mpcontrol.log` prüfen und `Boundary` wiederholen. Keine fremden Clients oder anonymen Downloads zulassen.

Nach erfolgreichem Abschluss auf CM01 das vollständige Verzeichnis `C:\Program Files\Microsoft Configuration Manager\Client` in ein neues Stagingverzeichnis kopieren und darin die erzeugte Datei `C:\ProgramData\Hpc08Site\client-root.txt` neben `ccmsetup.exe` ablegen. Den [öffentlichen Siteschlüssel](https://learn.microsoft.com/en-us/intune/configmgr/core/plan-design/security/configure-security) mit `mobileclient.tcf` abgleichen, dann den gemeinsamen Ordner hashgebunden als `C:\Hpc08Media\Client` verteilen.

```powershell
# Auf SQL01, HN01, CN01 und CN02
.\Initialize-Site.ps1 -Phase Client -MediaSha256 $clientHash -AcceptLicenseTerms

# Auf CM01 nach Registrierung und Prüfung aller vier Geräte
.\Initialize-Site.ps1 -Phase Validate
```

Bei Neustartanforderung oder noch ausstehender Registrierung `ccmsetup.log`, `LocationServices.log` und `ClientIDManagerStartup.log` prüfen. Die Phase erneut ausführen, sobald der Client bereit ist. Bereits installierte Clients werden geprüft und nie automatisch neu zugeordnet. Die vier ResourceIDs vor Übergabe an die Tasksequenzen mit der MCM-Konsole und dem tatsächlichen Labor abgleichen.

## 4. Zeitlich begrenzte SQL-Freigabe

Erst unmittelbar vor der SQL-Tasksequenz, nach Kontrolle der bereitgestellten Inhalte, **lokal auf SQL01** ausführen.

```powershell
.\Initialize-Site.ps1 -Phase EnableSqlInit -ApproveTemporarySqlAdmin
```

Die SQL-Tasksequenz läuft hier als SYSTEM. Sie soll das temporäre `sysadmin` nach dem Anlegen der sieben Kataloge entziehen. Sollte sie gar nicht anlaufen, bleibt das Recht bis zum manuellen Entzug bestehen. In jedem Fall auf SQL01 mit dem lokalen Wiederherstellungs-DBA kontrollieren und zurücknehmen, auch bei Abbruch, Timeout oder Fehler.

```powershell
.\Initialize-Site.ps1 -Phase RevokeSqlInit
```

Die Freigabe ist ausschließlich für diese isolierte Testinstanz gedacht. Für eine Unternehmensinstallation benötigt der Schritt einen vom DBA kontrollierten Ablauf. Die CM01-Datenbank und ihre dauerhaften Site-Kontorechte bleiben davon unabhängig.

## Prüfgrenze

`pwsh -NoProfile -File .\Site.Tests.ps1` prüft Rollen, Medienbindung, Antwortdatei, Client- und SQL-Parameter sowie SAN und EKU an lokal erzeugten Testzertifikaten. Installer, Windows-Dienste, Site-Provider, Enhanced HTTP, Policyabruf, Paketdownload und SQL-TLS müssen mit den konkret freigegebenen Medien auf den Zielhosts abgenommen werden. Bei unvollständiger Installation zuerst `ConfigMgrPrereq.log` und `ConfigMgrSetup.log` auswerten. Kein automatischer Reparatur- oder Löschvorgang wird ausgelöst.
