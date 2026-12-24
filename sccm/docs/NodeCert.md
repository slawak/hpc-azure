# HPC-Zertifikate auf Head und Compute Nodes

Der Cluster nutzt ein gemeinsames Kommunikationszertifikat. Ein Wechsel gelingt nur, wenn **alle Knoten dasselbe neue Blatt mit demselben privaten Schlüssel** besitzen und seiner Herkunft vertrauen. Bereitstellung, Umschalten, Neustart und Entfernen der Vorgängergeneration sind getrennte Schritte. Solange das alte Zertifikat gültig und vertrauenswürdig ist, kann es als Rückfallziel dienen. Die Restlaufzeit für einen Rückwechsel muss ebenfalls den Richtlinien entsprechen.

Die [Verwaltungsfunktionen](../Management/Hpc.Pki.ps1) erzeugen oder übernehmen das Zertifikat. [Transport und Auftragssignatur](Transport.md) schützen die knotenbezogene Übergabe. Auf jedem Mitgliedsserver verarbeitet [Certificate.ps1](../Operations/Certificate.ps1) den bereits geprüften Auftrag unter Windows PowerShell 5.1 x64. Diese interne Bibliothek darf keinen frei formulierten lokalen Auftrag ersetzen. Insbesondere fehlt beim direkten Aufruf die Prüfung der Auftragsfreigabe. Die Bibliothek führt weder eine Job-Sperre noch einen Neustart durch.

## Vor dem ersten Auftrag

1. Head, Rechenknoten und Domäne aus dem freigegebenen Profil prüfen. Ein Domänencontroller ist kein HPC-Knoten. Die Serverzeit muss stimmen. Die Anwendung verlangt ein einzelnes Kommunikationszertifikat pro Cluster. Ein vorhandener Mehrzertifikatbetrieb mit `TrustedClusterCertThumbprints` wird abgewiesen.
2. Die zuständige PKI bestätigt das Profil und liefert bei CA-Betrieb die freigegebenen SHA-256-Werte der ausstellenden CA und der Wurzel. Wurzel und Zwischenzertifikate auf Verwaltungsstation und Knoten über die Unternehmens-PKI bereitstellen. Sperrlisten oder OCSP müssen aus dem jeweiligen Ausführungskontext erreichbar sein. Den CA-Wechsel vorab planen und bei Bedarf beide Ketten für das Übergangsfenster freigeben.
3. Das Ausführungskonto benötigt erhöhte lokale Rechte für Maschinenzertifikate und Registry. Auf dem Head braucht es außerdem HPC-Rechte zum Lesen und Ändern der Clustereigenschaft. Die Aufgabe benötigt ein geprüftes, lokales Zustandsverzeichnis mit Zugriff für `SYSTEM` und die lokale Administratorengruppe. Die [gemeinsamen Funktionen](../Common.ps1) legen dieses Verzeichnis an und kontrollieren dessen Rechte.
4. Eine neue Generations-ID, den Windows-Thumbprint und SHA-256 über die vollständigen DER-Daten des Blatts festhalten. Der Thumbprint dient der HPC-Bindung. Die zweite Prüfsumme bindet die Freigabe an genau dieses Zertifikat. Ein Hash der PFX-Datei oder einer PEM-Textdatei ist dafür ungeeignet.

### Zulässiges Blatt

| Merkmal | Prüfung auf Verwaltungsstation und Knoten |
|---|---|
| Subject | Nur `CN=<Head>` oder `CN=<Head>.<Domäne>` |
| SAN | Je ein DNS-Kurzname und FQDN für Head und alle Computes, ohne andere Einträge. Großschreibung und Reihenfolge sind frei. Bei 1+8 sind es 18 Namen. |
| Schlüssel und Signatur | RSA mit 2048, 3072 oder 4096 Bit, RSA-PKCS#1-v1.5-Signatur mit SHA-256, SHA-384 oder SHA-512 |
| Basic Constraints | Explizites Endzertifikat, `CA=false`, ohne Pfadlänge |
| Key Usage | Genau `DigitalSignature` und `KeyEncipherment` (`0xA0`) |
| Extended Key Usage | Genau TLS Server Authentication und TLS Client Authentication |
| Erweiterungen | Keine doppelten OIDs und keine unbekannten kritischen Erweiterungen |
| Gültigkeit | Bereits gültig und beim Bereitstellen oder Aktivieren länger als `MinDays` gültig |

