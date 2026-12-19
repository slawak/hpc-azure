# HPC Pack 2019 im Azure-Labor

**Technischer Prüfbericht · 18. Dezember 2026**

Windows Server 2025 · Update 3 · Build 6.3.8364.0\
Ein Head Node, zwei Compute Nodes und verwaltetes Microsoft SQL

> **Empfehlung für die erste Ausführung**\
> Zuerst Terraform mit funktionsfähigen Providern prüfen. Dann in einer isolierten Azure-Testsubscription nur bis `Install` gehen. Erst wenn die sieben SQL-Zuordnungen und beide Testjobs stimmen, die Rotation freigeben. Die Produktionsfreigabe bleibt offen.

## Was bereits belastbar ist

Das Repository enthält Terraform für die Infrastruktur und PowerShell für den vollständigen geplanten Gastablauf. Die lokalen Tests erzeugten echte Schlüssel und verschlüsselte PFX-Dateien. Sie prüften die Installationsargumente, den Transport, die Reihenfolge der Umschaltung und die Reaktion auf Fehler mit simulierten Azure- und HPC-Schnittstellen. Das Microsoft-Vollmedium wurde separat heruntergeladen und statisch geprüft.

| Prüfbereich | Ergebnis zum Berichtsstand |
|---|---|
| Originalmedium | 372 ZIP-Einträge geprüft. Sieben ausgewählte Microsoft-Signaturen erfolgreich geprüft. |
| PowerShell und SQL | Alle acht lokalen Testsuiten mit Zusatzdateien durchlaufen. 22 unterschiedliche SQL-Batches syntaktisch gültig. |
| Terraform | Format und Initialisierung erfolgreich. 203 AzureRM-Feldprüfungen und vier isolierte Ausdruckstests bestanden. Provider-Prozesskommunikation lokal blockiert. |
| Reale Ausführung | Kein Azure-Plan, kein Deployment und kein echter Windows-, SQL- oder HPC-Joblauf. Es entstanden keine Azure-Ressourcen. |

## Wo die Dokumentation endet

