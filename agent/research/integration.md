# Integration und Herkunft der Laborquellen

**Stand 19. Dezember 2026.** Das ausgelieferte Git-Repository enthält beide Laborzweige sowie die Historie des ehemaligen separaten Zugriffsprojekts. Auf `main` liegt die Erweiterung unter [agent/](../README.md). Eine zweite ZIP-Datei und ein manueller Zusammenbau entfallen.

| Gegenstand | Geprüfter Stand |
|---|---|
| Ursprüngliches Upload-Archiv | `HPC8364-ADCS-Labor.zip`, SHA-256 `476e7f1025f492549e188b48bf85abee354b0888068b0a763569cdc952cb8913` |
| Vorheriges AD-Labor | `6e97e41a91ba69a3dbea629bb5661278d3eff52c`, Vorfahr von `main` |
| Vergleichszweig ohne AD | `workgroup` bei `bb36d8e` mit AzureRM 5.16.0. Der frühere Stand `1b8a8c3` bleibt in seiner Historie. |
| Ursprüngliche Zugriffs-Erweiterung | `0f2af685a58489f1611275781e0b4334c1c4c044`, ebenfalls Vorfahr von `main` |
| Erste Zusammenführung | `e29d0a5` übernahm alle 38 Dateien aus dem damaligen Erweiterungscommit unter `agent/`. |
| Integration | `852359a` ergänzt die Betriebsrechte, korrigiert die Richtlinie und ersetzt die einmalige Zusammenführung durch eine direkt verwendbare Arbeitskopie. `9f6ace4` bindet auch die zwei Ursprungscommits der Erweiterung ein. |

Die ursprüngliche Archivprüfung kontrollierte SHA-256, Git-Konfiguration, Objekttypen, beide Branches, sauberen Arbeitsbaum und Git-Objektintegrität. Die erste Zusammenführung lief erfolgreich mit dem tatsächlichen Archiv. Das alte Join-Skript ist nur noch in der Git-Historie vorhanden.

## Veröffentlichung und Windows-Kompatibilität

Die ursprünglichen Commit-IDs in dieser Tabelle gelten für das Git-ZIP. Die GitHub-Schnittstelle erstellt die Commits mit neuen Metadaten über einem Initialisierungscommit. Im [öffentlichen Repository](https://github.com/slawak/hpc-azure) verweisen die Fußzeilen `Original-Commit` auf den lokalen Stand. Die Dateiobjekte und Baum-IDs der korrespondierenden Stände werden abgeglichen. Für Pull Requests frisch von GitHub klonen. Das lokale Archiv enthält kein vorkonfiguriertes Remote. Den ursprünglichen Zweig `workgroup` nur zum Vergleich verwenden.

Das Profil ergänzt die Laufzeitanpassung [Windows-PFX-Import](../../research/certificates.md). Der erste Windows-Server-2025-Test zeigte einen Fehler bei der Übernahme flüchtiger Schlüssel in Windows PowerShell 5.1. Diese Laufzeitdatei und ihre Prüfsumme sind aktualisiert. Auch bei Übergabe des alten Originalarchivs lädt das Werkzeug nach dessen vollständiger SHA-256-Prüfung **fünf geprüfte Dateien** aus der aktuellen Arbeitskopie und bestätigt ihre Hashes. Das sind `src/guest/Certificates.ps1` sowie im Verzeichnis `infra/` die Dateien `versions.tf`, `compute.tf`, `sql.tf` und `.terraform.lock.hcl` für die Providerumstellung. Die anderen 21 Dateien stammen beim Archivimport aus dem geprüften Original. Änderungen außerhalb der Laufzeit betreffen unter anderem die Testfälle und Dokumentation.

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
git merge-base --is-ancestor 1b8a8c3 workgroup
if ($LASTEXITCODE) { throw 'Workgroup-Historie fehlt.' }
git diff --exit-code 99073f9 HEAD -- Invoke-Lab.ps1 src
if ($LASTEXITCODE) { throw 'Weitere Änderungen am Controller oder den Gastskripten seit VisualStudio50.' }
./agent/tests/Run.ps1
```

Weitere Informationen zu [git fsck](https://git-scm.com/docs/git-fsck) und [git merge-base](https://git-scm.com/docs/git-merge-base). Keine lokalen Anmeldedaten, Provider, Terraform-States oder Zertifikatschlüssel werden für diese Prüfungen benötigt.

## Dateiauswahl für die Bereitstellung

Die [SHA-256-Liste](../access/Lab.files.json) umfasst 26 Laufzeitdateien inklusive der Windows-Korrektur. Der [Lader](../access/Lab.Source.ps1) prüft die für den Neuaufbau benötigten Dateien vor der Verarbeitung im Speicher. Die Auswahl schließt Git-Dateien außer `.gitignore`, zusätzliche Terraform-Dateien, Secrets und den Zustand der Laborsteuerung aus. Ein geändertes `infra/main.tf` oder eine abweichende Lockdatei führt zum Abbruch. Die Hashliste erkennt Abweichungen zur geprüften Version. Administratoren müssen die Integrität der Skripte und der Liste selbst über den freigegebenen Git-Stand absichern.

Optional kann auch das bisherige Originalarchiv geprüft werden. Der zweite Test vergleicht **alle 27 Dateien** beider erzeugter Arbeitskopien einschließlich der erzeugten Variablen. Beide Wege lieferten identische Bytes.

```powershell
./agent/tests/Run.ps1 -LabZip ../HPC8364-ADCS-Labor.zip
```

Eine neue Fassung der Quellmodule nur nach Prüfung der Änderungen und Aktualisierung der referenzierten Hashes übernehmen. Die Entwicklung erfolgt zunächst in der separaten privaten Laufzeitkopie. Änderungen gezielt als Code zur Prüfung zurückführen. Weder State noch erzeugte Konfigurationsdateien oder lokale Projektverzeichnisse des Agenten als Administrator übernehmen.
