# HPC Pack mit AD DS und eigener CA

**Azure-Labor · Prüfbericht mit optionalem AD-CS-Versuch · 18. Dezember 2026**

Windows Server 2025 · HPC Pack 2019 Update 3 · 6.3.8364.0\
Ein Domänencontroller, ein Head Node, zwei Compute Nodes und Azure SQL

> **Empfehlung für die erste Ausführung**\
> Im frischen Labor zuerst `Domain` ausführen. Für die eigene CA vor dem HPC-Setup zusätzlich `CaTest` wählen. Erst fortfahren, wenn alle drei Mitglieder die Probe akzeptieren und nach ihrer Sperrung ablehnen. Den Ablauf beschreiben Kapitel 11 bis 13.

## Was bereits belastbar ist

Der Git-Zweig `main` enthält die Variante mit einer eigenen AD-DS-Gesamtstruktur. `workgroup` bewahrt die vorherige Fassung ohne AD. Terraform definiert alle Azure-Ressourcen. PowerShell richtet AD DS, optional die Zertifizierungsstelle und HPC ein. Die lokalen Tests verwenden simulierte Azure- und Windows-Schnittstellen sowie echte Testschlüssel. Die produktive Freigabe bleibt offen.

| Prüfbereich | Ergebnis zum Berichtsstand |
|---|---|
| Domäne | Schutz der AD-Datenplatte, Heraufstufung, DNS, Beitritte und Entzug der temporären Delegation lokal simuliert. |
| PowerShell und SQL | 16 Testsuiten unter Linux ausgeführt, 22 SQL-Batches geprüft. 8364-Medienhashes bestätigt. |
| Eigene CA | Signierte Anträge, Zertifikate und Sperrlisten lokal geprüft. AD CS und Azure simuliert. Windows-Abnahme offen. |
| Terraform | Format und Init erfolgreich. 242 AzureRM-Feldprüfungen und vier isolierte Tests bestanden. Provider-Sockets lokal gesperrt. |
| Reale Ausführung | Kein Azure-Plan oder Deployment. Keine Domäne angelegt, keine echten HPC-Jobs, keine Azure-Kosten. |

## Wo die Dokumentation endet

