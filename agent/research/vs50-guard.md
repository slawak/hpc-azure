# Engere Grenzen für das Visual-Studio-Labor

[Abgleich für AzureRM 5.16.0](v5-policy.md) · [Betriebsanleitung](../VisualStudio50.md)

Das Profil `VisualStudio50` ergänzt die [Grundregeln für Infra](guard.md). Der [Regelgenerator](../access/VS50.Guard.ps1) kopiert den vollständigen Regelbaum und fügt weitere Ablehnungsbedingungen hinzu. [Get-PolicyBodies](../access/Access.Model.ps1) erzeugt daraus die Zuweisung für genau eine Ressourcengruppe. Der bestehende Prüffall für die verbotene Test-NSG bleibt erhalten. Der Agent soll weder die Zuweisung noch die Richtlinie ändern können.

## Was zusätzlich eingeschränkt ist

| Objekt | Geprüfte Eigenschaften |
|---|---|
| Vier VMs | Der Administrator legt für jeden der vier Namen genau eine Größe aus `Standard_D2s_v5` oder `Standard_D4s_v5` fest. Eine bei einer anderen VM erlaubte Größe lässt sich nicht übernehmen. Der Windows-Computername muss zur VM passen. Trusted Launch, Secure Boot und vTPM werden verlangt. |
| Betriebssystem | Je VM nur `os-<labId>-<host>` mit `FromImage` und `StandardSSD_LRS`. Der reguläre Aufbau übernimmt die Größe aus dem Windows-Image. Für ausgewiesene Größen gilt ein Maximum von 128 GiB. |
| AD-Daten | Als fünfte Disk ist ausschließlich `disk-<labId>-adds` vorgesehen. Sie muss leer erstellt werden, 32 GiB groß sein und `StandardSSD_LRS` verwenden. [DenyAll](https://learn.microsoft.com/azure/virtual-machines/disks-restrict-import-export-overview) und deaktivierter öffentlicher Zugriff beschränken den Import und Export. Für die automatischen OS-Disks gelten die Plattformvorgaben. Der Agent erhält kein Recht zum Erstellen eines Disk-Exportlinks. |
| Netzwerkkarten | Je VM genau eine NIC mit übereinstimmendem Namen und vollständiger Ressourcen-ID in der Laborgruppe. Nur das Subnetz `hpc` ist dafür zulässig. Keine IP-Weiterleitung, direkt angehängte NSG oder Verknüpfungen zu Load-Balancer-, Application-Gateway- oder Anwendungssicherheitsgruppen. |
| Private Endpoint | Die fünfte NIC `nic-<labId>-sql` wird vom SQL-Endpunkt im Subnetz `sql-endpoint` erzeugt. Eine einzige IP-Konfiguration mit `10.77.1.10`. Den [NIC-Namen](https://learn.microsoft.com/azure/private-link/manage-private-endpoint) setzt der angepasste Terraform-Code bereits beim Erstellen. |
| Netz | Adressraum `10.77.0.0/16`, zwei feste Subnetznamen. Zugeordnete NSGs und NAT-Gateway müssen zur jeweiligen Rolle und Gruppe gehören. Sowohl Subnetzdefinitionen im VNet als auch separate Subnetz-Updates werden geprüft. Der standardmäßige Internetzugang muss ausdrücklich deaktiviert sein. Im SQL-Subnetz muss `NetworkSecurityGroupEnabled` gesetzt sein. Keine Freigabe für andere Subscriptions des Tenants, externen Routingtabellen, Dienstendpunkte, Subnetzdelegationen, zusätzlichen öffentlichen NAT-Präfixe oder explizit gebuchten DDoS-Optionen. |
| Datenbanken | Die sieben Größen aus der Grundregel bleiben bestehen. Die SQL-Datenbanken verlangen lokale Sicherungsredundanz. Zonenredundanz, eine Quelldatenbank und besondere Erstellungsmodi für Kopien oder Wiederherstellungen sind gesperrt. Die Systemdatenbank `master` bleibt ausgenommen. |

Die Namen von Disks und NICs begrenzen die gleichzeitig zulässigen Objekte in der Laborgruppe. Das [Arbeitsverzeichnis](../access/Initialize-AgentWorkspace.ps1) muss mit der passenden Edition neu erzeugt werden. Der ursprüngliche Terraform-Code überlässt die Namen der OS-Disks und der privaten Endpunkt-NIC teilweise der Plattform. Bereits bestehende Labs lassen sich daher nicht sicher umetikettieren.

## Prüfung und Restgefahren

Vom Repository-Stamm aus lassen sich die lokalen Prüfungen und bei Bedarf ein lesender Aliasabgleich im administrativen Azure-Kontext starten.

```powershell
./agent/tests/VS50Guard.Tests.ps1
# Optional nach Auswahl der richtigen Subscription im Admin-Kontext
./agent/tests/VS50Guard.Tests.ps1 -CheckAliasesInSubscription $subscriptionId
```

Der [Test](../tests/VS50Guard.Tests.ps1) verwendet den Auswerter der Grundrichtlinie und prüft 79 weitere Fälle einschließlich der tatsächlichen Übergabe an den Generator der Richtlinienzuweisung, falscher Ressourcen-IDs sowie fremder Subnetz-, NIC- und Plattenzuordnungen. Alle lokalen Fälle bestanden. Die erzeugte Regel bestand die Prüfung gegen das [Microsoft-Schema](https://schema.management.azure.com/schemas/2020-10-01/policyDefinition.json). Die 91 verwendeten Provider-Aliase wurden in [öffentlichen Aliasdaten](https://policyalias.mats.codes/) gefunden. Der CLI-Abgleich lief mit diesen Daten gegen eine simulierte CLI.

Die generierte Regel enthält 216 Vergleichsbedingungen und 52 Funktionsaufrufe. Das Array der VM-Netzwerkkarten nutzt mit einer Längenprüfung und vier Knotenzuordnungen genau fünf [Field-Count-Ausdrücke](https://learn.microsoft.com/azure/governance/policy/concepts/definition-structure-policy-rule#policy-rule-limits). Das ist die Obergrenze für dieses Array. Bei Änderungen auch [verschachtelte Felder](https://learn.microsoft.com/azure/governance/policy/how-to/author-policies-for-arrays) und die tatsächliche Wirksamkeit auf PUT und PATCH prüfen. Die lokale Simulation kann keine abweichenden API-Versionen, ausgelassenen Felder, Azure-internen Schreibvorgänge oder Namensnormalisierungen nachweisen. Beim ersten Versuch insbesondere die VM-Erstellung mit ihrer OS-Disk, das Anhängen der AD-Platte und den automatisch erzeugten Private Endpoint kontrollieren.

**Keine harte Kostengrenze.** Der Kontrollbereich umfasst regionale ARM-Ressourcen. Ausgehender Datenverkehr über NAT, wiederholte Bereitstellungen, Aufbewahrung, Laufzeit und Gastaktivitäten können weiter Kosten auslösen. Subnetzzuordnungen dürfen bei Erstellung und Abbau zeitweise fehlen. Eine fehlende Bindung oder geänderte interne NSG-Regeln können daher auch bei gültiger Policy die Isolation innerhalb des Labors schwächen. Netzwerkzugriffe zusätzlich prüfen. Die Schreibberechtigung auf VMs bleibt funktional eine administrative Berechtigung bis in die Testdomäne und zur optionalen CA. Keine produktiven Daten, Peering-Verbindungen oder zusätzlichen Rechte in dieses Labor einbringen.
