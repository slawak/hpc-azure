# VisualStudio50 im HPC-Labor

Entscheidungs- und Prüfbericht · 19. Dezember 2026 · Azure Public Cloud · West Europe

**Die vorhandene Visual-Studio-Subscription eignet sich für einen persönlichen Versuch, wenn alle anderen darin laufenden Dienste einen Ausfall verkraften.** Der Agent erhält nur Rechte für eine neue Laborgruppe. Das gesamte Abonnement teilt sich weiterhin Guthaben und Quoten.

## Entscheidung auf einen Blick

| Ziel | Ergebnis |
|---|---|
| Agent begrenzen | Eigene Identität, eng definierte Rolle und eine Richtlinie an einer frischen Gruppe. Die Verwaltung arbeitet aus einer getrennten Kontrollgruppe. |
| Unabhängig abbauen | Eine Azure Logic App beantragt ab Fristablauf die Löschung der Laborgruppe und der OIDC-Föderation. Der Ablauf benötigt weder Runner noch Admin-PC. |
| Versuch planen | Vier Windows-VMs, zehn vCPUs und sieben Azure-SQL-Datenbanken. Geschätzt **8,38 USD bei vier Stunden**, **11,87 USD bei sechs Stunden** inklusive Reserven. |
| Qualität prüfen | Windows Server 2025, Ubuntu und die Terraform-Prüfungen bestanden auf GitHub. Azure-Betrieb, Echtkosten und ein echter HPC-Job bleiben offen. |

> **Empfehlung für den Erststart**\
> Zuerst 60 Minuten mit leerer Laborgruppe und ohne Agentenfreigabe testen. Erst nach dokumentierter automatischer Löschung und erfolgreicher Nachkontrolle einen neuen Durchlauf für den Cluster genehmigen.

## Was ausgeliefert wird

