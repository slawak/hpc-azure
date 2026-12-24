# Das Azure-Labor für Lauf 08 bereitstellen

Der Agent erstellt mit [McmStandard24](../../infra/README.md) sieben Windows-VMs in Sweden Central. Er nutzt eine leere, vom Betreiber freigegebene Ressourcengruppe. Der Betreiber prüft vorab [Region und Kontingente](../../infra/Test-McmCapacity.ps1), richtet die [WSL-Sandbox](../sandbox/Sandbox.md) ein und startet den unabhängigen Abbau. Der Agent kann weder ein anderes Ziel noch weitere Terraform-Optionen wählen.

## Unterschiede in Lauf 10

Die [Freigabe für Lauf 10](../access/Access.md#lauf-10) bindet das Image an eine konkrete Version in Sweden Central. Die Übergabe, die Planvariablen, jede einzelne VM und der Azure-Istzustand müssen dazu passen. Der Plan enthält 46 Neuanlagen. Das Modul stellt 28 Azure-Objekte und 18 Kennwörter bereit.

Nach geprüftem Apply hält der Agent die von ARM gelieferten Instanzkennungen im privaten `run10-instances.json` fest. Nach erfolgreichem Terraform-Abbau gleicht [Residual.ps1](Residual.ps1) den Restbestand mit der festen Topologie, der Lease, dem Lauf und diesen Kennungen ab. Gleiche Namen reichen nicht aus. Bei fehlender eindeutiger Zuordnung, geänderten Ressourcen oder unbekannten Objekten muss die Aufsicht den [Notabbau](../access/Access.md#manueller-notabbau) prüfen. Die nachfolgenden Schritte mit Lösch-Timer betreffen ausschließlich Lauf 08.

## 1. In Etappen arbeiten

Die ersten beiden Prüfungen `Probe` und `TestProviders` laufen vor der Azure-Freigabe. `TestProviders` lädt die Provider aus dem lokalen Mirror und führt die sieben [Profiltests](../../infra/tests/profile.tftest.hcl) mit simulierten Azure-Antworten aus. Ein Test prüft die optionale Bastion-Variante des gemeinsamen Moduls. Im Agentenlauf bleibt Bastion ausgeschaltet.

Nach der Freigabe mit den Variablen `$agentRepo` und `$run` aus der Sandbox-Anleitung fortfahren. In `$labId` die exakte ID des freigegebenen Labors einsetzen.

```powershell
$labId = 'hpcmcm08-xxxxxxxx'
codex sandbox -C $agentRepo -P hpc-mcm -- @run -Action Check
codex sandbox -C $agentRepo -P hpc-mcm -- @run -Action Plan
```

`Check` prüft die [Zugriffsgrenzen](../access/Agent.ps1). `Plan` erwartet 38 Neuanlagen, davon 24 Azure-Ressourcen im Terraform-Plan und 14 generierte Kennwörter. Die Konsole zeigt die Anzahl, Labor-ID und SHA-256-Prüfsumme. Die Werte vor dem nächsten Schritt prüfen. Bei Fehlern anhalten.

```powershell
codex sandbox -C $agentRepo -P hpc-mcm -- @run -Action Apply -ConfirmLab $labId
codex sandbox -C $agentRepo -P hpc-mcm -- @run -Action Verify
```

`Apply` verwendet den gespeicherten Plan und prüft das Ergebnis in Azure. Erst dann schreibt der [Runner](../Invoke-McmAgent.ps1) das private Inventar für die [Installation](../../README.md). `Verify` wiederholt den Abgleich ohne Azure-Schreibzugriff. Das Inventar muss mit den aktuellen Terraform-Ausgaben übereinstimmen. Fehlt es nach einer unterbrochenen Prüfung, kann `Verify` es aus dem intakten Zustand neu erzeugen.

| Aktion | Erforderliche Restzeit der Agentenanmeldung |
|---|---|
| `Plan`, `Apply` | Über 40 Minuten |
| `Verify` | Über 5 Minuten |
| `Destroy` | Anmeldung noch gültig |

Die Zeitprüfungen gelten beim Start der jeweiligen Etappe. Früh genug Zeit für den Abbau einplanen. Die Anmeldung endet spätestens mit der Freigabe. Für die spätere Installation gelten weitere Prüfungen.

## 2. Die Prüfungen nachvollziehen

- [Terraform.ps1](Terraform.ps1) übernimmt nur die freigegebenen Moduldateien und prüft ihre Hashes bei jedem Aufruf. Es initialisiert Terraform mit `-lockfile=readonly` und einem frischen Datenverzeichnis. Für `plan` und `apply` erhält der Provider das freigegebene Zertifikat als passwortgeschütztes PKCS#12-Paket über die Prozessumgebung.
- [CheckPlan.ps1](CheckPlan.ps1) prüft das [Terraform-JSON](https://developer.hashicorp.com/terraform/internals/json-format) gegen das feste Profil. Es prüft unter anderem die Zielgruppe, VM-Größen, Datenträger, Netzwerkkarten und die 17 [NSG-Regeln](../../infra/security.tf). `Apply` prüft den Inhalt erneut und vergleicht die Hashes von Plan und Freigabe. Ist der Plan älter als 15 Minuten, muss `Plan` erneut laufen.
- [CheckAzure.ps1](CheckAzure.ps1) liest die Ressourcen direkt über Azure Resource Manager. Es prüft die Gruppenmarkierungen und gleicht unter anderem [VMs](https://learn.microsoft.com/rest/api/compute/virtual-machines/get), Bootschutz, Datenträger, private Adressen, [Subnetz](https://learn.microsoft.com/rest/api/virtualnetwork/virtual-networks/get), NAT und NSG mit den Sollwerten ab. Die Prüfung umfasst die Azure-Konfiguration. Erreichbarkeit, Windows-Firewall und Gruppenrichtlinien müssen im Gast getestet werden.
- Die lokalen Hashes erkennen versehentliche Änderungen. Wer im Arbeitsverzeichnis schreiben darf, kann auch die lokale Prüfdatei verändern. Die serverseitige Begrenzung übernehmen Azure-Rollen, Policy und der unabhängige Abbau. Das VM-Image verwendet `latest`. Für reproduzierbare Vergleiche die tatsächlich eingesetzte Image-Version erfassen.

## 3. Abbau und Fehlerfälle

Nach der Ergebnissicherung den Abbau starten. Falls das Journal eine offene SQL-Initialisierung meldet, zuerst `RevokeSqlInit` mit der Labor-ID ausführen.

```powershell
codex sandbox -C $agentRepo -P hpc-mcm -- @run -Action Destroy -ConfirmLab $labId
```

`Destroy` erzeugt einen neuen Löschplan. Er darf nur erwartete Ressourcen des Labors enthalten, auch nach einem Teilfehler. Anschließend prüft der Agent, ob die Arbeitsressourcen verschwunden sind. Ressourcengruppe, Berechtigungen, Steuergruppe und Zeitgeber bleiben unter Kontrolle des Betreibers. Bei Fehlern den Zeitgeber aktiv lassen und den Abbau in Azure prüfen.

Bei vorhandenem Zustand kein zweites `Apply` starten und keine Zustandsdateien löschen. Ältere Labore mit automatisch benannten Betriebssystemdatenträgern können beim Wechsel auf die [festen Namen](../../infra/compute.tf) Ersatzoperationen erfordern. Für diesen Agentenlauf eine neue Freigabe verwenden.

Unter `~/.local/state/hpc-azure-mcm/work` liegen `infra/terraform.tfstate`, Sicherung, `run08.tfplan`, `plan-review.json`, `run08-inventory.json` und im Fehlerfall `terraform-error.log`. Die Dateien können Kennwörter im Klartext enthalten. Sie bleiben privat, auch nach `Destroy`. Keine Rohdaten in Git, Chat oder CI-Protokolle übernehmen. Die [lokalen Tests](../../tests/McmTerraform.Tests.ps1) arbeiten mit synthetischen Daten.
