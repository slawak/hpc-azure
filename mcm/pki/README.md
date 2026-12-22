# Zertifikate für Lauf 08

Beim [Agentenlauf](../agent/README.md) übernimmt der Controller die Übergabe und prüft vor der Ausstellung [alle drei Gerätebelege](../agent/rollout/Rollout.md). Die folgenden Befehle dienen der manuellen Durchführung.

Der Standardpfad entspricht Lauf 07B. Alle drei HPC-Knoten erhalten dasselbe von CA01 ausgestellte Zertifikat v1 und anschließend v2 mit einem neuen Schlüssel. Die MCM-Tasksequenzen prüfen Vertrauen und Sperrung, importieren die Schlüssel und wechseln die Bindungen. CA01 bleibt als eigenständige Arbeitsgruppen-CA außerhalb von MCM. Nur der Betreiber löst dort über den [bestehenden CA-Code](../../src/Pki.ps1) Ausstellung und Sperrung aus. Auf DC01 prüft dieser Code die AD-Veröffentlichungen.

## Vorbereitung und Übergabe

Vorausgesetzt sind der abgeschlossene Domänenaufbau, die MCM-Clients, das Paket samt Lauf-ID und die [geschützte Freigabe auf CM01](../orchestration/Initialize-McmShares.ps1). Die Kennwörter, Terraform-Ausgaben, das CA-Journal und die PFX-Dateien bleiben im privaten Betreiberverzeichnis. Dieses Verzeichnis außerhalb des Repositorys und der Paketquelle mit Zugriff nur für den Betreiber anlegen. PowerShell-Transkripte und Debugausgaben ausschalten.

Auf dem Betreiberrechner in PowerShell 7.4 oder neuer die gleichen Pfade und dieselbe Lauf-ID wie beim Aufbau verwenden. Alle Befehle starten im Stamm der geprüften Arbeitskopie.

```powershell
$ca = @{
    InventoryPath = $inventory
    RuntimePath   = $runtime
    RunId         = $runId
}

# Vor der ersten Geräteprüfung die Zugangsdateien prüfen.
./mcm/pki/Import-CertDrop.ps1 -SourcePath "$runtime/access" -Phase Access -Measure

# Nach erfolgreichem Preflight aller vier Geräte ausführen.
./mcm/pki/Publish-Cert.ps1 @ca -Phase Probe

# Erst nach bestätigtem CheckIssued auf allen drei HPC-Knoten ausführen.
./mcm/pki/Publish-Cert.ps1 @ca -Phase Issue -ConfirmProbePassed
```

**Zwischen den Befehlen** jeweils die in der Tabelle genannten Dateien nach CM01 übertragen, dort importieren und den MCM-Lauf bis zum angegebenen Halt ausführen. Die Ordnerstruktur mit den drei Gerätenamen beibehalten. In jedem Zielordner liegt nur die für dieses Gerät bestimmte verschlüsselte Übergabe.

| Phase | Verzeichnis auf dem Betreiberrechner | Dateien je HN01, CN01 und CN02 | Danach MCM ausführen |
|---|---|---|---|
| Access | `$runtime/access` | `access.cms.json` | Bis einschließlich Preflight |
| Probe | `$runtime/pki/out` | `probe.cms.json` | Bis einschließlich Probe |
| Issue | `$runtime/pki/out` | `revoked.cms.json`, `stage-v1.cms.json`, `stage-v2.cms.json` | Ab Revoked bis zur nächsten Freigabe oder zum Ende |

