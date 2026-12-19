# Domänenbeitritt der drei HPC-Server

Die [Gastfunktion](../src/guest/Member.ps1) läuft über den Azure-VM-Agent unter SYSTEM. Sie ist ausschließlich für HN01, CN01 und CN02 vorgesehen. Der Controller startet diese Schritte erst nach Bereitstellung des Domänencontrollers. Für den Beitritt ist weder ein lokales RSAT-Modul auf den Mitgliedern noch eine Änderung der hosts-Datei erforderlich.

## Vor dem Beitritt

1. **Inventar und Rollen.** Servername, erwartete private IPv4-Adresse, DNS-Konfiguration, Domain und [Windows-Serverrolle](https://learn.microsoft.com/en-us/windows/win32/cimwin32prov/win32-computersystem) müssen passen. Eine fremde Domäne, eine weitere DNS-Adresse auf der geprüften IPv4-Schnittstelle oder ein unerwarteter Host führen zum Abbruch. Terraform legt DC01 als DNS auf den drei Azure-NICs fest. Bei falschen Werten zuerst die NIC-Einstellungen und die vom Gast übernommenen DHCP-Optionen prüfen.
2. **AD-DNS.** [Resolve-DnsName](https://learn.microsoft.com/en-us/powershell/module/dnsclient/resolve-dnsname?view=windowsserver2025-ps) fragt `_ldap._tcp.dc._msdcs.hpc.test` und den A-Eintrag für `DC01.hpc.test` direkt bei 10.77.0.4 ab. Genau ein DC und Port 389 sind vorgesehen. Die Wartephase hat 24 Versuche mit jeweils fünf Sekunden Pause zwischen den Versuchen. Die Laufzeit der DNS- und Netlogon-Aufrufe kommt hinzu.
3. **Konto und Namenskonflikte.** Der temporäre Benutzer `HPCLAB\hpcjoin` erhält [delegierte Berechtigungen zum Erstellen von Computerkonten](https://learn.microsoft.com/en-us/windows-server/identity/ad-ds/manage/active-directory-domain-join-permissions) in `OU=HPC,DC=hpc,DC=test`. Eine LDAP-Suche unterhalb der Domäne fordert [Signierung und Versiegelung](https://learn.microsoft.com/en-us/dotnet/api/system.directoryservices.authenticationtypes?view=netframework-4.8.1) an. Bei einer Namenskollision oder einem Verbindungsfehler stoppt der Beitritt. Der Verzeichniszugriff erfordert das Kennwort kurzzeitig als Zeichenkette im Gastprozess. Das Skript protokolliert es nicht. Ein Monitoring-System mit Einblick in den Prozess braucht entsprechenden Schutz.

## Beitritt und Neustart

[Add-Computer](https://learn.microsoft.com/en-us/powershell/module/microsoft.powershell.management/add-computer?view=powershell-5.1) adressiert den DC über seinen vollständigen DNS-Namen. Erst nach `HasSucceeded` erhält der Controller die Anforderung zum Neustart per Azure. Bei einem bereits beigetretenen Server wird kein neuer Join gestartet. Ein unterbrochener Versuch mit bestehendem Computerkonto braucht eine manuelle Prüfung von `C:\Windows\debug\NetSetup.log`, AD-Objekt, lokaler Mitgliedschaft und Neustartzeit. Weder die Windows-Regeln zur Wiederverwendung von Konten aufweichen noch das Computerobjekt automatisch löschen.

Die Namenssuche und das Anlegen sind zwei getrennte Vorgänge. Deshalb den Zugang zum Testverzeichnis beschränken, nur einen Controller verwenden und während des Beitritts keine weiteren Computerkonten anlegen.

## Nach dem Neustart

Die Aktion `Member` fordert per [Register-DnsClient](https://learn.microsoft.com/en-us/powershell/module/dnsclient/register-dnsclient?view=windowsserver2025-ps) die DNS-Aktualisierung an und verlangt den korrekten eigenen A-Eintrag. [Test-ComputerSecureChannel](https://learn.microsoft.com/en-us/powershell/module/microsoft.powershell.management/test-computersecurechannel?view=powershell-5.1) prüft das Vertrauen zu DC01 ohne automatische Reparatur. Danach wird `HPCLAB\hpcsetup` einmalig Mitglied der [lokalen Administratorengruppe](https://learn.microsoft.com/en-us/powershell/module/microsoft.powershell.localaccounts/add-localgroupmember?view=powershell-5.1) auf dem betreffenden Gast. Diese Identität ist privilegiert auf allen drei HPC-VMs.

Die lokale SID-Prüfung lehnt direkte Adminrechte für `HPCLAB\hpcjob` sowie Freigaben an Domain Users, Everyone, Authenticated Users und die lokale Gruppe Users ab. Zusätzliche Gruppen der Domänenkonten sind auch auf DC01 zu prüfen. Dies belegt noch nicht das effektive Prozess-Token eines HPC-Jobs oder alle indirekten Rechte nach späteren GPO-Änderungen.

Die [Offline-Tests](../tests/Member.Tests.ps1) simulieren drei Mitglieder, ungeeignete Rollen, Kollisionen, Fehler beim Beitritt, DNS- und Vertrauensprobleme, unzulässige Administratoren und wiederholte Ausführung. Die LDAP-Bindung, DNS-Registrierung, Windows-Authentifizierung und das Ausführen auf echten Servern bleiben offene Cloudprüfungen.
