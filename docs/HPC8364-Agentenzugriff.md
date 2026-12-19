# Agentenzugriff auf das HPC-Labor

**Entscheidung und technische Abnahme · 19. Dezember 2026**

HPC Pack 2019 · 6.3.8364.0 · Windows Server 2025 · Azure SQL Database\
Eigene Domäne `hpc.test` · DC01 · HN01 · CN01 und CN02 · optionale AD CS

> **Empfehlung.** Zum Entwickeln des Clusterbetriebs dem Agenten fünf Azure-Aktionen an vier konkreten VMs zuweisen. Muss er die Infrastruktur oder Domäne selbst aufbauen, erhält er eine eigene, entbehrliche Umgebung. In beiden Fällen muss der Betreiber den vollständigen Verlust des Testforests akzeptieren können.

## Welche Entscheidung zuerst ansteht

Der Vorschlag, eine eigene Ressourcengruppe und einen Dienstprinzipal einzusetzen, ist ein guter Ausgangspunkt. Für den wirklichen Schadensumfang ist entscheidend, welche Rechte hinter den Azure-Operationen liegen. Ein VM-Befehl unter SYSTEM kann auf dem Domänencontroller den Forest verändern. Auf dem Head kann ein lokaler Prozess dessen Datenbankidentität verwenden.

| Ziel | Passendes Vorgehen |
|---|---|
| Bestehendes Labor testen | `Operate` mit vier VM-Zuweisungen und einer reduzierten privaten Übergabe. Der Administrator behält Terraform-State und die direkte SQL-Administration. |
| Terraform, Domänenaufbau oder Installation entwickeln | `Infra` mit einer neuen, konkreten Ressourcengruppe, geprüften Berechtigungen und einer Azure Policy. Keine Verbindung zu produktiven Systemen zulassen. |
| Nur einzelne Jobs zulassen | Keines der Profile. Ein davon unabhängiger Jobdienst mit fester Eingabeprüfung und einem gewöhnlichen HPC-Benutzer wäre erforderlich. |
| Unternehmensdomäne oder produktive PKI verwalten | Beide Profile ausschließen. Diese Skripte wurden für ein wegwerfbares Testlabor entworfen. |

## Stand der Umsetzung

Die Erweiterung enthält einen Admin-Bootstrap, die passwortlose Anmeldung des Agenten, einen Betriebsadapter, die Anpassung des Terraform-Projekts, eine Berechtigungsprobe und Skripte für den Entzug. Acht lokale Testsuiten bestanden mit Testdaten. Die vollständige Azure-Umgebung wurde in diesem Lauf weder erstellt noch verändert.

**Lieferumfang** · Eigenständiges Git-ZIP mit lokaler Integration in die frühere Fassung `HPC8364-ADCS-Labor.zip`. Die Originaldatei war im neuen Arbeitsbereich nicht verfügbar. Die archivabhängigen Prüfungen sind deshalb ausdrücklich offen.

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
| `virtualMachines/restart/action` | Die kontrollierten Neustarts für den Zertifikatswechsel anstoßen. |
| `virtualMachines/runCommands/write` | Skripte als verwaltete Befehle im Gast ausführen. Dies ist das entscheidende Administratorrecht. |
| `virtualMachines/runCommands/read` | Ausgang und Ergebnis eines konkreten Befehls abfragen. |
| `virtualMachines/runCommands/delete` | Abgeschlossene Befehlsressourcen bereinigen. |

Diese Rolle wird separat auf DC01, HN01, CN01 und CN02 zugewiesen. Das Skript kontrolliert deren VM-IDs und die Identität des Head Nodes. Ein Austausch wird bei der nächsten Prüfung erkannt. Das ist eine Prüffunktion. Azure RBAC bindet an die Ressourcen-ID, in der der Name, aber nicht die unveränderliche Gast-ID steht.

### Infra für den Neuaufbau

