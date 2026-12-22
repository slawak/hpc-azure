# Lauf 08 – bestätigte Kontrollpunkte

| Schritt | Ergebnis |
| --- | --- |
| 21 | SQL-Zugriff über das Computerkonto geprüft |
| 22 | Neue Zertifikate auf allen drei Clusterknoten bereitgestellt |
| 23 | Auftragsverarbeitung für die Umstellung angehalten |
| 24 | Erster Rechenknoten auf v2 umgestellt |
| 25 | Zweiter Rechenknoten auf v2 umgestellt |
| 26 | Headknoten auf v2 umgestellt |
| 27 | Zustandsprüfung auf allen drei Clusterknoten bestanden |
| 28 | Zertifikatsbindungen auf allen drei Clusterknoten geprüft |
| 29 | Datenbanken nach der Umstellung geprüft |
| 30 | Auftragsannahme wieder freigegeben |
| 31 | Gezielte Jobs auf beiden Rechenknoten unter v2 erfolgreich |
| 32 | Erneute Zustandsprüfung auf allen drei Clusterknoten bestanden |
| 33 | Zertifikatsbindungen unter v2 erneut geprüft |
| 34 | Datenbankprüfung unter v2 wiederholt |
| 35 | Gezielte Jobs auf beiden Rechenknoten erneut erfolgreich |
| 36 | Automatische Knotenzuteilung erfolgreich |
| 37 | Parallele Tasks auf beiden Rechenknoten erfolgreich |
| 38 | Parameterlauf unter v2 erfolgreich |
| 39 | SQL-Zugriff über das Computerkonto unter v2 geprüft |

## Ergebnis

Alle 39 Schritte und 64 Gerätezuweisungen wurden bestätigt. In 14 Jobs wurden 90 Tasks mit Exitcode 0 abgeschlossen. Davon liefen 52 auf CN01 und 38 auf CN02. Alle sechs Neustarts wurden bestätigt.

Die [Auftragsdaten](jobs.csv) und [Neustarts](reboots.csv) enthalten die geprüften Ergebnisse für v1 und v2. Die [Zusammenfassung](summary.json) enthält die Kennzahlen ohne die interne SQL-Revisionskennung.
