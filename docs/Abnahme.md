# Erste Abnahme in Azure

Dieses Protokoll ist zum Ausfüllen nach dem [Aufbau](../README.md) vorgesehen. Die Statusspalte beginnt für jeden Lauf mit **offen**. In [Versuch 03](experiment-logs/20261219-03/README.md) gelangen Domänenbeitritt und Abbau. Die CA veröffentlichte Daten im AD und Azure lehnte die SQL-Bereitstellung ab. Das Labor wird ausschließlich vom vorgesehenen Controller verwaltet. Die Reihenfolge verhindert, dass Datenbankzugriffe, Jobtests und Schlüsselwechsel gleichzeitig als Fehlerursache infrage kommen.

Für jeden Lauf Region, Datum, Git-Commit, Betriebssystem-Imageversion, Terraform- und Provider-Versionen, HPC-Dateiversionen, Start-/Endzeit und Ergebnis erfassen. Nur bereinigte Nachweise weitergeben. Kennwörter, OAuth-Tokens, PFX, vollständige Setup-Protokolle oder vollständige Run-Command-Antworten gehören nicht in Tickets.

Für den lokalen WSL-Lauf dokumentiert der Agent dieselben Prüfschritte und das leere Azure-Inventar unter `docs/experiment-logs/YYYYMMDD-NN/`. Die [Verifikation in Versuch 02](experiment-logs/20261219-02/README.md) belegt den Sandbox-Zugang zur leeren Laborgruppe. Die [Codex-Anleitung](../agent/LocalCodex.md#3-gesamten-test-im-agenten-ausführen) beschreibt die anschließende Reihenfolge von Aufbau, Zertifikatssperrung und Abbau.

| Nr. | Prüfschritt | Erwarteter Befund | Status |
|---|---|---|---|
| 01 | Sicherheitsgrenze | Testsubscription, Budget, separater State, keine Verbindung zu produktiven Netzen, Image und Quoten bestätigt | offen |
| 02 | Terraform | `fmt`, `init`, `validate` und alle fünf Mock-Tests erfolgreich, geprüfter Plan ohne Ersatz oder Fremdobjekte | offen |
| 03 | Ressourcen | Lokal fünf private VMs einschließlich CA01, sonst vier VMs, 1 öffentliche IP für NAT, 7 leere DBs, Private Endpoint genehmigt, SQL bereit, öffentlicher Zugriff aus, Entra-only mit erwarteter Objekt-ID, TLS 1.2 und Proxy | offen |
| 04 | Gastkontext | VM-Agent bereit, Forest und Beitritt als SYSTEM, HPC unter erhöhtem HPCLAB-Setupkonto x64, Windows 2025 en-US | offen |
| 04a | Neuer Forest | DC01 als einziger PDC, AD-Daten auf F:, ADWS, DNS, NTDS und Netlogon laufen. SYSVOL und NETLOGON freigegeben | offen |
| 04b | DNS | Alle Mitglieder fragen nur 10.77.0.4. SRV und vier A-Records korrekt. DC leitet an 168.63.129.16 weiter, privater SQL-Name bleibt privat | offen |
| 04c | Domänenbeitritt | Genau drei passende Computerobjekte in OU=HPC. Auf jedem Mitglied neuer Windows-Start, `Test-ComputerSecureChannel` wahr und Kerberos-Anmeldung nachweisbar | offen |
| 04d | Rollen | `hpcjoin` deaktiviert, keine Join-Delegation mehr, MachineAccountQuota 0. `hpcsetup` nur auf Mitgliedern lokaler Admin, keine privilegierten Domänengruppen | offen |
| 04e | Getrennte Zertifikate | DC01 erhält keinen privaten HPC-Schlüssel. Der private CA-Schlüssel bleibt auf dem CA-Host, im lokalen Lauf ausschließlich auf CA01. Das gemeinsame HPC-Zertifikat enthält die drei kurzen Namen und drei FQDNs der HPC-Server | offen |
| 04f | Optional · CA | Lokal CA01 als Arbeitsgruppenserver mit Azure-DNS, ohne Domänenbeitritt, öffentliche IP oder verwaltete Identität. Nur ADCS-Cert-Authority auf dem CA-Host. AD-Inventar auf DC01 vor und nach Einrichtung und CRL-Verteilung leer. Eigenständige Stamm-CA mit erwartetem Namen, RSA 3072, SHA-256, unveränderte Pinbindung und keine ungewollte Veröffentlichung im AD | offen |
| 04g | Optional · Probe | Im lokalen Lauf CA-Pin auf CA01 erneut lesen. CA-Antrag zuerst ausstehend und genau einmal freigegeben. Eine Probe, drei gültige Ketten. Nach Sperrung höhere CRL-Nummer, dreimal ausdrücklich Revoked, keine Probe als PFX | offen |
| 05 | Netzwerk | HN01 löst den SQL-Namen ausschließlich privat auf. TLS und Token funktionieren auf HN01. CN01 und CN02 erreichen Port 1433 dort nicht. Effektive NSG-Regeln auf allen VM-Netzwerkkarten kontrollieren, lokal einschließlich CA01 | offen |
| 06 | Setup | Gültige Microsoft-Signaturen, 0 oder 3010, bei 3010 anderer Windows-Start, Dienstdateien 6.3.8364.0, kein lokaler SQL-Fallback | offen |
| 07 | Datenbanken | Alle Tabellenproben und sieben gespeicherten Zuordnungen bestehen. Keine Anmeldedialoge. Aktivität der HPC-Dienste mit erwarteter Managed Identity per SQL-Audit belegen | offen |
| 08 | Rechte | HN01 ohne Compute-Rolle und für Scheduling offline, `HPCLAB\hpcjob` ohne Adminrolle, Job-Cache aus, Ausgabe von `whoami` bestätigt dasselbe Prozesskonto | offen |
| 09 | v1 | Genau zwei gesunde Computes, aktuelle Bindung und Schlüsselzugriff bestätigt. Zwei unterschiedliche fertige Jobs mit je korrekter Zuordnung, Ausgabe und Exit 0 | offen |
| 10 | v2 | Offline vor Umschaltung. Unterschiedliche Fingerabdrücke. Drei Bootwechsel und konsistente Cluster-/Gastbindungen. Zwei neue erfolgreiche Jobs | offen |
| 11 | Rückfallprobe | Vor Bereinigung auf v1 zurückwechseln, Jobs bestätigen, wieder auf v2 wechseln. v2 bleibt beim Rückfall vertrauenswürdig | offen |
| 12 | Stilllegung | Vor und nach v1-Entfernung zwei erfolgreiche Jobs. v1 aus My entfernt, kein direktes Vertrauen in Root, Schlüsselcontainer und PFX-Reste kontrolliert | offen |
| 12a | Optional · AD CS | Im lokalen Lauf CRL von CA01 über den Controller verteilen und AD auf DC01 erneut prüfen. Neue CRL für v1 mit korrekter Seriennummer und Sperrgrund auf allen drei Gästen. Nur die öffentliche CA in Root, v1 explizit gesperrt, v2 weiterhin gültig. Erfolgreicher Job je Compute danach | offen |
| 13 | Erneuter Aufruf | `All` in Phase `done` startet Prüfungen und zwei Jobs, aktualisiert ggf. CA und CRL. Keine neue Installation oder Rotation | offen |
| 14 | Abbau | Abrechnung und Ressourcenreste nach `destroy` kontrolliert. Aufbewahrungsvorgaben für sensible Dateien berücksichtigt | offen |

## Fehler eingrenzen

| Meldung oder Phase | Nächster sicherer Schritt |
|---|---|
| Provider startet nicht | Lokale Ausführbarkeit, vertrauenswürdige Provider-Installation und lokale Prozesskommunikation prüfen. Der [isolierte Test](../tests/terraform_projection.py) ist nur eine Teilprüfung. |
| ARM 403, 429 oder fehlender Prozessstatus | Subscription, temporär aktivierte Rollen, VM-Agent und ausgehenden HTTPS-Zugriff prüfen. `pending.json` nach [Anleitung](../README.md) abgleichen. Nur Statusfelder abrufen. |
| `LAB_ERROR` mit Zeilennummer | Zeile bezieht sich auf das zusammengesetzte Skript aus [New-GuestSource](../src/Azure.ps1), nicht auf eine Einzeldatei. Dieselbe Aktion und denselben Git-Stand für die Zuordnung verwenden. |
| `Promote` oder `Directory` | `C:\ProgramData\Hpc8364Lab\forest.json`, `%windir%\debug\dcpromo.log`, Disk-Metadaten, Startzeit, ADWS, DNS und Freigaben abgleichen. Keine Neuformatierung erzwingen. |
| `DomainJoin` oder `Member` | `%windir%\debug\NetSetup.log`, Zeit, DNS, LDAP, Join-Kontofenster und Computerobjekte abgleichen. Vorhandene Objekte nicht automatisch übernehmen. |
| `Seal` oder `DirectoryCheck` | OU-Inhalt, Status des Join-Kontos und objektbezogene Delegation prüfen. Keine erweiterten Rechte erteilen. |
| `DomainCheck` | RunAs-Anmeldung als `HPCLAB\hpcsetup`, lokales Admin-Token, DNS-Antworten und Secure Channel kontrollieren. |
| `CaInstall` oder `CaCheck` | Auf dem CA-Host Rolle, effektive Rechte von SYSTEM, Dienst CertSvc, `CAPolicy.inf`, Schutz der CA-Ordner, AD-Veröffentlichung und CA-Fingerabdruck kontrollieren. Bei unvollständiger Ersteinrichtung keine fremde CA übernehmen. |
| `CaIssue` oder `CaRevoke` | Auf dem CA-Host (lokal CA01) `issue-<Generation>.json` im geschützten Ordner `C:\ProgramData\Hpc8364Lab\authority` mit CA-Datenbank abgleichen. Fehlt im Status `submitting` die sichere Zuordnung, keinen weiteren Antrag einreichen. [Statusmodell](../research/issuance.md) prüfen. |
| `TrustCa` oder `CheckRevoked` | Zeit, Aussteller, CRL-Nummer, Seriennummer, lokalen Verteilungspunkt und Windows-Kettenstatus prüfen. Kein pauschales Löschen von Caches. Keine Abschaltung der Sperrprüfung. Bei `retiring` niemals zurückschalten. |
| `Bootstrap` oder `Transport` | Gastname, Betriebssystem, lokale Gruppen, VM-Agent, Secondary Logon, erhöhte Rechte, Uhrzeit und Transportzertifikat prüfen. Geänderte Zertifikatspins nicht blind ersetzen. |
| `Prepare` oder `Setup` | IMDS und Client-ID, Azure-SQL-Administrator, DNS, DTU-Bereitschaft, effektive Rechte und Fremdobjekte prüfen. [SQL-Diagnose](../research/database.md). |
| Fehlgeschlagenes Setup oder Code `-1` | Auf der VM `C:\ProgramData\Hpc8364Lab\installation.json`, Prozesse und Microsoft-Setup-Logs abgleichen. `-1` markiert einen ungeklärten Versuch. Keine Marker oder Tabellen löschen, um Setup nochmals zu erzwingen. |
| `Health`, `Check` oder `Verify` | Rollen, Dienste, Startzeit, aktive Firewallprofile, Listener, beide Registry-Ansichten, ACLs, privaten DNS-Eintrag, SQL-Katalog und gespeicherte Zuordnungen kontrollieren. |
| `Join` oder `Job` | Erwartete private IP, AD-FQDN, NoImage-Vorlage, Domänenkonto, Dienste und Netzwerk prüfen. [Knotenannahmen](../research/domain-cluster.md). Keinen Adminjob als Ersatz werten. |
| `rotating` oder `rollback` | Zuerst aktive Zertifikate, Windows-Startzeiten, HPC-Zustände und ausstehende Aktionen prüfen. Unterbrochene Aktion erst dann wiederholen. Keine parallelen Änderungen. |
| `retiring` | Es können bereits alte Schlüssel fehlen. Nur die abgesicherte Bereinigung fortsetzen. Bei unklarer Bindung stoppen. |

### Kontrollierte Diagnosen

Das Labor öffnet keine Remotedesktop- oder WinRM-Verbindung. Für gezielte Nur-Lese-Diagnosen einen autorisierten, separaten [Run Command](https://learn.microsoft.com/azure/virtual-machines/windows/run-command-managed) erst nach Abschluss laufender Befehle verwenden. Wo HPC-Administratorrechte nötig sind, den gleichen Kontext wie beim Laborskript sicherstellen. Keine Anmeldedaten in CLI-Argumente schreiben. Beispiel für eine interaktive PowerShell auf dem Head unter dem autorisierten Administratorkontext.

```powershell
$hpcRoot = [Environment]::GetEnvironmentVariable('CCP_HOME','Machine')
Import-Module (Join-Path $hpcRoot 'Bin\ccppsh.dll')
Get-HpcNode -Scheduler HN01 |
    Select-Object NetBiosName, IsHeadNode, NodeRole, NodeState, HealthState, Template
Get-HpcClusterRegistry -Scheduler HN01 |
    Where-Object Name -in 'SSLThumbprint','TrustedClusterCertThumbprints' |
    Select-Object Name, Value
Get-HpcJob -Scheduler HN01 |
    Where-Object Name -like 'lab-hostname-*' | Select-Object Id, Name, State, RunAsUser
```

Auf den drei HPC-Mitgliedern kann man ohne Export von Schlüsseln kontrollieren, welche Laborzertifikate noch vorhanden sind.

```powershell
Get-ChildItem Cert:\LocalMachine\My,Cert:\LocalMachine\Root |
    Where-Object FriendlyName -like 'HPC8364-lab-*' |
    Select-Object PSParentPath, Subject, Thumbprint, HasPrivateKey, NotAfter
Get-CimInstance Win32_OperatingSystem | Select-Object Caption, Version, LastBootUpTime
Get-NetFirewallProfile -PolicyStore ActiveStore | Select-Object Name, Enabled, DisabledInterfaceAliases
```

### Zusätzliche Sicherheitsnachweise

- In einer eigenen, isolierten Negativprobe falsche SAN-Namen und fehlende Vertrauenskette mit einem separaten Testclient prüfen. Ablehnung durch den echten HPC-Dienst und Ereignis protokollieren. Kein produktives Vertrauen oder den laufenden Cluster für den Test verändern.
- Der Job prüft Host und Prozesskonto. Die effektiven Gruppen und Rechte des Windows-Tokens bleiben separat nachzuweisen. Für einen späteren Fachtest außerdem als normaler Benutzer selbst anmelden und einreichen.
- Tatsächliche SQL-Sitzungen, Datenbankberechtigungen und Schlüsselzugriffe nach einem Neustart kontrollieren. Der Zugriff auf IMDS ist eine Berechtigung der gesamten Head-VM. Audit- und Diagnosedaten erfordern eine separat genehmigte, gesicherte Ablage.
- Abbruch bei unerwarteten SQL-Objekten, zweiter Head-Identität, unklarer Zertifikatszuordnung, geforderter interaktiver Anmeldung oder einer offenen Netzwerkgrenze. Für das Wegwerflabor nach geklärtem Abschluss aktiver Prozesse den kontrollierten Neuaufbau bevorzugen.

## Lesende AD-Diagnose auf DC01

Mit autorisiertem Lesekontext auf dem DC ausführen. Die Ergebnisse enthalten interne Adressen und Kontennamen. Nach erfolgreicher Domänenphase muss das Beitrittskonto deaktiviert sein.

```powershell
Import-Module ActiveDirectory
Get-ADDomain | Select-Object DNSRoot, NetBIOSName, PDCEmulator
Get-ADComputer -SearchBase 'OU=HPC,DC=hpc,DC=test' -Filter '*' |
    Select-Object Name, DNSHostName, Enabled
Get-ADUser -Identity hpcjoin | Select-Object SamAccountName, Enabled
Get-DnsServerForwarder | Select-Object IPAddress, UseRootHint
Resolve-DnsName _ldap._tcp.dc._msdcs.hpc.test -Type SRV -Server 10.77.0.4
```

Zusätzlich Kerberos-Tickets oder Audit-Ereignisse aus der tatsächlichen Sitzung kontrollieren. `whoami` und ein erfolgreicher Secure-Channel-Test belegen für sich allein keinen bestimmten Anmeldeprovider.

## Nur bei AD CS ausfüllen

Auf dem **CA-Host** (im lokalen WSL-Profil CA01, bei vier VMs DC01) im bereits autorisierten Verwaltungskontext den öffentlichen CA-Fingerabdruck mit dem [Controller](../src/Pki.ps1) vergleichen. Keine privaten Schlüssel exportieren. Die folgenden Kommandos lesen ausschließlich Status- und Zertifikatsdaten.

```powershell
Get-WindowsFeature ADCS-* | Where-Object Installed | Select-Object Name
Get-Service CertSvc
$dir = 'C:\ProgramData\Hpc8364Lab\authority'
Get-FileHash "$dir\root.cer" -Algorithm SHA256
Get-ChildItem "$dir\issue-*.json" | ForEach-Object {
    Get-Content $_.FullName -Raw | ConvertFrom-Json |
        Select-Object generation,id,stage,serial,thumbprint
}
```

Der SHA-256-Wert muss mit `ca_sha256` des Controllers übereinstimmen. Die AD-Abfrage immer auf **DC01** ausführen.

```powershell
Get-ADObject -SearchBase 'CN=Public Key Services,CN=Services,CN=Configuration,DC=hpc,DC=test' `
    -LDAPFilter '(|(cACertificate=*)(certificateRevocationList=*)(objectClass=pKIEnrollmentService))' |
    Select-Object Name,ObjectClass
```

Die AD-Abfrage soll in dieser dedizierten Domäne leer bleiben. Bei einem Treffer stoppen und Ursache sowie Reichweite dokumentieren. Eine eigenständige CA auf einem Domänenmitglied garantiert allein keine leere AD-PKI. Ein frischer Versuch ist bei ungeklärtem Zustand sicherer als die manuelle Reparatur von Vertrauensobjekten.

Auf **jedem** Mitglied den SHA-256-Wert der vollständigen Sperrliste und die öffentlichen Zertifikate vergleichen. Der private CA-Schlüssel bleibt ausschließlich auf dem CA-Host. Ein Fingerabdruck des aktiven Endzertifikats muss zur aktuellen Generation im Journal und zum HPC-Clusterwert passen.

```powershell
Get-ChildItem C:\ProgramData\Hpc8364Lab\pki\*.crl | Get-FileHash -Algorithm SHA256
Get-ChildItem Cert:\LocalMachine\Root,Cert:\LocalMachine\My |
    Where-Object { $_.Subject -like 'CN=HN01' -or $_.Subject -like '*CN=HPC8364-*' } |
    Select-Object PSParentPath,Subject,Issuer,SerialNumber,Thumbprint,HasPrivateKey,NotAfter
```

| Nachweis je Mitglied | HN01 | CN01 | CN02 |
|---|---|---|---|
| Öffentliche Stamm-CA identisch und ohne privaten Schlüssel | offen | offen | offen |
| Optionales Testblatt vor und nach Sperrung überprüft | offen | offen | offen |
| v1 und v2 mit unterschiedlichen Schlüsseln, korrekter Laufzeit und lokalem CDP | offen | offen | offen |
| Nach `Retire` identische aktuelle CRL und nur noch v2 aktiv | offen | offen | offen |
| Verhalten der echten HPC-Dienste nach Neustart und nach CRL-Aktualisierung | offen | offen | offen |

Der [Windows-Kettentest](../research/trust.md) läuft in einem eigenen Prozess. Für eine Produktionsentscheidung fehlt zusätzlich der Nachweis, dass die tatsächlichen HPC-Verbindungen falsche Namen, fremde Aussteller und gesperrte Gegenstellen ablehnen. Dazu in einem separaten Wegwerflabor die negativen Fälle einzeln abnehmen. Erfolgreiche Jobs beweisen nur den Positivfall.
