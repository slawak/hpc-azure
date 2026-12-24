# Das WSL-Profil hpc-mcm einrichten

Der Betreiber veröffentlicht eine geprüfte Laufzeit für genau einen Versuch. Der Agent arbeitet in einer eigenen Codex-Kopie. Das Profil `hpc-lab`, die Arbeitsverzeichnisse aus Lauf 06/07 und der Azure-CLI-Cache des Betreibers bleiben getrennt. Für die Vorbereitung sind keine Azure-Schreibrechte nötig.

## 1. Werkzeuge und Arbeitskopien

Im regulären WSL-Terminal PowerShell 7.4 oder neuer, natives Codex für Linux mit [Berechtigungsprofilen](https://developers.openai.com/codex/permissions/), Azure CLI als Linux-Paket unter `/opt/az` und Terraform 1.11.4 installieren. Bei PowerShell aus Snap zusätzlich `readelf` aus `binutils` bereitstellen. Auf dem privaten WSL-Dateisystem arbeiten. Die Codebeispiele beginnen im Stamm der geprüften Betreiberkopie. Für die Betreiberkopie genügt das entpackte [Release-Archiv](../../../docs/Releases.md). Für den Agenten genügt ein neues, leeres Arbeitsverzeichnis mit `.codex`. Die benötigten Dateien werden über das geprüfte Manifest aus der Betreiberkopie veröffentlicht.

```powershell
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
$agentRepo = "$HOME/CodeWSL/hpc-mcm-agent"
if (Test-Path -LiteralPath $agentRepo) { throw 'Use a new workspace.' }
$null = New-Item -ItemType Directory -Path "$agentRepo/.codex" -Force
$sandbox = ./mcm/agent/sandbox/Initialize-McmSandbox.ps1 -Workspace $agentRepo
$run = @($sandbox.PowerShellExecutable, '-NoLogo', '-NoProfile', '-NonInteractive', '-File', $sandbox.Runner)
& $sandbox.TerraformExecutable "-chdir=$($sandbox.Source)/mcm/infra" providers mirror -platform=linux_amd64 $sandbox.ProviderMirror
```

Bei Bedarf dem [Initialisierer](Initialize-McmSandbox.ps1) den nativen Programmpfad mit `-CodexPath` oder `-TerraformPath` mitgeben. Der Befehl erzeugt ausschließlich für den neuen Arbeitsbereich die lokale `.codex/config.toml`. Die Paketquellen und Signaturen beider [Provider](https://developer.hashicorp.com/terraform/cli/commands/providers/mirror) beim Herunterladen prüfen. Die agentenseitige Initialisierung greift ausschließlich auf den lokalen Mirror zu und verwendet die eingecheckte Lockdatei.

## 2. Vor dem Anlegen der Ressourcengruppe prüfen

Die neue Projektkonfiguration in Codex prüfen und nur dieses Arbeitsverzeichnis als vertrauenswürdig einstufen. Alte Optionen wie `--sandbox` und `sandbox_mode` können Berechtigungsprofile verdrängen. Keine zusätzlichen Verzeichnisse freigeben. In zentral verwalteten Umgebungen die [verwalteten Vorgaben](https://developers.openai.com/codex/cli/reference/) bei `codex sandbox` mit `--include-managed-config` einbeziehen. Die folgenden Tests müssen im neuen Profil bestehen. Sie melden sich nicht bei Azure an.

```powershell
codex sandbox -C $agentRepo -P hpc-mcm -- @run -Action Probe
codex sandbox -C $agentRepo -P hpc-mcm -- @run -Action TestProviders
codex sandbox -C $agentRepo -P hpc-mcm -- /usr/bin/test '!' -r "$HOME/.azure/azureProfile.json"
codex sandbox -C $agentRepo -P hpc-mcm -- /usr/bin/test '!' -r "$HOME/.local/state/hpc-azure-lab/handoff/agent.json"
```

Erwartet werden eine positive Prüfung der Werkzeuge und des privaten Unix-Sockets sowie sieben erfolgreiche Terraform-Tests. Das veröffentlichte Skript prüft das Arbeitsverzeichnis, die schreibgeschützte Veröffentlichung und die Trennung von Betreiber und Agent. Der Offline-Test [McmSandbox.Tests.ps1](../../tests/McmSandbox.Tests.ps1) prüft zusätzlich Manipulationen der Laufzeit und der Pfade. Nur die obigen Befehle auf dem Zielgerät prüfen die tatsächlich wirksame Codex-Konfiguration.

## 3. Berechtigungen und Sitzung

| Pfad unter `~/.local/state/` | Zugriff des Agenten |
|---|---|
| `hpc-azure-mcm/tools` | Lesen der geprüften Skripte, Werkzeuge, Lockdatei und Provider |
| `hpc-azure-mcm/handoff` | Lesen der Medienfreigabe und später der zeitlich begrenzten Agentenanmeldung |
| `hpc-azure-mcm/auth` | Eigener Azure-CLI-Cache |
| `hpc-azure-mcm/work` | Eigene Terraform-Kopie, Pläne, Zustand, privates Inventar und Journale |
| `hpc-azure-mcm/tmp` | Temporäre Dateien, Provider und Unix-Sockets |
| `hpc-azure-mcm-operator` sowie die alten Laborverzeichnisse | Gesperrt |

Nach den Prüfungen die Medien und den Cloudzugang aus dem Betreiberterminal vorbereiten. Erst danach die Agentensitzung mit `codex -C $agentRepo` starten und das aktive Standardprofil `hpc-mcm` prüfen. Das Profil setzt die Umgebungsvariablen einschließlich der privaten Verzeichnisse für Azure, Terraform und temporäre Dateien. Die veröffentlichte PowerShell-Laufzeit setzt vor dem ersten Fachbefehl die Dateimaske `0077`. Für interaktive Aufrufe innerhalb der Sandbox die absoluten Pfade aus `$sandbox.PowerShellExecutable` und `$sandbox.Runner` verwenden. Beispiel für eine Installation unter `/opt/microsoft`

```powershell
& /opt/microsoft/powershell/7/pwsh -NoLogo -NoProfile -NonInteractive -File "$HOME/.local/state/hpc-azure-mcm/tools/source/mcm/agent/Invoke-McmAgent.ps1" -Action Probe
```

Der Agent darf die private Übergabe lesen und könnte die darin enthaltenen Zugangsdaten während ihrer Gültigkeit verwenden. Keine Betreiberkennwörter, produktiven Schlüssel oder Azure-Benutzertokens dort ablegen.

Das [Profil](hpc-mcm.toml.template) erlaubt aus der WSL-Sandbox nur die HTTPS-Zielnamen `login.microsoftonline.com` und `management.azure.com`. Für die dynamischen lokalen Provider-Sockets aktiviert es `dangerously_allow_all_unix_sockets`. Deshalb nur in einer kontrollierten WSL-Umgebung verwenden. Keine anderen Dienst-Sockets im Checkout oder in den freigegebenen Pfaden bereitstellen. Die [lokale Sandbox](https://developers.openai.com/codex/permissions/) begrenzt lokale Befehle. Azure-Rollen, Azure Policy sowie die Netzwerkregeln der Windows-Server müssen davon unabhängig wirksam sein.

## 4. Wiederholung und Änderungen

Vor einem neuen Lauf die Sitzung schließen, den Zugang entziehen und den Azure-Abbau prüfen. Die alte lokale Veröffentlichung, private Anmeldedaten, CLI-Caches und die Agentenkopie danach gemäß Aufbewahrungsregeln entfernen oder geschützt archivieren. Der Initialisierer überschreibt vorhandene Zustände und Profile absichtlich nicht.

Änderungen in der Agentenkopie ersetzen keine veröffentlichte Datei. Nach Codeprüfung im Betreiber-Checkout die [Dateipfade und SHA-256-Werte](Mcm.files.json) mit `./mcm/agent/sandbox/Update-McmPins.ps1` neu erzeugen. Das Diff und jede neue Abhängigkeit prüfen und zusammen mit dem Code versionieren. `-Check` verifiziert die Freigabe ohne Schreibzugriff. Erst dann eine neue Laufzeit veröffentlichen. Das Manifest setzt eine vertrauenswürdige Betreiberkopie voraus. Es ist keine externe Codesignatur.
