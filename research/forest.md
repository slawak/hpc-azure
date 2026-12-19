# Eigener Test-Forest auf DC01

Das Labor erzeugt eine **neue, isolierte AD-DS-Gesamtstruktur** mit einer einzigen Domäne `hpc.test` und dem NetBIOS-Namen `HPCLAB`. Die [Test-Endung](https://www.rfc-editor.org/rfc/rfc2606.html#section-2) soll keine öffentliche Zone ersetzen. Für einen Aufbau im eigenen Unternehmen sind entsprechend registrierte Namen und eine separate Architekturprüfung nötig. Kein Peering zu produktiven Netzen, keine Vertrauensstellung, kein Entra Connect. Nach dem Domänenaufbau richtet der Controller die [eigenständige Stamm-CA](authority.md) im lokalen WSL-Profil auf CA01 ein. CA01 bleibt außerhalb des Forests. Bei vier VMs ist die CA auf DC01 optional. Microsoft Entra bleibt für Azure und Azure SQL zuständig.

## Aufbau und Prüfpunkte

| Schritt in [Forest.ps1](../src/guest/Forest.ps1) | Erwartung |
|---|---|
| `Promote` | Nur als SYSTEM auf einem frischen, eigenständigen DC01 mit en-US Windows Server 2025 und IP 10.77.0.4. Ein geschützter Beleg `C:\ProgramData\Hpc8364Lab\forest.json` bindet den Versuch an die Labor-ID. |
| Datenplatte | Laut [Azure-Empfehlung](https://learn.microsoft.com/azure/architecture/reference-architectures/identity/adds-extend-domain) erhalten NTDS, Protokolle und SYSVOL eine eigene dauerhafte [Managed Disk](../infra/compute.tf) ohne Hostcache. [IMDS](https://learn.microsoft.com/azure/virtual-machines/instance-metadata-service) muss genau eine passende Datenplatte mit dem erwarteten Namen, LUN 0 und 32 GiB melden. Auf dem Gast müssen auch Größe, [SCSI-LUN](https://learn.microsoft.com/azure/virtual-machines/windows/azure-to-guest-disk-mapping) und RAW-Status passen. Nur diese neue Platte wird mit GPT und NTFS als F: initialisiert. Ein bereits verwendetes F: oder Fremddaten führen zum Abbruch. |
| Neustart | [Install-ADDSForest](https://learn.microsoft.com/en-us/powershell/module/addsdeployment/install-addsforest?view=windowsserver2025-ps) erzeugt die neue Gesamtstruktur, installiert DNS und setzt das gesonderte DSRM-Kennwort. Es gibt keine DNS-Delegation in einer übergeordneten Zone. Den notwendigen Neustart löst der Controller unmittelbar im Anschluss über ARM aus. Der folgende Schritt prüft die geänderte Windows-Startzeit und die PDC-Rolle. |
| `Directory` | DNS-Client auf DC01 auf die eigene IP setzen. Externe Auflösungen und private Azure-DNS-Zonen über den [Azure-Resolver](https://learn.microsoft.com/azure/virtual-network/virtual-networks-name-resolution-for-vms-and-role-instances) 168.63.129.16 weiterleiten. Das Azure-NIC der Mitglieder muss schon im Terraform-Plan DC01 als DNS nennen. Auf dem DC die Dienste ADWS, NTDS, DNS, Netlogon sowie SYSVOL, NETLOGON und den SRV-Eintrag `_ldap._tcp.dc._msdcs.hpc.test` prüfen. |
| Beitritt | [Member.ps1](../src/guest/Member.ps1) verbindet HN01, CN01 und CN02 mit der Domäne. Bei vorbestehenden Computerobjekten oder gescheitertem Beitritt den Zustand prüfen. Keine gelockerten Regeln für die Wiederverwendung alter Konten einrichten. |
| `Seal` | Genau drei passende, aktivierte Computer mit richtiger DNS-Zuordnung in `OU=HPC,DC=hpc,DC=test` verlangen. Dann `hpcjoin` deaktivieren und die direkte ACL-Delegation auf dieser OU entfernen. |
| `DirectoryCheck` | Nur lesende Prüfung von DC, DNS, OU, Gruppen, Konten, Computern, Quota und entzogener Delegation. Es werden keine Kennwörter für diesen Schritt benötigt. |

## Konten und Vertrauensgrenzen

Das Konto des DC-Administrators und das gesonderte DSRM-Kennwort sind hochprivilegiert. Sie gehören nicht auf HPC-Server. Wie die Kennwörter der Testkonten sind sie im Terraform-State schutzbedürftig. Lokale Laborausführung, private Zustandsablage und kontrollierter Abbau sind Voraussetzung.

Die drei Domänenbenutzer liegen in `CN=Users,DC=hpc,DC=test`. Sie müssen die primäre Gruppe mit RID 513 und keine direkten zusätzlichen Gruppenmitgliedschaften besitzen. Die Prüfungen decken weder alle effektiven Rechte noch SID-Historie, GPOs oder spezielle Gruppenmitgliedschaften ab.

- `HPCLAB\hpcsetup` dient dem Setup und der Administration auf den drei HPC-VMs. Der DC gehört ausdrücklich nicht dazu.
- `HPCLAB\hpcjob` ist das reguläre Testkonto für Scheduler-Jobs.
- `HPCLAB\hpcjoin` erhält für höchstens einen Tag ein Anmeldefenster. [Microsoft beschreibt für neue Computerobjekte](https://learn.microsoft.com/windows-server/identity/ad-ds/manage/active-directory-domain-join-permissions) die explizite Berechtigung `CreateChild` auf die [Computerklasse](https://learn.microsoft.com/windows/win32/adschema/c-computer). Die Delegation ist auf die neue OU beschränkt und wird nicht vererbt. Die domänenweite `ms-DS-MachineAccountQuota` wird in dieser frischen Testdomäne auf 0 gesetzt. Die Delegation selbst begrenzt die Namen oder Zahl der Computer nicht. Bis zum Abschluss von `Seal` daher keinen Fremdzugriff zulassen. Das Deaktivieren widerruft bereits ausgestellte Tickets nicht sofort und ändert keinen Objekteigentümer.

## Abbruch und Wiederanlauf

Bei ungeklärtem Promotionsbeleg, unpassender Datenplatte oder fehlendem DC die Ereignisprotokolle sowie `%windir%\debug\dcpromo.log` prüfen. Den Schutzbeleg nicht entfernen und Datenträger nicht neu formatieren. Bei einem abgebrochenen Beitritt den Zeitrahmen des Join-Kontos und `%windir%\debug\NetSetup.log` prüfen. Es gibt keine automatische Reaktivierung des Join-Kontos. Einen unsicheren Laborkontext kontrolliert abbauen.

[Forest.Tests.ps1](../tests/Forest.Tests.ps1) prüft Datenträgerbedingungen und die Konto-, OU- und Zustandslogik mit lokalen Testdaten. Die echte Ausführung von AD DS unter SYSTEM, DNS-Auflösung einschließlich Azure SQL, Datenträgerformatierung, AD-ACL und Kerberos bleiben Prüfungen auf den Azure-VMs. Ein einzelner DC ist ein Ausfallpunkt. Für den produktiven Einsatz wären mindestens ein weiterer DC und ein getestetes Wiederherstellungskonzept einzuplanen.
