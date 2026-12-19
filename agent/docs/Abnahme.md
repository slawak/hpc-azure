# Admin-Berechtigungen und erste Abnahme

Das Protokoll dient der [Einrichtung](../README.md) und der Abnahme durch einen separaten Administrator. **Alle echten Cloud-Prüfungen stehen aus.** Nur die Tests mit lokalen Ersatzdaten sind gelaufen. Zeitpunkt, Tenant, Subscription, Gruppen-ID, Git-Commit, Lauf-ID, Agenten-Objekt-ID und den Namen der Freigabeperson protokollieren. Keine Tokens, Kennwörter, Terraform-Pläne oder unbereinigten Run-Command-Inhalte kopieren.

## Wer benötigt einmalig welche Rechte?

Ein Administrator mit zeitweise aktivierten Rechten arbeitet vom eigenen vertrauenswürdigen Rechner. Für das tatsächliche Bootstrapkonto hängen die konkreten Zuweisungen von den Organisationsvorgaben ab. Die Tabelle benennt die für die Skripte erforderlichen Vorgänge. Sie ist keine neue pauschale Subscription-Rolle.

| Bereich und Scope | Vorgang durch den Administrator |
|---|---|
| Bestehende Testsubscription | Subscription und Standorte lesen, Provider lesen und ggf. separat durch den Eigentümer registrieren. Die kontrollierten Gruppen anlegen, lesen und ihre Ressourcen auflisten. Für den späteren Abbau gezielt die betroffenen Gruppen löschen. |
| Kontrollgruppe | `Microsoft.ManagedIdentity/userAssignedIdentities` sowie deren `federatedIdentityCredentials` lesen, schreiben und löschen. Für das Lesen der Föderationsliste darf es keine unerkannten Einträge geben. |
| Rolle und Zuweisungen | [Rollen definieren](https://learn.microsoft.com/azure/role-based-access-control/custom-roles-rest) über `Microsoft.Authorization/roleDefinitions/read`, `write`, `delete` mit Berechtigung auf den zuweisbaren Bereichen. Die REST-Aufrufe adressieren die Definition unter der Subscription. Rollenzuweisungen für die Subscription lesen, auf den gewählten VM- oder Gruppenscopes anlegen und entfernen. Die Rollen-ID ist zufällig und an das lokale Kontrollprotokoll gebunden. |
| Nur Operate | Vier VMs inklusive OS-Profil und Systemidentität lesen. Die Gruppe gehört weiter dem ursprünglichen Betreiber. Für die reduzierte Übergabe separat Zugriff auf die eigenen vertraulichen Terraform-Ausgaben, das Journal und die PFX-Dateien. |
| Nur Infra | Policy-Definition unter der Subscription lesen, schreiben und entfernen. Zuweisung und Ausnahmen an der Laborgruppe lesen, Zuweisung erstellen. Die reservierte Test-NSG in der Laborgruppe lesen und zur Verifikation anzulegen versuchen. Bei unerwartetem Erfolg ist für die manuelle Bereinigung auch Löschrecht nötig. |
| Nur [VisualStudio50](../VisualStudio50.md) | Zusätzlich Compute-SKUs und Verbrauch/Quoten lesen. `Microsoft.Logic/workflows` in der Kontrollgruppe erstellen, lesen und löschen, `workflows/runs/read` für den Funktionsnachweis. Zwei gesonderte [Ablaufrollen](../research/vs50-expiry.md) verwalten. Gruppenbudget über `Microsoft.Consumption/budgets/read` und `write` einrichten. Keine Änderung der Ausgabengrenze. |
| GitHub | Ein unabhängiger Verantwortlicher schützt das Environment, Branches, Reviewpflicht und Workflow. Der Agent darf weder dieses Environment verwalten noch sich selbst freigeben. |

Eine eingebaute Rolle allein muss diese Kombination nicht vollständig abdecken. Insbesondere reichen normale Ressourcen-Schreibrechte zum Erstellen von RBAC-Zuweisungen nicht aus. Eine vorhandene privilegierte Identität nur zeitbegrenzt einsetzen. In der Kontrollgruppe keine sonstigen Ressourcen ablegen. Die Bootstrap-Identität nie im Agentenjob verwenden.

## Abnahme vor dem Zugriff

| Prüffall | Erwartung | Status |
|---|---|---|
| Tenant und Subscription | Richtige Azure-Public-Sitzung, frische UAMI, keine fremden Rollen, Gruppen oder App-Berechtigungen. Keine alte Verbindung zu anderen Subscriptions | offen |
| Personen und Code | Getrennte Freigabeperson. Geprüfte Workflow-Revision. Keine Übernahme von nicht geprüften PRs oder Chat-Eingaben in einen Shell-Befehl | offen |
| Laufzeit | Ein isolierter Runner ohne Hostidentität, Arbeitsverzeichnisse aus anderen Jobs, persönliche CLI-Caches oder produktive Netzverbindung. Verbindlicher Abbauzeitpunkt und zweiter Entzugsweg | offen |
| Netzwerk | Kein Peering, Gateway, Hybridvertrauen oder produktiver DNS-Pfad. Gültige Egress-Beschränkung unabhängig von änderbaren Labor-NSGs. Keine fremden Anmeldungen im Gast | offen |
| Kostengrenze | Genehmigte VM-Größen, Regionalquoten, Budgetalarm, Laufzeit und Eigentümer des Abbaus. Keine Annahme eines automatischen Kostenstopps | offen |
| Vorbereitung | `Prepared` und positive `Audit`-Antwort. Noch keine föderierte Anmeldeinformation. Keine direkte RBAC-Zuweisung an die Agentenidentität | offen |
| Operate | Die vier gespeicherten VM-IDs und die Azure-Objekt-ID von HN01 stimmen mit ARM und dem vertrauenswürdigen Journal überein. Head hat keine direkten RBAC-Rollen. SQL-Datenrechte für HN01 getrennt bewerten | offen |
| Infra | Aktueller Providerkatalog und 31 Policy-Aliase im Abonnement bestätigt. Kein Administrationsobjekt des Agenten in der Laborgruppe. Erwartete Richtlinie verbietet die reservierte Probe | offen |

## Abnahme nach Grant

1. Admin ruft `Invoke-AgentAccess.ps1 -Action Audit` auf. Exakt eine Zuweisung an der Laborgruppe oder vier Zuweisungen an den einzelnen VMs. Keine weiteren direkten Rollen im geprüften Bereich. Die tatsächliche Entra-Gruppenmitgliedschaft, Managementgruppen, fremde Subscriptions, Azure SQL, Datendienste und Zugriff auf den Runner separat kontrollieren.
2. Agent startet das [Anmeldebeispiel](../examples/agent-check.yml). Zulässiger Lesezugriff gelingt. Bei `Operate` müssen auch die vier separaten `instanceView`-Aufrufe erfolgreich sein. Die Kontrollgruppe antwortet mit HTTP 403 und `AuthorizationFailed`. Ein 404 beweist keine Sperre. Nur solche verabredeten eigenen Testressourcen verwenden.
3. Ohne die Freigabe des geschützten Environments darf kein neuer Job starten. Für den falschen Branch bereits die GitHub-Zulassung abweisen. Kein Test mit entwendeten oder archivierten Tokens.
4. Bei Infra zuerst `terraform plan` prüfen. Keine Verwaltung der RG, keine fremden Ressourcen. Genau vier VMs, erwartete SKUs, eine NAT-IP, ein Private Endpoint, sieben erwartete Datenbanken, kein öffentlicher SQL-Zugang. Anschließend den normalen Laborablauf mit Microsoft-Authenticode, SQL-Nachweisen, Domäne und gegebenenfalls Sperrprobe abnehmen.
5. Bei Operate zunächst nur `Test` mit zwei Jobs ausführen. Erst danach die Schlüsselrotation ausprobieren. Für den Anwendungsnachweis weiterhin die Abnahmematrix im Hauptlabor verwenden.
6. Den Azure Activity Log und die Entra-Anmeldungen in ein vom Agenten unbeeinflussbares Ziel sichern. Alarmieren bei abweichenden Dienstprinzipalen, Zugriff auf DC01, Erstellen weiterer Identitäten, Richtlinien- oder Rollenanpassungen und ungewöhnlichen Kosten.

## Entzug und Aufräumen

| Prüffall | Erfolgskriterium | Status |
|---|---|---|
| OIDC | Jobs gestoppt, Environment gesperrt, föderierte Anmeldeinformation und zugehörige Identität entfernt | offen |
| ARM | Rollenzuweisungen entfernt und nach Propagierung erneut bestätigt. Fremde Zuweisungen werden gemeldet und nicht automatisch gelöscht | offen |
| Daten und Gast | Keine weitere Nutzung der Testdomäne, SQL-Verbindungen, CA oder Zugangsdaten. Gegebenenfalls externen Zugriff unabhängig sperren. Labor bei Verdacht verwerfen | offen |
| Gruppen | Nur markierte Infra-Gruppe über `DestroyLab` entfernen. Operate übernimmt diese Löschung nie. Erst danach `Cleanup` und `Audit`. Restkosten und Abrechnungszeitraum prüfen | offen |
| Lokaler Zustand | Private Handoff-Dateien, Terraform-State, Agentenarbeitsverzeichnis und Cache gemäß Aufbewahrungsvorgaben vernichtet. Bereinigte Nachweise separat gesichert | offen |

### Störung und Wiederanlauf

- `Preparing` kann mit unveränderter Admin-Datei erneut ausgeführt werden. Bei abweichenden Tags oder IDs stoppen. Ein unklarer Zustand rechtfertigt keine Übernahme bestehender Ressourcen.
- `Granting` nach einem Prozessabbruch ist potenziell aktiv. Sofort `Revoke` und anschließend `Audit` ausführen. Der normale Fehlerpfad versucht selbstständig zu widerrufen.
- `Revoking` nach fehlgeschlagenem Entzug erfordert eine unabhängige Prüfung und erneutes `Revoke`. Wenn das Admin-Journal verloren ist, über die erfassten IDs im Azure-Portal zuerst Föderation und Rollenzuweisungen entfernen. Die Identität löschen und den Zustand der Testressourcen prüfen. Keine fremden Gruppen löschen.
- Die ARM-Leseprüfung protokolliert die direkten Zuweisungen dieser Subscription. Sie ist keine vollständige Analyse aller effektiven Berechtigungen. [Microsoft zur Rollenpropagierung](https://learn.microsoft.com/azure/role-based-access-control/troubleshooting) und [zu Azure Activity Log](https://learn.microsoft.com/azure/azure-monitor/essentials/activity-log).
