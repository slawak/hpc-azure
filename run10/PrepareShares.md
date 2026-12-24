# Freigaben auf CM01 in Phase 10A

Der [Controller](Provision.ps1) führt [PrepareShares.ps1](PrepareShares.ps1) lokal auf CM01 in erhöhter Windows PowerShell 5.1 x64 als `HPCLAB\McmAdmin` aus. Die Domänenvorbereitung legt die Sicherheitsgruppe `HPCLAB\HpcOperators` mit diesem Konto an. Vor der ersten Anmeldung muss die Gruppenmitgliedschaft wirksam sein. CM01 braucht die zum Lauf passende Datei `C:\Program Files\Hpc08Agent\run.txt` und die freigegebenen Dateien `run10/PrepareShares.ps1`, `sccm/Common.ps1` und `sccm/ConfigMgr/Initialize-Exchange.ps1` in ihrer ursprünglichen Struktur.

## Automatische Aufrufe des Controllers

1. Vor dem [Build auf OPS01](PrepareStation.md) auf CM01 die Paketquelle mit folgendem Aufruf öffnen. Das Ergebnis enthält `SourceRoot` für die vorab genehmigte Datei `Station.json`.

```powershell
. 'C:\Program Files\Hpc08Agent\run10\PrepareShares.ps1'
$source = Invoke-Run10Shares -RunId $runId -Action Open
```

2. Die Integration führt `Initialize-Run10Station` auf OPS01 aus. Den folgenden Schritt in einem `finally`-Block auf CM01 auch bei einem fehlgeschlagenen Build ausführen. Die Integration darf erst nach positivem Ergebnis fortfahren.

```powershell
. 'C:\Program Files\Hpc08Agent\run10\PrepareShares.ps1'
$sealed = Invoke-Run10Shares -RunId $runId -Action Seal
```

3. Nach erfolgreichem Build den Hash von `C:\Hpc10\<RunId>\Approved.json` auf OPS01 mit `ApprovalSha256` abgleichen. Aus dieser geprüften Datei `Hashes.Cluster` als `$clusterSha256` übernehmen. Auf CM01 den getrennten Austausch anlegen.

```powershell
. 'C:\Program Files\Hpc08Agent\run10\PrepareShares.ps1'
$exchange = Invoke-Run10Shares -RunId $runId -Action Exchange -ClusterSha256 $clusterSha256
```

## Zugriffsgrenzen

| Freigabe | Zugriff |
|---|---|
| `\\CM01.hpc.test\HpcPackages$` unter `C:\Hpc10Packages` | Während des Builds hat McmAdmin Änderungszugriff. CM01$ kann lesen. Nach `Seal` haben beide Konten über diese Freigabe nur Lesezugriff. |
| `<RunId>\Probes` und `<RunId>\Client\UserCheck` | HN01$ und CL01$ erhalten erst nach `Seal` Lesezugriff auf diese beiden Teilbäume. Die Eltern dürfen sie nur durchlaufen. |
| `\\CM01.hpc.test\HPC$` unter `C:\Hpc10Exchange` | [Initialize-Exchange.ps1](../sccm/ConfigMgr/Initialize-Exchange.ps1) prüft neun Verzeichnisse mit eigenen Rechten für Aufträge und Belege je Rechner. |

Beide Freigaben erfordern verschlüsseltes SMB und lokale NTFS-Verzeichnisse. `Seal` entzieht zuerst den SMB-Schreibzugriff, prüft die geschützten NTFS-Rechte im Paketbaum und stoppt bei offenen Dateien, Verknüpfungen oder abweichenden Freigaberechten. Den Lauf bei einem Fehler abbrechen und die betroffenen Ressourcen kontrolliert abbauen. Die lokale Administratorrolle von McmAdmin auf CM01 bleibt bestehen. Administratoren können Berechtigungen lokal erneut ändern. Deshalb bleiben die unabhängigen Hashprüfungen in der Veröffentlichung erforderlich.