Microsoft nennt [Windows Server 2025 für Head und Compute](https://www.microsoft.com/en-us/download/details.aspx?id=108895), beschreibt [Azure SQL Database](https://learn.microsoft.com/en-us/powershell/high-performance-computing/step-1-prepare-the-remote-database-servers?view=hpc19-ps) und zeigt einen [Azure-Aufbau mit neuer Domäne](https://github.com/Azure/hpcpack-template/blob/dea762e0b8150a2fcf9788a8226a48e74f9cd366/Bicep/new-1hn-wincn-ad.bicep). Die Kombination aus allen drei Bausteinen mit Silent Setup, einer systemseitigen Identität, eigener Schlüsselrotation und Rückfall ist durch diese Beispiele allein nicht belegt.

**Entscheidungshorizont.** Microsoft nennt den [27. August 2027 als Supportende](https://learn.microsoft.com/en-us/powershell/high-performance-computing/hpc-pack-2019-retirement-migration-guide?view=hpc19-ps) und schränkt die Unterstützung in der Übergangszeit ein. Für einen neuen Dauerbetrieb ist parallel eine Migrationsentscheidung erforderlich.

## 01 · Architektur und Kosten

Die isolierte Gesamtstruktur `hpc.test` hat den NetBIOS-Namen `HPCLAB`. AD DS übernimmt die Windows-Anmeldung, Computerobjekte und Namensauflösung. Azure SQL Database läuft auf einem eigenen logischen Server. Azure und SQL verwenden weiterhin Microsoft Entra ID. Es gibt keine Kopplung an das Unternehmensverzeichnis.

| Bestandteil | Auslegung und Zweck |
|---|---|
| DC01 · 10.77.0.4 | AD DS mit Datenplatte, DNS und optional AD CS. Kein HPC Pack, kein privater HPC-Schlüssel und kein SQL-Zugriff. |
| HN01 · 10.77.0.10 | Scheduler und Verwaltung. Einzige VM mit systemseitig zugewiesener Managed Identity. Für die Zuteilung von Nutzerjobs offline. |
| CN01 und CN02 | 10.77.0.11 und 10.77.0.12. Zwei getrennt adressierbare Ziele zur Prüfung von Registrierung und Jobverteilung. |
| SQL · 10.77.1.10 | Privater Endpunkt mit eigener DNS-Zone. TCP 1433 nur vom Head. Regulärer Server-FQDN für TLS, Verbindungspolitik Proxy. |
| Bedienrechner | Terraform und PowerShell 7.4 oder neuer. Azure-Hauptkonto, State und lokales Journal müssen zum selben Versuch gehören. |
| Netzwerk | Eigenes VNet, getrennte Subnetze, zwei NSGs, keine öffentliche VM-IP. Eine öffentliche NAT-IP ermöglicht ausgehende Verbindungen. |

### Was sich mit der Domäne testen lässt

Microsoft verlangt im [AD-Szenario](https://learn.microsoft.com/en-us/powershell/high-performance-computing/step-1-prepare-for-your-deployment?view=hpc19-ps) für die Installation ein Domänenkonto mit lokalen Administratorrechten auf dem Head. Das Labor prüft zusätzlich die Windows-Identität beider Jobs. Das [Microsoft-Einzel-Head-Beispiel](https://github.com/Azure/hpcpack-template/blob/dea762e0b8150a2fcf9788a8226a48e74f9cd366/Bicep/new-1hn-wincn-ad.bicep) enthält lokales SQL Express. Die [Azure-SQL-Referenz](https://github.com/Azure/hpcpack-template/blob/dea762e0b8150a2fcf9788a8226a48e74f9cd366/Bicep/new-2hn-wincn-existing-ad-azuresql.bicep) setzt zwei Heads und eine bestehende Domäne voraus. Hier werden diese Pfade für einen neuen Forest mit einem Head kombiniert.

### Leistungsbedarf und laufende Kosten

Standard sind vier `Standard_D4s_v5` in `swedencentral`. Mindestens 16 freie vCPUs der Familie und der Region einplanen. Den englischen Gen2-Image-Stand für wiederholbare Läufe nach der Verfügbarkeitsprüfung festsetzen. `latest` ist für die Erkundung voreingestellt. Secure Boot und vTPM sind aktiviert.

Sieben SQL-Datenbanken, NAT-Gateway, IP, Private Endpoint, DNS, VM-Datenträger und Datenverkehr einzeln im [Preiskalkulator](https://azure.microsoft.com/pricing/calculator/) prüfen. Die drei Gäste laden zusammen rund 3,91 GB Installationsarchive. Eine ausgeschaltete VM beendet die übrigen Kosten nicht. Ein automatischer Abbau ist nicht eingerichtet.

**Nachlesen im Repository** · `infra/README.md`, `infra/compute.tf`, `infra/security.tf`, `research/domain-cluster.md`.

## 02 · Einrichtung der Testdomäne

`-Action Domain` löst die folgenden Schritte nach dem Terraform-Apply aus. Der Controller vergleicht vier Azure-VM-IDs mit dem Terraform-Inventar. Ein Austausch des DC oder eines Mitglieds verhindert die Wiederverwendung des alten Journals.

### DC01 wird zur ersten und einzigen Domäneninstanz

Vor der Formatierung müssen Name, Größe und LUN des zusätzlichen Azure-Datenträgers mit den Gastdaten übereinstimmen. Nur ein unformatierter 32-GiB-Datenträger mit deaktiviertem Hostcache und freiem Laufwerk F: ist zulässig. Die [Azure-Architekturempfehlung](https://learn.microsoft.com/en-us/azure/architecture/example-scenario/identity/adds-extend-domain) sieht für die AD-Daten eine eigene persistente Platte vor.

[Install-ADDSForest](https://learn.microsoft.com/en-us/powershell/module/addsdeployment/install-addsforest?view=windowsserver2025-ps) erstellt unter SYSTEM den neuen Forest mit DNS. Die Datenbank, Protokolle und SYSVOL liegen auf F:. DSRM erhält ein eigenes Kennwort. Nach dem Neustart werden die neue Startzeit, PDC-Rolle, Dienste, Freigaben und der LDAP-SRV-Eintrag geprüft. DC01 leitet unbekannte Namen an 168.63.129.16 weiter. Alle drei Mitglieder nutzen ausschließlich DC01 als Resolver.

### Aufgaben der drei Konten

| Konto in HPCLAB | Berechtigung und Nachweis |
|---|---|
| `hpcjoin` | Für höchstens einen Tag zum Anlegen von Computerobjekten in der OU HPC delegiert. Nach drei bestätigten Beitritten Konto deaktivieren und direkte Delegation entfernen. |
| `hpcsetup` | Lokaler Administrator auf HN01, CN01 und CN02. Verwendet für das HPC-Setup und die Verwaltung. Keine Mitgliedschaft in Domain Admins. |
| `hpcjob` | Normaler Domänenbenutzer. Keine lokale Administratorrolle. Soll als tatsächlicher Prozessbenutzer auf jedem Compute erscheinen. |

Die [OU-Delegation](https://learn.microsoft.com/en-us/windows-server/identity/ad-ds/manage/active-directory-domain-join-permissions) gilt nur für neue Computerobjekte. Die allgemeine MachineAccountQuota wird in dieser frischen Domäne auf null gesetzt. Vorhandene Objekte werden abgewiesen. Der Entzug der Delegation ändert weder bestehende Eigentümer noch bereits ausgestellte Tickets.

### Wann die Prüfung stoppen muss

Bei unerwartetem Speicher, fehlendem DNS, fremder Domäne, unklarem Beitritt, fehlender Administratoranmeldung oder aktivem Join-Konto bleibt das HPC-Setup gesperrt. Die lokale Simulation kann die Rechte des SYSTEM-Kontexts und die Domänenanmeldung über Azure Run Command nicht belegen. Ein einzelner DC ist ein Ausfallpunkt. Das Labor eignet sich für einen Funktionstest, nicht für den Nachweis der Verfügbarkeit.

**Nachlesen** · `research/forest.md`, `research/domain-join.md` und `docs/Abnahme.md`.

## 03 · Was der Installer tatsächlich unterstützt

Für eine Neuinstallation dient [HPCPack2019Update3-Full-v8364.zip](https://www.microsoft.com/en-us/download/details.aspx?id=108895) als Quelle. Der separate Patch für bestehende Installationen ist kein Bestandteil dieses Ablaufs. Im Git-Archiv liegen ausschließlich Automatisierung, Tests und Dokumentation.

### Befunde am Vollmedium

| Artefakt | Befund und Konsequenz |
|---|---|
| Vollarchiv | 1.302.621.666 Bytes. 372 Einträge. Größe, Prüfsummen und Integrität wurden lokal kontrolliert. |
| Setup und Chainer | `setup.exe` trägt Version 6.3.8364.0. Die Hilfe enthält die Einzel-Head-Parameter für sieben entfernte Datenbanken. |
| MSI-Pakete | Server und Client melden als ProductVersion teils 6.3.8328.0. Allein daraus lässt sich die installierte Patchstufe nicht sicher ableiten. |
| Dienstdateien | `HpcScheduler.exe` und `HpcNodeManager.exe` tragen 6.3.8364.0. Der Gast prüft die vier numerischen Versionsfelder seiner Rollendatei. |
| Beispielskripte | Die SQL-Skripte für klassische Windows-Logins und Dateipfade erfordern Anpassungen für Azure SQL. Das Zertifikatsskript zeigt die Erzeugung, die vollständige Rückfalllogik fehlt. |

**Lokal ermittelter SHA-256-Wert des Archivs**

```text
30d5949c3994812d93aeff7dd518f5fb421e9baf1a375f0cdd901831b32fe04f
```

Der Wert bindet den Test an den untersuchten Download. Die separate Signaturprüfung stammt aus dem vorangegangenen Test desselben Mediums. `osslsigncode 2.9` bestätigte zwei EXE-, drei MSI- und zwei Skriptsignaturen mit Zeitstempeln und bereitgestellten Sperrlisten. Beim Zeitstempel von `CreateHpcCertificate.ps1` trat eine Ablaufwarnung auf. Die Abschlussprüfung war erfolgreich. Der Gast verlangt vor dem Start zusätzlich gültige Windows-Authenticode-Ergebnisse für die beiden EXE- und drei MSI-Dateien. Bei einer Abweichung stoppt das Setup.

### Schutz vor einer zweiten Installation

Head und Computes starten mit `-Unattend -Quiet` und dem v1-Fingerabdruck. Der Head erhält `-HeadNode` und sieben Verbindungsargumente. Computes bekommen `-ComputeNode:"HN01"`. Vor dem Start entsteht ein geschützter Beleg mit Code −1. Nur 0 oder 3010 gelten als Erfolg. Bei 3010 muss eine neue Windows-Startzeit folgen. Ungeklärte Versuche, abweichende Fingerabdrücke oder vorhandene Installationen sperren eine automatische Neuinstallation.

**Nachlesen** · `src/guest/Setup.ps1` und `research/medium.md` mit Einzelhashes, Signaturketten und Reproduktionsbefehlen.

## 04 · Sieben Datenbanken und eine Head-Identität

Microsoft führt [beide HA-Kataloge auch für einen Einzel-Head](https://learn.microsoft.com/en-us/powershell/high-performance-computing/database-capacity-planning-and-tuning-for-microsoft-hpc-pack?view=hpc19-ps). Der erste Test übernimmt für fünf Datenbanken die [dokumentierten DTU-Untergrenzen](https://learn.microsoft.com/en-us/powershell/high-performance-computing/step-1-prepare-the-remote-database-servers?view=hpc19-ps). Die beiden übrigen Kataloge starten versuchsweise mit S0. Eine Kapazitätsbewertung für acht Rechenknoten ist daraus nicht ableitbar.

| Datenbank | Setup-Schalter | Stufe | Geprüfte Tabelle |
|---|---|---|---|
| HPCManagement | `-MgmtDbConStr` | S1 | UserAuthorization |
| HPCScheduler | `-SchdDbConStr` | S3 | NodeCounter |
| HPCReporting | `-RptDbConStr` | S1 | AggJob |
| HPCDiagnostics | `-DiagDbConStr` | S0 | DiagnosticTests |
| HPCMonitoring | `-MonDbConStr` | S1 | tbhpcmon_MetricDefinitions |
| HPCHAStorage | `-HAStorageDbConStr` | S0 | DataTable |
| HPCHAWitness | `-HAWitnessDbConStr` | S0 | HeartBeatTable |

### Trennung von Einrichtung und Dienstbetrieb

1. Terraform setzt den Operator als Entra-Administrator. Öffentlicher Zugriff und SQL-Kennwortanmeldung sind deaktiviert. HN01 muss den normalen SQL-Namen ausschließlich zur privaten IP auflösen.
2. Der Operator lässt zuerst alle sieben Kataloge auf Leere und Identitätskonflikte prüfen. Anschließend wird `hpc_head` je Datenbank als externer Benutzer mit der SID der **Client-ID** angelegt. Die Objekt-ID identifiziert die VM-Identität bei IMDS. Diese Kennungen haben unterschiedliche Aufgaben.
3. Der Head fordert ein eigenes Token an. Seine Rechte umfassen Lesen, Schreiben, DDL, ALTER, EXECUTE und VIEW DEFINITION. `db_owner` ist unzulässig. Vor dem ersten Setup prüft er nach dem Download nochmals alle sieben Kataloge. Nach Setup kontrolliert er Tabellen und gespeicherte Zuordnungen.

### Der entscheidende Live-Test

Die 8364-Konfiguration registriert für `Authentication=Active Directory Interactive` einen speziellen AppAuthentication-Provider. Das Medium enthält dazu `UID=AnyString`. Die [Microsoft-Anleitung zur benutzerseitigen Identität](https://learn.microsoft.com/en-us/powershell/high-performance-computing/modify-hpcpack-sqlauth-usermanaged-identity?view=hpc19-ps) beschreibt einen verwandten Pfad. Der vorliegende Versuch verwendet eine **systemseitige** Identität. Die Zeichenfolge ist HPC-spezifisch.

Eine erfolgreiche IMDS-Probe allein beweist keine Dienstanmeldung. Im ersten Lauf sind ein vollständig dialogfreier Start, die erwarteten SQL-Sitzungen nach Neustart und das Ausbleiben einer lokalen SQL-Instanz nachzuweisen. Bei einem Prompt den Versuch stoppen.

**Nachlesen** · `infra/sql.tf`, `src/guest/Database.ps1` und `research/database.md`.

## 05 · Eigene Zertifikate und Rückfall

Die [Microsoft-Änderungshinweise](https://github.com/Azure/hpcpack/blob/25374c26eadcbc6a206c5db89bee4aa3271a596b/CHANGELOG.md#L15-L33) empfehlen ein gemeinsames Kommunikationszertifikat. Jede Generation erhält ein neues RSA-Schlüsselpaar. Standard ist die Selbstsignatur. Optional stellt DC01 das Blatt aus. Der erste Fingerabdruck wird schon beim Setup benötigt. Die eigentliche Rotationsprobe beginnt erst nach erfolgreichen v1-Jobs.

| Merkmal | Umsetzung und Grenze |
|---|---|
| Profil | RSA 2048, SHA-256. Selbstsigniert 90 Tage, CA-Sollwert 59 Tage. Alle drei HPC-Kurznamen und deren FQDNs unter `hpc.test` als SAN. DC01 bleibt ausgeschlossen. Client- und Server-EKU, kein CA-Schlüssel. |
| Key Usage | DigitalSignature und KeyEncipherment entsprechen dem mitgelieferten Skript. Der [Learn-Text](https://learn.microsoft.com/en-us/powershell/high-performance-computing/manage-hpc-pack-certificates?view=hpc19-ps) nennt zusätzliche Verwendungen. Das Labor macht den gemeinsamen Schlüssel nicht zum CA-Schlüssel. |
| Ablage | Verschlüsseltes PFX je Generation auf dem Bedienrechner. Auf den drei Mitgliedern liegt der nicht exportierbare Schlüssel in My. In Root liegt die öffentliche CA oder das selbstsignierte Blatt. ACL nur SYSTEM und Administratoren. |
| Prüfung | Fingerabdruck, Profil, ACL, Clusterwert und lokale Zuordnung. Beide Registry-Ansichten müssen `CertificateValidationType = 2` als DWORD enthalten. Abweichende Umgebungsvariable im prüfbaren Kontext führt zum Abbruch. |

### Ablauf mit geplanter Unterbrechung

1. **Verteilen.** v2 mit neuem Schlüsselpaar erzeugen. Auf den drei HPC-Servern importieren und prüfen. v1 bleibt erhalten.
2. **Stilllegen.** Beide Computes aus dem Scheduling nehmen. Bei laufenden Jobs auf Offline warten. Kein erzwungener Abbruch fremder Aufträge.
3. **Umschalten.** Erst CN01, dann CN02, dann HN01. Die Administration läuft unabhängig über Azure. Auf HN01 den Clusterwert vor der lokalen Bindung ändern. Jeden Neustart durch geänderte Windows-Startzeit belegen.
4. **Prüfen.** Dienste, SQL, Schlüssel und Bindungen kontrollieren. Beide Computes müssen wieder online und gesund sein. Je ein Job auf jedem Ziel muss bestehen.
5. **Entscheiden.** Solange v1 gültig und vertrauenswürdig ist, kann `Rollback` zurückschalten. v2 bleibt dann installiert. `Retire` prüft v2 nochmals, entfernt v1 auf den Gästen, sperrt v1 bei CA-Betrieb, wiederholt die Jobs und entfernt zuletzt die lokale v1-PFX.

Der Schlüssel wird auf drei Rechner verteilt. Eine kompromittierte VM gefährdet deshalb die Identität des gesamten Verbunds. Das Labor bildet genau zwei Generationen ab. Die optionale CA ändert daran nichts. Getrennte Knotenidentitäten und unterbrechungsfreie Rotation bleiben offen.

**Nachlesen** · `research/certificates.md`, `research/validation.md` und das [Azure-Originalskript](https://github.com/Azure/hpcpack-template/blob/dea762e0b8150a2fcf9788a8226a48e74f9cd366/Scripts/Update-HpcNodeCertificate.ps1#L317-L326).

## 06 · Grenzen der Härtung

Die Steuerung benötigt keine erreichbaren RDP- oder WinRM-Ports. Der Azure-VM-Agent ist hingegen eine privilegierte Verwaltungsverbindung. Wer Run Commands ausführen oder den Controller verändern kann, ist sicherheitlich als VM-Administrator zu behandeln.

| Risiko | Schutz im Labor | Was zusätzlich zu prüfen ist |
|---|---|---|
| Lokale Geheimnisse | Privater Arbeitsordner, PFX-Verschlüsselung, ignorierte State- und Plan-Dateien, Sperrdatei | Neun Kennwörter im State, einschließlich DSRM und DC-Admin. Zugriff, Sicherungen und Löschung streng absichern. |
| Übermittlung | Geschützte ARM-Parameter, getrennte CMS-Schlüssel für Beitritt und HPC, AD-Kennwörter im Gast sofort in SecureString umwandeln | Der erste Empfang der Zertifikate vertraut ARM und Gast. Das RunAs-Kennwort läuft über ein separates ARM-Feld. Temporäre Klartextwerte im Speicher bleiben möglich. |
| Netzwerk | Feste private Adressen, getrenntes SQL-Subnetz, kein öffentlicher SQL-Zugang, RDP und WinRM blockiert | Breite Regeln zwischen den drei HPC-VMs. Ausgehend TCP 80/443 ins Internet. Effektive Regeln und Egress im echten Netz bewerten. |
| Head-Identität | Ausschließlich HN01 hat eine Managed Identity. Head ohne Nutzerjobs. Kein SQL-Login mit Kennwort | Jeder lokale Head-Prozess kann grundsätzlich [IMDS](https://learn.microsoft.com/en-us/entra/identity/managed-identities-azure-resources/how-to-use-vm-token) nutzen. DDL und ALTER bleiben im Versuch bestehen. Minimalrechte für Dauerbetrieb separat ermitteln. |
| Windows-Dienste | Firewallprofile und ausgeschlossene Adapter kontrollieren. TCP-Listener 9093 ablehnen. Job-Credential-Cache deaktivieren | Firewallregeln einzeln bewerten. Rechte des tatsächlichen Dienstkontos, hinterlegte Installationsidentität und weitere aktivierte Komponenten kontrollieren. |
| TLS und Namen | Keine bekannte Abschaltung der CA- oder Namensprüfung zulassen. SQL mit Verschlüsselung und Serverprüfung | Unzulässigen Namen und fehlende Vertrauenskette mit gesondertem Testclient prüfen. Ein sauberer Registry-Wert beweist die Durchsetzung nicht. |

### Ein relevanter Befund aus den MSI-Tabellen

Die Eigenschaft `CERTSECOPTION` enthält in zwei Paketen den Vorgabewert `#1`. Im Chainer entspricht 1 dem Überspringen der Namensprüfung, 2 dem Prüfen von CA und Namen. Welche Komponenten tatsächlich installiert werden, hängt von der Rolle ab. Die Skripte setzen daher nach bestätigtem Setup explizit 2 in beiden Ansichten. Der spätere Gesundheitstest liest die Werte nur.

**Betriebsgrenze.** Die v1-Prüfung belegt den konfigurierten Zustand nach Setup. Frühere Verbindungen während der Installation sowie fremde Benutzerprofile sind damit nicht vollständig erfasst. Das ist ein weiterer Grund für das isolierte Netz.

**Nachlesen** · [Managed Run Command](https://learn.microsoft.com/en-us/azure/virtual-machines/windows/run-command-managed), [Terraform-State](https://developer.hashicorp.com/terraform/language/manage-sensitive-data) und [Änderungen in 8364](https://github.com/Azure/hpcpack/blob/25374c26eadcbc6a206c5db89bee4aa3271a596b/CHANGELOG.md#L5-L10).

## 07 · Was einen erfolgreichen Job belegt

Die erste Abnahme benötigt zwei voneinander unabhängige Ergebnisse. Ein einzelner erfolgreich geplanter Job könnte ausschließlich auf CN01 laufen und einen fehlerhaften CN02 verdecken. Deshalb fordert der Controller für jeden Knoten einen eigenen Job mit einer einzigen Task an.

### Voraussetzungen für die Freigabe

- HN01 ist der einzige Head. Für Scheduling ist er offline und hat keine zusätzliche Worker- oder Brokerrolle. Die Verwaltungsdienste müssen laufen.
- CN01 und CN02 müssen als AD-Computes mit erwarteter IP, Domäne und akzeptierter Vorlage online und gesund sein. Bei fehlender Zuweisung ist eine neue [Vorlage ohne Betriebssystemabbild](https://learn.microsoft.com/en-us/powershell/module/hpcpack2019/new-hpcnodetemplate?view=hpc19-ps) vorgesehen. DC01 darf kein HPC-Mitglied sein.
- `HPCLAB\hpcjob` ist regulärer Domänenbenutzer und als HPC User eingetragen. Bei Fehlern gibt es keinen automatischen Ersatz durch das Setup-Konto.

### Sollwerte der beiden Aufträge

| Merkmal | Auftrag für CN01 | Auftrag für CN02 |
|---|---|---|
| RequestedNodes und RequiredNodes | CN01 | CN02 |
| `whoami.exe` | `HPCLAB\hpcjob` | `HPCLAB\hpcjob` |
| Job-ID | positiv | positiv und verschieden |
| Job und Task | beide Finished | beide Finished |
| AllocatedNodes und `hostname.exe` | beide CN01 | beide CN02 |
| Exitcode | 0 | 0 |

Dies sind **erwartete Ergebnisse**. Es liegen noch keine realen Azure-Job-IDs vor. Der Gast prüft zusätzlich den vom Scheduler gemeldeten RunAsUser. Erst danach schreibt der Controller die Ergebnisdaten nach `.lab/<lab_id>/evidence.jsonl`. Zeitüberschreitungen betreffen ausschließlich den eigenen Testjob.

### Was bei der Auswertung zu trennen ist

Das Domänenkonto `HPCLAB\hpcsetup` reicht die Aufträge auf HN01 ein und verwendet die Anmeldeinformationen des Jobkontos. `whoami.exe` prüft den tatsächlichen Prozessbenutzer auf jedem Ziel. Ein separater Versuch muss die eigenständige Einreichung als Standardbenutzer, effektive Gruppenrechte und den Einsatz von Kerberos belegen.

Ein vollständiger Erstlauf `All` löst vier Jobpaare aus. Sie liegen nach Installation, nach Umschaltung, vor der Bereinigung und nach der Bereinigung. Ein weiterer `Test` erzeugt zwei neue Jobs. MPI, SOA, Datenfreigaben, parallele Last, RDMA und Skalierung gehören in Folgeversuche.

**Nachlesen** · [New-HpcJob](https://learn.microsoft.com/en-us/powershell/module/hpcpack2019/new-hpcjob?view=hpc19-ps), [Add-HpcTask](https://learn.microsoft.com/en-us/powershell/module/hpcpack2019/add-hpctask?view=hpc19-ps), [Submit-HpcJob](https://learn.microsoft.com/en-us/powershell/module/hpcpack2019/submit-hpcjob?view=hpc19-ps), `src/guest/Cluster.ps1`.

## 08 · Lokale Prüfungen und offene Nachweise

Die Prüfung lief unter Linux mit PowerShell 7.6.9 und Terraform 1.11.4. Sie umfasste den tatsächlichen Download, erzeugte Testschlüssel, gespeicherte Konfigurationen und simulierte Gegenstellen. Die Microsoft-Binärdateien wurden unter Linux nicht installiert oder als HPC-Dienst ausgeführt.

| Prüfung | Ergebnis | Reichweite |
|---|---|---|
| PowerShell-Parser | Bestanden | 34 PS1-Dateien und zusammengesetzte Gastskripte geprüft. Windows PowerShell 5.1 bleibt CI- und Gastprüfung. |
| AD DS und DNS | Bestanden | Simulierte Heraufstufung, fremde Datenplatte, Benutzer, Delegation, Beitrittsabbruch, Entzug der Rechte und fehlerhafte Namensauflösung. |
| ARM und Controller | Bestanden | HTTP-Doubles für Verzögerung, Drosselung, fehlende Antwort, Fehlerausgabe, Geheimnisschutz, falsche Subscription und geänderte Head-Identität. |
| Zertifikate und Registry | Bestanden | Beide PFX-Modi, Schlüsselbesitz, CMS, Signatur, Pin und Registry-Ansichten geprüft. AD-CS-Details in Kapitel 13. |
| Datenbank | Bestanden | Sieben Zuordnungen, Benutzer und Rechte, Leerheitskontrolle und Rücklesen simuliert. ScriptDom 180.154.0 akzeptiert 22 unterschiedliche SQL-Batches im Azure-Modus. |
| Scheduler und Ablauf | Bestanden | Abbruch, 3010, fehlender Bootwechsel, Rückfall, Teil-Resume, falsche Ziel-IP und unerwartetes Prozesskonto simuliert. |
| Vollmedium | Bestanden | ZIP und sieben Komponentenhashes, Argumente und Provider-Zuordnung geprüft. Windows-Authenticode steht aus. |
| Terraform lokal | Teilprüfung | Format, Init mit lokalem Spiegel und Lockdatei, AzureRM 4.50.0 und Random 3.7.2 statisch geprüft. Vier isolierte Terraform-Tests bestanden. |
| Vollständiges Terraform | Blockiert | `validate` und `test` scheiterten am lokalen Unix-Socket der Provider. Im Mock-Lauf scheiterte der erste Start, drei weitere Läufe wurden übersprungen. |
| CI und Cloud | Offen | Workflow mit actionlint kontrolliert. Kein gehosteter CI-Lauf, kein Azure-Plan, keine Kosten- oder Laufzeitmessung. |

### Einordnung der Werkzeuge

Der reduzierte Terraform-Test ersetzt Ressourcenattribute durch feste Daten und prüft echte Variablen und Ausdrücke. Er kann keinen Fehler in Azure-Ressourcen oder Provider-Logik ausschließen. Die vollständige Suite liegt in `infra/tests/lab.tftest.hcl`. Die GitHub-Actions-Datei erteilt keine Azure-Anmeldung.

PSScriptAnalyzer 1.24.0 meldete in `src` 19 Warnungen und 38 Hinweise, keine Befunde der Kategorie Error. Dazu gehören die PFX-Kennwörter im Arbeitsspeicher sowie Benennung und Positionsargumente. Eine vollständige Windows-Sicherheitsprüfung steht aus.

**Reproduktion** · `tests/Run.ps1`, `tests/terraform_projection.py` und `research/pruefstand.md`.

## 09 · Erster Durchlauf und Wiederanlauf

Die vollständigen Befehle mit Kosten-, Rechte- und Lizenzhinweisen stehen in `README.md`. Vor dem ersten Apply die Registrierung von Microsoft.Compute, Microsoft.Network und Microsoft.Sql, die verfügbaren Images, das Budget und die Quoten prüfen. Für Terraform und PowerShell dasselbe Entra-Konto nutzen. Bei jedem Fehler anhalten.

### Erst lokal, dann mit Azure

```powershell
./tests/Run.ps1
terraform -chdir=infra fmt -check -recursive
terraform -chdir=infra init -input=false -lockfile=readonly
terraform -chdir=infra validate
terraform -chdir=infra test -filter=tests/lab.tftest.hcl
```

Nach Login und geprüftem, kostenpflichtigem Terraform-Apply die Ausgabe `lab` lesen. Jeden Schritt einzeln bestätigen. Vor `Install` die Lizenzbedingungen prüfen.

```powershell
$lab = terraform -chdir=infra output -json lab | ConvertFrom-Json
$id = $lab.lab_id
./Invoke-Lab.ps1 -LabId $id -Action Domain
# Optional vor Install mit eigener CA ausführen
# ./Invoke-Lab.ps1 -LabId $id -Action CaTest
./Invoke-Lab.ps1 -LabId $id -Action Install -AcceptHpcLicense
./Invoke-Lab.ps1 -LabId $id -Action Rotate
./Invoke-Lab.ps1 -LabId $id -Action Test
```

### Entscheidung bei Abbruch

| Journalzustand | Sicherer nächster Schritt |
|---|---|
| `joining` oder `domain` | Belege und Computerobjekte prüfen. `Domain` wiederholen. Begonnenen `CaTest` vor `Install` abschließen. |
| `installing` | Gastbeleg und SQL-Zustand prüfen. Nur eindeutig wiederholbare Schritte mit `Install` fortsetzen. |
| `v1` | Baseline prüfen. Bei zwei erfolgreichen Jobs und gesunden Diensten `Rotate` starten. |
| `rotating` oder `rollback` | Bindungen, Windows-Startzeit und Offline-Zustand abgleichen. Begonnene Aktion fortsetzen oder bei noch verfügbarer v1 kontrolliert zurückschalten. |
| `v2` | `Test` ausführen. Optional `Rollback` und erneut `Rotate`. Erst dann `Retire` freigeben. |
| `retiring` oder `done` | Begonnene Bereinigung fortsetzen. Bei `done` sind erneute Jobtests möglich. Es gibt keinen automatischen Rückweg mehr. |

**Vorrang hat `pending.json`.** Vor einer Wiederholung ARM-Zustand, Gastprozess und Setup-Beleg abgleichen. Ein fehlender Azure-Eintrag beweist nicht, dass der Installer beendet wurde.

## 10 · Entscheidung nach dem Labor

### Freigabe für die nächste Versuchsstufe

Die Kombination kann als funktional für diesen Versuch gelten, wenn eine frische Bereitstellung ohne Anmeldedialog reproduzierbar gelingt, der Scheduler beide Compute Nodes verwendet und die Jobs auch nach Entfernung des alten Schlüssels erfolgreich sind. Die Abnahme erfordert zusätzlich den tatsächlichen SQL-Dienstzugriff und die Prüfung der Vertrauensgrenzen.

| Priorität | Was einen positiven Befund verhindert | Erforderlicher Beleg |
|---|---|---|
| P0 | Ungeklärter Providerfehler, fehlende Berechtigung oder abweichende Zielressourcen | Erfolgreiche Originaltests, überprüfter Plan und übereinstimmendes Inventar |
| P0 | SQL-Anmeldedialog, unerwartete Objekte oder lokaler Fallback | Unbeaufsichtigte Installation, sieben erwartete Schema- und Verbindungsproben sowie bestätigte Dienstidentität |
| P0 | Offenes Join-Konto, fehlender Domänenkanal oder falscher Jobbenutzer | Deaktivierter Join-Benutzer, entzogene Delegation, gültige Mitgliedschaften und echte Ausgaben beider Jobs |
| P0 | Nicht vertrauenswürdige Zertifikate, fehlender Neustart oder unvollständiger Wechsel | Eindeutige Bindungen, strikte Validierung, geänderte Startzeiten und Jobs ohne v1 |
| P1 | Zu breite SQL-, Schlüssel- oder Netzwerkrechte für einen Dauerbetrieb | Effektive Berechtigungen, Negativtests und abgestimmter Härtungsplan vor jeder Übertragung |

### Abbau und Nachweis

Der Abbau löscht auch den einzigen DC samt AD-Daten, CA und CA-Schlüssel. Bereinigte Nachweise sichern. Im zugehörigen Arbeitsverzeichnis `terraform -chdir=infra plan -destroy` prüfen und anschließend `terraform -chdir=infra destroy` bestätigen. Den leeren Ressourcenbestand und die entfernte Ressourcengruppe separat kontrollieren. Auch nach fehlgeschlagenem Apply auf Reste prüfen. Lokale PFX, State-Sicherungen und alte Pläne bis zur sicheren Löschung schützen.

### Übertragung auf den ursprünglichen Aufbau mit acht Computes

Geprüfte Mechanismen für Beitritt, Konten, Setup-Argumente, Neustarts und Rotation können den späteren Entwurf unterstützen. Für acht Computes im Firmennetz sind AD-Delegation und Gruppenrichtlinien, redundantes DNS, die dedizierte SQL-Instanz mit eigenem TLS-Zertifikat sowie FQDNs und PKI separat zu prüfen. Die optionale CA auf DC01 ist kein Modell für eine produktive PKI. Ein zweiter DC fehlt.

**Ergebnis.** Die öffentliche Dokumentation und die Beispiele reichen für einen begründeten Laborversuch. Eine vollständig gehärtete, unbeaufsichtigte Installation ist für die gewählte Kombination erst nach den offenen Windows- und Azure-Prüfungen belegt.

**Arbeitsunterlagen** · `README.md`, `docs/Abnahme.md` und die technischen Einzelnachweise unter `research/`.

## 11 · Eine eigene Stamm-CA auf DC01

Das Labor kann seine HPC-Zertifikate über Active Directory Certificate Services ausstellen. Es benötigt dafür keine weitere Azure-Ressource. Die CA ist eine eigenständige Stammzertifizierungsstelle auf dem vorhandenen Domänencontroller. Die Auswahl erfolgt in PowerShell nach dem Aufbau von `hpc.test`. Eine Enterprise-CA mit Vorlagen und automatischer Registrierung ist ein anderer Testfall.

> **Nur in der Wegwerfdomäne.** Eine Person mit administrativer Kontrolle über DC01 kann auch die ausstellende Stelle beeinflussen. Die Online-Stamm-CA konzentriert beide Risiken auf eine VM. Ihr Vertrauensanker darf das isolierte Labor nicht verlassen.

### Was eingerichtet und geprüft wird

| Bereich | Konfiguration im Repository |
|---|---|
| Rolle | [Install-AdcsCertificationAuthority](https://learn.microsoft.com/en-us/powershell/module/adcsdeployment/install-adcscertificationauthority?view=windowsserver2025-ps) mit `StandaloneRootCA`. Der Name enthält die eindeutige Labor-ID. Kein IIS und keine Webregistrierung. |
| CA-Schlüssel | RSA 3072 im Microsoft Software Key Storage Provider, SHA-256, zwei Jahre. Die Automatisierung exportiert nur das öffentliche CA-Zertifikat. |
| Zugriff | Lokale Antragsbearbeitung auf DC01. Das Skript beschränkt entfernte CA-Verwaltung und Antragsannahme. Die Freigabe erfolgt programmgesteuert erst nach Prüfung der eigenen Antrags-ID. |
| Blätter | RSA 2048, Client- und Server-EKU, sechs feste DNS-Namen, keine CA-Berechtigung. 59 Tage Soll-Laufzeit. Der Controller prüft Signatur und Schlüsselbindung vor dem PFX-Export. |
| Vertrauen | Beim Erstzugriff vertraut der Controller auf Azure-Anmeldung, VM-IDs und DC01. Anschließend bindet das Journal die gesamte öffentliche CA-Datei. Der CA-Schlüssel bleibt auf DC01. |
| Verteilung | HN01, CN01 und CN02 erhalten die öffentliche CA in Root und die Vollsperrliste über Managed Run Command. Der verschlüsselte HPC-Schlüssel geht getrennt an diese drei Rechner. |

### Zwei Gründe für einen Stopp vor dem ersten Antrag

Microsoft nennt bei der [Installation in der Domäne](https://learn.microsoft.com/en-us/powershell/module/adcsdeployment/install-adcscertificationauthority?view=windowsserver2025-ps#-credential) Domänenadministratorrechte. Der Versuch verwendet den lokalen SYSTEM-Kontext von DC01. Ob dieser Kontext für Rolleninstallation und COM ausreicht, muss der reale Versuch zeigen. Das Skript wechselt bei einem Fehler nicht selbstständig auf ein privilegiertes Domänenkonto.

Außerdem kontrolliert es die [PKI-Objekte in AD](https://learn.microsoft.com/en-us/windows-server/identity/ad-cs/monitor-ad-cs-health-enterprise-pki) vor und nach der Installation. Unerwartet veröffentlichte Zertifikate, Sperrlisten oder Registrierungsdienste führen zum Abbruch. Bereits angelegte Objekte verschwinden dadurch nicht. Vor einem weiteren Versuch den Zustand klären oder das Labor kontrolliert abbauen.

**Nachlesen** · `src/guest/Authority.ps1` und `research/authority.md`.

## 12 · Ausstellung, Rotation und Sperrung

Der zusätzliche Test ist unabhängig vom HPC-Installer möglich. Nach erfolgreicher Bereitstellung durch Terraform den ersten Befehl für die Domäne ausführen. Erst nach erfolgreichem Beitritt aller drei Mitglieder die CA-Probe starten. Die Auswahl bleibt für diesen Versuch gespeichert.

```powershell
$id = (terraform -chdir=infra output -json lab | ConvertFrom-Json).lab_id
./Invoke-Lab.ps1 -LabId $id -Action Domain
./Invoke-Lab.ps1 -LabId $id -Action CaTest
```

| Phase | Freigabebedingung für den nächsten Schritt |
|---|---|
| `CaTest` | Eine eigene Probe wird ausgestellt. Alle drei Mitglieder müssen das öffentliche Blatt zuerst akzeptieren. Nach Sperrung und neuer Sperrliste müssen alle drei ausdrücklich `Revoked` feststellen. Das Journal zeigt `domain` und `probeState = complete`. |
| `Install` | Nach Lizenzprüfung und `-AcceptHpcLicense` lässt der Controller v1 mit einem anderen Schlüssel ausstellen. Nur die drei HPC-Mitglieder erhalten die private PFX-Nutzlast. Beide Jobs müssen erfolgreich sein. |
| `Rotate` | Neuer Schlüssel und neuer Antrag für v2. Nach Wechsel und Neustarts die Bindungen, die Windows-Kette und beide neuen Jobs prüfen. v1 bleibt gültig. |
| `Rollback` | Optional vor der endgültigen Bereinigung zu v1 zurückkehren. Die Freigaben beider Generationen bleiben erhalten. Erneut auf v2 wechseln und mit `Test` prüfen. |
| `Retire` | Nach erfolgreichen v2-Tests v1 auf den Mitgliedern entfernen, die bestätigte v1-Seriennummer sperren und eine neue CRL verteilen. Dreimal `Revoked` für v1 und weiter gültige v2 mit beiden Jobs verlangen. Erst danach die lokale v1-PFX entfernen. |

### Direkter Einstieg und Wiederaufnahme

Ohne getrennte Probe beim ersten `Install` den Parameter `-CertificateMode Adcs` ergänzen. `All` mit diesem Parameter umfasst auch die unwiderrufliche Bereinigung. Ohne Auswahl bleibt ein neues Labor selbstsigniert. Die CA selbst wird bei diesem Wechsel nicht erneuert.

Der Bedienrechner speichert den privaten Antragsschlüssel bis zur Bestätigung verschlüsselt. Bei verlorener Antwort kann er denselben Antrag wiederholen. DC01 prüft die gespeicherte ID und den Originalantrag vor der [Freigabe](https://learn.microsoft.com/en-us/windows/win32/api/certadm/nf-certadm-icertadmin-resubmitrequest). Fehlt nach der Einreichung eine sichere ID, bleibt die Automatisierung stehen. Bei `pending.json` zuerst den ARM-Befehl und den Gastzustand abgleichen.

> **Kein Rückfall ab `retiring`.** Einen fehlenden Sperrnachweis untersuchen und anschließend `Retire` fortsetzen. Die alte PFX kann dann noch auf dem Controller liegen, obwohl das Zertifikat bereits gesperrt ist.

**Nachlesen** · `src/Pki.ps1`, `research/request-policy.md` und `research/issuance.md`.

## 13 · Was der Sperrtest tatsächlich beweist

Die Einzelprüfungen trennen den kryptografischen Nachweis von der Frage, wie Windows und die laufenden HPC-Dienste reagieren. Das lokale Ergebnis belegt den Ablauf mit einer temporären .NET-CA und simulierten Verwaltungsdiensten. Die Prüfung mit der echten Windows-Rolle steht aus.

| Lokale Prüfung | Ergebnis und Grenze |
|---|---|
| PKCS#10 | Die Prüfung akzeptierte das vorgegebene Profil. Sie verwarf 756 einzelne Byteänderungen, eine fremde Signatur und korrekt signierte Abweichungen. |
| Ausstellung | Simulierte COM-Antworten prüften Antrags-ID, Originaldaten und Wiederaufnahme. Eine sofortige ungeprüfte Ausstellung und ein unklarer Einreichungsstatus führten zum Stopp. |
| Rotation | Echte RSA-Schlüssel, signierte Zertifikate und verschlüsselte PFX. Eine beschädigte Signatur sowie ein geänderter CA-Nachweis wurden abgewiesen. Rückfall vor der Sperre und Fortsetzung nach einem fehlenden Mitgliedsnachweis bestanden. |
| Sperrliste | OpenSSL akzeptierte ein Testblatt mit der ersten signierten CRL. Nach der Sperrung wies es dasselbe Blatt mit Fehler 23 zurück. Tests für eine zurückgesetzte CRL-Nummer und widersprüchliche Listen bestanden. |
| Windows | Der eingebettete CryptoAPI-Adapter kompilierte. Native Ausführung, Maschinenspeicher und PFX-Übernahme mit Windows PowerShell 5.1 wurden unter Linux übersprungen. |

### Die Sperrliste muss auf allen Mitgliedern aktuell bleiben

DC01 erzeugt vollständige, signierte Listen für sieben Tage. Bei Bedarf erneuert der Controller eine mehr als fünf Tage alte Liste. Eine Sperrung erzwingt die erneute Veröffentlichung. Die Mitglieder prüfen Signatur, Aussteller, Laufzeit, Nummer und Seriennummer. Der eine erlaubte Verteilungspunkt verweist auf eine lokale Datei. Die Liste wird zusätzlich im Windows-Maschinenspeicher abgelegt.

`Test` verteilt den aktuellen Stand vor den Prüfungen und startet zwei Jobs. Bei mehrtägigen Versuchen täglich ausführen und kontrollieren. Für die Verteilung gibt es keinen automatischen Hintergrunddienst. Bei längerem Ausfall keine veralteten Listen zulassen.

### Was im Azure-Versuch noch fehlt

Auf jeder VM müssen die signierte lokale Liste und das Windows-Kettenurteil übereinstimmen. `OfflineRevocation` oder ein unbekannter Status gelten als Fehler. Der Bedienrechner prüft lokal nur Signatur, Profil und Aussteller. Der verbindliche Sperrtest läuft auf den drei Mitgliedern.

[Windows kann Sperrinformationen zwischenspeichern](https://learn.microsoft.com/en-us/windows/win32/seccrypto/certificate-revocation-list-semantics). Ein erfolgreicher Kettentest im Prüfprozess garantiert keine sofortige Ablehnung durch alle laufenden HPC-Dienste. Dazu gehören eigene Negativtests im isolierten Labor. Bis dahin bleibt die Produktionsfreigabe offen.

**Nachlesen** · `tests/Pki.Tests.ps1`, `tests/Trust.Tests.ps1`, `research/trust.md` und `docs/Abnahme.md`.