Dies ist die Eingangsprüfung des Pakets für die vorgesehene Umgebung. Sie ist enger als ein allgemeines TLS-Profil. Eingehende Zertifikate mit zusätzlichen Subject-Feldern, Wildcards, fehlenden Basic Constraints oder weiteren Nutzungen vor dem Rollout neu ausstellen lassen. Änderung der Knotenliste bedeutet auch Änderung der geforderten SAN-Menge. Eine solche Migration vorab gesondert erproben.

### Vertrauen und Eigentum

| Quelle | Bereitstellung auf dem Knoten | Automatisierte Entfernung nach Freigabe |
|---|---|---|
| `SelfSigned` | PFX mit genau einem Blatt und Schlüssel. Zusätzlich öffentliche Kopie des geprüften Blatts in `LocalMachine\Root` | Ja, inklusive öffentlicher Kopie |
| `EnterpriseCA` | PFX mit Blatt und Schlüssel, CA-Vertrauen bereits vorhanden | Ja, nur Blatt und zugehöriger Schlüssel |
| `ExternalPfx` | Auf der Verwaltungsstation auf ein Blatt und Schlüssel reduzierte PFX. Vertrauen entsprechend `CA` oder `SelfSigned` | Durch externen Eigentümer |
| `ExternalCSR` | Extern signierte Antwort nach Zuordnung zum Antragsschlüssel, Übergabe als PFX | Durch externen Eigentümer |
| `ExistingStore` | Eigentümer installiert Blatt, Schlüssel und Vertrauen vorab auf allen Knoten. Nur Prüfung und lokaler Nachweis, kein Schlüsseltransport | Durch externen Eigentümer |

