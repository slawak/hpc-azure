# Integration und Herkunft der Laborquellen

**Stand 19. Dezember 2026.** Das ausgelieferte Git-Repository enthält beide Laborzweige sowie die Historie des ehemaligen separaten Zugriffsprojekts. Auf `main` liegt die Erweiterung unter [agent/](../README.md). Eine zweite ZIP-Datei und ein manueller Zusammenbau entfallen.

| Gegenstand | Geprüfter Stand |
|---|---|
| Ursprüngliches Upload-Archiv | `HPC8364-ADCS-Labor.zip`, SHA-256 `476e7f1025f492549e188b48bf85abee354b0888068b0a763569cdc952cb8913` |
| Vorheriges AD-Labor | `6e97e41a91ba69a3dbea629bb5661278d3eff52c`, Vorfahr von `main` |
| Unveränderter Zweig ohne AD | `workgroup` bei `1b8a8c3205cba0ae8171a34dc7423b7ab18e6aa9` |
| Ursprüngliche Zugriffs-Erweiterung | `0f2af685a58489f1611275781e0b4334c1c4c044`, ebenfalls Vorfahr von `main` |
| Erste Zusammenführung | `e29d0a5` übernahm alle 38 Dateien aus dem damaligen Erweiterungscommit unter `agent/`. |
| Integration | `852359a` ergänzt die Betriebsrechte, korrigiert die Richtlinie und ersetzt die einmalige Zusammenführung durch eine direkt verwendbare Arbeitskopie. `9f6ace4` bindet auch die zwei Ursprungscommits der Erweiterung ein. |

Die ursprüngliche Archivprüfung kontrollierte SHA-256, Git-Konfiguration, Objekttypen, beide Branches, sauberen Arbeitsbaum und Git-Objektintegrität. Die erste Zusammenführung lief erfolgreich mit dem tatsächlichen Archiv. Das alte Join-Skript ist nur noch in der Git-Historie vorhanden.

## Lokale Nachprüfung

Im Stamm des ausgepackten Repositorys ausführen. Die Git-Prüfungen setzen die vollständige Historie voraus. Ein flacher CI-Checkout reicht für die übrigen Skripte und Tests.

```powershell
git fsck --full --strict
git log --oneline --graph --all
git rev-parse workgroup
git merge-base --is-ancestor 6e97e41 main
if ($LASTEXITCODE) { throw 'Laborhistorie fehlt.' }
git merge-base --is-ancestor 0f2af68 main
if ($LASTEXITCODE) { throw 'Historie der Erweiterung fehlt.' }
git diff --exit-code 6e97e41 HEAD -- Invoke-Lab.ps1 src infra tests
if ($LASTEXITCODE) { throw 'Die ursprüngliche Laufzeit wurde geändert.' }
./agent/tests/Run.ps1
```

Weitere Informationen zu [git fsck](https://git-scm.com/docs/git-fsck) und [git merge-base](https://git-scm.com/docs/git-merge-base). Keine lokalen Anmeldedaten, Provider, Terraform-States oder Zertifikatschlüssel werden für diese Prüfungen benötigt.

## Dateiauswahl für die Bereitstellung

Die [SHA-256-Liste](../access/Lab.files.json) umfasst 26 Dateien aus dem ursprünglichen Archiv. Der [Lader](../access/Lab.Source.ps1) prüft die für den Neuaufbau benötigten Dateien vor der Verarbeitung im Speicher. Die Auswahl schließt Git-Dateien außer `.gitignore`, zusätzliche Terraform-Dateien, Secrets und den Zustand der Laborsteuerung aus. Ein geändertes `infra/main.tf` oder eine abweichende Lockdatei führt zum Abbruch. Die Hashliste erkennt Abweichungen zur geprüften Version. Administratoren müssen die Integrität der Skripte und der Liste selbst über den freigegebenen Git-Stand absichern.

Optional kann auch das bisherige Originalarchiv geprüft werden. Der zweite Test vergleicht **alle 27 Dateien** beider erzeugter Arbeitskopien einschließlich der erzeugten Variablen. Beide Wege lieferten identische Bytes.

```powershell
./agent/tests/Run.ps1 -LabZip ../HPC8364-ADCS-Labor.zip
```

Eine neue Fassung der Quellmodule nur nach Prüfung der Änderungen und Aktualisierung der referenzierten Hashes übernehmen. Die Entwicklung erfolgt zunächst in der separaten privaten Laufzeitkopie. Änderungen gezielt als Code zur Prüfung zurückführen. Weder State noch erzeugte Konfigurationsdateien oder lokale Projektverzeichnisse des Agenten als Administrator übernehmen.