Das [Repository](https://github.com/slawak/hpc-azure) enthält den AD-Zweig, die Vergleichsvariante ohne AD, den Bootstrap für die Verwaltung, Terraform, die Windows-Skripte, den [Leitfaden für VisualStudio50](https://github.com/slawak/hpc-azure/blob/main/agent/VisualStudio50.md) und die Tests. Die öffentliche CI enthält keine Azure-Anmeldung. Für den Betrieb ist ein gesondertes privates Repository mit geschütztem Environment vorgesehen.

Der geprüfte Aufbau verwendet HPC Pack 2019, Build 6.3.8364.0, Windows Server 2025, einen Head und zwei Compute-Knoten. Eine vierte VM führt die eigene Testdomäne und optional die Zertifizierungsstelle. Die Produktionsgröße mit acht Computes gehört nicht zu diesem Guthabenprofil.

Lieferumfang und Nachweise · [Quellstand der geprüften Laufzeit](https://github.com/slawak/hpc-azure/commit/d466d629d956abe1ae9f2687f0b328895f27ad28) · [Grüner CI-Lauf](https://github.com/slawak/hpc-azure/actions/runs/50455972587) · [Bisheriger Laborbericht](https://github.com/slawak/hpc-azure/blob/main/docs/HPC8364-ADCS-Laborbericht.md)

## 01 · Reicht das persönliche Guthaben?

Der Inhaber prüft vor jedem Lauf die [persönliche Berechtigung](https://azure.microsoft.com/en-us/pricing/offers/ms-azr-0059p/), die Währung USD, den verfügbaren Saldo, ausstehende Buchungen und die nächste Gutschrift. Die Prüfung erwartet `spendingLimit = On`. Eine feste Quoten-ID allein beweist weder das Angebot noch den Saldo. Ohne bestätigte Angaben bleibt die Freigabe gesperrt.

### Die Kalkulation für West Europe

| Posten | Planungsansatz pro Stunde in USD |
|---|---|
| Windows-VMs | Dreimal D2s v5 zu 0,207 und einmal D4s v5 zu 0,414 ergeben 1,035. Volle Windows-Listenpreise als vorsichtige Annahme. |
| Azure SQL Database | Sieben einzelne Standard-DTU-Datenbanken, davon dreimal S0, dreimal S1 und einmal S3. Zusammen mit Puffer 0,40. |
| Datenträger | Vier Standard-SSD-Systemplatten und eine 32-GiB-Platte für AD DS. Einschließlich Reserve 0,08. |
| Netz und DNS | NAT-Gateway, eine öffentliche IPv4 für ausgehende Verbindungen, privater SQL-Endpunkt und DNS zusammen 0,07. |
| Summe | Auf Cent aufgerundet **1,59 USD pro Stunde**. |

Die Rechnung addiert eine halbe Stunde für den Abbau, danach zehn Prozent Reserve und 0,50 USD für variable Posten. Für sechs Stunden ergibt sich `1,59 × 6,5 × 1,10 + 0,50 = 11,8685` USD. Der Code rundet auf 11,87 USD auf. Der Grenzwert für eine Freigabe liegt bei höchstens 12 USD pro Lauf. Preisänderungen, Downloads, ausgehender Verkehr, Datenträgeroperationen, Logic Apps, Wiederholungen und verzögerte Löschungen können die tatsächliche Rechnung erhöhen.

### Was bei einer Überschreitung passiert

Ein Budget von 50 USD in der jeweiligen Gruppe warnt bei 10, 25, 40 und 45 USD. Neue Gruppen beginnen eigene Zählungen. Nachrichten können nach dem Versuch eintreffen. Das [Budget](https://learn.microsoft.com/azure/cost-management-billing/costs/tutorial-acm-create-budgets) beendet keine Nutzung. Die [Ausgabengrenze](https://learn.microsoft.com/azure/cost-management-billing/manage/spending-limit) kann Dienste im gesamten Abonnement deaktivieren und auch den Löschworkflow treffen. Deshalb vorab offene Kosten abziehen und Abstand zur Grenze lassen.

**Keine Freigabe** bei produktiven Abhängigkeiten, unklarem Tarif, fehlender Ausgabengrenze oder zu wenig Guthaben. Bei unbekannter Budgetwährung ebenfalls stoppen. Der explizite Ausnahmefall `AllowMissingBudget` gilt ausschließlich bei der bestätigten Azure-Antwort `SubscriptionTypeNotSupported` und verlangt externe Überwachung.

Grundlagen · [Preise und Quoten](https://github.com/slawak/hpc-azure/blob/main/agent/research/vs50-preflight.md) · [Budgetregeln](https://github.com/slawak/hpc-azure/blob/main/agent/research/vs50-budget.md) · [Preisrechner](https://azure.microsoft.com/en-us/pricing/calculator/)

## 02 · Welche Rechte werden vergeben?

Drei Identitäten teilen sich den Betrieb. HN01 nutzt zusätzlich eine eigene Identität für SQL. Der Administrator behält die Kontrolle über Berechtigungen und Richtlinien. Der Agent baut das Labor auf. Die Identität der Logic App kümmert sich ausschließlich um den Ablauf. Für die operative Autorisierung sind die Azure-Rollenzuweisungen entscheidend. Ein Agent kann die lokalen Prüfskripte umgehen, solange seine Azure-Rechte gelten.

| Identität | Erlaubter Bereich | Sicherung und Restrisiko |
|---|---|---|
| Administrator | Einmalig Anbieter, Gruppen, Rollen, Policy, Workflow und Budget einrichten. Später entziehen und aufräumen. | Separater geprüfter Checkout mit MFA. Kein fremder State oder Agentencode im Administratorkontext. |
| Agent | 71 einzelne Azure-Operationen an genau einer Laborgruppe. OIDC über ein festgelegtes GitHub-Environment. | Keine Zuweisung am Abo, keine Rollenverwaltung, Gruppenlöschung oder Steuerung des Timers. Volle Kontrolle innerhalb der Windows-Gäste. |
| Ablaufidentität | Die Laborgruppe lesen und löschen. Die eigene Agentenidentität lesen und ihre föderierten Anmeldeinformationen löschen. | Zwei eigene Rollen mit jeweils zwei Aktionen. Nur die eine Laborgruppe und die eine Identität als Zuweisungsziele. Keine Kontrolle über die Verwaltung selbst. |
| HN01 | Systemseitige Identität für den vorgesehenen Zugriff auf SQL. | Keine gemeinsamen Identitäten mit anderen Projekten. SQL-Rechte separat prüfen. |

### Schutz anderer Gruppen

Beide Gruppen erhalten zufällige Namensbestandteile. Die Verwaltung weist vorhandene Gruppen zurück. Der Agent erhält keinen abonnementweiten Reader, Contributor oder Owner. Die Richtlinie gilt ausschließlich an der neuen Laborgruppe. Administratoren lesen direkte Rollenzuweisungen pro Principal zurück. Zusätzliche Gruppenmitgliedschaften, andere Abonnements und Datenrechte sind gesondert zu prüfen.

Der Agent muss seine eigene Gruppe lesen können. Beim Zugriff auf Kontrollgruppe, Agentenidentität und Workflow verlangt die Probe ausdrücklich HTTP 403 mit `AuthorizationFailed`. Ein 404 oder ein Timeout belegt keinen Schutz. Diese drei Gegenproben prüfen gezielt Verwaltungsressourcen desselben Labors. Sie liefern keinen Vollbeweis über alle Ressourcen im Tenant.

**Grenze des Modells.** VM-Run-Command auf DC01 bedeutet faktisch Kontrolle der Testdomäne und der optionalen CA. Das Profil verleiht außerdem SQL-Administrationsrechte am Testserver. Keine produktiven Geheimnisse, Vertrauensbeziehungen, Netzverbindungen oder wiederverwendeten Zertifikate zulassen.

Grundlagen · [Azure-Rollen](https://github.com/slawak/hpc-azure/blob/main/agent/research/infra-actions.md) · [Microsoft zu minimalen Rechten](https://learn.microsoft.com/azure/role-based-access-control/best-practices) · [OIDC](https://github.com/slawak/hpc-azure/blob/main/agent/research/login.md)

## 03 · Wer löscht das Labor bei Ausfall?

Die Frist beginnt vor dem ersten schreibenden Azure-Aufruf von `Prepare`. Sie beträgt 60 bis 360 Minuten. Wiederholungen übernehmen den ursprünglichen Termin. Vor jeder Freigabe prüft die Verwaltung die zurückgelesene Workflowdefinition, die Identität, die beiden Rollen und einen aktuellen erfolgreichen Lauf derselben Version. Bei höchstens 15 Minuten verbleibender Zeit sperrt das Skript eine neue Freigabe.

### Ablauf der Azure Logic App

| Zeitpunkt | Vorgang |
|---|---|
| Alle drei Minuten | Zwei unabhängige HTTP-Aktionen lesen genau die Gruppe und die Agentenidentität. Die [verwaltete Identität](https://learn.microsoft.com/azure/logic-apps/create-managed-service-identity) holt die Azure-Berechtigung ohne Runner-Secret. |
| Vor dem Termin | Nur lesen. Ein erfolgreicher Durchlauf bestätigt den Auslöser und diese Lesezugriffe. Der Löschpfad steht erst bei Fälligkeit unter Beweis. |
| Ab dem UTC-Termin | Jeder Zweig vergleicht die vollständige Ressourcen-ID sowie Labor-ID, zufällige Lease-ID und Ablaufmarkierung. Für die Identität muss auch die Principal-ID stimmen. |
| Bei Übereinstimmung | Der erste Zweig beantragt das Löschen der ganzen Laborgruppe. Der zweite löscht die einzelne OIDC-Föderation. Der Ausfall eines Zweigs blockiert den anderen nicht. |
| Weitere Termine | Erneute Leseprüfung vor jedem neuen Antrag. Keine Suche nach Präfix, keine Auswahl fremder Gruppen und keine blinde Wiederholung einer alten Löschung. |

### Woran der Betreiber Erfolg erkennt

Eine erfolgreiche HTTP-Annahme des Löschauftrags kann noch ausstehende Arbeiten bedeuten. Nach dem Ablauf kontrolliert `VerifyCleanup`, dass die Laborgruppe fehlt, keine Föderation mehr vorhanden ist und keine direkten Agentenrollen im geprüften Abonnement übrig sind. Bei Abweichungen die Aktivitätsprotokolle, Sperren, Tags und den Status der Subscription prüfen.

> **Die Kontrollgruppe bleibt absichtlich bestehen.** Bis zur administrativen Bereinigung läuft die Logic App weiter und kann Kosten auslösen. Der Workflow erhält kein Recht zur Selbstlöschung oder zum Ändern der Berechtigungen.

Bei einem frühen Ende oder einem Fehler sofort den Runner isolieren, das Environment sperren und `Revoke` nutzen. Der Timer bleibt aktiv. `DestroyLab` bietet den gezielten manuellen Abbau nach Bestätigung. Nach Entfernung der Laborgruppe beendet `Cleanup` die Verwaltungsressourcen. Zum Abschluss `VerifyCleanup` wiederholen.

Grundlagen · [Implementierung](https://github.com/slawak/hpc-azure/blob/main/agent/access/VS50.Watchdog.ps1) · [Fehlerleitfaden](https://github.com/slawak/hpc-azure/blob/main/agent/research/vs50-expiry.md) · [Azure-Gruppenlöschung](https://learn.microsoft.com/azure/azure-resource-manager/management/delete-resource-group)

## 04 · Was darf Terraform erstellen?

Das Profil ist eine eingeschränkte Variante von `Infra`. Terraform liest die vom Administrator erzeugte Laborgruppe als Datenquelle. Die Kontrollgruppe, die Rolle, das Gruppenbudget und der Löschworkflow liegen außerhalb des Agenten-State. Der Agent erhält ausschließlich das reduzierte Manifest und die freigegebene Arbeitskopie.

### Fester Aufbau

| System | Vorgesehene Konfiguration |
|---|---|
| DC01 · 10.77.0.4 | D2s v5. AD DS und DNS für `hpc.test`. Eigene 32-GiB-Datenplatte. Optional eine isolierte AD-CS-Labor-CA auf dem DC. |
| HN01 · 10.77.0.10 | D4s v5. HPC-Verwaltung und Scheduler. Einziger vorgesehener VM-Zugriff zum privaten SQL-Endpunkt. |
| CN01 und CN02 | Je D2s v5 mit 10.77.0.11 und 10.77.0.12. Keine eigene verwaltete Identität. Jobprüfung auf beiden Hosts. |
| Azure SQL Database | Logischer Server und sieben einzelne Datenbanken. Entra-Anmeldung, TLS, lokaler Sicherungsspeicher und Private Endpoint 10.77.1.10. Die Datenbanken werden als Einzeldatenbanken betrieben. |

Die [Azure-Richtlinie](https://github.com/slawak/hpc-azure/blob/main/agent/research/vs50-guard.md) bindet VM-Namen an Größen, Image und Netzwerkkarten. Sie begrenzt die Namen der Datenträger, die Subnetze, NAT-Verbindungen und SQL-Optionen. Die öffentliche Adresse ist für ausgehendes NAT vorgesehen. Es gibt keinen direkten öffentlichen VM- oder SQL-Zugang im vorgesehenen Aufbau. Die negative NSG-Probe verlangt einen expliziten Deny durch die erwartete Zuweisung.

### Plan und Anwendung

Der [Planprüfer](https://github.com/slawak/hpc-azure/blob/main/agent/access/Invoke-VS50Terraform.ps1) erwartet zwei Datenabfragen und genau 41 Neuanlagen. Darunter sind 32 Azure-Objekte einschließlich Zuordnungen sowie neun generierte Kennwörter. Er kontrolliert Identität, Gruppe, Termin, Kosten, Adressen, Größen und SQL-Einstellungen. Nur ein unabhängig freigegebener SHA-256-Wert erlaubt dem Wrapper den einmaligen Apply.

Beide Schritte benötigen ein privates, verschlüsseltes Dateisystem. State und Plan können Klartextgeheimnisse enthalten. Keine Weitergabe an den Administrator, keine Veröffentlichung als CI-Artefakt. Eine gültige Prüfsumme schützt vor Verwechslung. Die tatsächliche Autorisierung bleibt beim Azure-Dienst. Änderungen im Labornetz, wiederholte Builds und ausgehender Verkehr bleiben Risiken.

Betriebsunterlagen · [Terraform-Anpassung](https://github.com/slawak/hpc-azure/blob/main/agent/research/terraform.md) · [Plan und Apply](https://github.com/slawak/hpc-azure/blob/main/agent/research/vs50-plan.md) · [Microsoft zu Azure Policy](https://learn.microsoft.com/azure/governance/policy/concepts/definition-structure-policy-rule)

## 05 · Zertifikate und Windows-Kompatibilität

Nach dem Aufbau legt `Domain` den getrennten Forest an, verbindet die drei HPC-Rechner und prüft die Domänenzugehörigkeit. Der optionale Schritt `CaTest` richtet vor der Installation die Labor-CA auf DC01 ein. Ohne diesen Schritt erstellt der Controller selbstsignierte Zertifikate. Die Kombination aus Domänencontroller und CA ist für das kurzlebige Labor vorgesehen.

### Befund aus dem Windows-Test

Der erste Test auf Windows Server 2025 deckte eine echte Kompatibilitätslücke auf. Die Übernahme des flüchtig geladenen PFX-Schlüssels für den älteren Windows-Schlüsselanbieter schlug in Windows PowerShell 5.1 fehl. Der Linux-Test konnte das Verhalten des Windows-Anbieters nicht nachbilden.

1. Das Skript kontrolliert im Speicher das Profil und den erwarteten Fingerabdruck. Bei CA-Ausstellung kommen Aussteller, Vertrauenskette und Sperrprüfung hinzu.
2. Erst nach diesen Prüfungen öffnet Windows PowerShell 5.1 die PFX-Daten für das ausführende Konto nochmals mit `UserKeySet,Exportable`. Der Import erfolgt ohne `PersistKeySet`. Der Fingerabdruck muss erneut passen.
3. Der Zielschlüssel im Maschinenkontext bleibt nicht exportierbar. Der Code räumt das temporäre Objekt im `finally`-Block auf. Der Windows-Test bestätigte den Übergang in einen flüchtigen Test-CSP für beide Zertifikatsvarianten.

> **Verbleibendes Risiko**\
> Der temporäre Quellschlüssel kann im Windows-Benutzerprofil auf dem Datenträger liegen. Bei Prozessabbruch sind Reste möglich. Bei einem Verbot solcher Zwischenablagen ist diese Variante ungeeignet. Die produktive Speicherung und ihre ACLs müssen im Gast überprüft werden.

### Fachliche Abnahme

Nach `Install` einen Testjob auf beiden Computes ausführen. Danach `Rotate`, `Test`, `Rollback`, `Test`, erneut `Rotate` und `Test`. Für jeden Wechsel die erwarteten Fingerabdrücke, Rechnernamen und Ausführungsidentitäten festhalten. Bei AD CS zusätzlich die Seriennummern und Aktualität der Sperrliste prüfen. `Retire` ist ein eigenständiger, irreversibler Schritt nach erfolgreicher Abnahme.

Das aktualisierte Gastskript ist per SHA-256 gebunden. Auch beim Import der früheren ZIP wird genau diese Datei aus dem aktuellen Repository übernommen. Die übrigen 25 geprüften Laufzeitdateien bleiben unverändert.

Betriebsunterlagen · [Gastcode](https://github.com/slawak/hpc-azure/blob/main/src/guest/Certificates.ps1) · [Windows-Test](https://github.com/slawak/hpc-azure/blob/main/tests/WindowsPfx.Tests.ps1) · [Speicheroptionen von .NET](https://learn.microsoft.com/dotnet/api/system.security.cryptography.x509certificates.x509keystorageflags?view=netframework-4.8.1)

## 06 · Prüfergebnisse und Freigabe

Der [GitHub-Lauf 50455972587](https://github.com/slawak/hpc-azure/actions/runs/50455972587) prüfte die korrigierte Laufzeit. Alle drei Jobs bestanden. Das Repository enthält die Prüfungen zum Wiederholen. Kein Job erhielt Cloudzugang oder HPC-Installationsmedien.

| Prüffeld | Nachweis und Aussagegrenze |
|---|---|
| Terraform 1.11.4 | [Providerprüfung](https://github.com/slawak/hpc-azure/actions/runs/50455972587/job/155684507514) mit AzureRM 4.50.0. Alle drei Konfigurationen validiert. Vier Tests für das Grundmodul, einer für Infra und zwei für VisualStudio50 bestanden mit simulierten Providern. Eine leere Testsuite wird im Agentenmodul jetzt abgewiesen. |
| Agent und Verwaltung | 13 isolierte Testprozesse unter Linux. Darunter 41 Ablehnungsfälle der Vorprüfung, 19 Budgetabweichungen, 65 zusätzliche Policy-Fälle und 69 Fälle der Grundrichtlinie. Die 81 Provider-Aliase wurden gegen öffentliche Metadaten geprüft. |
| Ablauf und Sperren | Zwei simulierte Verwaltungsabläufe einschließlich fehlender, alter und falscher Workflowläufe, mehr Rechten als vorgesehen, geänderter Marker, unterbrochener Löschung und verbliebener Föderation. Kein echter Azure-Timer ausgeführt. |
| Windows und Linux | [Windows-2025-Prüfung](https://github.com/slawak/hpc-azure/actions/runs/50455972587/job/155684507675) mit PowerShell 5.1, CryptoAPI und echten temporären Zertifikaten. [Ubuntu](https://github.com/slawak/hpc-azure/actions/runs/50455972587/job/155684507783) mit PowerShell 7. Lokal zusätzlich 22 SQL-Batches mit ScriptDom und vier Terraform-Projektionstests. |
| Offene Prüfungen | Originale 8364-Installationsmedien und Authenticode, reale Azure-Rollen und Richtlinie, Budgetversand, Löschdauer, SQL-Anmeldung, Domänenbeitritt, CA-Ausstellung, Maschinen-ACLs, Silent Setup und HPC-Job. |

### Freigabekriterien im eigenen Abonnement

1. **Leere Gruppe.** 60 Minuten vorbereiten, ohne Freigabe den Rechner schließen. Activity Log und `VerifyCleanup` auf einem getrennten Rechner prüfen. Verbleibende Kontrollobjekte entfernen.
2. **Erster Cluster.** Aktuelle Kosten und Rechte prüfen, für maximal sechs Stunden neu planen. Runner nach dem Versuch stoppen. Beide Löschzweige im Ausführungsverlauf sowie das Fehlen der Laborgruppe und Föderation nachweisen. Frühzeitig manuell eingreifen, wenn die Löschung stockt.
3. **Abschluss.** Letzte Prüfung mit `controlRemaining = False` und null direkten Agentenrollen dokumentieren. Private Zustände und Schlüssel sicher entfernen. Spätere Kostenbuchungen kontrollieren.

Betriebsunterlagen · [Schrittfolge](https://github.com/slawak/hpc-azure/blob/main/agent/VisualStudio50.md) · [Abnahme der Rollen](https://github.com/slawak/hpc-azure/blob/main/agent/docs/Abnahme.md) · [Abnahme von HPC und AD CS](https://github.com/slawak/hpc-azure/blob/main/docs/Abnahme.md)
