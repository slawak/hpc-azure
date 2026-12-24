# Welche Rechte erhält der Agent in Lauf 08?

Der Betreiber gibt dem Agenten für `McmStandard24` genau eine frisch markierte Ressourcengruppe. Die [Anleitung zur Freigabe](Access.md) führt durch Einrichtung, Audit und Entzug. [Guard.ps1](Guard.ps1) erstellt die Azure-Rolle und die Richtlinie. Die Skripte für Terraform und die Gäste laufen später mit dem eingeschränkten Dienstprinzipal.

**Das Labor ist vollständig unter Kontrolle des Agenten.** Managed Run Command erlaubt administrative Skripte auf allen sieben VMs, einschließlich DC01, CA01 und CM01. Deshalb gehören ausschließlich kurzlebige Testdaten, Schlüssel und Konten in dieses Labor. Keine Vertrauensstellung, Produktionszertifikate oder Verbindung zu anderen Netzen einrichten.

## Unterschiede in Lauf 10

Für [Lauf 10](Access.md#lauf-10) bleiben die 36 Aktionen der Standardrolle unverändert. Die Richtlinie bindet zusätzlich die ermittelte Image-Version und die beiden D2s-v5-VMs CL01 und OPS01. Die erlaubten neun Namen und VM-Größen ergeben 28 vCPUs. Die Netzprüfung erwartet 23 Regeln. Der Betreiber prüft die bestehende Gruppe `rg-hpc-test-probe` als Negativziel. Die Laborgruppe trägt `hpcRun=10` und `hpcCleanup=Agent`. Der Agent baut Arbeitsressourcen selbst ab. Bei seinem Ausfall muss die Aufsicht manuell eingreifen. Es gibt keine Steuergruppe und keinen Timer. Die folgenden Abschnitte beschreiben den Ablauf für Lauf 08.

## 1. Was Azure durchsetzt

Die [benutzerdefinierte Rolle](https://learn.microsoft.com/azure/role-based-access-control/custom-roles-rest) und die Policy werden im Abonnement definiert. Die Rolle ist nur für `rg-hpcmcm08-<acht Zeichen der Lease-ID>` zuweisbar. Der Betreiber weist beide Objekte nur dieser Gruppe zu. Jede neue Lease erhält eigene Objekt-IDs.

Bei [manuellem Abbau](Access.md#manueller-abbau) entfallen die Löschrechte für VMs, Datenträger und Netzwerkobjekte. Nur abgeschlossene Run-Command-Objekte räumt der Agent selbst auf. Der Betreiber prüft die vorhandene Probegruppe statt der Löschautomatik. Die folgende Tabelle beschreibt den Standardablauf mit Zeitgeber.

| Bereich | Erlaubter Umfang |
| --- | --- |
| [Gruppe](https://learn.microsoft.com/azure/role-based-access-control/permissions/management-and-governance) | Gruppe und Ressourcenliste lesen. Der Betreiber und der separate Timer kontrollieren den Abbau. |
| [Compute](https://learn.microsoft.com/azure/role-based-access-control/permissions/compute) | VMs, Managed Run Commands und Datenträger lesen, schreiben und löschen. Zusätzlich Instanzstatus lesen und VMs neu starten. |
| [Netzwerk](https://learn.microsoft.com/azure/role-based-access-control/permissions/networking) | VNet, Subnetz, Netzwerkkarten, NSG, NAT Gateway und öffentliche IP lesen, schreiben und löschen. Nur die zugehörigen fünf `join/action`-Operationen. |

`Get-McmAgentActions` enthält 36 einzelne Operationen ohne Wildcards oder Datenzugriffe. Der Agent kann weder Gruppen erstellen oder löschen noch Berechtigungen, Sperren, Richtlinien, den Timer oder Providerregistrierungen ändern. Die Rolle enthält keine Rechte zur Verwaltung von Storage Accounts, Azure SQL, VM-Erweiterungen oder Bastion. Für SQL Server auf SQL01 und CM01 gelten die Administratorrechte im Gast.

Die [Deny-Policy](https://learn.microsoft.com/azure/governance/policy/concepts/effect-deny) beschränkt die Compute- und Netzwerkobjekte der Gruppe. Sie gilt bei deren Anlage und Änderung auch für den Betreiber.

| Objekt | Geprüfte Vorgaben |
| --- | --- |
| VMs | Ausschließlich die sieben Namen mit Laborpräfix in `swedencentral`. DC01 und CA01 je D2s v5, CM01 und SQL01 je D4s v5, HN01 und beide Compute-Knoten je D4as v7. Zusammen 24 vCPUs. |
| VM-Einstellungen | Microsoft Windows Server `2025-datacenter-g2`, Trusted Launch, Secure Boot, vTPM, keine Managed Identity. Passender Computername, Rollen-Tag, Controller und genau eine zugeordnete Netzwerkkarte. Die Policy bindet die Image-SKU. Die genaue Buildversion gehört zusätzlich in die Bereitstellungsprüfung. |
| Gastverwaltung | Die VM-Konfiguration darf Azure-VM-Agent, automatische Updates und Erweiterungsvorgänge nicht explizit abschalten. Managed Run Commands müssen unter einer der sieben VMs liegen und mit `hpc-` beginnen. Ihr Skriptinhalt bleibt frei wählbar. |
| Datenträger | Standard SSD LRS. OS-Datenträger mit festen Namen und 128 GiB, bei CM01 256 GiB. Nur DC01 darf die eigene leere 32-GiB-Datenplatte an LUN 0 ohne Hostcache anbinden. Für diese Platte sind öffentlicher Zugriff und Netzwerkzugriff deaktiviert. |
| [Netz](../../infra/network.tf) | Ein VNet `10.77.0.0/16`, Subnetz `hpc` mit `10.77.0.0/24`, Standard-Outbound aus, keine Peerings. Feste private IPs. Keine öffentliche IP an einer Netzwerkkarte. Als öffentlicher Ausgang ist eine statische Standard-IP für NAT vorgesehen. |
| [Netzwerksicherheitsgruppe](../../infra/security.tf) | 17 Regeln. Die Policy prüft Namen, Richtung, Aktion, Protokoll, Priorität, Adressen und Ports. Einzelne untergeordnete Regelressourcen sind gesperrt. |
| Markierung | `purpose`, `lab_id` und `build` für VMs, Netzwerkkarten, VNet, NSG, NAT, öffentliche IP und AD-Datenträger. Die Lease-Tags auf der Gruppe bleiben dem Betreiber vorbehalten. |

## 2. Wie die Freigabe geprüft wird

1. `Prepare` liest die Gruppenmarkierungen und prüft die [Löschautomatik](../../infra/Lease.ps1). Die Gruppe muss leer sein. Bekannte Zugriffsobjekte des Laufs sind zulässig.
2. [Die gemeinsame Prüfung](../../../agent/access/Access.Lifecycle.ps1) liest Definitionen und Zuweisungen zurück. Unerwartete Aktionen, abweichende Policyregeln, Ausnahmen für diese Zuweisung und unvollständige Listen stoppen die Freigabe.
3. Bei einer neuen Policy-Zuweisung wartet das Skript fünf Minuten auf die [Verteilung in Azure](https://learn.microsoft.com/azure/governance/policy/how-to/get-compliance-data#evaluation-triggers). Es prüft anschließend die Konfiguration erneut. Der Betreiber versucht, eine leere, unverbundene NSG mit verbotenem Namen zu erstellen. [Der ARM-Client](../../../agent/access/Access.Arm.ps1) akzeptiert ausschließlich HTTP 403 mit `RequestDisallowedByPolicy` und der erwarteten Zuweisungs-ID als Nachweis.
4. Erst danach legt das Skript die Rollenzuweisung an und prüft die direkten Zuweisungen des Dienstprinzipals im ausgewählten Abo. Erst nach den weiteren Kontrollen gibt der Betreiber das Anmeldezertifikat frei. Bei einem Abbruch nach der Probe die Hinweise in [Access.md](Access.md) beachten.
5. `Audit` prüft die Konfiguration lesend. `Revoke` entzieht die bekannte Zuweisung auch nach Ablauf der Lease. Die Richtlinie bleibt bis zur Löschung der Laborgruppe aktiv. `Cleanup` entfernt anschließend die Definitionen im Abo.

## 3. Wo zusätzliche Kontrollen nötig sind

- **Netzwerkbindung.** Terraform legt NSG, NAT und Subnetz getrennt an und löst die Verknüpfungen beim Abbau. Die Policy prüft vorhandene Verweise, lässt fehlende Bindungen aber zu. Ein Agent mit Schreibzugriff auf das Subnetz kann die NSG lösen. [Planprüfung](../terraform/CheckPlan.ps1) und [Abruf des Ist-Zustands](../terraform/CheckAzure.ps1) kontrollieren den vollständigen Zielzustand zu einzelnen Zeitpunkten. Für eine durchgehend erzwungene Filterung müsste der Betreiber das Netz getrennt verwalten und dem Agenten diese Schreibrechte entziehen.
- **Abfluss von Daten.** Webzugriffe über TCP 80 und 443 erreichen öffentliche Ziele. NSGs erlauben keine Beschränkung auf einzelne Download-Domains. [Run Command](https://learn.microsoft.com/azure/virtual-machines/windows/run-command-managed) kann frei gewählte Gastbefehle starten. Auch ausgehender Verkehr kann Kosten erzeugen. Die Anzahl der VM-Namen begrenzt weder das Datenvolumen noch die Kosten durch wiederholte Bereitstellungen.
- **Zeitgrenze.** Die Policy verweigert unterstützte Compute- und Netzwerkschreibvorgänge ab 15 Minuten vor dem Löschtermin. Dies beendet keine laufenden Prozesse und blockiert Lese-, Lösch- oder Neustartaktionen nicht zuverlässig. Ein bereits ausgestelltes Token kann weiter gültig sein. [RBAC-Änderungen](https://learn.microsoft.com/azure/role-based-access-control/troubleshooting#role-assignment-changes-are-not-being-detected) benötigen Zeit. Den regulären Abbau rechtzeitig beginnen und Entzug sowie tatsächliche Löschung prüfen.
- **Weitere Berechtigungen.** Der Rollenumfang setzt eine neue Identität ohne zusätzliche Rechte voraus. Die Prüfungen beziehen sich auf das gewählte Abo und die überprüfbaren Verzeichnisobjekte. Neue externe Zuweisungen oder Ausnahmen darf der Betreiber während des Laufs nicht erteilen.

## 4. Prüfungen vor dem ersten Azure-Lauf

[Der lokale Test](../../tests/McmGuard.Tests.ps1) verwendet ein vereinfachtes Modell der [Policy-Ausdrücke](https://learn.microsoft.com/azure/governance/policy/concepts/definition-structure-policy-rule). Er simuliert ARM-Antworten und prüft zulässige Anfragen, gezielte Änderungen, eine fehlgeschlagene Probe, Rechteänderungen und den Entzug. Der zweite Aufruf liest optional den [Alias-Katalog](https://learn.microsoft.com/azure/governance/policy/concepts/definition-structure-alias) und die angebotenen API-Versionen mit der Azure CLI des Betreibers. `$account` stammt aus der [Einrichtung](../../infra/README.md).

```powershell
./mcm/tests/McmGuard.Tests.ps1
./mcm/tests/McmGuard.Tests.ps1 -CheckAliasesInSubscription $account.SubscriptionId
```

Im ersten Azure-Test müssen zusätzlich die Annahme der Definitionen, die echte Ablehnung durch die erwartete Policy sowie ein vollständiges Apply und Destroy unter dieser Rolle gelingen. Besonders prüfen, wie der Provider verschachtelte [Arrays](https://learn.microsoft.com/azure/governance/policy/how-to/author-policies-for-arrays), optionale Felder und die nachträgliche DC-Datenträgerzuordnung übermittelt. Bei einer Abweichung die konkrete Aktion, Ressourcen-ID und API-Version prüfen. Die Rolle auf den erforderlichen Vorgang beschränkt halten.