Microsoft nennt [Windows Server 2025 für Head und Compute](https://www.microsoft.com/en-us/download/details.aspx?id=108895), beschreibt [Azure SQL Database](https://learn.microsoft.com/en-us/powershell/high-performance-computing/step-1-prepare-the-remote-database-servers?view=hpc19-ps) und zeigt einen [Azure-Aufbau ohne Domäne](https://github.com/Azure/hpcpack-template/blob/dea762e0b8150a2fcf9788a8226a48e74f9cd366/Bicep/new-1hn-wincn-no-ad.bicep). Die Kombination aus allen drei Bausteinen mit Silent Setup, einer systemseitigen Identität, eigener Schlüsselrotation und Rückfall ist durch diese Beispiele allein nicht belegt.

**Entscheidungshorizont.** Microsoft nennt den [27. August 2027 als Supportende](https://learn.microsoft.com/en-us/powershell/high-performance-computing/hpc-pack-2019-retirement-migration-guide?view=hpc19-ps) und schränkt die Unterstützung in der Übergangszeit ein. Für einen neuen Dauerbetrieb ist parallel eine Migrationsentscheidung erforderlich.

## 01 · Architektur und Kosten

Drei private Windows-VMs bilden den kleinsten hier untersuchten Aufbau. Die Datenbank läuft als **Azure SQL Database** auf einem dedizierten logischen Server. Dadurch entfallen ein vierter Windows-Gast und eine eigene SQL-Instanzverwaltung. Wer explizit Instanzfunktionen von Azure SQL Managed Instance oder eigene SQL-Serverzertifikate prüfen muss, braucht einen separaten Versuch.

| Bestandteil | Auslegung und Zweck |
|---|---|
| HN01 · 10.77.0.10 | Scheduler und Verwaltung. Einzige VM mit systemseitig zugewiesener Managed Identity. Für die Zuteilung von Nutzerjobs offline. |
| CN01 und CN02 | 10.77.0.11 und 10.77.0.12. Zwei getrennt adressierbare Ziele zur Prüfung von Registrierung und Jobverteilung. |
| SQL · 10.77.1.10 | Privater Endpunkt mit eigener DNS-Zone. TCP 1433 nur vom Head. Regulärer Server-FQDN für TLS, Verbindungspolitik Proxy. |
| Bedienrechner | Terraform und PowerShell 7.4 oder neuer. Azure-Hauptkonto, State und lokales Journal müssen zum selben Versuch gehören. |
| Netzwerk | Eigenes VNet, getrennte Subnetze, zwei NSGs, keine öffentliche VM-IP. Eine öffentliche NAT-IP ermöglicht ausgehende Verbindungen. |

### Warum dieser Versuch ohne AD läuft

Die [Bereitstellungsanleitung](https://learn.microsoft.com/en-us/powershell/high-performance-computing/step-1-prepare-for-your-deployment?view=hpc19-ps) ordnet den Betrieb ohne Domänenbeitritt Azure zu. Die [Microsoft-Beispiele](https://github.com/Azure/hpcpack-template/blob/dea762e0b8150a2fcf9788a8226a48e74f9cd366/Bicep/README.md) behandeln ihn als Testfall. Das Beispiel mit einem Head verwendet lokales SQL Express. Die [Vorlage mit Azure SQL](https://github.com/Azure/hpcpack-template/blob/dea762e0b8150a2fcf9788a8226a48e74f9cd366/Bicep/new-2hn-wincn-existing-ad-azuresql.bicep) setzt zwei Heads und eine Domäne voraus. Die Abweichung ist die zentrale technische Frage dieses Labors.

### Leistungsbedarf und laufende Kosten

Standard sind drei `Standard_D4s_v5` in `westeurope`. Mindestens zwölf freie vCPUs der Familie und der Region einplanen. Den englischen Gen2-Image-Stand für wiederholbare Läufe nach der Verfügbarkeitsprüfung festsetzen. `latest` ist für die Erkundung voreingestellt. Secure Boot und vTPM sind aktiviert.

Sieben SQL-Datenbanken, NAT-Gateway, IP, Private Endpoint, DNS, VM-Datenträger und Datenverkehr einzeln im [Preiskalkulator](https://azure.microsoft.com/pricing/calculator/) prüfen. Die drei Gäste laden zusammen rund 3,91 GB Installationsarchive. Eine ausgeschaltete VM beendet die übrigen Kosten nicht. Ein automatischer Abbau ist nicht eingerichtet.

**Nachlesen im Repository** · `infra/README.md`, `infra/compute.tf`, `infra/security.tf`, `research/nondomain.md`.

## 02 · Was der Installer tatsächlich unterstützt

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

Der Wert bindet den Test an den untersuchten Download. Der Herausgeber wurde separat geprüft. `osslsigncode 2.9` bestätigte zwei EXE-, drei MSI- und zwei Skriptsignaturen mit Zeitstempeln und bereitgestellten Sperrlisten. Beim Zeitstempel von `CreateHpcCertificate.ps1` trat eine Ablaufwarnung auf. Die Abschlussprüfung war erfolgreich. Der Gast verlangt vor dem Start zusätzlich gültige Windows-Authenticode-Ergebnisse für die beiden EXE- und drei MSI-Dateien. Bei einer Abweichung stoppt das Setup.

### Schutz vor einer zweiten Installation

Head und Computes starten mit `-Unattend -Quiet` und dem v1-Fingerabdruck. Der Head erhält `-HeadNode` und sieben Verbindungsargumente. Computes bekommen `-ComputeNode:"HN01"`. Vor dem Start entsteht ein geschützter Beleg mit Code −1. Nur 0 oder 3010 gelten als Erfolg. Bei 3010 muss eine neue Windows-Startzeit folgen. Ungeklärte Versuche, abweichende Fingerabdrücke oder vorhandene Installationen sperren eine automatische Neuinstallation.

**Nachlesen** · `src/guest/Setup.ps1` und `research/medium.md` mit Einzelhashes, Signaturketten und Reproduktionsbefehlen.

## 03 · Sieben Datenbanken und eine Head-Identität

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

## 04 · Eigene Zertifikate und Rückfall

Die [Microsoft-Änderungshinweise](https://github.com/Azure/hpcpack/blob/25374c26eadcbc6a206c5db89bee4aa3271a596b/CHANGELOG.md#L15-L33) empfehlen ein gemeinsames Kommunikationszertifikat. Das Labor erzeugt für jede Generation ein selbstsigniertes Endzertifikat mit eigenem RSA-Schlüssel. Der erste Fingerabdruck wird schon beim Setup benötigt. Die eigentliche Rotationsprobe beginnt erst nach erfolgreichen v1-Jobs.

| Merkmal | Umsetzung und Grenze |
|---|---|
| Profil | RSA 2048, SHA-256, 90 Tage, DNS-SANs HN01, CN01, CN02. Server- und Client-EKU. Keine CA-Berechtigung. |
| Key Usage | DigitalSignature und KeyEncipherment entsprechen dem mitgelieferten Skript. Der [Learn-Text](https://learn.microsoft.com/en-us/powershell/high-performance-computing/manage-hpc-pack-certificates?view=hpc19-ps) nennt zusätzliche Verwendungen. Das Labor macht den gemeinsamen Schlüssel nicht zum CA-Schlüssel. |
| Ablage | Verschlüsseltes PFX je Generation auf dem Bedienrechner. Auf jeder VM liegt der nicht exportierbare Maschinen-Schlüssel in My, das öffentliche Zertifikat als Vertrauensanker in Root. ACL nur SYSTEM und Administratoren. |
| Prüfung | Fingerabdruck, Profil, ACL, Clusterwert und lokale Zuordnung. Beide Registry-Ansichten müssen `CertificateValidationType = 2` als DWORD enthalten. Abweichende Umgebungsvariable im prüfbaren Kontext führt zum Abbruch. |

### Ablauf mit geplanter Unterbrechung

1. **Verteilen.** v2 mit neuem Schlüsselpaar erzeugen. Auf allen Knoten importieren und prüfen. v1 bleibt erhalten.
2. **Stilllegen.** Beide Computes aus dem Scheduling nehmen. Bei laufenden Jobs auf Offline warten. Kein erzwungener Abbruch fremder Aufträge.
3. **Umschalten.** Erst CN01, dann CN02, dann HN01. Die Administration läuft unabhängig über Azure. Auf HN01 den Clusterwert vor der lokalen Bindung ändern. Jeden Neustart durch geänderte Windows-Startzeit belegen.
4. **Prüfen.** Dienste, SQL, Schlüssel und Bindungen kontrollieren. Beide Computes müssen wieder online und gesund sein. Je ein Job auf jedem Ziel muss bestehen.
5. **Entscheiden.** Solange v1 gültig und vertrauenswürdig ist, kann `Rollback` zurückschalten. v2 bleibt dann installiert. `Retire` prüft v2 nochmals, löscht v1 auf den Gästen, wiederholt die Jobs und entfernt zuletzt die lokale v1-PFX.

Der Schlüssel wird auf drei Rechner verteilt. Eine kompromittierte VM gefährdet deshalb die Identität des gesamten Verbunds. Das Labor bildet genau zwei Generationen ab. Eigene CA, Sperrlistenbetrieb, getrennte Knotenidentitäten und unterbrechungsfreie Rotation sind nicht abgedeckt.

**Nachlesen** · `research/certificates.md`, `research/validation.md` und das [Azure-Originalskript](https://github.com/Azure/hpcpack-template/blob/dea762e0b8150a2fcf9788a8226a48e74f9cd366/Scripts/Update-HpcNodeCertificate.ps1#L317-L326).

## 05 · Grenzen der Härtung

Die Steuerung benötigt keine erreichbaren RDP- oder WinRM-Ports. Der Azure-VM-Agent ist hingegen eine privilegierte Verwaltungsverbindung. Wer Run Commands ausführen oder den Controller verändern kann, ist sicherheitlich als VM-Administrator zu behandeln.

| Risiko | Schutz im Labor | Was zusätzlich zu prüfen ist |
|---|---|---|
| Lokale Geheimnisse | Privater Arbeitsordner, PFX-Verschlüsselung, ignorierte State- und Plan-Dateien, Sperrdatei | Terraform speichert die Kennwörter im State. Zugriff, Sicherungen und Löschung organisatorisch absichern. |
| Übermittlung | ARM über HTTPS, geschützte Parameter, CMS-Verschlüsselung der fachlichen Geheimnisse mit eigenem VM-Zertifikat | Erster Empfang des Transportzertifikats vertraut ARM und Gast. Das RunAs-Kennwort läuft separat über das dafür vorgesehene ARM-Feld. |
| Netzwerk | Feste private Adressen, getrenntes SQL-Subnetz, kein öffentlicher SQL-Zugang, RDP und WinRM blockiert | Breite Regeln zwischen den drei VMs. Ausgehend TCP 80/443 ins Internet. Effektive Regeln und Egress im echten Netz bewerten. |
| Head-Identität | Ausschließlich HN01 hat eine Managed Identity. Head ohne Nutzerjobs. Kein SQL-Login mit Kennwort | Jeder lokale Head-Prozess kann grundsätzlich [IMDS](https://learn.microsoft.com/en-us/entra/identity/managed-identities-azure-resources/how-to-use-vm-token) nutzen. DDL und ALTER bleiben im Versuch bestehen. Minimalrechte für Dauerbetrieb separat ermitteln. |
| Windows-Dienste | Firewallprofile und ausgeschlossene Adapter kontrollieren. TCP-Listener 9093 ablehnen. Job-Credential-Cache deaktivieren | Firewallregeln einzeln bewerten. Rechte des tatsächlichen Dienstkontos, hinterlegte Installationsidentität und weitere aktivierte Komponenten kontrollieren. |
| TLS und Namen | Keine bekannte Abschaltung der CA- oder Namensprüfung zulassen. SQL mit Verschlüsselung und Serverprüfung | Unzulässigen Namen und fehlende Vertrauenskette mit gesondertem Testclient prüfen. Ein sauberer Registry-Wert beweist die Durchsetzung nicht. |

### Ein relevanter Befund aus den MSI-Tabellen

Die Eigenschaft `CERTSECOPTION` enthält in zwei Paketen den Vorgabewert `#1`. Im Chainer entspricht 1 dem Überspringen der Namensprüfung, 2 dem Prüfen von CA und Namen. Welche Komponenten tatsächlich installiert werden, hängt von der Rolle ab. Die Skripte setzen daher nach bestätigtem Setup explizit 2 in beiden Ansichten. Der spätere Gesundheitstest liest die Werte nur.

**Betriebsgrenze.** Die v1-Prüfung belegt den konfigurierten Zustand nach Setup. Frühere Verbindungen während der Installation sowie fremde Benutzerprofile sind damit nicht vollständig erfasst. Das ist ein weiterer Grund für das isolierte Netz.

**Nachlesen** · [Managed Run Command](https://learn.microsoft.com/en-us/azure/virtual-machines/windows/run-command-managed), [Terraform-State](https://developer.hashicorp.com/terraform/language/manage-sensitive-data) und [Änderungen in 8364](https://github.com/Azure/hpcpack/blob/25374c26eadcbc6a206c5db89bee4aa3271a596b/CHANGELOG.md#L5-L10).

## 06 · Was einen erfolgreichen Job belegt

Die erste Abnahme benötigt zwei voneinander unabhängige Ergebnisse. Ein einzelner erfolgreich geplanter Job könnte ausschließlich auf CN01 laufen und einen fehlerhaften CN02 verdecken. Deshalb fordert der Controller für jeden Knoten einen eigenen Job mit einer einzigen Task an.

### Voraussetzungen für die Freigabe

- HN01 ist der einzige Head. Für Scheduling ist er offline und hat keine zusätzliche Worker- oder Brokerrolle. Die Verwaltungsdienste müssen laufen.
- CN01 und CN02 tragen die erwarteten privaten Adressen. Beide wurden vom Cluster mit der englischen Nicht-Domänenvorlage registriert und sind online mit Gesundheitszustand OK. Unerwartete Knoten führen zum Abbruch.
- Das lokale Konto `HN01\hpcjob` ist Standardbenutzer und als HPC User eingetragen. Das Installationskonto ist davon getrennt. Es gibt keinen automatischen Ersatz durch einen Adminjob.

### Sollwerte der beiden Aufträge

| Merkmal | Auftrag für CN01 | Auftrag für CN02 |
|---|---|---|
| RequestedNodes und RequiredNodes | CN01 | CN02 |
| Kommando | `hostname.exe` | `hostname.exe` |
| Job-ID | positiv | positiv und verschieden |
| Job und Task | beide Finished | beide Finished |
| AllocatedNodes und Ausgabe | beide CN01 | beide CN02 |
| Exitcode | 0 | 0 |

Dies sind **erwartete Ergebnisse**. Es liegen noch keine realen Azure-Job-IDs vor. Der Gast prüft zusätzlich den vom Scheduler gemeldeten RunAsUser. Erst danach schreibt der Controller die Ergebnisdaten nach `.lab/<lab_id>/evidence.jsonl`. Zeitüberschreitungen betreffen ausschließlich den eigenen Testjob.

### Was bei der Auswertung zu trennen ist

Die Administration auf HN01 reicht den Job mit dem lokalen Jobkonto als Anmeldeinformation ein. Ob die lokale HPC-Mitgliedschaft und das Mapping auf Compute-Benutzer in dieser Konfiguration funktionieren, ist ein zentraler Versuchspunkt. Der Erfolg allein beweist weder das tatsächliche Windows-Zugriffstoken noch eine selbständige Einreichung durch einen nicht privilegierten Nutzer. Dafür sind zusätzliche Konten- und Prozesstests nötig.

Ein vollständiger Erstlauf `All` löst vier Jobpaare aus. Sie liegen nach Installation, nach Umschaltung, vor der Bereinigung und nach der Bereinigung. Ein weiterer `Test` erzeugt zwei neue Jobs. MPI, SOA, Datenfreigaben, parallele Last, RDMA und Skalierung gehören in Folgeversuche.

**Nachlesen** · [New-HpcJob](https://learn.microsoft.com/en-us/powershell/module/hpcpack2019/new-hpcjob?view=hpc19-ps), [Add-HpcTask](https://learn.microsoft.com/en-us/powershell/module/hpcpack2019/add-hpctask?view=hpc19-ps), [Submit-HpcJob](https://learn.microsoft.com/en-us/powershell/module/hpcpack2019/submit-hpcjob?view=hpc19-ps), `src/guest/Cluster.ps1`.

## 07 · Lokale Prüfungen und offene Nachweise

Die Prüfung lief unter Linux mit PowerShell 7.6.9 und Terraform 1.11.4. Sie umfasste den tatsächlichen Download, erzeugte Testschlüssel, gespeicherte Konfigurationen und simulierte Gegenstellen. Die Microsoft-Binärdateien wurden unter Linux nicht installiert oder als HPC-Dienst ausgeführt.

| Prüfung | Ergebnis | Reichweite |
|---|---|---|
| PowerShell-Parser | Bestanden | 18 PS1-Dateien und zusammengesetzte Gastskripte geprüft. Windows PowerShell 5.1 bleibt CI- und Gastprüfung. |
| ARM und Controller | Bestanden | HTTP-Doubles für Verzögerung, Drosselung, fehlende Antwort, Fehlerausgabe, Geheimnisschutz, falsche Subscription und geänderte Head-Identität. |
| Zertifikate und Registry | Bestanden | Zwei reale verschlüsselte PFX, Schlüsselbesitz, CMS-Rundlauf, Manipulation, falscher Pin, Ablaufsteuerung und beide simulierten Registry-Ansichten. |
| Datenbank | Bestanden | Sieben Zuordnungen, Benutzer und Rechte, Leerheitskontrolle und Rücklesen simuliert. ScriptDom 180.154.0 akzeptiert 22 unterschiedliche SQL-Batches im Azure-Modus. |
| Scheduler und Ablauf | Bestanden | Simulierte Knoten, Abbruch, 3010, fehlender Bootwechsel, Rückfall, Teil-Resume, falsche Jobausgabe und verhinderte vorzeitige Löschung. |
| Vollmedium | Bestanden | ZIP und sieben Komponentenhashes, Argumente und Provider-Zuordnung geprüft. Windows-Authenticode steht aus. |
| Terraform lokal | Teilprüfung | Format, Init mit lokalem Spiegel und Lockdatei, AzureRM 4.50.0 und Random 3.7.2 statisch geprüft. Vier isolierte Terraform-Tests bestanden. |
| Vollständiges Terraform | Blockiert | `validate` und `test` scheiterten am lokalen Unix-Socket der Provider. Im Mock-Lauf scheiterte der erste Start, drei weitere Läufe wurden übersprungen. |
| CI und Cloud | Offen | Workflow mit actionlint kontrolliert. Kein gehosteter CI-Lauf, kein Azure-Plan, keine Kosten- oder Laufzeitmessung. |

### Einordnung der Werkzeuge

Der reduzierte Terraform-Test ersetzt Ressourcenattribute durch feste Daten und prüft echte Variablen und Ausdrücke. Er kann keinen Fehler in Azure-Ressourcen oder Provider-Logik ausschließen. Die vollständige Suite liegt in `infra/tests/lab.tftest.hcl`. Die GitHub-Actions-Datei erteilt keine Azure-Anmeldung.

PSScriptAnalyzer meldet unter anderem Positionsargumente, Funktionsbenennungen und die Verarbeitung von Kennwörtern als Zeichenketten. Letztere sind an PFX-, CLI- und Gastgrenzen relevant. Keine pauschale Unterdrückung der Warnungen und keine Behauptung eines warnungsfreien Laufs.

**Reproduktion** · `tests/Run.ps1`, `tests/terraform_projection.py` und `research/pruefstand.md`.

## 08 · Erster Durchlauf und Wiederanlauf

Die vollständigen Befehle mit Kosten-, Rechte- und Lizenzhinweisen stehen in `README.md`. Vor dem ersten Apply die Registrierung von Microsoft.Compute, Microsoft.Network und Microsoft.Sql, die verfügbaren Images, das Budget und die Quoten prüfen. Für Terraform und PowerShell dasselbe Entra-Konto nutzen. Bei jedem Fehler anhalten.

### Erst lokal, dann mit Azure

```powershell
./tests/Run.ps1
terraform -chdir=infra fmt -check -recursive
terraform -chdir=infra init -input=false -lockfile=readonly
terraform -chdir=infra validate
terraform -chdir=infra test -filter=tests/lab.tftest.hcl
```

Nach erfolgreichem Login mit expliziter Testsubscription, geprüftem Terraform-Plan und dessen kostenpflichtigem Apply nur die öffentliche Ausgabe `lab` lesen. Die folgenden Einzelaktionen lassen zwischen den Schritten Zeit zur Sichtprüfung. Die HPC-Lizenzbedingungen sind vor `Install` zu prüfen.

```powershell
$lab = terraform -chdir=infra output -json lab | ConvertFrom-Json
$id = $lab.lab_id
./Invoke-Lab.ps1 -LabId $id -Action Install -AcceptHpcLicense
./Invoke-Lab.ps1 -LabId $id -Action Rotate
./Invoke-Lab.ps1 -LabId $id -Action Test
```

### Entscheidung bei Abbruch

| Journalzustand | Sicherer nächster Schritt |
|---|---|
| `installing` | Gastbeleg und SQL-Zustand prüfen. Nur eindeutig wiederholbare Schritte mit `Install` fortsetzen. |
| `v1` | Baseline prüfen. Bei zwei erfolgreichen Jobs und gesunden Diensten `Rotate` starten. |
| `rotating` oder `rollback` | Bindungen, Windows-Startzeit und Offline-Zustand abgleichen. Begonnene Aktion fortsetzen oder bei noch verfügbarer v1 kontrolliert zurückschalten. |
| `v2` | `Test` ausführen. Optional `Rollback` und erneut `Rotate`. Erst dann `Retire` freigeben. |
| `retiring` oder `done` | Begonnene Bereinigung fortsetzen. Bei `done` sind erneute Jobtests möglich. Es gibt keinen automatischen Rückweg mehr. |

**Vorrang vor jedem Wiederanlauf hat `pending.json`.** Die Datei enthält die Referenz auf einen möglicherweise noch laufenden Run Command. Der Controller legt sie vor dem PUT an. Fehlt ein sicherer Abschluss, bleiben neue Befehle gesperrt. ARM-Zustand, Gastprozess und Setup-Beleg abgleichen. Ein fehlender Azure-Eintrag beweist nicht, dass der Installer beendet wurde.

## 09 · Entscheidung nach dem Labor

### Freigabe für die nächste Versuchsstufe

Die Kombination kann als funktional für diesen Versuch gelten, wenn eine frische Bereitstellung ohne Anmeldedialog reproduzierbar gelingt, der Scheduler beide Compute Nodes verwendet und die Jobs auch nach Entfernung des alten Schlüssels erfolgreich sind. Die Abnahme erfordert zusätzlich den tatsächlichen SQL-Dienstzugriff und die Prüfung der Vertrauensgrenzen.

| Priorität | Was einen positiven Befund verhindert | Erforderlicher Beleg |
|---|---|---|
| P0 | Ungeklärter Providerfehler, fehlende Berechtigung oder abweichende Zielressourcen | Erfolgreiche Originaltests, überprüfter Plan und übereinstimmendes Inventar |
| P0 | SQL-Anmeldedialog, unerwartete Objekte oder lokaler Fallback | Unbeaufsichtigte Installation, sieben erwartete Schema- und Verbindungsproben sowie bestätigte Dienstidentität |
| P0 | Fehlende Nicht-Domänenrolle, falsches Konto oder nicht arbeitsfähiger Compute | Korrekte Mitgliedschaft und echte Jobbelege auf beiden Zielen |
| P0 | Nicht vertrauenswürdige Zertifikate, fehlender Neustart oder unvollständiger Wechsel | Eindeutige Bindungen, strikte Validierung, geänderte Startzeiten und Jobs ohne v1 |
| P1 | Zu breite SQL-, Schlüssel- oder Netzwerkrechte für einen Dauerbetrieb | Effektive Berechtigungen, Negativtests und abgestimmter Härtungsplan vor jeder Übertragung |

### Abbau und Nachweis

Nach der letzten Prüfung nur die notwendigen, bereinigten Nachweise sichern. Im zugehörigen Arbeitsverzeichnis `terraform -chdir=infra plan -destroy` prüfen und anschließend `terraform -chdir=infra destroy` bestätigen. Den leeren Ressourcenbestand und die entfernte Ressourcengruppe separat kontrollieren. Auch nach fehlgeschlagenem Apply auf Reste prüfen. Lokale PFX, State-Sicherungen und alte Pläne bis zur sicheren Löschung schützen.

### Übertragung auf den ursprünglichen Aufbau mit acht Computes

Das Labor liefert einen Prüfweg für Setup-Argumente, Versionserkennung, Rollen, Neustarts und Schlüsselwechsel. Für ein System außerhalb von Azure müssen AD, Dienstkonten, dediziertes SQL Server TLS, Anmelderechte, FQDNs und Zertifikatsausstellung neu geplant werden. Das Ersetzen der Knotenzahl genügt nicht. Vor einem Rollout zusätzlich Last, Wiederherstellung, Ausfall des einzigen Heads, Softwarepflege und Migration bewerten.

**Ergebnis.** Die öffentliche Dokumentation und die Beispiele reichen für einen begründeten Laborversuch. Eine vollständig gehärtete, unbeaufsichtigte Installation ist für die gewählte Kombination erst nach den offenen Windows- und Azure-Prüfungen belegt.

**Arbeitsunterlagen** · `README.md`, `docs/Abnahme.md` und die technischen Einzelnachweise unter `research/`.
