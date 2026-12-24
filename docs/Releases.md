# Quellarchive herunterladen

[GitHub Releases](https://github.com/slawak/hpc-azure/releases) enthält pro freigegebenem Stand diese Dateien. Der [Workflow](../.github/workflows/release.yml) stellt dieselben Dateien für 30 Tage als gemeinsames Actions-Artefakt `hpc-<Commit-SHA>` bereit.

| Datei | Verwendung |
|---|---|
| `hpc-azure.zip` | Vollständiger Quellbaum eines Commits einschließlich Dokumentation, Tests, Vorlagen und Sperrdateien. Ohne Git-Historie und lokale Arbeitsdaten. |
| `hpc-sccm.zip` | Nur das Verzeichnis `sccm/`, sofern es im Commit enthalten ist. Für die isolierte Windows-Buildstation. |
| `SOURCE.json` | Vollständige Commit-ID, PR-Nummer bei einem RC und Dateizahl je Archiv. |
| `SHA256SUMS` | Prüfsummen beider verfügbarer Archive und der Herkunftsdatei. |

Die Archive enthalten Paketquellen. Installationsmedien und Signaturschlüssel bleiben bei den Betreibern. Die vier signierten Pakete entstehen erst auf der Buildstation. Die lokale Codex-Konfiguration wird aus der Vorlage im neuen Agentenverzeichnis erstellt.

## Download prüfen

Das gewünschte Archiv, `SOURCE.json` und `SHA256SUMS` in ein neues Verzeichnis herunterladen. Die vollständige Commit-ID anhand des geprüften Stands in GitHub bestätigen. Prüfsummen aus derselben Freigabe prüfen die Übertragung und ersetzen keine unabhängige Freigabe des Quellcodes.

```powershell
$ErrorActionPreference = 'Stop'
$archive = 'hpc-azure.zip'
$approved = Read-Host 'Freigegebene Commit-SHA (40 Zeichen)'
$sums = @(Get-Content -LiteralPath SHA256SUMS)
foreach ($file in $archive,'SOURCE.json') {
    $digest = (Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash.ToLowerInvariant()
    if ("$digest  $file" -cnotin $sums) { throw "Ungültige Prüfsumme für $file" }
}
$source = Get-Content -Raw -LiteralPath SOURCE.json | ConvertFrom-Json
if ($approved -cnotmatch '^[0-9a-f]{40}$' -or $source.commit -cne $approved) { throw 'Falscher Stand' }
if (Test-Path -LiteralPath './hpc') { throw 'Neues Zielverzeichnis wählen' }
Expand-Archive -LiteralPath $archive -DestinationPath './hpc'
Set-Location './hpc'
if ($archive -eq 'hpc-azure.zip') { ./mcm/agent/sandbox/Update-McmPins.ps1 -Check }
```

Danach das [WSL-Profil](../mcm/agent/sandbox/Sandbox.md) aus der Betreiberkopie vorbereiten. Für einen reinen Paketbuild `$archive` vor der Prüfung auf `hpc-sccm.zip` setzen.

## Veröffentlichung

Der Workflow muss zunächst in `main` vorhanden sein. Er erzeugt nach der erfolgreichen Validierung eines Pushs auf `main` die reguläre Freigabe `main-<12 Zeichen der Commit-ID>`. Nur die aktuelle Spitze von `main` wird als neueste Version markiert. Bestehende Tags werden nicht verschoben.

Für einen Kandidaten zu Lauf 10 in **Actions → Release HPC sources → Run workflow** den Branch **main** auswählen und die Nummer des offenen PRs nach `main` angeben. Mit der GitHub CLI geht das beispielsweise für PR 42 so.

```powershell
gh workflow run release.yml --repo slawak/hpc-azure --ref main -f pr=42
```

Der Workflow verpackt die Spitze des PRs als Vorabversion `run10-pr-42-rc-…`. Er lehnt Forks, fehlende Paketquellen und zwischen Abruf und Veröffentlichung geänderte PR-Stände ab. Ein RC erhält keine Markierung als neueste Version. Vor Einsatz des RC den zugehörigen CI-Lauf und den PR prüfen.

Im Verpackungsjob hat das GitHub-Token nur Leserechte. Der Job liest den PR als Git-Objekte, führt keine seiner Skriptdateien aus und prüft die beiden Manifeste der Agenten. Der getrennte Veröffentlichungsjob hat Schreibrechte für Releases und führt keinen Checkout aus. Beide Jobs benötigen weder Azure-Zugang noch Signaturmaterial.
