# Lauf 08 mit dem Sandbox-Agenten

Für [Lauf 10 mit neun VMs](../../run10/README.md) gelten eine eigene Lease und der Einstieg `-Action Run10`. Der Agent baut das Labor nach der Abnahme ab. **Ein unabhängiger Timer existiert in diesem Profil nicht.** Scheitert der Abbau, muss die Aufsicht über den [manuellen Notabbau](access/Access.md#manueller-notabbau) eingreifen. Die [Einzelbefehle für Lauf 10](access/Access.md#lauf-10) beschreiben den Ablauf von der Vorprüfung bis zur Bereinigung.

Die folgenden Schritte betreffen den früheren Lauf 08.

Der Agent baut ein neues Azure-Labor mit sieben Windows-Servern auf. Configuration Manager (MCM) verteilt HPC Pack 2019 Update 3, Build 8364. Die Aufgabe ist erfüllt, wenn beide Compute-Knoten mit zwei Generationen von CA-Zertifikaten Jobs ausführen, die Nachweise geprüft sind und der Betreiber den Abbau bestätigt hat.

Der Ablauf verwendet das WSL-Verfahren aus Lauf 06/07 mit **eigenem Profil `hpc-mcm`, eigener Anmeldung und eigenem Terraform-State**. Der Betreiber behält die Kontrolle über Berechtigungen und Löschtermin. Für den ersten Versuch empfiehlt sich die schrittweise Ausführung. [Prüfstand und offene Abnahmen](../Review.md) beschreiben die Grenzen der Simulation.

## Interaktiv mit manuellem Abbau

Mit `-ManualCleanup` entscheidet der Betreiber über die Löschung. Nach der Sandbox-Einrichtung und der Medienfreigabe in Abschnitt 2 direkt [Zugang ohne Löschautomatik einrichten](access/Access.md#manueller-abbau). Die Schritte zur Lease und zum Zeitgeber im folgenden Standardablauf entfallen. `Check` muss den Zugriff auf `rg-hpc-test-probe` und die Ressourcenliste dieser Gruppe ausdrücklich verweigern.

Im Arbeitsverzeichnis des Agenten den Auftrag schrittweise ausführen. Nach `Plan` die Freigabe des Betreibers abwarten. Nach `Export` die Ergebnisse prüfen und das Labor stehen lassen. `Full` und `Destroy` sind gesperrt. Auch bei einem Abbruch entscheidet der Betreiber über den Abbau. Der Ablauf des Zertifikats löscht keine Ressourcen.

## 1. Aufgaben im Standardablauf mit Löschautomatik

| Verantwortlich | Aufgabe |
|---|---|
| Betreiber | Medien, Lizenzen und Signaturen prüfen. Kosten und Quoten prüfen. Zwei Gruppen, Zeitgeber, eingeschränkte Rolle, Richtlinie und temporäre Identität einrichten. Zugriff entziehen und Abbau bestätigen. |
| Agent in WSL | Terraform ausführen, Domäne und CA aufbauen, SQL und MCM installieren, Übergaben und Tasksequenzen steuern, Nachweise prüfen und Arbeitsressourcen löschen. |
| CM01 und vier MCM-Clients | Tasksequenzen auf SQL01, HN01, CN01 und CN02 ausführen. SQL-Datenbanken initialisieren, Zertifikate prüfen und wechseln, HPC installieren, Neustarts und Jobs belegen. |
| Logic App in der Steuergruppe | Die markierte Laborgruppe nach Ablauf der Frist löschen, auch wenn WSL beendet wurde. |

[Topologie und manuelle Alternative](../README.md) verwenden dieselben Server und Tasksequenzen. Für die automatisierte Variante bleibt Bastion aus. Die Agentenrechte umfassen die Administration aller sieben VMs, einschließlich DC01 und CA01. Auch SQL-Kennwörter, Zugangsdateien und Laborschlüssel müssen deshalb als für den Agenten zugänglich betrachtet werden. Nur Testdaten verwenden und keine Verbindung zu produktiven Netzen herstellen.

## 2. Als Betreiber vorbereiten

Alle Schritte beginnen in der geprüften Betreiberkopie. Das WSL-Terminal des Betreibers und die Agentensitzung bleiben getrennt. Für jede Freigabe mit einem frischen Arbeitsbereich starten. Eine bestehende Installation kann durch geänderte Datenträgernamen ersetzt werden.

1. [Offline-Tests ausführen](../Review.md). [Das WSL-Profil einrichten](sandbox/Sandbox.md), Agenten-Arbeitsverzeichnis und Provider-Mirror erstellen. `Probe` und `TestProviders` im Profil ausführen. Beide brauchen keinen Azure-Zugang. Die Anleitung liefert `$agentRepo` und `$run`.
2. [Medienweg wählen und freigeben](Media.md). Im Evaluierungsmodus laden CM01 und SQL01 die Programme selbst. CM01 signiert das Paket mit einem temporären Laborschlüssel. Alternativ stellt der Betreiber vier private ZIP-Dateien und signierte Skripte bereit. In diesem Fall müssen die Leselinks die gesamte Agentenlaufzeit abdecken.
3. [Infrastruktur, Schritte 1 und 2](../infra/README.md) ausführen. Sweden Central benötigt 24 freie vCPUs, davon 12 DSv5 und 12 Dasv7. Kosten einschließlich der Medienablage prüfen. `New-McmLease.ps1` liefert `$lease`. Hier mit der **leeren** Gruppe anhalten. Der Timer läuft ab jetzt.
4. [Zugang vorbereiten und prüfen](access/Access.md). Kontingent, Zeitgeber und wirksame Richtlinie prüfen. `Prepare` und `Audit` ausführen. `$labId`, `$scope` und die Ablaufzeit für den Abschluss sichern. Dem Agenten nur die Labor-ID und den Auftrag mitteilen.
5. [Schutzgrenzen prüfen](access/Guard.md). Bei fehlender Ablehnung, unbekannten Rollen, abweichender Richtlinie oder fehlendem Zeitgeber keine Bereitstellung starten. Der Dienstprinzipal hat keinen Auftrag außerhalb der Laborgruppe. Die NSG-Zuordnung bleibt innerhalb dieser Gruppe änderbar. Der Kostenvergleich ist eine Schätzung.

## 3. Im Profil ausführen

Die Beispiele starten einzelne Befehle im selben Codex-Profil aus dem WSL-Terminal des Betreibers. Bei einer interaktiven Agentensitzung `codex -C $agentRepo` starten, das aktive Profil `hpc-mcm` prüfen und darin das veröffentlichte Skript mit PowerShell und denselben Argumenten aufrufen. Der genaue Befehl steht im [Sandbox-Handbuch](sandbox/Sandbox.md). Niemals das Skript direkt aus dem beschreibbaren Checkout ausführen.

### Netzwerkzugriff und Infrastruktur prüfen

```powershell
$PSNativeCommandUseErrorActionPreference = $true
codex sandbox -C $agentRepo -P hpc-mcm -- @run -Action Check
codex sandbox -C $agentRepo -P hpc-mcm -- @run -Action Plan
```

`Check` muss die Laborgruppe lesen können und zwei ausdrückliche Zugriffsverweigerungen für Steuergruppe und Zeitgeber erhalten. [Plan und Bereitstellung](terraform/Terraform.md) prüfen die erwarteten 38 Neuanlagen einschließlich 14 Kennwörtern. Nur bei korrektem Plan und ausreichender Restzeit fortfahren.

```powershell
codex sandbox -C $agentRepo -P hpc-mcm -- @run -Action Apply -ConfirmLab $labId
codex sandbox -C $agentRepo -P hpc-mcm -- @run -Action Verify
```

### Site aufbauen und HPC installieren

Jeder Aufruf arbeitet bis zum angegebenen Ziel. Nach bestätigten Schritten speichert der [Controller](Workflow.ps1) den Stand. Die Befehle für den ersten Test einzeln ausführen und den letzten Beleg sowie die verbleibende Zeit prüfen.

```powershell
codex sandbox -C $agentRepo -P hpc-mcm -- @run -Action Domain -ConfirmLab $labId
codex sandbox -C $agentRepo -P hpc-mcm -- @run -Action Site -ConfirmLab $labId
codex sandbox -C $agentRepo -P hpc-mcm -- @run -Action Preflight -ConfirmLab $labId
codex sandbox -C $agentRepo -P hpc-mcm -- @run -Action Install -ConfirmLab $labId
codex sandbox -C $agentRepo -P hpc-mcm -- @run -Action Rotate -ConfirmLab $labId
codex sandbox -C $agentRepo -P hpc-mcm -- @run -Action Workloads -ConfirmLab $labId
codex sandbox -C $agentRepo -P hpc-mcm -- @run -Action Export -ConfirmLab $labId
```

| Ziel | Erwartetes Ergebnis |
|---|---|
| `Domain` | DC01 betreibt `hpc.test`. Die fünf Mitglieder sind beigetreten. CA01 bleibt in der Arbeitsgruppe. |
| `Site` | [Zwei SQL-Instanzen, SQL-TLS, Site H08](site/Site.md), vier genehmigte Geräte, geschützte Freigaben und geprüftes Paket. |
| `Preflight` | Schritt 01 prüft Identitäten und Bereitschaft der Zielsysteme. |
| `Install` | [Probe, Sperrprüfung und Freigabe der CA](rollout/Rollout.md), SQL-Initialisierung, Installation von Head und Compute sowie erster Jobdurchlauf bis Schritt 21. |
| `Rotate` | Zertifikat und Schlüssel wechseln, Bindungen und Funktion prüfen. Regulär bis 31, bei vorab freigegebenem Rollback mit Rückwechsel und erneuter Rotation bis 51. |
| `Workloads` | Zweite vollständige Jobserie und abschließende Prüfungen. Optionaler Rückbau der alten Bindung nach [Paketplan](../common/Plan.ps1). |
| `Export` | Berichte von CM01 abrufen und auf Reihenfolge, Anzahl, Größe und SHA-256 prüfen. |

Für Folgeversuche gibt es zwei Sammelbefehle. `Run` beginnt mit der Prüfung einer bereits bereitgestellten Umgebung und arbeitet bis zum Export. `Full` beginnt bei einer leeren Laborgruppe, führt Plan und Apply selbst aus und startet nach erfolgreichem Export sofort Destroy. **Full überspringt die manuelle Sichtprüfung des Plans.** Beide benötigen `-ConfirmLab $labId`. Die Freigabe und abschließende Bereinigung durch den Betreiber bleiben erforderlich.

## 4. Ergebnis sichern und abbauen

Die Sollwerte des Standardlaufs sind **39 Schritte, 64 Gerätezuweisungen, 14 Jobs, 90 Tasks und sechs belegte Neustarts im HPC-Ablauf**. Neustarts beim Aufbau der Site kommen hinzu. Für Rollback oder Entfernung von v1 gelten [abweichende Sollwerte](rollout/Client.ps1).

Nur `summary.json`, `jobs.csv` und `reboots.csv` aus `~/.local/state/hpc-azure-mcm/work/results` nach Sichtprüfung übernehmen. Inventar, Pläne, Zustand, CMS-Dateien, private Protokolle und die Übergabe enthalten vertrauliche Daten. Vor dem Löschen bei Bedarf weitere Originalbelege auf CM01 gesichert prüfen.

Nur im Standardablauf mit Löschautomatik ausführen.

```powershell
codex sandbox -C $agentRepo -P hpc-mcm -- @run -Action Destroy -ConfirmLab $labId
```

Nach erfolgreichem `Full` entfällt dieser Aufruf. Agentensitzung beenden. Im Betreiberterminal [Revoke und Cleanup ausführen](access/Access.md#4-entziehen-und-aufräumen). Die Löschung beider Gruppen, des Dienstprinzipals und der temporären Berechtigungen kontrollieren. Medienablage, Leselinks und lokale Daten getrennt bereinigen. Der Zeitgeber entfernt ausschließlich die Laborgruppe.

## 5. Nach einem Abbruch

- Bei Verdacht auf Missbrauch die Agentensitzung beenden und sofort als Betreiber `Revoke` ausführen. Den Timer bis zum bestätigten Abbau aktiv lassen.
- Bei offenem SQL-Recht zuerst `-Action RevokeSqlInit -ConfirmLab $labId` ausführen und das Ergebnis auf SQL01 prüfen. Eine unterbrochene Freigabe wird nur abgefragt. Zusätzlich ist der [lokale Rechteentzug nach 65 Minuten](site/Site.md) vorgesehen. Bei unerreichbarem Gast bleibt sein Erfolg offen.
- Bei unklarer ARM-Antwort die zugehörige VM und den aufgezeichneten Befehlsnamen im Aktivitätsprotokoll prüfen. [Remote.ps1](Remote.ps1) fragt einen offenen Befehl erneut ab. Bei unbekanntem Zustand weder Journale löschen noch einen zweiten Installationsvorgang starten.
- Bei intaktem Terraform-State, bestätigtem Gastzustand und ausreichender Zeit dieselbe Etappe oder `Run` fortsetzen. Nach einem unvollständigen Apply mit `Verify` prüfen. Wenn eine sichere Fortsetzung ausscheidet, kontrolliert abbauen oder die Löschung durch den Zeitgeber überwachen.
- Die Agentenanmeldung endet 15 Minuten vor dem Löschtermin. Bereits ausgestellte Tokens können länger gültig sein. Die Laufzeit für eine vollständige Site mit allen Jobs innerhalb des gewählten Zeitfensters muss der erste Azure-Test zeigen.