Für den Transport zum Beispiel [Azure Bastion Standard mit nativem RDP-Client](https://learn.microsoft.com/en-us/azure/bastion/vm-upload-download-native) verwenden. Die Dateien in einen leeren, zugriffsbeschränkten Eingangsordner auf CM01 kopieren. Pro Phase den SHA-256-Wert unabhängig vom Dateitransfer direkt aus der vertrauenswürdigen Betreiberkonsole übernehmen. Auf CM01 als `HPCLAB\McmAdmin` den folgenden Aufruf in erhöhter Windows PowerShell 5.1 mit passender Phase und Prüfsumme wiederholen.

```powershell
# Beispiel für C:\Run08-In\Probe\HN01\probe.cms.json und die beiden Computes
.\mcm\pki\Import-CertDrop.ps1 -SourcePath C:\Run08-In\Probe -Phase Probe -ExpectedSha256 $digest
```

Der [Import](Import-CertDrop.ps1) prüft die Prüfsumme, Freigabe und NTFS-Rechte. Nur der Betreiber schreibt die Dateien nach `\\CM01.hpc.test\Hpc08$\private\<Gerät>\`. Die Computerkonten lesen jeweils ihren Ordner. Der MCM-Client übergibt den Inhalt im SYSTEM-Kontext an [Cert.ps1](../guest/Cert.ps1). Die [CMS-Verschlüsselung](https://learn.microsoft.com/en-us/dotnet/api/system.security.cryptography.pkcs.envelopedcms) schützt die Vertraulichkeit. Die Herkunft hängt zusätzlich vom getrennten Prüfsummenvergleich, den Schreibrechten und der verschlüsselten SMB-Freigabe ab. Zum [MCM-Inhalt und seinen Protokollen](https://learn.microsoft.com/en-us/intune/configmgr/osd/plan-design/security-and-privacy-for-operating-system-deployment) gehören keine Übergaben.

## Prüfpunkte und Varianten

- Bei Probe muss Windows das öffentliche Probezertifikat auf allen drei Geräten akzeptieren. Der Betreiber vergleicht den gemeldeten Aussteller und das Probezertifikat mit `pki/state.json` und bestätigt die drei Belege explizit. Für die Probe wird kein PFX erstellt.
- Issue sperrt ausschließlich die Probe und stellt die beiden Generationen vorab bereit. Bei Revoked verlangt jeder Client eine höhere Sperrlistennummer und den eindeutigen Windows-Fehler `Revoked`. Unbekannter Sperrstatus genügt nicht. Wie bei [07B](../../docs/experiment-logs/20261220-07/README.md) prüft [Trust.ps1](../../src/guest/Trust.ps1) die signierte lokale Liste. Ein automatischer Abruf neuer Sperrlisten oder die laufende Sperrprüfung durch HPC-Dienste ist damit nicht belegt.
- [Stage](../../src/guest/Certificates.ps1) installiert den nicht exportierbaren Maschinenschlüssel unter `LocalMachine\My`. Nur SYSTEM und lokale Administratoren erhalten Vollzugriff. Das eingeschränkte Setupkonto arbeitet auf den drei HPC-Servern mit erhöhtem lokalem Administratortoken und prüft den Schlüssel erneut. Der [Wechsel](../Hpc.md) startet mit CN01, dann CN02, dann HN01.
- Für einen separaten Migrationstest bei Issue zusätzlich `-SelfSignedV1` setzen. Dann folgt auf eine selbstsignierte v1 direkt die CA-signierte v2. Dieser verkürzte Pfad überspringt den Zwischenwechsel von 07A. Der Modus ist danach im Journal festgelegt.
- Nach jedem bestätigten Import die jeweilige Übergabe aus dem Eingangsordner und der Freigabe entfernen. Die Access-Dateien werden bis zum letzten HPC-Test benötigt. Der optionale Retire-Schritt löscht die alten lokalen Schlüssel. Er sperrt das alte Betriebszertifikat nicht auf CA01. Für die Rückkehr zu v1 bleibt es bis zur Abnahme gültig.

Bei einer Unterbrechung zuerst `pending.json`, CA-Journal und MCM-Status abgleichen. Keine fremden Zustände übernehmen und den Vertrauensanker niemals durch Entfernen der lokalen Sperrlistenmarke ersetzen. Zertifikatsübergaben laufen nach acht Stunden ab. Bei erforderlicher Neubereitstellung die identische, noch zulässige Phase mit unverändertem Lauf und denselben Schlüsseln wiederholen, ältere Übergaben erst nach Abgleich entfernen und die neue Prüfsumme prüfen. Nach Sperrung ist Probe blockiert. Die [Offline-Tests](../tests/Cert.Tests.ps1) ersetzen CA-Dienst, Windows-Zertifikatsspeicher, MCM und Azure durch Testobjekte.