| Bereich | Anzahl | Erlaubter Umfang innerhalb der Laborgruppe |
|---|---:|---|
| Ressourcengruppe | 2 | Gruppe und Bestand lesen. Keine Gruppenänderung oder Gruppenlöschung. |
| Compute | 11 | VMs und Disks verwalten, Instanzstatus abfragen sowie die benötigten Betriebsaktionen. |
| Netzwerk | 38 | VNet, Subnetze, NSGs, NICs, NAT, feste Egress-IP, Private Link und DNS verwalten. |
| SQL | 20 | Logischen Laborserver, Datenbanken und benötigte Betriebsparameter verwalten. |
| Gesamt | 71 | 67 Infrastrukturaktionen plus vier zusätzliche Betriebsaktionen. VM-Lesen kommt in beiden Listen vor. |

Die Azure-Rechte erlauben keine Zuweisung weiterer Rollen, keine Verwaltung der Agentenidentität und keine neue Peering-Ressource. Andere Rollen oder Gruppen wirken additiv. Direkte Zuweisungen werden im geprüften Abonnement kontrolliert. Übergreifende Rechte sind zusätzlich durch den Administrator abzugleichen.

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
3. **Offline planen.** `New-AgentAccess.ps1` erhält für den bestehenden Bestand `-ExistingLabId` oder für den Neuaufbau `-NewPrefix` und `-VmSizes`. Aktionsliste, Subscription, Gruppe und Subjekt prüfen.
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

## 05 · Prüfergebnisse und Freigabegrenzen

Die lokalen Tests liefen mit PowerShell 7.4.19, Terraform 1.11.4 und Git unter Linux. HTTP-Antworten, CLI-Anmeldung und die ursprüngliche Controller-Schnittstelle wurden simuliert. Die Prüfschritte erteilten keine Azure-Rechte.

| Prüfung | Lokaler Befund |
|---|---|
| Admin-Lebenszyklus | Vorbereitung, Freigabe, Kontrolle, Entzug und Bereinigung in beiden Profilen. Fremder Scope, zusätzliche Rechte, abweichende VM-ID, zusätzliche Head-Berechtigung und geänderte Policy blockiert. |
| Verlorene Antwort | Eine unterbrochene Antwort nach Anlage der Föderation führte im Test zum automatischen Entzug. Der lokale Timer löste auch bei einer simulierten Unterbrechung Widerruf und Nachprüfung aus. |
| Richtlinie und RBAC | 58 lokale Policy-Fälle und 67 deklarierte Infrastrukturaktionen geprüft. 31 Azure-spezifische Aliase anhand öffentlicher Metadaten abgeglichen. Der Zieltenant bleibt maßgeblich. |
| OIDC und Agent | Falsche Identität, abgelaufene Bestätigung, zusätzliche Subscription, falscher Branchkontext und Fehler bei der Anmeldung geprüft. Erneuerung nach 65 simulierten Minuten. |
| Übergabe | Echte temporäre PFX, reduzierte Kennwörter, gesperrte Fremddateien, laufende Vorgänge und fremde Journale geprüft. |
| Terraform und Git | Eine zulässige und neun abgewiesene Terraform-Zielkombinationen. Git-Test mit zwei Zweigen und erhaltener Historie. Unbekannte ZIPs, fremde Remotes und Hooks abgewiesen. |

### Was noch nachzuweisen ist

**Originalarchiv.** Der alte Download war im neuen Arbeitsverzeichnis nicht eingehängt. Der Befehl `./tests/Run.ps1 -LabZip ../HPC8364-ADCS-Labor.zip` prüft zusätzlich die konkrete Git-Integration und Terraform-Umstellung. Er erfordert die unveränderte ZIP-Datei.

**Zielabonnement.** Alle 71 ARM-Operationen, insbesondere drei NAT-Gateway-Operationen, müssen vom Zielprovider akzeptiert werden. Danach folgen Azure-Policy-Wirkung, tatsächliche Anmeldung, Terraform-Plan, Installation, SQL-Zugriff und der Entzugsnachweis. Ein erfolgreiches lokales Ergebnis begründet noch keine Freigabe für produktive Daten.

**Betriebsunterlagen** · `README.md` enthält die Befehle. `docs/Abnahme.md` enthält die Prüfliste. Die detaillierten Quellennachweise zu Identitäten, Rollen, Netz, Terraform, Betriebsübergabe und Git stehen unter `research/`.