Für `CA` baut Windows eine [Maschinenkette](https://learn.microsoft.com/dotnet/api/system.security.cryptography.x509certificates.x509chain.-ctor) mit beiden TLS-Nutzungen auf. Die Sperrprüfung läuft im Modus `Online` für alle Zertifikate außer der Wurzel. Windows kann aktuelle Cache-Einträge verwenden. Eine nicht prüfbare Kette, eine unzulässige ausstellende CA oder Wurzel und ein CA-Blatt direkt in `Root` stoppen den Vorgang. Selbst eine mitgelieferte CA erhält nie automatisch Maschinenvertrauen. Für `SelfSigned` werden vor dem Import die Signatur mit dem eigenen öffentlichen Schlüssel sowie die freigegebene Blattidentität geprüft. Die öffentliche Kopie in `Root` erweitert das Vertrauen der ganzen Maschine. Dieses Verfahren bietet keinen zentralen CA-Widerruf.

## Ablauf bei Installation und Wechsel

| Interne Aktion | Was der Knoten prüft und ändert |
|---|---|
| `Stage` | Prüft Profil und Identität, legt erforderliche eigene Objekte an und liest anschließend den Store erneut. Bei vorhandener Quittung nur erneute Prüfung. Keine Änderung der HPC-Bindungen. |
| `Test` | Prüft Quittung, Blatt, Schlüssel, Rechte, Vertrauen und Mindestrestlaufzeit ohne installierte HPC-Rolle. |
| `Check` | Prüft zusätzlich die installierte Rolle und die aktiven Bindungen. Eine kurze positive Restlaufzeit ist zulässig. |
| `Switch` | Prüft neues Blatt, weiterhin gültigen Vorgänger und alle alten Bindungen. Schreibt den neuen Thumbprint. Der Neustart steht noch aus. |
| `Retire` | Prüft aktuelle Generation samt Bindungen und den Besitz am exakt benannten Vorgänger. Entfernt ausschließlich die freigegebenen alten lokalen Objekte. |

Bei der **Erstinstallation** schließt der Plan `Stage` auf allen Mitgliedern ab. Im jeweiligen `Setup` prüft der [Worker](../Operations/Worker.ps1) das Blatt intern mit `Test`, bevor er den Installer startet. Nach dem Neustart kontrolliert `Verify` die aktive Bindung. Nach allen Installationen folgen separate `Check`-Aktionen, SQL-Maschinenprobe, Aufnahme der Computes und Abnahmejobs.

Für einen **Wechsel** die neue Generation vor dem Wartungsfenster auf allen Mitgliedern bereitstellen. Alle neuen Blätter mit `Test` und die aktiven mit `Check` prüfen. Neue Arbeit anhalten und laufende Jobs abschließen lassen. Den freigegebenen Wechsel auf allen Mitgliedern durchführen. Während des Wechsels ist ein unterbrechungsfreier Betrieb nicht zugesichert. Die Knoten kontrolliert neu starten. Erst nach `Check` auf jedem Mitglied, Prüfung des vollständigen Inventars und erfolgreichem Testjob auf allen Computes wieder Arbeit zulassen. Vorgänger bis zum Ende des vereinbarten Rückfallfensters aufbewahren. Widerruf durch die PKI und Entfernung alter Sicherungskopien sind eigenständige Schritte.

Die Computes ändern nacheinander ihre lokale Bindung. Der Head wechselt als letztes Gerät. Auf dem Head ändert das Skript zuerst die Clustereigenschaft `SSLThumbprint`, solange der alte lokale Client den Scheduler noch erreicht, und danach die lokale Bindung. Lokal werden jeweils `HKLM:\SOFTWARE\Microsoft\HPC` und eine bereits belegte 32-Bit-Sicht unter `WOW6432Node` aktualisiert. Geprüft werden `InstalledRole` mit `HN` oder `CN`, `NonDomainRole` als DWORD 0 und auf den Computes der konfigurierte Head in `ClusterConnectionString`. Siehe [Laborreferenz zur Bindung](https://github.com/slawak/hpc-azure/blob/4a2803e5d56b68637cb98c2aa9d1be0e1fcc36d8/src/guest/Certificates.ps1#L235-L295) und [Microsofts Wartungsskript](https://github.com/Azure/hpcpack-template/blob/dea762e0b8150a2fcf9788a8226a48e74f9cd366/Scripts/Update-HpcNodeCertificate.ps1#L317-L326).

### Kontrolle ohne Schreibzugriff

Im freigegebenen Operations-Paket auf dem jeweiligen Server in der erhöhten Windows PowerShell 5.1 ausführen. Die folgenden Befehle lesen nur die vorhandenen Bindungen und das aktive Blatt. Auf dem Head muss der Scheduler erreichbar sein.

```powershell
$ErrorActionPreference = 'Stop'
. .\Operations\Certificate.ps1
$cluster = Get-Content .\Cluster.json -Raw -Encoding UTF8 | ConvertFrom-Json
$bindings = Get-HpcNodeBindings $cluster
$bindings.GetEnumerator() | Select-Object Key, Value
$pin = $bindings['HKLM:\SOFTWARE\Microsoft\HPC']
if ($pin -notmatch '\A[0-9a-f]{40}\z') { throw 'Unexpected thumbprint' }
$leaf = Get-Item -LiteralPath "Cert:\LocalMachine\My\$pin"
try {
    $leaf | Select-Object Subject, Thumbprint, NotAfter, HasPrivateKey
    Get-HpcLeafSha256 $leaf
} finally { $leaf.Dispose() }
```

Alle angezeigten Bindungen müssen nach dem Neustart dem freigegebenen Ziel-Thumbprint entsprechen. Der letzte Wert muss `LeafSha256` entsprechen. Für einen vollständigen Nachweis zusätzlich den regulären Prüfauftrag ausführen.

## Lokale Schlüssel und Wiederanlauf

Die Maschinenablage ist `LocalMachine\My`. Für `ExistingStore` gelten dieselben Schlüsselregeln wie für eigene Importe. Gefordert ist ein nicht exportierbarer Maschinenschlüssel im `Microsoft Enhanced RSA and AES Cryptographic Provider`, Typ 24, `AT_KEYEXCHANGE`. Die Schlüsseldatei gehört SYSTEM oder den lokalen Administratoren. Genau diese beiden Identitäten erhalten Vollzugriff ohne Vererbung. Der Dienstkontext muss hierzu passen. CNG-, HSM- und Benutzerprofilschlüssel werden in diesem Paket nicht unterstützt.

Die Übergabe wird zunächst ohne dauerhaften Schlüssel geöffnet. Für den Wechsel in den klassischen Windows-Provider nutzt das Paket kurzzeitig einen exportierbaren Maschinenschlüssel ohne `PersistKeySet` und verwirft diesen nach der Übertragung. Der dauerhafte Schlüssel erhält einen neuen, zufälligen Container. Ein Abbruch im Import kann verwaiste Objekte hinterlassen. Die [Implementierung im Labor](https://github.com/slawak/hpc-azure/blob/4a2803e5d56b68637cb98c2aa9d1be0e1fcc36d8/src/guest/Certificates.ps1#L100-L193) erklärt die Besonderheit von Windows PowerShell 5.1. Das Kennwort liegt während der Verarbeitung zeitweise im Prozessspeicher. Speicherabbilder und ausführliche Diagnosen entsprechend schützen.

Die lokale Datei `certificate-<id>.json` enthält Cluster, Rechner, Generation, beide Prüfsummen, Quelle, Vertrauensmodus und Schlüsseldateinamen. Sie enthält kein PFX und kein Kennwort. Bei selbst importierten Objekten müssen zusätzlich die Kennzeichnung `HpcOps-<id>` und der Containername passen. Bereits vorhandene Blätter ohne Quittung übernimmt `Stage` nur im expliziten Modus `ExistingStore`. Die Quittung bleibt auch nach der Entfernung erhalten und verhindert die Wiederverwendung einer Generation.

| Fehlerbild | Vorgehen |
|---|---|
| `Stage` abgebrochen, Blatt bereits vorhanden | Thumbprint, DER-Hash, Label, Schlüsseldatei und Quittung abgleichen. Nur nach Besitznachweis und Freigabe unvollständige Objekte bereinigen. Nie beliebige Blätter mit gleichem CN löschen. |
| Alle Knoten vollständig umgestellt und Wechsel abgeschlossen, Rückkehr notwendig | Die ursprünglichen Identitäten und die Verfügbarkeit des Vorgängers kontrollieren. Bei freiem Journal einen vollständigen [Rollback-Plan gemäß Operations, Abschnitt 6.2](Betrieb-Operations.md) mit vertauschten Generationen freigeben. Ein isolierter `Switch` ist kein zulässiger Betriebsauftrag. |
| Innerhalb eines Knotens abweichende Bindungen | Umschaltung stoppen, beide Generationen erhalten, lokale und zentrale Werte dokumentieren. Bindungen sind keine gemeinsame Transaktion. Freigegebenen Reparaturplan mit dem HPC-Verantwortlichen festlegen. Das Paket überschreibt einen Mischzustand nicht automatisch. |
| Vorgänger abgelaufen oder gesperrt | Kein regulärer Wechsel von einem ungültigen aktiven Zertifikat. Wiederherstellung im gesperrten Wartungsfenster separat planen. Ein bereits ersetztes, inzwischen abgelaufenes Blatt lässt sich anhand der bei `Stage` erfassten Identität entfernen. |
| `Retire` unterbrochen | My, Root, Maschinencontainer und Quittung einzeln abgleichen. Bei fehlenden Objekten verbleibende Teile nur manuell nach Freigabe bereinigen. Bei externer Herkunft ist die zuständige Stelle einzubeziehen. |

## Prüfumfang

[NodeCert.Tests.ps1](../tests/NodeCert.Tests.ps1) erzeugt unter PowerShell 7.4+ echte RSA-Testzertifikate im Speicher und prüft unter anderem die 18 SAN-Einträge eines Clusters mit acht Computes. Manipulierte Signaturen, unzulässige Namen, fehlende Nutzungen und falsche Prüfsummen müssen scheitern. Die Tests simulieren Registry, Scheduler und Maschinenablage. Sie verändern keinen Windows-Store.

Der Abnahmelauf muss den Import mit Windows PowerShell 5.1, Schlüsselzugriff nach Neustart, CA-Kette samt Sperrprüfung, erneutes Bereitstellen, beide Wechselrichtungen und explizites Entfernen auf echten Knoten belegen. Zusätzlich externe Zertifikate nach dem Wechsel auf unveränderten Bestand prüfen. Das Ergebnis jeweils über Rechnername, Zeitpunkt, Generation, öffentliche Hashes, Bindungen und Job-ID dokumentieren. Keine Schlüssel oder Auftragsinhalte protokollieren.
