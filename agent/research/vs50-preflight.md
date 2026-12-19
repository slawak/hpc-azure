# Persönliches Visual-Studio-Guthaben vor dem HPC-Test prüfen

Stand 19. Dezember 2026. Der Standardlauf in West Europe benötigt **10 freie vCPUs der Familie Dsv5** und mindestens ebenso viele freie regionale vCPUs. Für sechs Stunden ergibt die Planung **11,87 USD** einschließlich Reserven. Wenn auch nur eine Voraussetzung fehlt, stoppt die Vorprüfung. Ein fehlgeschlagener Test entzieht bereits bestehende Berechtigungen nicht.

## Was die Person mit dem Abonnement bestätigen muss

1. Im Azure-Portal das richtige Verzeichnis und das isolierte Abonnement wählen. Angebotsnummer, persönliche Berechtigung für Entwicklung und Tests, monatlich 50 USD, Währung USD und den Tag der nächsten Gutschrift prüfen. Den Agenten ausschließlich für eigene Tests verwenden. Dritte erhalten keinen Zugang zu diesem persönlichen Vorteil.
2. Restguthaben kontrollieren. Noch nicht verbuchte Kosten und andere geplante Ausgaben abziehen. Nur den danach verfügbaren Betrag mit `-RemainingUsd` an [New-AgentAccess.ps1](../access/New-AgentAccess.ps1) übergeben. `-OfferConfirmed` bestätigt die manuelle Prüfung. Wenn die Daten fehlen oder sich vor der Freigabe ändern, anhalten und mit aktuellen Werten neu planen.
3. Die [Ausgabengrenze](https://learn.microsoft.com/en-us/azure/cost-management-billing/manage/spending-limit) aktiviert lassen. Sie gilt für das Abonnement, umfasst nicht jede mögliche Zusatzleistung und kann beim Erschöpfen des Guthabens auch den laufenden Versuch unterbrechen. Einen separaten Termin für Abbau und Nachkontrolle festlegen.

| Manuell geprüftes Angebot | Erwartete `subscriptionPolicies.quotaId` |
|---|---|
| [Visual Studio Professional, MS-AZR-0059P](https://azure.microsoft.com/en-us/pricing/offers/ms-azr-0059p/) | `MSDN_2014-09-01` |
| [Visual Studio Test Professional, MS-AZR-0060P](https://azure.microsoft.com/en-us/pricing/offers/ms-azr-0060p/) | `MSDNDevTest_2014-09-01` |

Die [Microsoft-Tabelle](https://learn.microsoft.com/en-us/azure/cost-management-billing/costs/understand-cost-mgt-data) ordnet mehrere Angebote derselben Quoten-ID zu. Darunter sind Visual Studio Enterprise und verbrauchsbasierte Dev/Test-Angebote. **Die Quoten-ID belegt weder das konkrete Angebot noch den Saldo.** Der Code akzeptiert nur die beiden Tabellenwerte sowie die ausdrückliche Bestätigung. Bei unbekannter ID oder Widerspruch den Abonnementtyp mit Microsoft klären und die Liste erst nach belegter Änderung und Test anpassen. Es gibt keinen automatischen Wechsel des Tarifs oder der Region.

## Prüfungen durch den Administrator

[VS50.Preflight.ps1](../access/VS50.Preflight.ps1) ruft über [Access.Arm.ps1](../access/Access.Arm.ps1) ausschließlich lesende ARM-Operationen auf. Der Administrator braucht Lesezugriff auf Abonnement, Ressourcenanbieter, Regionen, Compute-SKUs und Compute-Auslastung. Der Agent braucht dafür keine Rechte auf Abonnementebene. Fehler bei Authentifizierung, fehlende Daten, unvollständige Kontingente oder nicht unterstützte Werte blockieren die Freigabe.

| Prüfung | Anforderung und Quelle |
|---|---|
| [Abonnement](https://learn.microsoft.com/en-us/rest/api/resources/subscriptions/get?view=rest-resources-2022-12-01) | Ausgewählte Subscription-ID und Tenant-ID, Zustand `Enabled`, bekannte Quoten-ID, `spendingLimit = On`. Auch `CurrentPeriodOff` führt zum Abbruch. |
| [Anbieter](https://learn.microsoft.com/en-us/azure/azure-resource-manager/management/resource-providers-and-types) und [Region](https://learn.microsoft.com/en-us/rest/api/resources/subscriptions/list-locations?view=rest-resources-2022-12-01) | `Microsoft.Compute`, `Microsoft.ManagedIdentity`, `Microsoft.Network`, `Microsoft.Sql` und `Microsoft.Logic` müssen bereits registriert sein. Gewählte Region und Abonnement müssen `westeurope` unterstützen. |
| [Compute-Katalog](https://learn.microsoft.com/en-us/rest/api/compute/resource-skus/list?view=rest-compute-2021-07-01) | Pro geplanter Größe genau ein Eintrag für regionale VMs der [Dsv5-Serie](https://learn.microsoft.com/en-us/azure/virtual-machines/sizes/general-purpose/dsv5-series), zwei oder vier vCPUs, Generation 2 und kein Ausschluss von [Trusted Launch](https://learn.microsoft.com/en-us/azure/virtual-machines/trusted-launch-faq). Standortbeschränkungen sperren die Freigabe. Reine Zonenbeschränkungen sind erlaubt, weil Terraform keine Zone anfordert. Nur Folgeseiten am selben Azure-ARM-Pfad, höchstens 25 Seiten. |
| [Verbrauch und Limits](https://learn.microsoft.com/en-us/rest/api/compute/usage/list?view=rest-compute-2025-04-01) | Jeweils `limit − currentValue` für `cores` und `standardDSv5Family` gegen den Gesamtbedarf prüfen. Falls `virtualMachines` gemeldet wird, müssen zusätzlich vier VM-Plätze frei sein. Es wird keine Erhöhung beantragt. |

Die [vCPU-Kontingente](https://learn.microsoft.com/en-us/azure/virtual-machines/quotas) reservieren keine Kapazität. [SKU-Verfügbarkeit](https://learn.microsoft.com/en-us/azure/azure-resource-manager/templates/error-sku-not-available), Image-Version, Azure SQL, Netzwerkkontingente und übergeordnete Richtlinien können eine Bereitstellung weiterhin verhindern. Fehlgeschlagene Versuche können bereits Kosten verursachen. Bei knappem Kontingent kann ein administrativ geprüfter Plan mit vier D2s v5 den Bedarf auf acht vCPUs senken. Für HN01 bleiben dann nur 8 GiB RAM. Die Eignung für den eigenen HPC-Test muss geprüft werden.

## Rechenweg für den Standardlauf

Die Werte sind eine lokale Planung in USD. Die [Azure Retail Prices API](https://learn.microsoft.com/en-us/rest/api/cost-management/retail-prices/azure-retail-prices) liefert öffentliche Preise. Für die VM-Kalkulation werden volle Windows-Listenpreise angesetzt, auch wenn für berechtigte Entwicklungstests der günstigere Linux-Tarif gelten kann. Die Kalkulation setzt weder Rabatte noch ein vorhandenes Guthaben automatisch voraus. Die Vorprüfung sendet keine Daten an den Preisdienst.

| Posten | Annahme aus Terraform und öffentlichen Listenpreisen | USD je Stunde im Modell |
|---|---|---:|
| [Windows-VMs](../../infra/compute.tf) | DC01, CN01, CN02 je [D2s v5](https://prices.azure.com/api/retail/prices?%24filter=armRegionName%20eq%20%27westeurope%27%20and%20armSkuName%20eq%20%27Standard_D2s_v5%27) für 0,207. HN01 als [D4s v5](https://prices.azure.com/api/retail/prices?%24filter=armRegionName%20eq%20%27westeurope%27%20and%20armSkuName%20eq%20%27Standard_D4s_v5%27) für 0,414 | 1,035 |
| [Azure SQL](../../infra/sql.tf) | Sieben einzelne [Standard-DTU-Datenbanken](https://prices.azure.com/api/retail/prices?%24filter=armRegionName%20eq%20%27westeurope%27%20and%20productName%20eq%20%27SQL%20Database%20Single%20Standard%27). Tagespreise von 3 × 0,4839 für S0, 3 × 0,9677 für S1 und 1 × 4,8387 für S3 ergeben zusammen rund 0,3831 USD pro Stunde | 0,40 |
| [Standard SSD LRS](https://azure.microsoft.com/en-us/pricing/details/managed-disks/) | Vier OS-Datenträger bis 128 GiB (E10 zu 9,60 USD/Monat) und ein AD-Datenträger mit 32 GiB (E4 zu 2,40 USD/Monat). Zusammen rund 0,056 USD pro Stunde bei 730 Stunden im Monat, mit Reserve für Operationen | 0,08 |
| [Netzwerk](../../infra/network.tf) | [NAT Gateway Standard](https://azure.microsoft.com/en-us/pricing/details/azure-nat-gateway/) 0,045, [öffentliche IPv4](https://azure.microsoft.com/en-us/pricing/details/ip-addresses/) 0,005, [Private Endpoint](https://azure.microsoft.com/en-us/pricing/details/private-link/) 0,01 plus Reserve für Private DNS | 0,07 |

Das Modell rundet 1,585 auf **1,59 USD pro Stunde** auf. Es addiert zur geplanten Dauer 30 Minuten für den Abbau, schlägt 10 % auf und reserviert weitere 0,50 USD für variable Kosten. Auf ganze Cent aufgerundet ergibt `1,59 × (6 + 0,5) × 1,10 + 0,50` den Prüfwert **11,87 USD**. Der Code verlangt eine Laufzeit von 60 bis 360 Minuten, ein Limit pro Lauf von 1 bis 12 USD und ein angegebenes Restguthaben von 0,01 bis 50 USD. Der Prüfwert muss in beide Beträge passen.

**Das ist keine Kostengarantie.** Größere OS-Images, Windows-Updates, große Installationspakete, Datenverkehr, Storage-Operationen, Logic-Apps-Aktionen, Steuern, Zusatzdienste, wiederholte Builds oder verzögerter Abbau können die Reserven aufbrauchen. Schon 12 GB über das NAT Gateway kosten bei 0,045 USD/GB rund 0,54 USD zusätzlich. Bei umfangreichen Downloads entsprechend kürzer planen oder den Test aussetzen. Aktuelle Preise vor dem Aufbau im [Azure-Preisrechner](https://azure.microsoft.com/en-us/pricing/calculator/) kontrollieren. Das [Monatsbudget](vs50-budget.md) warnt zeitversetzt. Nach jedem Versuch Ressourcen und Abrechnung prüfen, bevor ein weiterer Lauf freigegeben wird.

## Reproduzierbare lokale Prüfung

Aus dem Repository-Stamm mit PowerShell 7.4 oder neuer ausführen.

```powershell
pwsh -NoProfile -File ./agent/tests/VS50Preflight.Tests.ps1
```

[Die Tests](../tests/VS50Preflight.Tests.ps1) nutzen die echte ARM-URL-Erzeugung und ersetzen HTTP durch synthetische Antworten. Sie prüfen beide Quoten-IDs, Preisgrenzen, Abonnementzuordnung, Anbieterregistrierung, Folgeseiten, SKU-Eigenschaften und fehlende Kapazität im Kontingent. Es werden weder Anmeldedaten noch eine echte Subscription verwendet. Die tatsächliche Verfügbarkeit kann nur der Administrator am Zielabonnement prüfen.
