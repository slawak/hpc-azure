# Ablauf, Löschgrenzen und Fehlerbehandlung

[Startanleitung](../VisualStudio50.md) · [Implementierung](../access/VS50.Watchdog.ps1) · [Lebenszyklus](../access/Access.Lifecycle.ps1) · [Simulierte Abnahme](../tests/VS50Lifecycle.Tests.ps1)

## Was unabhängig läuft

Der Administrator erstellt eine [Logic App im Verbrauchstarif](https://learn.microsoft.com/rest/api/logic/workflows/create-or-update?view=rest-logic-2019-05-01) mit [systemseitiger Identität](https://learn.microsoft.com/azure/logic-apps/create-managed-service-identity) im selben Abonnement, aber außerhalb der Laborgruppe. Der einzige Trigger ist die [Wiederholung](https://learn.microsoft.com/azure/logic-apps/concepts-schedule-automated-recurring-tasks-workflows) im Abstand von drei Minuten. Kein GitHub-Schedule, Callback, Webhook, Runbook-Secret oder aktiver Admin-Rechner wird vorausgesetzt. Auch beim Abbruch von Terraform ist der Löschpfad verfügbar, sofern Azure, Abonnement, Identität, Rollen und Tags weiter funktionieren.

Der Administrator besitzt das Journal. Die erstmalig gestartete Frist bleibt bei weiteren Aufrufen erhalten. Die fest eingebetteten Ziele stammen aus Subscription-ID, Labor-ID und zufälliger Lease-ID. Kein externer Trigger und keine dynamische Auswahl über Tags. Die Lease-ID ist ein Verwechslungsmerkmal, kein Geheimnis. Volle administrative Kontrolle über das Abonnement oder die Kontrollgruppe liegt außerhalb dieser Absicherung.

| Zuweisung | Gültigkeitsbereich und Rechte |
|---|---|
| Agent | Rolle `Infra` ausschließlich auf der neuen Laborgruppe. Keine Berechtigung für Logic Apps, Identity, RBAC, Richtlinien, Lock oder das Schreiben und Löschen der Gruppe. |
| Workflow für die Gruppe | Eigene Rollendefinition und Zuweisung ausschließlich für die Laborgruppe mit `Microsoft.Resources/subscriptions/resourceGroups/read` und `delete`. [Azure verlangt für den Gruppenabbau](https://learn.microsoft.com/azure/azure-resource-manager/management/delete-resource-group) keine individuelle Löschberechtigung auf den enthaltenen Ressourcen. |
| Workflow für die Föderation | Eine zweite Rollendefinition ist in der Kontrollgruppe zuweisbar. Die Zuweisung erfolgt nur an der einen Benutzeridentität und gestattet deren Lesen und [Löschen von FICs](https://learn.microsoft.com/azure/role-based-access-control/built-in-roles/identity). Der Code adressiert nur `agent-environment`. RBAC erlaubt technisch das Löschen aller FICs dieser einen Identität. Deshalb keine weiteren Föderationen einrichten. |
| Verwaltung | Nur der vertrauenswürdige Betreiber erstellt und entfernt Rollendefinitionen, Richtlinie und Kontrollgruppe. Weder Agent noch Ablaufidentität erhalten über diesen Aufbau Rechte auf andere Ressourcengruppen. |

Die Administratorprüfung zählt die direkten Rollenzuweisungen je Principal im Zielabonnement. Zusätzliche Gruppenmitgliedschaften, andere Abonnements, Verzeichnisrollen, Zugriffe auf Datenebene, verbundene Netze und externe Vertrauensbeziehungen müssen separat ausgeschlossen werden. Die Negativproben des Agenten lesen nur die eigenen Kontrollressourcen. Eine Abfrage aller anderen Gruppen wäre ein unnötiger Zugriff.

## Zwei unabhängige Pfade im selben Workflow

1. **Labor**. Bei jedem Tick liest der Workflow die genaue Gruppe und erwartet die vollständige Ressourcen-ID sowie `hpcLab`, `hpcLease` und `hpcExpiry`. Erst ab dem eingebetteten UTC-Termin und bei Übereinstimmung beantragt er das Löschen der gesamten Gruppe einschließlich SQL, VMs, Datenträgern, DNS, Netzen und der Testdomäne.
2. **Identität**. Eine zweite Aktion liest die Benutzeridentität unabhängig davon und prüft zusätzlich die gespeicherte Principal-ID. Dann löscht sie nur die angegebene Föderation. Bei vorzeitigem `Revoke` kann das Lesen dieser Identität scheitern. Die Laboraktion hängt davon nicht ab. Umgekehrt sperrt ein Lock an der Laborgruppe den zweiten Pfad nicht.

Für HTTP-Aufrufe gibt es keine automatischen Wiederholungen innerhalb der Aktion. [DisableAsyncPattern](https://learn.microsoft.com/azure/logic-apps/logic-apps-workflow-actions-triggers#disable-asynchronous-pattern-in-actions-json-definition) verhindert die automatische Verfolgung der asynchronen DELETE-Antwort. Der nächste Tick liest das Ziel neu. Die Azure-Antwort 202 bestätigt nur die Annahme. Spätere 404- oder 403-Rückmeldungen sind nach dem Löschen von Ressourcen oder ihren Berechtigungen möglich. Daher ist der grüne oder rote Status eines einzelnen Laufs nach Ablauf kein Löschbeleg.

`Grant` setzt einen erfolgreichen aktuellen [Lauf](https://learn.microsoft.com/rest/api/logic/workflow-runs/list?view=rest-logic-2019-05-01) derselben Version innerhalb von zehn Minuten voraus. Der Vergleich prüft die Definition nach dem [Rücklesen](https://learn.microsoft.com/rest/api/logic/workflows/get?view=rest-logic-2019-05-01). Das öffentlich abrufbare [Workflow-Schema](https://schema.management.azure.com/providers/Microsoft.Logic/schemas/2016-06-01/workflowdefinition.json) bildet die dokumentierte Identitätsauthentifizierung nicht vollständig ab. Bei abweichender Normalisierung der Definition verweigert das Skript die Freigabe. Erst nach fachlichem Abgleich und einem neuen Test anpassen.

## Eskalation

| Symptom | Reaktion des Betreibers |
|---|---|
| Einrichtung unterbrochen | Journal sichern. Kein Grant. Vor Ablauf dieselbe Vorbereitung nach Prüfen der bestehenden Objekte wiederholen oder manuell widerrufen und abbauen. Die reine Existenz der Gruppe beweist keinen funktionierenden Timer. |
| Lauf fehlt oder ist vor der Frist rot | Version, Timer, beide GET-Aktionen, die Rollen der Workflowidentität und RBAC-Replikation prüfen. Beim aktiven Agenten unabhängig widerrufen. Kein Ausweichen auf eine weiter gefasste Rolle. |
| Keine Löschung nach Frist | `VerifyCleanup`, Azure Activity Log, [Sperren](https://learn.microsoft.com/azure/azure-resource-manager/management/lock-resources), Ressourcenzustände, Tags und Abonnementstatus kontrollieren. Bei Sperre, abweichender ID oder fremden Inhalten keine automatische Reparatur. Nach Klärung gezielt `Revoke` und `DestroyLab` nutzen. Bei Abonnementdeaktivierung den Anbieter einbeziehen. |
| Föderation verschwunden, aber Token aktiv | Runner und Workflows sperren. Widerrufen, Gruppenumfang entfernen, gespeicherte Sitzungen löschen, ausstehende Aktionen kontrollieren. Bereits ausgegebene Tokens und Gastkennwörter können weiter funktionieren. |
| Gruppe weg | Verbliebene Föderation und direkte Agentenrollen prüfen. `Revoke` und `Cleanup` abschließen. Bei verzögerter RBAC-Bereinigung kontrolliert wiederholen. Über die Gruppe hinaus bleiben gegebenenfalls Aufbewahrung, Abrechnungsdaten und externe Protokolle bestehen. |

**Kein harter Zeit- oder Kostenstopp.** Diese Variante verkleinert die Reichweite des Agenten und lässt die automatische Entfernung der kostenintensiven Laborressourcen außerhalb seiner Prozesse anstoßen. Ein Weiterlaufen der [Logic App](https://azure.microsoft.com/pricing/details/logic-apps/) bis zur administrativen Endkontrolle ist beabsichtigt. Sie erhält kein Recht, ihre eigene Kontrollgruppe oder Rollendefinitionen zu löschen.
