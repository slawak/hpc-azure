# Zugriff für den WSL-Agenten in Lauf 08

Der Betreiber lässt die [Sandbox](../sandbox/Sandbox.md) unter `hpc-mcm` mit einem getrennten Checkout laufen. Sie erhält eine neue Entra-Anwendung mit eigenem Dienstprinzipal und einer befristeten Zertifikatsanmeldung. Die Rollen und die Anmeldedaten aus Lauf 06 und 07 bleiben unverändert.

Der Dienstprinzipal darf innerhalb einer einzigen, neu angelegten Laborgruppe Infrastruktur erstellen und über Run Command die sieben Labor-VMs administrieren. Das schließt die Domäne, den CA-Schlüssel auf CA01 und die MCM-Site ein. Wer einen Prozess als Administrator einer Labor-VM starten kann, hat dort auch Zugriff auf die vertraulichen Laufdaten. Das Labor benötigt eine isolierte Domäne, eigene Schlüssel, eigene Zugangsdaten und ein getrenntes Netzwerk. Keine produktiven Systeme einbinden.

## 1. Voraussetzungen für den Betreiber

Aus einer geprüften Arbeitskopie in der normalen WSL-PowerShell arbeiten. Der Betreiber braucht für das gewählte Testabo die Berechtigungen für [Labor und Löschautomatik](../../infra/README.md), das Anlegen der [benutzerdefinierten Rolle](https://learn.microsoft.com/azure/role-based-access-control/custom-roles-rest) und der [Azure Policy](https://learn.microsoft.com/azure/governance/policy/overview) samt Zuweisungen. Er muss die Wirksamkeit der Zuweisungen im Abo lesen können. Zur Prüfung der Durchsetzung wird ein ausdrücklich verbotener Anlegeversuch für eine leere Netzwerksicherheitsgruppe im Labor ausgeführt.

Im ausgewählten Entra-Mandanten muss der Betreiber die [Anwendung](https://learn.microsoft.com/graph/api/application-post-applications), den [Dienstprinzipal](https://learn.microsoft.com/graph/api/serviceprincipal-post-serviceprincipals) und ein [Zertifikatsattribut](https://learn.microsoft.com/graph/applications-how-to-add-certificate) anlegen und wieder entfernen können. Er muss außerdem bestehende Anmeldemittel, Gruppenmitgliedschaften und App-Rollenzuweisungen dieser neuen Identität über Microsoft Graph prüfen können. Die Implementierung verwendet die interaktive Azure-CLI-Anmeldung des Betreibers. Sie gibt dem Agenten keine Graph-Berechtigungen.

Vor dem Anlegen der Gruppen die Sandbox, den privaten Terraform-Mirror und die Freigabe der Installationsmedien vorbereiten. [Register-McmMedia.ps1](../Register-McmMedia.ps1) schreibt die genehmigten Medienverweise nach `handoff/media.json`. Der Azure-CLI-Cache des Betreibers und sein privates Journal unter `~/.local/state/hpc-azure-mcm-operator` müssen außerhalb der Sandbox bleiben. Den Agenten anhalten, bevor der Betreiber die Übergabe ändert.

## Lauf 10

Für diesen Lauf die Sandbox, den privaten Provider-Mirror, die [Medien](../Media.md) und die [Standortintegration](../../../run10/README.md#standortanbindung) vorbereiten. Im Betreiberterminal enthält `$account` die geprüften Werte für `TenantId` und `SubscriptionId`. `$hourlyUsd` ist die geprüfte Gesamtschätzung pro Stunde für [neun VMs und Nebenkosten](../../infra/README.md). `$remainingUsd` ist das bestätigte Restbudget. Beide Angaben sind Pflicht. Die Skripte rechnen für 48 Stunden zuzüglich 30 Minuten und 10 % Reserve. Die Schätzung und der Budgetbetrag stehen in den Tags der beiden Gruppen und der Logic App.

```powershell
$cost = @{EstimatedHourlyUsd=$hourlyUsd; RemainingUsd=$remainingUsd}
./mcm/infra/New-McmLease.ps1 @account @cost -Run10 -WhatIf
```

Nach Kostenfreigabe und vor der Ausführung den unabhängigen Zeitgeber einrichten. Warten, bis mindestens ein erfolgreicher Timerlauf vorliegt und die Berechtigungen repliziert sind. Die Kapazitätsprüfung liest den aktuellen Zustand erneut.

```powershell
$lease = ./mcm/infra/New-McmLease.ps1 @account @cost -Run10
./mcm/infra/Test-McmCapacity.ps1 @account -ResourceGroupName $lease.ResourceGroupName
$scope10 = $account.Clone()
$scope10.LeaseId = $lease.LeaseId
$scope10.Run10 = $true
$access = './mcm/agent/access/Initialize-McmAccess.ps1'
$issued = & $access @scope10 -Action Prepare
& $access @scope10 -Action Audit -ConfirmLab $issued.LabId
```

Der Zeitgeber startet mit der Lease. Das Agentenzertifikat endet 15 Minuten vor der 48-Stunden-Grenze. `-ManualCleanup` und `Renew` sind für Lauf 10 gesperrt. Die Rolle des Agenten behält die bisherigen Aktionen im Labor. Auf OPS01 erhält das Konto McmAdmin lokale Administratorrechte für die Verwaltung. Die lokale Laborintegration prüft auf OPS01 und CA01 die PowerShell-Version und installiert bei Bedarf das freigegebene Paket. CA01 bleibt in der Arbeitsgruppe. DC01 setzt das Ablaufdatum für McmJoin auf höchstens sechs Stunden nach Beginn der Site-Beitritte und spätestens auf das Medienende. Ein lokaler SYSTEM-Auftrag entzieht dem Konto bei Ablauf das Recht zum Anlegen von Computern in der MCM-OU. Bei erfolgreichem Abschluss prüft der Controller die vier Site-Beitritte und entfernt den Auftrag nach bestätigtem Entzug.

Wenn der Controller bei einer SQL-Freigabe ausfällt, erlaubt der Agent `-Action RevokeSqlInit -ConfirmLab $issued.LabId` für das registrierte Labor. Der Wiederanlauf prüft nur den ursprünglichen Auftrag auf SQL01 und entzieht die Berechtigung. Der Controller sendet weder eine neue Freigabe noch einen neuen Einrichtungsauftrag. `-Action Destroy` versucht den Entzug auch selbstständig. Bei unbestätigtem Ergebnis bleiben die lokale SQL-Sicherung und die unabhängige Löschautomatik aktiv. Die Löschung des Labors hat Vorrang vor weiteren fachlichen Schritten.

Die Agentenaktion `Run10` versucht auch bei Fehlern den Terraform-Abbau und prüft das leere Inventar. Bei Ausfall des Agenten läuft die separate Logic App weiter. Sie stößt ab Fälligkeit im Dreiminutentakt die Gruppenlöschung an. Der tatsächliche Abschluss hängt von Azure ab. Bei `Revoke` verschiebt der Betreiber die registrierte Kombination aus `Run10.psm1` und `run10.json` automatisch unter `run10-<RunId>` in die private Betreiberablage. Fremde oder geänderte Dateien bleiben zur Prüfung erhalten. Nach dem Agentenende verbleiben beim Betreiber der Entzug des Zugangs und das Entfernen der leeren Gruppe, Steuergruppe und der Rollendefinitionen. `Cleanup` erst nach bestätigtem Abbau oder abgeschlossener Gruppenlöschung ausführen.

```powershell
& $access @scope10 -Action Revoke -ConfirmLab $issued.LabId
& $access @scope10 -Action Cleanup -ConfirmLab $issued.LabId
```

## Manueller Abbau

Nach der Sandbox-Einrichtung und Medienfreigabe diesen Abschnitt anstelle der Schritte 2 bis 4 verwenden. Er benötigt die vorhandene Gruppe `rg-hpc-test-probe` als Leseprobe. Sie bleibt unverändert. `Prepare` prüft die Quoten und erstellt eine neue Laborgruppe, die Rolle, die Richtlinie und den Zugang. Es gibt keine Steuergruppe, Logic App oder automatische Löschung. Die Markierung `hpcExpiry` bezeichnet hier das Ende des Zugangs. Die acht Stunden beginnen beim ersten echten `Prepare` und schließen die Verteilung der Richtlinie ein.

```powershell
$access = './mcm/agent/access/Initialize-McmAccess.ps1'
$scope = $account.Clone()
$scope.ManualCleanup = $true
$scope.LabKey = [guid]::NewGuid().ToString()
$labId = "hpcmcm08-$($scope.LabKey.Substring(0,8))"
& $access @scope -Action Prepare -LifetimeMinutes 480 -WhatIf
```

Nach erfolgreicher Vorschau mit derselben Kennung fortfahren. Bei einer Wiederholung von `Prepare` den Schlüssel beibehalten. Das geschützte Betreiberjournal enthält ihn im Feld `lease`.

```powershell
$issued = & $access @scope -Action Prepare -LifetimeMinutes 480
& $access @scope -Action Audit -ConfirmLab $labId
codex sandbox -C $agentRepo -P hpc-mcm -- @run -Action Check
```

`Check` verlangt zwei Ablehnungen mit HTTP 403 und `AuthorizationFailed` für die Probegruppe und ihre Ressourcenliste. Erst dann `codex -C $agentRepo` interaktiv starten. Den Agenten nach dem Export anhalten. Nach Sitzungsende den Zugang entziehen. Die Ressourcen bleiben bestehen und können weiter Kosten verursachen.

```powershell
& $access @scope -Action Revoke -ConfirmLab $labId
```

Der Betreiber löscht die Laborgruppe zum selbst gewählten Zeitpunkt. Erst nach dieser Löschung mit `& $access @scope -Action Cleanup -ConfirmLab $labId` die Rollen- und Richtliniendefinitionen entfernen. `Cleanup` verweigert die Ausführung, solange die Gruppe vorhanden ist.

### Zugang im laufenden Labor erneuern

Vor Ablauf des Zertifikats den Controller an einem bestätigten Kontrollpunkt pausieren. Offene Gastbefehle und die temporäre SQL-Freigabe vorher abschließen. Der Betreiber verwendet das bestehende `$scope` mit `ManualCleanup` und denselben Laborschlüssel. Die neue Frist beginnt beim tatsächlichen Aufruf von `Renew`. Die Vorschau prüft den bestehenden Zugang und die Medienfreigabe.

```powershell
& $access @scope -Action Renew -ConfirmLab $labId -LifetimeMinutes 480 -WhatIf
& $access @scope -Action Renew -ConfirmLab $labId -LifetimeMinutes 480
& $access @scope -Action Audit -ConfirmLab $labId
codex sandbox -C $agentRepo -P hpc-mcm -- @run -Action Check
```

`Renew` ersetzt das Zertifikat derselben Anwendung, aktualisiert die Zeitgrenze der Richtlinie und die Gruppenmarkierung und veröffentlicht die geprüfte Übergabe. Lauf-ID, VM-Zuordnung, Medien, Terraform-State und Fortschritt bleiben erhalten. Bei einem Abbruch nach Anlage von `renewal.json` die Fehlermeldung prüfen und denselben `Renew`-Aufruf wiederholen. Die vorgemerkte Frist und der private Schlüssel bleiben für die Wiederaufnahme erhalten. Keine neue Gruppe erzeugen und das Betreiberjournal nicht entfernen. Erst nach erfolgreichem Audit und `Check` einen neuen Controllerprozess starten und die letzten Gastbelege abgleichen.

## 2. Neue Laborgruppe mit Löschautomatik freigeben

Die Schritte 1 und 2 der [Infrastrukturanleitung](../../infra/README.md) liefern `$account` und `$lease`. Danach **kein manuelles Terraform Apply** durchführen. Die Gruppe muss leer bleiben. Den ersten erfolgreichen Durchlauf der unabhängigen Löschautomatik und die Verteilung der RBAC-Rechte abwarten. Die Kapazitätsprüfung vor der Freigabe ausführen.

```powershell
./mcm/infra/Test-McmCapacity.ps1 @account -ResourceGroupName $lease.ResourceGroupName
$access = './mcm/agent/access/Initialize-McmAccess.ps1'
$scope = @{
    SubscriptionId = $account.SubscriptionId
    TenantId       = $account.TenantId
    LeaseId        = $lease.LeaseId
}
$issued = & $access @scope -Action Prepare
$issued | Format-List
$labId = $lease.ResourceGroupName.Substring(3)
& $access @scope -Action Audit -ConfirmLab $labId
```

[Prepare](Initialize-McmAccess.ps1) prüft den Timer, die leere Laborgruppe, das Quellmanifest und die Freigabe der Medien. Es legt die neue Identität an und prüft [Rolle und Policy](Guard.md). Bei neuer Policy wartet das Skript vor dem Test fünf Minuten auf die Verteilung. Erst nach einer nachgewiesenen Ablehnung durch die erwartete Policy und dem Rücklesen der Rollenzuweisung wird das für diesen Lauf erzeugte Zertifikat veröffentlicht. Die letzte Viertelstunde der Lease bleibt für den Betreiber reserviert. Das Anmeldezertifikat endet 15 Minuten vor dem Löschtermin.

Der Agent darf `handoff/agent.json`, `handoff/certificate.pem` und `handoff/media.json` lesen. Der private Schlüssel ist für die Anmeldung erforderlich und kann von Prozessen in der Sandbox kopiert werden. Die [serverseitige Begrenzung der Rolle und des Geltungsbereichs](https://learn.microsoft.com/azure/role-based-access-control/best-practices) ist deshalb entscheidend. Auch eine bereits ausgestellte Zugriffsmarke kann nach Ende der Zertifikatsgültigkeit noch verwendbar sein. Den Entzug und den Abbau ausdrücklich prüfen.

Eine fehlende oder unvollständige Bestätigung stoppt die Freigabe. Bei noch laufender Verteilung der Azure-Rechte später `Prepare` mit denselben Daten wiederholen. Falls die Policy noch nicht wirksam war, kann eine unverbundene NSG namens `deny-probe-<LabId>` entstanden sein. Vor einer Wiederholung nur dieses Objekt mit der korrekten Laborgruppe, Markierung und leerer Konfiguration abgleichen und als Betreiber entfernen. Bei unklarer Eigentümerschaft den Versuch anhalten. Die Lauf-ID und weitere Objekt-IDs stehen im privaten `control.json` des Betreibers.

## 3. Grenze prüfen und beobachten

Der [Agent](Agent.ps1) verwendet den separaten CLI-Cache und meldet sich mit dem Schlüssel des Dienstprinzipals an. Er vergleicht Typ, Mandant, Anwendung und Abonnement. Jeder Start mit Azure-Zugriff setzt einen erfolgreichen Abruf der markierten Laborgruppe voraus. Der Zugriff auf die Steuergruppe und der direkte Zugriff auf die Logic App müssen beide mit HTTP 403 und `AuthorizationFailed` scheitern. Ein fehlendes Objekt oder ein Verbindungsfehler reicht nicht als Beleg.

Diese beiden Tests sind Stichproben. Sie prüfen keine fremden Produktionsgruppen. `Audit` gleicht zusätzlich die für diese Identität sichtbaren direkten Rollenzuweisungen im bekannten Abo, die Verzeichnisobjekte, das Ablaufdatum, die Berechtigungen der Löschautomatik und die aktive Policy mit dem Betreiberjournal ab. Die Prüfung funktioniert auch nach der Bereitstellung. Bei Abweichungen die Agentensitzung stoppen und den Zugriff entziehen.

## 4. Entziehen und aufräumen

Regulär zuerst über den Agenten die geprüften Ergebnisse sichern und Terraform Destroy ausführen. Die Agentensitzung beenden. Im Notfall sofort `Revoke` ausführen. Dazu werden weder eine gültige Agentenanmeldung noch die Medien benötigt. Bei einem abgebrochenen `Prepare` die Kennung direkt aus `$lease.ResourceGroupName.Substring(3)` ableiten.

```powershell
& $access @scope -Action Revoke -ConfirmLab $labId
& $access @scope -Action Cleanup -ConfirmLab $labId
az group exists --subscription $account.SubscriptionId --name $lease.ResourceGroupName
az group exists --subscription $account.SubscriptionId --name $lease.ControlGroupName
```

`Revoke` versucht den Entzug der Rolle, das Entfernen der Entra-Objekte und die Beseitigung der lokalen Zertifikatsdateien und Übergabedateien unabhängig voneinander. Ein verändertes `media.json` bleibt zur Prüfung erhalten. Diese Datei als Betreiber prüfen und aus der Übergabe entfernen. Bei Teilerfolg nach Prüfung und Replikation `Revoke` wiederholen.

`Cleanup` akzeptiert eine leere markierte oder bereits gelöschte Laborgruppe. Verbleiben VMs oder andere Ressourcen, bleibt der Timer aktiv. Nach dessen Ausführung den Abbau prüfen und `Cleanup` wiederholen. Nur der Betreiber entfernt die Rollen- und Policydefinitionen sowie die Steuergruppe. Die Logic App löscht ausschließlich die Laborgruppe.

Beide Gruppenabfragen müssen `false` ergeben. Privaten CLI-Cache, Medienzugriffe, Terraform-State und Arbeitsverzeichnisse sicher bereinigen. Das geprüfte Betreiberjournal geschützt archivieren. Die Bereinigung lokaler Dateien widerruft keine bereits kopierten Medien-URLs. Deren Gültigkeit gesondert begrenzen und überprüfen.

## Prüfumfang

[Die Offline-Tests](../../tests/McmAccess.Tests.ps1) simulieren Azure und Graph. Unter Linux nutzen sie eine lokal erzeugte, kurzlebige Testidentität und prüfen den erneuten Einstieg nach einem Fehler, abweichende Rechte, falsche Zielgruppen sowie den getrennten Entzug der Anmeldemittel. Das Verhalten des konkreten Mandanten, die Zeit bis zur Durchsetzung der Policy, die tatsächlichen Ablehnungen und die Löschung der Gruppen gehören in den ersten Azure-Test.
