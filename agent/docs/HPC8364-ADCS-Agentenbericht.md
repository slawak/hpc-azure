# Agentenzugriff auf das HPC-Labor

**Integrierte Fassung · Rechte und technische Prüfung · 19. Dezember 2026**

HPC Pack 2019 · 6.3.8364.0 · Windows Server 2025 · Azure SQL Database\
Eigene Domäne `hpc.test` · DC01 · HN01 · CN01 und CN02 · optionale AD CS

> **Empfehlung.** Zum Entwickeln des Clusterbetriebs dem Agenten sechs Azure-Aktionen an vier konkreten VMs zuweisen. Muss er die Infrastruktur oder Domäne selbst aufbauen, erhält er eine eigene, entbehrliche Umgebung. In beiden Fällen muss der Betreiber den vollständigen Verlust des Testforests akzeptieren können.

## Welche Entscheidung zuerst ansteht

Der Vorschlag, eine eigene Ressourcengruppe und einen Dienstprinzipal einzusetzen, ist ein guter Ausgangspunkt. Für den wirklichen Schadensumfang ist entscheidend, welche Rechte hinter den Azure-Operationen liegen. Ein VM-Befehl unter SYSTEM kann auf dem Domänencontroller den Forest verändern. Auf dem Head kann ein lokaler Prozess dessen Datenbankidentität verwenden.

| Ziel | Passendes Vorgehen |
|---|---|
| Bestehendes Labor testen | `Operate` mit vier VM-Zuweisungen und einer reduzierten privaten Übergabe. Der Administrator behält Terraform-State und die direkte SQL-Administration. |
| Terraform, Domänenaufbau oder Installation entwickeln | `Infra` mit einer neuen, konkreten Ressourcengruppe, geprüften Berechtigungen und einer Azure Policy. Keine Verbindung zu produktiven Systemen zulassen. |
| Nur einzelne Jobs zulassen | Keines der Profile. Ein davon unabhängiger Jobdienst mit fester Eingabeprüfung und einem gewöhnlichen HPC-Benutzer wäre erforderlich. |
| Unternehmensdomäne oder produktive PKI verwalten | Beide Profile ausschließen. Diese Skripte wurden für ein wegwerfbares Testlabor entworfen. |

## Stand der Umsetzung

Der Agentenbetrieb ist in das ursprüngliche Git-Repository integriert. Die 26 benötigten Quelldateien stimmen mit dem Originalarchiv überein. Die Konvertierung des Archivs und die Konvertierung aus dem neuen Repository erzeugten 27 bytegleiche Dateien. Der integrierte Weg benötigt kein weiteres ZIP.

**Lieferumfang** · Das Archiv enthält die Laborzweige `main` und `workgroup` sowie die Historie der Erweiterung. Im Stamm mit `README.md` starten. Für Agentenarbeit zu `agent/README.md` wechseln. Die Azure- und Windows-Abnahme ist offen.

