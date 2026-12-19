# 50-USD-Budget für das persönliche Visual-Studio-Labor

Stand 19. Dezember 2026. Das Profil `VisualStudio50` soll bei der Kostenkontrolle helfen. **Ein Azure-Budget verschickt Warnungen. Laufende Ressourcen und die Berechtigungen des Agenten bleiben dabei aktiv.** Das verfügbare Guthaben und die tatsächliche Ausgabengrenze der Subscription müssen vor jeder Freigabe im Azure-Portal geprüft werden.

## Vor dem ersten Aufbau

1. Im eigenen Konto prüfen, ob der persönliche [Visual-Studio-Vorteil](https://azure.microsoft.com/en-us/pricing/member-offers/credit-for-visual-studio-subscribers/) aktiv ist. Microsoft führt unter den [unterstützten Cost-Management-Angeboten](https://learn.microsoft.com/en-us/azure/cost-management-billing/costs/understand-cost-mgt-data) Visual Studio Professional mit `MS-AZR-0059P`. Die Verfügbarkeit von Region, VM-Größen und Quoten hängt von der Subscription ab. Die Vorteile gelten für persönliche Entwicklung und Tests. Microsoft behält sich vor, dauerhaft laufende Instanzen nach mehr als 120 Stunden auszusetzen.
2. Restguthaben, Abrechnungswährung USD und den Tag der nächsten Gutschrift prüfen. Das Laborbudget misst monatliche Kosten innerhalb **einer** Ressourcengruppe. Guthabenabzüge, parallele Ressourcengruppen und frühere Versuche mit anderer Gruppen-ID werden damit nicht abgebildet. Der Kalendermonat kann vom Abrechnungszeitraum abweichen. Ein neuer Versuch mit neuer Gruppe startet eine neue Messung.
3. Die [Ausgabengrenze der Subscription](https://learn.microsoft.com/en-us/azure/cost-management-billing/manage/spending-limit) aktiviert lassen. Sie ist eine eigene Funktion für geeignete Guthabenangebote. Bei Verbrauch des Guthabens können Dienste und VMs abgeschaltet werden. Bestimmte externe Leistungen können vom Schutz ausgenommen sein. Das Skript ändert weder Ausgabengrenze noch Zahlungsart.
4. Eine einzelne erreichbare Administratoradresse für `budgetEmail` festlegen. Diese Adresse gehört ausschließlich in die private Administratorkonfiguration und in die Budgetressource. Personen mit Leserechten auf das Budget können sie sehen. Keine Adresslisten, Adressen in Logs, PowerShell-Transkripten oder ungeschützten Workflow-Daten verwenden. Die Agentenrollen benötigen keine Kostenberechtigungen.

## Was automatisch geprüft wird

[VS50.Budget.ps1](../access/VS50.Budget.ps1) verwendet den authentifizierten Administratorzugang. Er benötigt [Microsoft.Consumption/budgets/read und Microsoft.Consumption/budgets/write](https://learn.microsoft.com/en-us/azure/role-based-access-control/permissions/management-and-governance#microsoftconsumption) für die Laborgruppe und einen für das Angebot zulässigen Kostenzugriff. Das Skript erzeugt keine weiteren Rollenzuweisungen.

| Schritt | Verhalten |
|---|---|
| `Prepare` | Im ARM-Pfad der Laborgruppe das Budget `hpc-vs50-<labId>` suchen. Nur bei fehlendem Budget und bisher fehlendem Erfolgsnachweis das Budget [anlegen](https://learn.microsoft.com/en-us/rest/api/consumption/budgets/create-or-update?view=rest-consumption-2026-06-01) und erneut lesen. Die neue, exklusiv reservierte Gruppe währenddessen nur mit einem Administratorprozess verwalten. Die API hat die Semantik „Erstellen oder aktualisieren“. |
| `Grant` und `Audit` | Budget ausschließlich [lesen](https://learn.microsoft.com/en-us/rest/api/consumption/budgets/get?view=rest-consumption-2026-06-01). Ressourcen-ID, Monat, Laufzeit, Betrag, Währung, fehlende Filter, vier aktive Istkostenwarnungen und den einzelnen Empfänger kontrollieren. Bei einer Abweichung stoppen. Eine fehlgeschlagene Prüfung entzieht bereits bestehende Rechte nicht. Den Entzug separat ausführen. |
| Monatswechsel | Der Start ist der erste UTC-Kalendertag des Erstellungsmonats. Die Budgetlaufzeit umfasst zwölf Kalendermonate. Der ursprüngliche Monat bleibt im privaten Kontrollsatz gespeichert. Der Kostenvergleich beginnt monatlich neu. Fehlt die Laufzeit für das nächste Prüfintervall, stoppt die Kontrolle. |
| Währung | Der ARM-Antrag legt den Betrag fest. Die Währung ergibt sich aus dem Abrechnungskontext. Die Rückleseprüfung verlangt `currentSpend.unit = USD`. Bei fehlender Währungsbestätigung oder einer anderen Währung gibt es keine Freigabe und keine automatische Umrechnung. Ein angelegtes Budget kann dann bereits in der lokalen Währung vorhanden sein. |
| Stilllegung | Das Budget bleibt beim Entzug der Agentenrechte zur Kontrolle bestehen. Nach dem Abbau die Gruppe, offene Kosten und gegebenenfalls übrig gebliebene Benachrichtigungen im Portal kontrollieren. |

| Warnung bei Istkosten ab | Anteil von 50 USD | Empfohlene manuelle Reaktion |
|---|---|---|
| 10 USD | 20 % | Prognose und tatsächliche Laufzeit abgleichen. |
| 25 USD | 50 % | Restguthaben und laufende Dienste prüfen. |
| 40 USD | 80 % | Keine weiteren Testläufe beginnen. Abbau vorbereiten. |
| 45 USD | 90 % | Agentenzugriff entziehen und Labor kontrolliert abbauen. |

Laut [Microsofts Budgetanleitung](https://learn.microsoft.com/en-us/azure/cost-management-billing/costs/tutorial-acm-create-budgets) können Kostendaten typischerweise erst nach 8 bis 24 Stunden erscheinen. Azure wertet Budgets täglich aus und versendet Hinweise üblicherweise innerhalb einer weiteren Stunde. Bei kurzen Testläufen kann die erste E-Mail erst nach dem Abbau eintreffen. **Die geplante Abschaltzeit bereits vor dem Start festlegen und unabhängig von E-Mails überwachen.** Auch nach dem Stoppen von VMs können Kosten für Datenbanken, Datenträger und Netzwerkressourcen anfallen.

## Eng begrenzte Ausnahme

Bei neuen Subscriptions können Cost-Management-Funktionen bis zu 48 Stunden benötigen. Fehlende Berechtigungen, Zeitüberschreitungen, ein unklarer HTTP-Fehler, fehlende Kostendaten, falsche Währung oder ein unvollständiges Budget blockieren die Freigabe.

Nur nach expliziter administrativer Entscheidung mit `-AllowMissingBudget` darf die Prüfung beim dokumentierten Azure-Fehler [SubscriptionTypeNotSupported](https://learn.microsoft.com/en-us/azure/cost-management-billing/costs/cost-management-error-codes#subscriptiontypenotsupported) ohne bestätigtes Budget weiterlaufen. Die Implementierung akzeptiert hierfür ausschließlich HTTP 400 oder 409 mit genau diesem Fehlercode für den konkreten Budgetpfad. Diese Statusauswahl ist eine lokale Sicherheitsvorgabe. Hat die Prüfung schon einmal USD bestätigt, ist eine spätere Ausnahme ausgeschlossen.

Die Ausnahme erzeugt eine erneute Warnung mit Labor-ID und UTC-Zeit und setzt `budgetState` auf `SubscriptionTypeNotSupported`. Erfolgreiche Kontrollen setzen `VerifiedUSD`. Eine gespeicherte Ausnahme ersetzt keinen erneuten Nachweis. Meldet eine spätere Leseprüfung bloß „nicht gefunden“, wird der Zugriff nicht neu freigegeben. Bei fehlenden Benachrichtigungen muss die verantwortliche Person das Restguthaben und die Laufzeit selbst kontrollieren.

## Prüfnachweis

[VS50Budget.Tests.ps1](../tests/VS50Budget.Tests.ps1) verwendet den echten ARM-Adapter mit simuliertem HTTP und kontrollierter UTC-Uhr. Die lokalen Tests prüfen unter anderem das Zurücklesen nach der Erstellung, Jahreswechsel, 19 Konfigurationsabweichungen, falsche Währung sowie Fehler mit und ohne Ausnahmeschalter. Reale Abrechnungsdaten, die Verfügbarkeit des Angebots und der E-Mail-Versand bleiben im Zielkonto zu bestätigen.
