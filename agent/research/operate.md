# Vier VM-Zuweisungen für ein vorhandenes HPC-Labor

Das Profil `Operate` ist für die Weiterentwicklung von Zertifikatswechsel, Jobtests und Wiederanlauf in einer **separat aufgebauten Wegwerfdomäne** bestimmt. Es setzt ein bereits geprüftes Labor mit vier Azure-VMs voraus. Ein vom Agenten zuvor als `Infra` eingerichteter Bestand hat eine andere Vertrauensgeschichte. Ein späterer Rollenwechsel kann abgeflossene Schlüssel, SQL-Rechte und Änderungen an den Gästen nicht rückgängig machen.

## Tatsächliche Reichweite

Der Betreiber hält den Terraform-State, den SQL-Administrator und den eigenen Azure-Zugang getrennt. Die [Rollenliste](../access/Operate.actions.json) wird an vier einzelnen VM-Ressourcen zugewiesen. Die sechs Rechte umfassen das Lesen der VM-Daten und des [Laufzeitstatus](https://learn.microsoft.com/en-us/azure/role-based-access-control/permissions/compute), Neustart sowie Lesen, Schreiben und Löschen von [Managed Run Commands](https://learn.microsoft.com/en-us/azure/virtual-machines/windows/run-command-managed). Neue Azure-VMs, Netzwerkänderungen, Rollenzuweisungen und direkte SQL-Administration gehören nicht dazu.

**Der Agent erhält trotzdem administrative Kontrolle über alle vier Gäste.** Beliebige Befehle auf DC01 unter SYSTEM können den gesamten Forest und gegebenenfalls die Online-CA kontrollieren. Auf HN01 kann der Agent die Managed Identity des Heads und damit dessen SQL-Berechtigungen nutzen. Auch private HPC-Schlüssel, Dienstkonten, Daten und erreichbare Netzwerkziele sind betroffen. Die Befehlsauswahl im Skript schützt gegen versehentliche Fehlbedienung. Wer nur Ergebnisse lesen oder vorab definierte Jobs auslösen soll, braucht einen separaten Dienst mit enger Schnittstelle und darf keine dieser Run-Command-Schreibrechte erhalten.

## Einmalige Übergabe durch den Betreiber

Die folgenden Aufrufe erfolgen aus dem Unterverzeichnis `agent` und verwenden absolute Pfade zum jeweiligen Labor.

1. Im vertrauenswürdigen Labor des mitgelieferten Git-Standes die Infrastruktur bereitstellen. `Domain`, optional `CaTest`, dann `Install` und `Test` mit den bisherigen Skripten ausführen. Die Übergabe erfordert einen stabilen Status `v1`, `v2` oder `done`. Alle weiteren Steuerprozesse stoppen.
2. Mit `-ExistingLabId` die Rechte vorbereiten und die öffentliche Datei `agent.json` für exakt diesen Lauf verwenden. Vier VM-IDs, die Identität von HN01, das Abonnement und die Gruppe müssen übereinstimmen. Das administrative `control.json` bleibt beim Betreiber.
3. In der eigenen geschützten Umgebung den [Export](../access/Export-OperatorHandoff.ps1) ausführen. Den Pfad des bereits vorhandenen, exklusiv zugänglichen Elternverzeichnisses einsetzen. Das Ziel muss neu sein und außerhalb beider Git-Arbeitsverzeichnisse liegen. Anmeldedaten niemals über Kommandozeilenargumente übergeben.

```powershell
./access/Export-OperatorHandoff.ps1 -Manifest /private/control/agent.json `
    -Repository /trusted/hpc-azure-ad -Handoff /private/transfer
```

Der Export liest [Terraform-Outputs](https://developer.hashicorp.com/terraform/cli/commands/output) einmal im Speicher. `output -json` enthält auch als sensibel markierte Werte im Klartext. Keine Debug-, Trace- oder Transkriptaufzeichnung aktivieren. Vorhandene Administratorzugänge ausschließlich auf dem Betreiberrechner nutzen. Die Skripte oder Provider eines vom Agenten veränderten Arbeitsverzeichnisses dort niemals ungeprüft ausführen.

| Enthalten | Bewusst ausgeschlossen |
|---|---|
| Ausgewählte Laborfelder, VM-IDs, lokale IPs und Identitätsbindung | Terraform-State, Pläne, Provider, Azure-CLI-Cache, OAuth-Token |
| `setup_password`, `job_password`, `pfx_password` | DC-/VM-Administrator-, DSRM- und Beitrittskennwörter |
| Reduziertes Zustandsjournal, HPC-Transportpins, erforderliche verschlüsselte PFX-Dateien, öffentliche CA-Belege | Private CA-Schlüssel, nicht abgeschlossene Anträge, Ereignisprotokolle und Bereitstellungsdaten |

**Das Übergabeverzeichnis ist ein Geheimnis.** Die Datei `operator.json` enthält drei Klartextkennwörter, darunter das PFX-Kennwort. Nur verschlüsselt, authentisiert und direkt auf ein geschütztes Laufwerk des dedizierten Runners übertragen. Keine GitHub-Artefakte, Caches oder Repository-Dateien dafür verwenden. Das Verzeichnis und `checkpoint` müssen unter Linux Berechtigungen `0700` haben, die Dateien `0600`. Windows-Exporte erhalten eine geschützte ACL für den aktuellen Benutzer und SYSTEM. Den ursprünglichen Controller ab jetzt stilllegen und keinen zweiten Export parallel verwenden.

## Betrieb auf einem isolierten Linux-Runner

Ein frisches, geprüftes Exemplar des Labor-Repositories ohne State, Provider oder `.lab` bereitstellen. Den geheimen Transfer und das Labor auf demselben lokalen Dateisystem halten. Im freigegebenen GitHub-Environment wird die [Sitzung](login.md) mit einem eigenen Agentenkonto gestartet.

```powershell
./access/Connect-Agent.ps1 -Manifest /run/private/agent.json -Run {
    ./access/Invoke-OperatorLab.ps1 -Manifest /run/private/agent.json `
        -Repository /run/private/hpc-azure-ad -Handoff /run/private/transfer -Action Test
}
```

Der [Adapter](../access/Invoke-OperatorLab.ps1) stellt dem ursprünglichen Controller ausschließlich den erwarteten Aufruf `terraform -chdir=…/infra output -json` als lokale Funktion bereit. Ein echter Terraform-Aufruf wird dafür nicht benötigt. Der Controller verwendet bei der Prüfung der echten VM-IDs und beim Ausführen der Jobs die föderierte Azure-Sitzung.

Beim ersten Aufruf verschiebt das Skript das exportierte Journal samt Schlüsseln in `.lab/<lab_id>`. Danach bleiben **dieses** Verzeichnis und `transfer/operator.json` gemeinsam auf dem geschützten Laufwerk. Den Zustand beim Wechsel des Runners als eine Einheit übernehmen und die alte Instanz sperren. Der lokale SHA-256-Abgleich verhindert Verwechslungen, bietet jedoch weder Manipulationsschutz gegenüber einem berechtigten Agenten noch einen globalen Schutz gegen das Wiedereinspielen alter Kopien.

Nach `Test` sind `Rotate`, optional `Rollback` und nach erneutem Wechsel `Retire` möglich. Vor der Stilllegung die erfolgreiche Ausführung beider Jobs bestätigen. Bei `pending.json` die tatsächliche Gastaktivität nach der Laboranleitung klären. Niemals einen älteren Export darüberkopieren. Nach dem Entzug des Zugangs verbleiben die Windows-Konten, CA, SQL-Berechtigungen und laufenden Gastprozesse zunächst bestehen. Das Labor über den separat verwahrten vertrauenswürdigen Terraform-State abbauen und alle Übergabekopien sicher entsorgen.

## Lokale Testgrenze

[Operator.Tests.ps1](../tests/Operator.Tests.ps1) prüft zuerst die Auswahl der benötigten Felder, den Schutz der Übergabedateien, die Bindung an das Azure-Konto und die Ablehnung eines offenen Run Commands. Eine weitere Prüfung verwendet den [unveränderten Controller](../../Invoke-Lab.ps1) und den zugehörigen Quellcode aus dem Repository mit echten, verschlüsselten PFX-Dateien und CMS-Umschlägen.

Im zweiten Lauf werden `Test`, `Rotate`, `Rollback`, `Rotate`, `Retire` und erneut `Test` ausgeführt. Die Testumgebung simuliert Azure CLI, die HTTP-Gegenstelle, Wartezeiten und Gastantworten. Sie verlangt 24 VM-Inventarabrufe, neun Neustartprüfungen einschließlich des ARM-Endpunkts `instanceView`, sieben erfolgreiche simulierte Jobpaare und die Entfernung der alten PFX-Datei. Der gemeinsame Controller-Test verwendet selbstsignierte Zertifikate. Für AD CS wird hier zusätzlich die Übertragung der öffentlichen CA-Belege geprüft. Die echte Ausführung unter Azure-RBAC und Windows Server 2025 bleibt offen.