**Grundlagen** · [Microsoft zu minimalen Rechten](https://learn.microsoft.com/azure/role-based-access-control/best-practices) und [Verwaltung von VM-Befehlen](https://learn.microsoft.com/azure/virtual-machines/windows/run-command-managed).

## 01 · Identitäten und Vertrauensgrenzen

Eine benutzerseitig zugewiesene verwaltete Identität in Azure besitzt einen eigenen Dienstprinzipal in Microsoft Entra ID. Der Bootstrap legt diese Identität in einer gesonderten Kontrollgruppe an. Eine föderierte Anmeldeinformation erlaubt einem freigegebenen GitHub-Job, ein kurzlebiges Token zu beziehen. Es gibt kein dauerhaftes Agentenkennwort in Terraform oder Git.

| Identität | Ort und Befugnisse |
|---|---|
| Bootstrap-Administrator | Vertrauenswürdige separate Sitzung. Erstellt Gruppen, Identität, Rolle und bei Infra die Richtlinie. Kontrolliert die Freigabe und entfernt die Rechte. Seine Sitzung bleibt für den Agenten unzugänglich. |
| Agent | `id-agent-<labId>` in `rg-hpcctl-<Kennung>`. Die Client-ID wird zur Anmeldung verwendet, die Objekt-ID für Azure-RBAC. Der Agent besitzt keine Rechte zum Ändern der eigenen Identität oder der Kontrollgruppe. |
| Head Node | HN01 verwendet weiterhin eine eigene systemseitig zugewiesene Identität für Azure SQL. Das ursprüngliche Labor benötigt für den anwendungsbezogenen Datenbank-SID die passende Client-ID. |
| Windows-Gäste | Der Azure-VM-Agent führt privilegierte Provisionierungsschritte unter SYSTEM aus. Das erhöhte Konto `HPCLAB\hpcsetup` dient auf den drei Mitgliedern der Installation und Verwaltung. |
| Fachlicher Test | `HPCLAB\hpcjob` ist das reguläre Prozesskonto. Die auf beiden Computes erwartete Jobidentität bleibt unabhängig vom Azure-Dienstprinzipal. |

### Muss der Dienstprinzipal Mitglied der Domäne werden?

Nein. Die Azure-Identität authentifiziert den Zugriff auf die Verwaltungs-API. Der bestehende Controller erstellt den separaten Forest, richtet die Windows-Konten ein und führt die drei Beitritte aus. Der Agent benötigt im Testforest keine zusätzliche Identität, keine Mitgliedschaft in Domain Admins und keine Synchronisierung mit Entra ID.

Die praktische Kontrolle bleibt erheblich. Wer das Skript für DC01 bestimmen kann, kann dort auch den Inhalt von AD DS und einer auf demselben Server laufenden Stamm-CA beeinflussen. Die eingeschränkten Konten des normalen Installationsablaufs begrenzen dieses Azure-Recht nicht.

**Grundlagen** · [Verwaltete Identitäten](https://learn.microsoft.com/entra/identity/managed-identities-azure-resources/overview), [Föderation mit einer UAMI](https://learn.microsoft.com/entra/workload-id/workload-identity-federation-create-trust-user-assigned-managed-identity) und [Dienstprinzipale in Azure SQL](https://learn.microsoft.com/azure/azure-sql/database/authentication-aad-service-principal?view=azuresql).

## 02 · Welche Rechte erteilt werden

Beide Rollen sind eigene Positivlisten ohne Wildcards oder explizite DataActions. Die Rollen dürfen ausschließlich innerhalb der gewählten Laborgruppe zugewiesen werden. Der tatsächliche Zuweisungsbereich ist im Betriebsprofil enger. Eine auf Subscription-Ebene gespeicherte Rollendefinition ist für sich noch keine Berechtigung an der Subscription.

### Operate für ein vorhandenes Labor

| Aktion unter Microsoft.Compute | Warum der Controller sie braucht |
|---|---|
| `virtualMachines/read` | Plattform-ID, Computername und Zustand vergleichen. |
| `virtualMachines/instanceView/read` | Nach jedem Neustart den VM-Agent und den Betriebszustand prüfen. |
| `virtualMachines/restart/action` | Die kontrollierten Neustarts für den Zertifikatswechsel anstoßen. |
| `virtualMachines/runCommands/write` | Skripte als verwaltete Befehle im Gast ausführen. Dies ist das entscheidende Administratorrecht. |
| `virtualMachines/runCommands/read` | Ausgang und Ergebnis eines konkreten Befehls abfragen. |
| `virtualMachines/runCommands/delete` | Abgeschlossene Befehlsressourcen bereinigen. |

Die Rolle wird einzeln an DC01, HN01, CN01 und CN02 zugewiesen. Der Agent prüft alle vier Instanzansichten und VM-IDs. RBAC bindet an den Ressourcenpfad. Ein Ersatz unter demselben Namen wird erst bei der nächsten Prüfung erkannt.

### Infra für den Neuaufbau

| Bereich | Anzahl | Erlaubter Umfang innerhalb der Laborgruppe |
|---|---:|---|
| Ressourcengruppe | 2 | Gruppe und Bestand lesen. Keine Gruppenänderung oder Gruppenlöschung. |
| Compute | 11 | VMs und Disks verwalten, Instanzstatus abfragen sowie die benötigten Betriebsaktionen. |
| Netzwerk | 38 | VNet, Subnetze, NSGs, NICs, NAT, feste Egress-IP, Private Link und DNS verwalten. |
| SQL | 20 | Logischen Laborserver, Datenbanken und benötigte Betriebsparameter verwalten. |
| Gesamt | 71 | 67 Infrastrukturaktionen und sechs Betriebsaktionen. VM und Instanzansicht sind in beiden Listen enthalten. |

Keine Rollenvergabe, Identitätsverwaltung oder Peering-Rechte. Andere Zuweisungen wirken additiv. Übergreifende Rechte und Gruppen muss der Administrator separat abgleichen.

**Grundlagen** · [Berechtigungskatalog für Compute](https://learn.microsoft.com/azure/role-based-access-control/permissions/compute) und [Zuweisungen per REST](https://learn.microsoft.com/azure/role-based-access-control/role-assignments-rest).

## 03 · Wo der Schaden begrenzt ist

Die Ressourcengruppe begrenzt viele Verwaltungsoperationen. Sie begrenzt weder das Netzwerk eines kompromittierten Gasts noch den Inhalt seiner Prozesse. Die wichtigste Maßnahme ist daher eine vollständig separate Laborumgebung ohne produktive Daten, Verbindungen und wiederverwendbare Anmeldeinformationen.

| Grenze | Technische Kontrolle | Was weiterhin möglich ist |
|---|---|---|
| Identität | Neue verwaltete Identität außerhalb der Laborgruppe. Exaktes OIDC-Subjekt, keine langlebigen Secrets. | Ein anderer berechtigter Job im selben Environment kann ebenfalls Tokens anfordern. |
| VM und AD | Vier feste Namen, bei Operate vier einzelne Scopes. Keine Betreuung fremder Domänen. | Eigener privilegierter Code, Neustarts, neue Konten, Zugriff auf das Labor und mögliche Persistenz. |
| Netz | Infra-Policy gegen Peering, öffentliche NICs und abweichende Private-Link-Ziele. | NSGs sind im Infra-Profil änderbar. Über zugelassenen ausgehenden Verkehr können Daten abfließen. |
| SQL | Privater Endpoint, zugelassener Servername und festgelegte Entra-Administrator-ID. | Infra kann Daten und SQL-Sicherheitsparameter ändern. Auch Operate kann die Befugnisse von HN01 nutzen. |
| Zertifikate | Gemeinsames HPC-Zertifikat, isolierte Test-CA und eigener Forest. | Wer DC01 kontrolliert, kann neue Zertifikate ausstellen. Eine Sperrung macht fremde Kopien nicht ungeschehen. |
| Kosten | Ausgewählte VM-Größen, vier Namen, Datenträgergrenzen und feste SQL-Stufen. | Verbrauch, erneute Erstellung, zusätzliche Disks und Netzverkehr bleiben möglich. Ein Budget warnt nur. |

### Zusätzliche Azure Policy beim Aufbau

Die Richtlinie prüft unter anderem die Region, zulässige VM-Namen und Größen, den Windows-Server-2025-Imagepfad und die SQL-Parameter. Der Administrator versucht vor der Freigabe eine leere NSG mit reserviertem Namen anzulegen. Erst ein ausdrückliches Verbot durch die erwartete Zuweisung gibt den Weg zur Rollenzuweisung frei.

Eine einzelne Sperrprobe testet die Wirksamkeit dieser Regel. Sie beweist nicht, dass alle Aliasverwendungen in jedem API-Aufruf greifen. Besonders die internen Folgeoperationen von SQL und der VM-Datenträger müssen im Zielabonnement geprüft werden.

**Grundlagen** · [Azure Policy mit Deny](https://learn.microsoft.com/azure/governance/policy/concepts/effect-deny), [Ablehnung einer Anforderung](https://learn.microsoft.com/azure/azure-resource-manager/troubleshooting/error-policy-requestdisallowedbypolicy) und [Budgets](https://learn.microsoft.com/azure/cost-management-billing/costs/tutorial-acm-create-budgets).

## 04 · Minimaler Start und sicherer Entzug

Als konkrete Laufzeit ist ein GitHub-Actions-Job auf einem isolierten Linux-Runner vorgesehen. Wer lokal mit dem Agenten entwickelt, kann das geprüfte Repository als Arbeitskopie nutzen und den Zugriff erst im freigegebenen Job einschalten. Ein persönliches Azure-Login wird dem Agenten zu keinem Zeitpunkt übergeben.

### Einmalige Vorbereitung

1. **Isolation nachweisen.** Verantwortlichen für Freigabe und Entzug benennen. Region, Quoten und Budget prüfen. Den erforderlichen Providern die Registrierung durch einen Administrator ermöglichen.
2. **Laufzeit festlegen.** Privates Repository, geschütztes `main`, Environment `hpc-lab`, unabhängige Freigabe und keine Selbstfreigabe. Das genaue OIDC-Subjekt mit dem Beispielworkflow ablesen und bestätigen.
3. **Offline planen.** `New-AgentAccess.ps1` erhält für das vorhandene Labor `-ExistingLabId` oder für den Neuaufbau `-NewPrefix` und `-VmSizes`. Aktionsliste, Subscription, Gruppe und Subjekt prüfen.
4. **Vorbereiten.** `Prepare` legt die Administrationsobjekte zunächst ohne Tokenvertrauen an. Das öffentliche Manifest separat bereitstellen. Für Operate die vertrauliche Übergabe ausschließlich über den privaten Transportweg liefern.
5. **Freigeben.** `Open-AgentWindow.ps1` startet die zeitlich begleitete Freigabe. Das Skript kontrolliert das Ziel, erstellt die Zuweisungen und öffnet die OIDC-Vertrauensstellung zuletzt. Den Agenten erst nach positivem und negativem Lesetest arbeiten lassen.

### Notfall und reguläres Ende

```powershell
$dir = Join-Path $HOME 'hpc-admin-01'
$state = Get-Content -Raw "$dir/control.json" | ConvertFrom-Json
$argsAdmin = @{ Directory=$dir; ConfirmLab=$state.labId }
./access/Invoke-AgentAccess.ps1 @argsAdmin -Action Revoke
./access/Invoke-AgentAccess.ps1 @argsAdmin -Action Audit
```

Der Entzug entfernt die Föderation, die bekannten Rollenzuweisungen und die dedizierte Agentenidentität. Angefangene Befehle, bereits ausgestellte Tokens, SQL-Zuordnungen und Windows-Konten können weiterwirken. Bei einem Sicherheitsvorfall die Umgebung zusätzlich von außen isolieren und kontrolliert verwerfen.

> **Der Timer lebt auf dem Admin-Rechner.** Ein harter Prozessabbruch, eine verlorene Anmeldung oder ein Netzfehler können den Entzug verhindern. Der Zeitpunkt ist keine durch Azure erzwungene Ablaufzeit. Eine zweite, vom Runner unabhängige Eingriffsmöglichkeit bleibt erforderlich.

**Grundlagen** · [GitHub-Subjekte](https://docs.github.com/en/actions/reference/security/oidc#immutable-subject-claims) und [Azure-Rollenänderungen](https://learn.microsoft.com/azure/role-based-access-control/troubleshooting).

## 05 · Prüfung am Originalrepository

Die erste Integration übernahm 38 Dateien aus dem bisherigen Agentenprojekt. Die Nachprüfung am echten Labor ergab drei Änderungen für die aktuelle Fassung.

| Befund | Korrektur und Nachweis |
|---|---|
| Fehlendes Leserecht | `Restart-LabVM` in `src/Azure.ps1` fragt nach dem Neustart `/instanceView` ab. Die Betriebsrolle hat nun sechs Aktionen. Eine simulierte Verweigerung dieser Abfrage stoppt die Vorprüfung. |
| Falscher NAT-Name | Nur die öffentliche IP hat den Zusatz `-egress`. Das Gateway heißt `nat-<labId>`. Ein Test vergleicht Richtlinie und Terraform. Die NSG-Namen, das Windows-Image und die sieben Datenbankgrößen sind ebenfalls gebunden. |
| Abweichende VM-Größe | Die Arbeitskopie setzt `vm_size` aus der administrativen Freigabe. `Standard_D4s_v5` wird nur bei Zulassung gewählt. Für eine andere freigegebene Größe steht `-VmSize` bereit. Die generierte Terraform-Vorbedingung prüft die Auswahl. |

### Nachvollziehbare Git-Historie

Die bisherige Laborrevision `6e97e41` und der frühere Agentenstand `0f2af68` sind Vorfahren von `main`. Der ursprüngliche Zweig `workgroup` bleibt auf `1b8a8c3`. Die Laborquellen in `infra/` und `src/`, der Laborcontroller und die Basistests sind unverändert. Die Agentenfassung erzeugt ihre Anpassungen ausschließlich in einem neuen privaten Arbeitsverzeichnis.

```powershell
# Im Stamm des ausgepackten Repositorys
git fsck --strict --full
git log --graph --all --oneline
./tests/Run.ps1
./agent/tests/Run.ps1
```

Die Tests lesen nur ausgewählte Projektdateien. Im Betriebsverzeichnis liegen später Kennwörter, Terraform-State und Zertifikatsschlüssel. Dieses Verzeichnis bleibt auf dem isolierten Runner und wird getrennt vom Quellcode gesichert.

**Grundlagen** · [Microsoft zu VM-Rechten](https://learn.microsoft.com/azure/role-based-access-control/permissions/compute), [Terraform-Bedingungen](https://developer.hashicorp.com/terraform/language/meta-arguments/lifecycle#precondition) und [Git-Objektprüfung](https://git-scm.com/docs/git-fsck).

## 06 · Testergebnisse und offene Abnahme

Geprüft mit PowerShell 7.4.19 und Terraform 1.11.4 unter Linux. Die tatsächlichen Skripte und lokalen Zertifikatsoperationen wurden ausgeführt. Antworten von Azure, GitHub und Windows-Gästen sowie der Scheduler waren simuliert. Keine Ressourcen oder Berechtigungen wurden im Zielmandanten angelegt.

| Prüfung | Lokaler Befund |
|---|---|
| Agentenbetrieb | Alle acht Testsuiten bestanden. Aufbau, Freigabe, Rücknahme und Fehlerfälle bei beiden Profilen. Abweichende Rollen, VM-IDs, Head-Zusatzrechte und geänderte Richtlinien wurden erkannt. |
| Richtlinie und RBAC | 69 lokale Fälle und die beiden Aktionslisten geprüft. 31 anbieterspezifische Aliase mit öffentlichen Metadaten abgeglichen. Zusätzliche Abfragen für die Zielsubscription sind enthalten. |
| Anmeldung | Originalcontroller mit vier Inventarabfragen, vier Befehlen, abgelehntem Graph-Zugriff und erneuertem SQL-Token. Falsche Identität und unerwartete Subscription wurden abgewiesen. |
| Zertifikatswechsel | `Test → Rotate → Rollback → Rotate → Retire → Test` mit dem Originalcontroller, temporären PFX, neun Neustartprüfungen und sieben simulierten Jobpaaren. Alte PFX entfernt. |
| Labor und SQL | Die ausführbaren lokalen Labortests bestanden. 22 SQL-Batches mit ScriptDom geparst. Lokale CRL-Prüfung mit OpenSSL und 756 negative Änderungen an Zertifikatsanträgen geprüft. |
| Terraform | Vier isolierte Basistests und zwölf Prüfungen der Agentenbedingungen bestanden. Statischer AzureRM-Abgleich für 242 bzw. 240 Felder. Beide Module ließen sich initialisieren. |

### Was noch nachzuweisen ist

**Terraform.** Die Umgebung verbietet den Providern lokale Unix-Sockets. Das vollständige `validate` und die Mock-Tests mit Providern müssen separat laufen. Die CI-Datei enthält beide Modulvarianten. In diesem Durchgang wurde kein GitHub-Workflow ausgelöst.

**Live-Abnahme.** Alle 71 Aktionen einschließlich der drei NAT-Operationen und die Policy-Aliase im Zielabonnement bestätigen. Danach Sperrprobe, OIDC, Terraform-Plan, Installation, Windows-Signatur und PFX-Import, SQL-Zugriff, echte Jobs, Rotation und Entzug prüfen. Das Microsoft-Installationsmedium wurde beim Integrationslauf nicht erneut eingelesen.

**Betriebsunterlagen** · `agent/README.md` enthält die Befehle. `agent/docs/Abnahme.md` enthält die Prüfliste. Die Einzelbelege stehen unter `agent/research/`, die Laboranalyse unter `docs/` und `research/`.
