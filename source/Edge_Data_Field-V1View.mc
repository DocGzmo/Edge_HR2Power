import Toybox.Activity;
import Toybox.Graphics;
import Toybox.Lang;
import Toybox.WatchUi;
import Toybox.Math;
import Toybox.FitContributor;
import Toybox.Position;

// Neue Imports für User-Profil und Mathe
import Toybox.UserProfile;
import Toybox.Math;

class MyDataField extends WatchUi.DataField {


    // --- Variablen für die Geräte-Dimensionen ---
    hidden var totalScreenWidth as Number = 0;
    hidden var totalScreenHeight as Number = 0;

    // --- Variablen für den gleitenden 15-Sekunden-Durchschnitt ---
    private var hrHistory as Array<Number> = [];
    private var powerHistory as Array<Number> = [];
    private var currentRatio as Float = 0.0f;

    // --- Variablen für den Gesamtdurchschnitt ---
    private var totalPowerSum as Float = 0.0f;
    private var totalHrSum as Number = 0;

    private var sampleCount as Number = 0;
    private var overallAverageRatio as Float = 0.0f;

    // --- Konstanten für Bewegungs-Erkennung ---
    private const MIN_SPEED_THRESHOLD = 1.0; //3.6 km/h entspricht 1.0 m/s. Alles darunter wird als "Stehen/Rollen" gewertet.

    // ============================================================
    //HYBRID DRIFT ALGORITHMUS (Regression + Fallback)

    // --- User Profil (wird in initialize geladen) ---
    hidden var userRestingHR as Number = 60;   // Fallback
    hidden var userFTP as Number = 250;        // Fallback

// --- Konfiguration ---
    private const CALIB_WARMUP_SEC = 300;      // 5 Min Warmup ignorieren
    private const CALIB_DURATION_SEC = 1200;   // Bis Minute 20 Daten sammeln
    private const MIN_CALIB_SAMPLES = 300;     // Mindestens 5 Min echte Daten nötig
    
    // --- Regressions-Variablen (Double für Präzision) ---
    private var sumPower as Double = 0.0d;
    private var sumHr as Double = 0.0d;
    private var sumPowerHr as Double = 0.0d;
    private var sumPowerSq as Double = 0.0d;
    private var sumHrSq as Double = 0.0d;      // Für Korrelations-Check (r^2)
    
    // --- Fallback-Variablen (Netto-Ratio) ---
    private var sumNetRatio as Double = 0.0d;
    private var baselineNetRatio as Float = 0.0f; 

    // --- Modell-Ergebnisse ---
    private var slope_m as Float = 0.0f;       // Steigung (HF pro Watt)
    private var intercept_c as Float = 0.0f;   // Offset (Tages-Basis-HF)
    
    // --- Status ---
    private var validSamples as Number = 0;
    private var isCalibrated as Boolean = false;
    private var activeModel as String = "WAIT"; // "WAIT", "REG" (Regression), "FBK" (Fallback)
    private var isAnaerobic as Boolean = false; // Status für Anzeige
    
    // --- Ergebnisse für Anzeige & FIT ---
    hidden var currentDriftPercent as Float = 0.0f; // Live-Wert (geglättet)
    private var sessionDriftSum as Float = 0.0f;    // Für den Gesamtschnitt
    private var sessionDriftCount as Number = 0;
    // ============================================================

    // --- Variablen für HF/Watt-Latenz ---
    private var isLagDetectionActive as Boolean = false; // Ist eine Messung aktiv?
    private var lagDetectionStartTime as Number = 0;     // Wann hat der Leistungs-Event begonnen?
    private var lagDetectionStartHr as Number = 0;       // Was war die HF zu Beginn?
    private var powerHistoryForLag as Array<Float> = [];  // Verlauf für Leistungs-Erkennung
    
    private var detectedLagTimes as Array<Number> = [];  // Array mit allen gemessenen Latenzen
    private var averageLagTime as Float = 0.0f;          // Der Gesamtdurchschnitt

    // --- Konstanten für die Latenz ---
    private const LAG_POWER_WINDOW = 30; // 30s-Fenster für Durchschnittsleistung
    private const LAG_POWER_THRESHOLD = 50; // 50W über Schnitt
    private const LAG_HR_RESPONSE_THRESHOLD = 5; // 5 Schläge Anstieg
    private const LAG_COOLDOWN = 60; // 60s Cooldown nach einer Messung

    // --- Variablen für den Graphen ---
    private var graphHistory as Array<Float> = [];
    private var maxGraphValue as Float = 0.0f; // Um den Graphen zu skalieren

    // --- Variablen für FitContributor ---
    hidden var fitGraphField as FitContributor.Field? = null;
    hidden var fitAverageField as FitContributor.Field? = null;
    hidden var fitDriftField as FitContributor.Field? = null;
    hidden var fitLagField as FitContributor.Field? = null;

    // --- Konstanten für FIT-Felder ---
    private const FIELD_ID_GRAPH = 0;
    private const FIELD_ID_AVERAGE = 1;
    private const FIELD_ID_DRIFT = 2;
    private const FIELD_ID_LAG = 3;

    hidden var elapsedTime as Number = 0; // Wird für compute() und onUpdate() benötigt


    // --- Ende der Variablen ---

    // onLayout wird aufgerufen, wenn das Layout des Datafields bestimmt wird
    function onLayout(dc as Dc) as Void {
        // Die Layout-Berechnungen finden in onUpdate statt.
        // Da wir ansonsten State Bugs bekommen bei mehreren Objekten des selben Datenfeldes,
        // Wir können die Member-Variablen für die Breite und Höhe trotzdem initial setzen,
        // um den allerersten Frame-Aufbau zu unterstützen.
        //width = dc.getWidth();
        //height = dc.getHeight();

        // --- Lese die gesamte Bildschirmgröße aus ---
        var settings = System.getDeviceSettings();
        if (settings != null) {
            self.totalScreenWidth = settings.screenWidth;
            self.totalScreenHeight = settings.screenHeight;
        }
    }    

    // Der Konstruktor wird beim Start des Datafields aufgerufen
    public function initialize() {
        DataField.initialize();

        // --- FIT-Felder erstellen ---

        // 1. Das Graph-Feld (wird jede Sekunde geschrieben)
        //    Wir verwenden deinen 15s-Schnitt `currentRatio` dafür.
        fitGraphField = createField(
            "watt_hr_graph", // Entwickler-Name
            FIELD_ID_GRAPH,  // Unsere ID
            FitContributor.DATA_TYPE_FLOAT, // Datentyp
            { 
                :mesgType => FitContributor.MESG_TYPE_RECORD, 
                :units => "W/HR" 
            }
        );

        // 2. Das Zusammenfassungs-Feld (wird einmal am Ende geschrieben)
        //    Wir verwenden deinen `overallAverageRatio` dafür.
        fitAverageField = createField(
            "watt_hr_avg", // Entwickler-Name
            FIELD_ID_AVERAGE, // Unsere ID
            FitContributor.DATA_TYPE_FLOAT, // Datentyp
            { 
                :mesgType => FitContributor.MESG_TYPE_SESSION, 
                :units => "W/HR" 
            }
        );

        // 3. Das Drift-Feld (Zusammenfassung) ---
        fitDriftField = createField(
            "hr_pwr_drift", // Entwickler-Name
            FIELD_ID_DRIFT, // Unsere ID
            FitContributor.DATA_TYPE_FLOAT, // Datentyp
            { 
                :mesgType => FitContributor.MESG_TYPE_SESSION, 
                :units => "%" 
            }
        );

        // 4. Das Latenz-Feld (Zusammenfassung) ---
        fitLagField = createField(
            "hr_pwr_lag", // Entwickler-Name
            FIELD_ID_LAG, // Unsere ID
            FitContributor.DATA_TYPE_FLOAT, // Datentyp
            { 
                :mesgType => FitContributor.MESG_TYPE_SESSION, 
                :units => "s" // Einheiten in Sekunden
            }
        );

        // --- User Profil laden ---
        var profile = UserProfile.getProfile();
        if (profile != null) {
            // 1. Ruhepuls holen (Wichtig für Fallback-Modell)
            if (profile.restingHeartRate != null && profile.restingHeartRate > 30) {
                userRestingHR = profile.restingHeartRate;
            }
            // 2. FTP holen (Wichtig für Anaerob-Filter)
            if (profile has :functionalThresholdPower && profile.functionalThresholdPower != null) {
                userFTP = profile.functionalThresholdPower;
            }
        }
    }

    // Diese Funktion wird bei jedem Datenupdate vom Gerät aufgerufen (ca. jede Sekunde)
    public function compute(info as Activity.Info) as Void {
        var currentHeartRate = info.currentHeartRate;
        var currentPower = info.currentPower;
        // Geschwindigkeit holen für den Outdoor-Filter
        var currentSpeed = info.currentSpeed; 

        self.elapsedTime = info.timerTime != null ? info.timerTime / 1000 : 0;

        // ---  LOGIK: Indoor vs. Outdoor Filter ---
        var isValidDataPoint = false;

        // 1. GPS Status prüfen (Indoor Erkennung)
        // Wenn GPS-Qualität "NOT_AVAILABLE" ist, ist GPS aus = Indoor Profil
        var gpsInfo = Position.getInfo();
        var isIndoor = (gpsInfo.accuracy == Position.QUALITY_NOT_AVAILABLE);

        // 2. Entscheidung
        if (isIndoor) {
            // Indoor: Wir nehmen alles (auch 0 km/h, da man auf der Rolle steht)
            isValidDataPoint = true; 
        } else {
            // Outdoor: Wir prüfen die Geschwindigkeit
            // Wir nehmen 0.0 an, falls currentSpeed null ist
            var speedVal = (currentSpeed != null) ? currentSpeed : 0.0;
            
            // Nur validieren, wenn wir schneller als die Schwelle (1.0 m/s) rollen
            if (speedVal > MIN_SPEED_THRESHOLD) {
                isValidDataPoint = true;
            }
        }
        // ----------------------------------------------

        // Wir ergänzen die Bedingung um "&& isValidDataPoint"
        if (currentHeartRate != null && currentPower != null && currentHeartRate > 0 && isValidDataPoint) {
            
            // 1. Daten für den gleitenden Durchschnitt sammeln
            hrHistory.add(currentHeartRate);
            powerHistory.add(currentPower);

            // Daten entfernen, die älter als 15 Sekunden sind
            if (hrHistory.size() > 15) {
                hrHistory = hrHistory.slice(1, null);
                powerHistory = powerHistory.slice(1, null);
            }

            // 2. Gleitenden Durchschnitt der letzten 15s berechnen
            var sumHr = 0;
            var sumPower = 0;
            for (var i = 0; i < hrHistory.size(); i++) {
                sumHr += hrHistory[i];
                sumPower += powerHistory[i];
            }

            if (sumHr > 0) {
                var avgHr = sumHr.toFloat() / hrHistory.size();
                var avgPower = sumPower.toFloat() / powerHistory.size();
                currentRatio = avgPower / avgHr;
                // Das ist unser Watt/HR-Verhältnis
            }

            // 3. Gesamtdurchschnitt berechnen
            // Wir summieren die rohen Werte, anstatt die Verhältnisse zu mitteln.
            // Das entspricht: (Avg Power / Avg HR) der gesamten Fahrt.
            totalPowerSum += currentPower;
            totalHrSum += currentHeartRate;
            sampleCount++;

            if (totalHrSum > 0) {
                // Hier berechnen wir den Schnitt neu: Gesamt-Watt / Gesamt-HF
                var avgPwrSoFar = totalPowerSum / sampleCount;
                var avgHrSoFar = totalHrSum.toFloat() / sampleCount;
                
                if (avgHrSoFar > 0) {
                    overallAverageRatio = avgPwrSoFar / avgHrSoFar;
                }
            }
            
            // 4. BERECHNETE DATEN IN FIT-DATEI SCHREIBEN
            // Stelle sicher, dass die Felder erstellt wurden, bevor du darauf zugreifst
            if (fitGraphField != null) {
                // Schreibe den 15s-Schnitt in den Graphen
                fitGraphField.setData(currentRatio);
            }
            if (fitAverageField != null) {
                // Schreibe den Gesamtschnitt in die Zusammenfassung
                fitAverageField.setData(overallAverageRatio);
            }

            // 5. KARDIOVASKULÄREN DRIFT BERECHNEN ---
            // Sicherstellen, dass wir Zeit und Daten haben
            if (currentHeartRate != null && currentPower != null && isValidDataPoint) {
            
                // --- A: STATUS PRÜFEN (Anaerob?) ---
                // Wenn wir über 105% der FTP fahren, ist das kein "Aerobic Drift" mehr.
                if (currentPower > (userFTP * 1.05)) {
                    isAnaerobic = true;
                } else {
                    isAnaerobic = false;
                }

                // Valid für Algorithmus: Fahrend, Puls da, und NICHT Anaerob
                var algValid = (currentPower > 0 && currentHeartRate > userRestingHR && !isAnaerobic);

                // --- B: KALIBRIERUNG (Phase 1) ---
                // Wir sammeln Daten zwischen Minute 5 und 20
                if (!isCalibrated && algValid) {
                    if (self.elapsedTime > CALIB_WARMUP_SEC) {
                        
                        // 1. Daten für Regression (mx + c)
                        var p = currentPower.toDouble();
                        var h = currentHeartRate.toDouble();
                        
                        sumPower += p;
                        sumHr += h;
                        sumPowerHr += (p * h);
                        sumPowerSq += (p * p);
                        sumHrSq += (h * h);

                        // 2. Daten für Fallback (Netto-Ratio)
                        // Formel: Watt / (HR - Ruhepuls)
                        var netHr = (h - userRestingHR);
                        if (netHr < 5) { netHr = 5; } // Schutz vor Division durch 0
                        sumNetRatio += (p / netHr);

                        validSamples++;

                        // Check: Ist Zeit abgelaufen?
                        if (self.elapsedTime >= CALIB_DURATION_SEC) {
                            finalizeCalibration();
                        }
                    }
                }

                // --- C: LIVE BERECHNUNG (Phase 2) ---
                else if (isCalibrated && algValid) {
                    var expectedHr = 0.0f;

                    if (activeModel.equals("REG")) {
                        // Modell 1: Regression -> HF = m * Watt + c
                        expectedHr = (slope_m * currentPower) + intercept_c;
                    } else {
                        // Modell 2: Fallback -> HF = (Watt / BaseRatio) + RHR
                        if (baselineNetRatio > 0) {
                            expectedHr = (currentPower.toFloat() / baselineNetRatio) + userRestingHR;
                        }
                    }

                    // Drift berechnen (Abweichung Ist vs Soll)
                    if (expectedHr > 10) { // Plausibilitäts-Check
                        var rawDriftVals = currentHeartRate - expectedHr;
                        var rawDriftPct = (rawDriftVals / expectedHr) * 100.0;

                        // Glättung für Anzeige (Exponential Moving Average)
                        // Wenn currentDriftPercent noch 0 ist, direkt setzen
                        if (currentDriftPercent == 0.0f) { currentDriftPercent = rawDriftPct; }
                        else { currentDriftPercent = (currentDriftPercent * 0.95) + (rawDriftPct * 0.05); }

                        // --- D: SESSION SCHNITT UPDATE ---
                        // Wir speichern den Durchschnitt aller validen Drift-Werte
                        // Nur wenn wir nicht komplett leerlauf rollen (> 50% FTP macht Sinn für Statistik)
                        if (currentPower > (userFTP * 0.5)) {
                            sessionDriftSum += rawDriftPct;
                            sessionDriftCount++;
                            
                            // Direkt in das FIT-Summary Feld schreiben (aktualisiert sich laufend)
                            if (fitDriftField != null) {
                                var avgDrift = sessionDriftSum / sessionDriftCount;
                                fitDriftField.setData(avgDrift);
                            }
                        }
                    }
                }
            }       

            // 6. HF/WATT-LATENZ BERECHNEN ---
            // A: Leistungsdaten für den Schnitt sammeln
            powerHistoryForLag.add(currentPower.toFloat());
            if (powerHistoryForLag.size() > LAG_POWER_WINDOW) {
                powerHistoryForLag = powerHistoryForLag.slice(1, null);
            }

            // Wir brauchen genügend Daten, um zu starten
            if (powerHistoryForLag.size() >= LAG_POWER_WINDOW) {
                // Berechne den 30s-Schnitt
                var sumPowerLag = 0;
                for (var i = 0; i < powerHistoryForLag.size(); i++) {
                    sumPowerLag += powerHistoryForLag[i];
                }
                var avgPowerLag = sumPowerLag / powerHistoryForLag.size();
                // B: Event-Logik (State Machine)
                if (isLagDetectionActive == false) {

                     // --- ZUSTAND 1: WARTEN AUF EVENT ---
                    // Bedingung: Aktuelle Leistung ist deutlich höher als der Schnitt
                    // UND wir sind nicht im Cooldown
                    if (currentPower > (avgPowerLag + LAG_POWER_THRESHOLD) && 
                        (lagDetectionStartTime == 0 || (self.elapsedTime - lagDetectionStartTime) > LAG_COOLDOWN)) 
                    {
                        // Event erkannt! Starte die Messung
                        isLagDetectionActive = true;
                        lagDetectionStartTime = self.elapsedTime;
                        lagDetectionStartHr = currentHeartRate;
                    }
                } else {
                    // --- ZUSTAND 2: WARTEN AUF HF-REAKTION ---
                    // Bedingung: HF ist um den Schwellenwert gestiegen
                    if (currentHeartRate >= (lagDetectionStartHr + LAG_HR_RESPONSE_THRESHOLD)) {
                        // HF-Reaktion erkannt!
                        var detectedLag = self.elapsedTime - lagDetectionStartTime;
                         // Nur plausible Werte speichern (z.B. 1s - 60s)
                        if (detectedLag > 1 && detectedLag < 60) {
                            detectedLagTimes.add(detectedLag);
                            // Gesamtdurchschnitt neu berechnen
                            var sumLag = 0;
                            for (var i = 0; i < detectedLagTimes.size(); i++) {
                                sumLag += detectedLagTimes[i];
                            }
                            self.averageLagTime = sumLag.toFloat() / detectedLagTimes.size();
                            // Messung beenden und Cooldown starten
                        }
                        isLagDetectionActive = false;
                        // lagDetectionStartTime bleibt gesetzt für den Cooldown-Check
                    }
                    // Abbruchbedingung: Wenn Event zu lange dauert (z.B. 90s)
                    if (self.elapsedTime - lagDetectionStartTime > 90) {
                         isLagDetectionActive = false; 
                    }
                }
            }
            // C: Berechneten Durchschnittswert in FIT-Datei schreiben
            if (fitLagField != null && self.averageLagTime > 0) {
                 fitLagField.setData(self.averageLagTime);
            }

            // 7. Daten für den Graphen speichern
            // Auch der Graph wird sauberer, da keine Nullen mehr vom Rollen reinkommen
            if (currentRatio != null) { 
                graphHistory.add(currentRatio);
                // Wir begrenzen die Anzahl der Datenpunkte, damit der Speicher nicht überläuft
                if (graphHistory.size() > 90) { // Speichert die letzten ~1.5 Minuten
                    graphHistory = graphHistory.slice(1, null);
                }
                // Maximalwert für die Skalierung des Graphen finden
                if (currentRatio > maxGraphValue) {
                    maxGraphValue = currentRatio;
                }
            }

        } else {
            // Wenn keine validen Daten (z.B. Outdoor Ampelstopp):
            // Ratio auf 0 setzen für die Anzeige im Datenfeld
            currentRatio = 0.0f;
            
            // WICHTIG: Wir fügen hier NICHTS zur History hinzu und erhöhen NICHT sampleCount.
            // Dadurch bleibt der Durchschnittswert (overallAverageRatio) unberührt und sinkt nicht ab.

            // HINWEIS: Wir schreiben hier absichtlich KEINE 0.0 in die FIT-Datei,
            // um Lücken zu erzeugen, wenn die Daten ungültig sind (z.B. Pedal nicht verbunden).
            // Wenn du stattdessen 0.0 aufzeichnen willst, setze hier auch fitGraphField.setData(0.0f);
        }
    }

    // --- HILFSFUNKTION: MODELL BERECHNEN ---
    function finalizeCalibration() {
        if (validSamples < MIN_CALIB_SAMPLES) {
            // Zu wenig Daten -> Erzwinge Fallback (oder warte länger)
            activeModel = "FBK";
            if (validSamples > 0) {
                 baselineNetRatio = (sumNetRatio / validSamples).toFloat();
                 isCalibrated = true;
            }
            System.println("Drift Calib: Zu wenig Daten (" + validSamples + " Samples). Fallback aktiviert.");
            return;
        }

        var n = validSamples.toDouble();

        // Regression berechnen
        var denominator = (n * sumPowerSq) - (sumPower * sumPower);
        var numerator = (n * sumPowerHr) - (sumPower * sumHr);
        
        // Korrelation (r^2) prüfen
        var y_denom = (n * sumHrSq) - (sumHr * sumHr);
        var r_sq = 0.0;
        if (denominator > 0 && y_denom > 0) {
             var r = numerator / Math.sqrt(denominator * y_denom);
             r_sq = r * r;
        }

        // Entscheidung: Regression oder Fallback?
        // Wir nehmen Regression nur, wenn wir Varianz haben (denominator hoch) 
        // und die Korrelation gut ist (> 0.4)
        if (r_sq > 0.4 && denominator > 5000) {
            activeModel = "REG";
            slope_m = (numerator / denominator).toFloat();
            intercept_c = ((sumHr - (slope_m * sumPower)) / n).toFloat();
        } else {
            activeModel = "FBK";
            baselineNetRatio = (sumNetRatio / n).toFloat();
        }

        System.println("Drift Calib abgeschlossen. Modell: " + activeModel);
        
        isCalibrated = true;
    }
    

// onUpdate wird aufgerufen, um die Ansicht auf dem Bildschirm zu aktualisieren
    public function onUpdate(dc as Dc) as Void {
        // === ANFANG DER SPACE BESTIMMUNG ===
        
        // 1. Hole die wahren Dimensionen für den *aktuellen* Slot 
        var currentWidth = dc.getWidth();
        var currentHeight = dc.getHeight(); 

        // 2. Fallback, falls onLayout nicht richtig funktioniert hat
        //    oder wenn onUpdate vor onLayout aufgerufen wird
        if (self.totalScreenWidth == 0) {
            var settings = System.getDeviceSettings();
            if (settings != null) {
                self.totalScreenWidth = settings.screenWidth;
                self.totalScreenHeight = settings.screenHeight;
            }
        }

        // 3. Berechne die Verhältnisse (Ratios)
        //    Stelle sicher, dass nicht durch 0 geteilt wird
        var widthRatio = 0.0f;
        var heightRatio = 0.0f;
        
        if (self.totalScreenWidth > 0) {
            widthRatio = currentWidth.toFloat() / self.totalScreenWidth.toFloat();
        }
        if (self.totalScreenHeight > 0) {
            heightRatio = currentHeight.toFloat() / self.totalScreenHeight.toFloat();
        }

        // 4. Definiere Layouts basierend auf den Ratios
        //    (Diese Werte sind gute Startpunkte, passe sie bei Bedarf an)
        
        // z.B. 1er-Feld (breit und hoch)
        var isLargeLayout = (widthRatio > 0.51) && (heightRatio > 0.35); 
        
        // z.B. 2er-Feld (breit, aber nicht hoch)
        var isMediumLayout = (widthRatio > 0.51) && (heightRatio <= 0.35); 
        
        // Alles andere (z.B. 4er, 6er, 8er-Feld)
        // var isSmallLayout = (widthRatio <= 0.49); // Wird durch 'else' abgedeckt


        // === Dynamische Farben ===
        var bgColor = getBackgroundColor(); // Holt die Farbe vom Edge (Schwarz oder Weiß)
        var fgColor = Graphics.COLOR_WHITE; // Standard Schriftfarbe

        // Wenn der Hintergrund Weiß ist (Tag-Modus), machen wir die Schrift Schwarz
        if (bgColor == Graphics.COLOR_WHITE) {
            fgColor = Graphics.COLOR_BLACK;
        } else {
            // Fallback: Sicherstellen, dass bgColor Schwarz ist, wenn nicht Weiß
            bgColor = Graphics.COLOR_BLACK;
            fgColor = Graphics.COLOR_WHITE;
        }

        // Bildschirm löschen mit der System-Hintergrundfarbe
        dc.setColor(Graphics.COLOR_TRANSPARENT, bgColor);
        dc.clear();
        
        // Schriftfarbe für den Text setzen
        dc.setColor(fgColor, Graphics.COLOR_TRANSPARENT);
        // === Dynamische Farben ===        



        // --- PRÜFE VON GROSS NACH KLEIN ---

        if (isLargeLayout) {
            // === LAYOUT: GROSS (Alles zeichnen) ===
            
            // --- 1. Haupt-Anzeige: Aktuelles 15s-Verhältnis ---
            var ratioString = currentRatio.format("%.2f"); 
            // Links positionieren
            dc.drawText(5, 5, Graphics.FONT_NUMBER_MEDIUM, ratioString, Graphics.TEXT_JUSTIFY_LEFT); 
            dc.drawText(5, 45, Graphics.FONT_XTINY, "Watt / HR (15s)", Graphics.TEXT_JUSTIFY_LEFT); 

            // --- 2. Neben-Anzeige: Durchschnitt & Drift ---
            // (Dein Code aus der 'hasAverageSpace' Sektion)
            
            // --- Drift String Logik für onUpdate ---
            var driftString = "---";
            var driftLabel = "Drift";
            var driftColor = fgColor; // Standardfarbe

            if (isAnaerobic) {
                // Sonderfall: Zu hohe Leistung
                driftString = "HI PWR";
                driftLabel = "> Aerob";
                driftColor = Graphics.COLOR_ORANGE; 
            } 
            else if (isCalibrated) {
                // Normaler Betrieb
                driftString = currentDriftPercent.format("%.1f") + "%";
                
                // Färbung nach Wert
                if (currentDriftPercent < -3.0) {
                     // Negativ = Effizient/Erholung (oder Messfehler)
                     // Wenn Hintergrund weiß, dunkelgrün, sonst hellgrün
                     driftColor = (bgColor == Graphics.COLOR_WHITE) ? Graphics.COLOR_DK_GREEN : Graphics.COLOR_GREEN;
                } else if (currentDriftPercent > 5.0) {
                     // Positiv = Ermüdung
                     driftColor = Graphics.COLOR_RED;
                }
            } 
            else if (self.elapsedTime > CALIB_WARMUP_SEC) {
                // Wir sammeln gerade
                driftString = "Calib";
                driftLabel = "S: " + validSamples; // Debug Info: Wieviele Samples haben wir?
            }
            
            // Durchschnitts-String
            var avgString = Lang.format("Ø $1$", [overallAverageRatio.format("%.2f")]); 
            
            // Layout-Positionen
            var xAvg = currentWidth / 2 + 10; 
            var xDrift = currentWidth - 5; 
            var yValues = 10; 
            var yLabels = 30; 

            // Zeichnen (Durchschnitt)
            dc.setColor(fgColor, Graphics.COLOR_TRANSPARENT); // Nutze dynamische Farbe
            dc.drawText(xAvg, yValues, Graphics.FONT_MEDIUM, avgString, Graphics.TEXT_JUSTIFY_LEFT); 
            dc.drawText(xAvg, yLabels, Graphics.FONT_XTINY, "Avg W/HR", Graphics.TEXT_JUSTIFY_LEFT); 
            
            // Zeichnen (Drift)
            dc.setColor(driftColor, Graphics.COLOR_TRANSPARENT);
            dc.drawText(xDrift, yValues, Graphics.FONT_MEDIUM, driftString, Graphics.TEXT_JUSTIFY_RIGHT); 
            dc.setColor(fgColor, Graphics.COLOR_TRANSPARENT); // Nutze dynamische Farbe
            dc.drawText(xDrift, yLabels, Graphics.FONT_XTINY, driftLabel, Graphics.TEXT_JUSTIFY_RIGHT); 

            // --- 3. Graph zeichnen ---
            if (graphHistory.size() >= 2) { 
                drawGraph(dc); 
            }

        } else if (isMediumLayout) {
            // === LAYOUT: MITTEL (Hauptwert + Durchschnitt, KEIN Graph) ===
            
            // --- 1. Haupt-Anzeige: Aktuelles 15s-Verhältnis ---
            var ratioString = currentRatio.format("%.2f"); 
            // Links positionieren
            dc.drawText(5, 5, Graphics.FONT_NUMBER_MEDIUM, ratioString, Graphics.TEXT_JUSTIFY_LEFT); 
            dc.drawText(5, 45, Graphics.FONT_XTINY, "Watt / HR (15s)", Graphics.TEXT_JUSTIFY_LEFT);

            // --- 2. Neben-Anzeige: Durchschnitt & Drift ---
            // (Exakt derselbe Code wie im Large-Layout)
            
            // --- Drift String Logik für onUpdate ---
            var driftString = "---";
            var driftLabel = "Drift";
            var driftColor = fgColor; // Standardfarbe

            if (isAnaerobic) {
                // Sonderfall: Zu hohe Leistung
                driftString = "HI PWR";
                driftLabel = "> Aerob";
                driftColor = Graphics.COLOR_ORANGE; 
            } 
            else if (isCalibrated) {
                // Normaler Betrieb
                driftString = currentDriftPercent.format("%.1f") + "%";
                
                // Färbung nach Wert
                if (currentDriftPercent < -3.0) {
                     // Negativ = Effizient/Erholung (oder Messfehler)
                     // Wenn Hintergrund weiß, dunkelgrün, sonst hellgrün
                     driftColor = (bgColor == Graphics.COLOR_WHITE) ? Graphics.COLOR_DK_GREEN : Graphics.COLOR_GREEN;
                } else if (currentDriftPercent > 5.0) {
                     // Positiv = Ermüdung
                     driftColor = Graphics.COLOR_RED;
                }
            } 
            else if (self.elapsedTime > CALIB_WARMUP_SEC) {
                // Wir sammeln gerade
                driftString = "Calib";
                driftLabel = "S: " + validSamples; // Debug Info: Wieviele Samples haben wir?
            }
            
            var avgString = Lang.format("Ø $1$", [overallAverageRatio.format("%.2f")]); 
            
            var xAvg = currentWidth / 2 + 10; 
            var xDrift = currentWidth - 5; 
            var yValues = 10; 
            var yLabels = 30; 

            // Zeichnen (Durchschnitt)
            dc.setColor(fgColor, Graphics.COLOR_TRANSPARENT); // Nutze dynamische Farbe
            dc.drawText(xAvg, yValues, Graphics.FONT_MEDIUM, avgString, Graphics.TEXT_JUSTIFY_LEFT); 
            dc.drawText(xAvg, yLabels, Graphics.FONT_XTINY, "Avg W/HR", Graphics.TEXT_JUSTIFY_LEFT); 
            
            // Zeichnen (Drift)
            dc.setColor(driftColor, Graphics.COLOR_TRANSPARENT);
            dc.drawText(xDrift, yValues, Graphics.FONT_MEDIUM, driftString, Graphics.TEXT_JUSTIFY_RIGHT); 
            dc.setColor(fgColor, Graphics.COLOR_TRANSPARENT); // Nutze dynamische Farbe
            dc.drawText(xDrift, yLabels, Graphics.FONT_XTINY, driftLabel, Graphics.TEXT_JUSTIFY_RIGHT); 

            // KEIN Graph in diesem Layout

        } else {
            // === LAYOUT: KLEIN (Nur Hauptwert, zentriert) ===

            var ratioString = currentRatio.format("%.2f"); 
            var xPos = currentWidth / 2;
            
            // Y-Position leicht nach oben verschoben, um Platz für Label zu machen (für Edge_1040)
            var yPos = (currentHeight / 2) - 20; 
            var yPos_WHR = yPos + 35;
            if(currentHeight > 90) {
                // Sehr kleiner Platz, Label darunter zeichnen
                yPos_WHR = yPos_WHR + 10; 
            }
            
            dc.drawText(xPos, yPos, Graphics.FONT_NUMBER_MEDIUM, ratioString, Graphics.TEXT_JUSTIFY_CENTER);
            
            // Angepasstes Label für kleinen Platz
            dc.drawText(xPos, yPos_WHR, Graphics.FONT_XTINY, "Watt / HR (15s)", Graphics.TEXT_JUSTIFY_CENTER);
        }
    }

    // Hilfsfunktion zum Zeichnen des Graphen 
    private function drawGraph(dc as Dc) as Void {
        if (graphHistory.size() < 2) {
            return; // Nichts zu zeichnen
        }

        // === FARBEN BESTIMMEN ===
        var bgColor = getBackgroundColor();
        var fgColor = Graphics.COLOR_WHITE;
        var gridColor = Graphics.COLOR_DK_GRAY;
        var fillColor = Graphics.COLOR_DK_BLUE;

        if (bgColor == Graphics.COLOR_WHITE) {
            fgColor = Graphics.COLOR_BLACK;
            gridColor = Graphics.COLOR_LT_GRAY; // Hellgraues Gitter auf weißem Grund
            // Optional: Helleres Blau für den Graphen im Tag-Modus?
            // fillColor = Graphics.COLOR_BLUE; 
        } else {
            bgColor = Graphics.COLOR_BLACK; // Fallback
        }

        // --- 1. Layout-Definitionen ---
        var totalWidth = dc.getWidth();
        var graphHeight = 40; // Höhe des Graphen in Pixeln
        var graphBottom = dc.getHeight() - 15; // Y-Position des Graphenbodens
        // var graphTop = graphBottom - graphHeight; // Y-Position des Graphen-Tops

        // NEU: Definiere einen Rand für die Skala
        var scaleWidth = 30; // 30px Platz für die Y-Achsen-Beschriftung
        
        // NEU: Der Graph startet erst NACH dem Skala-Rand
        var graphX_Start = scaleWidth; 
        // NEU: Die Breite des Graphen ist die Gesamtbreite minus dem Rand
        var graphWidth = totalWidth - scaleWidth; 

        if (graphWidth <= 0) { return; } // Nichts zu zeichnen, wenn kein Platz

        // --- 2. Min/Max Logik (HYBRIDE LÖSUNG) ---
        var minHistoryValue = graphHistory[0];
        var maxHistoryValue = graphHistory[0];
        
        // Min/Max im aktuellen Fenster finden
        for (var i = 1; i < graphHistory.size(); i++) {
            if (graphHistory[i] > maxHistoryValue) {
                maxHistoryValue = graphHistory[i];
            }
            if (graphHistory[i] < minHistoryValue) {
                minHistoryValue = graphHistory[i];
            }
        }

        // HYBRIDE ANPASSUNG:
        // Wir definieren eine "Mindest-Höhe" für den Graphen (z.B. 1.0 Einheiten).
        // Das verhindert, dass kleine Schwankungen (1.41 vs 1.42) wie riesige Berge aussehen.
        var minRange = 1.5; 
        
        // Berechne die echte Range
        var currentRange = maxHistoryValue - minHistoryValue;
        
        // Padding oben und unten hinzufügen (jeweils 10% der Range), sieht schöner aus
        var padding = currentRange * 0.1;
        if (padding == 0) { padding = 0.1; } // Fallback falls Linie flach

        var displayMax = maxHistoryValue + padding;
        var displayMin = minHistoryValue - padding;

        // Prüfen, ob die Range zu klein ist (Steady State Problem)
        if ((displayMax - displayMin) < minRange) {
            // Wir zentrieren die kleine Schwankung in der festen Mindest-Range
            var center = (displayMax + displayMin) / 2.0;
            displayMax = center + (minRange / 2.0);
            displayMin = center - (minRange / 2.0);
        }

        // Sicherstellen, dass wir nicht unter 0 rutschen (physikalisch unmöglich bei W/HR)
        if (displayMin < 0) {
            displayMin = 0.0f;
            // Wenn wir unten anstoßen, schieben wir Max nach oben, um Range zu halten
            if (displayMax < minRange) { displayMax = minRange; }
        }

        var valueRange = displayMax - displayMin;
        // ---------------------------------------------

        
        // Horizontaler Abstand (basierend auf der *neuen* Graph-Breite)
        var stepX = graphWidth.toFloat() / (graphHistory.size() - 1);
        var barWidth = Math.ceil(stepX).toNumber() + 1; // Breite für Füll-Rechtecke


        // === ZEICHENREIHENFOLGE (Angepasst für neue Bereiche) ===

        // --- 1. Graph-Fläche füllen ---
        dc.setColor(fillColor, Graphics.COLOR_TRANSPARENT); // Variable nutzen
        for (var i = 0; i < graphHistory.size(); i++) {
             var x = graphX_Start + (i * stepX).toNumber();
             var yScaled = graphBottom - ((graphHistory[i] - displayMin) / valueRange * graphHeight);
             var barHeight = graphBottom - yScaled;
             if (barHeight < 0) { barHeight = 0; } 
             dc.fillRectangle(x, yScaled, barWidth, barHeight);
        }

        // --- 2. Gitterlinien zeichnen ---
        dc.setColor(gridColor, Graphics.COLOR_TRANSPARENT); // Variable nutzen
        var numScaleLines = 3;
        for (var i = 0; i < numScaleLines; i++) {
            var y = (graphBottom - (i.toFloat() / (numScaleLines - 1) * graphHeight)).toNumber();
            dc.drawLine(graphX_Start, y, totalWidth, y);
        }

        // --- 3. Graph-Linie zeichnen ---
        dc.setColor(fgColor, Graphics.COLOR_TRANSPARENT); // Variable nutzen (Weiß oder Schwarz)
        dc.setPenWidth(2); 
        for (var i = 1; i < graphHistory.size(); i++) {
            var y1 = graphBottom - ((graphHistory[i-1] - displayMin) / valueRange * graphHeight);
            var y2 = graphBottom - ((graphHistory[i] - displayMin) / valueRange * graphHeight);
            var x1 = graphX_Start + ((i - 1) * stepX);
            var x2 = graphX_Start + (i * stepX);
            dc.drawLine(x1, y1, x2, y2);
        }
        dc.setPenWidth(1);

        // --- 4. Skala-Text zeichnen ---
        for (var i = 0; i < numScaleLines; i++) {
            var y = graphBottom - (i.toFloat() / (numScaleLines - 1) * graphHeight);
            var labelValue = displayMin + (valueRange * i / (numScaleLines - 1));
            var textX_Position = scaleWidth - 5;

            // Hintergrundkasten 
            dc.setColor(bgColor, bgColor); 
            dc.fillRectangle(0, y - 8, scaleWidth - 2, 16); 
            
            // Textfarbe
            dc.setColor(fgColor, Graphics.COLOR_TRANSPARENT);
            dc.drawText(
                textX_Position, y, 
                Graphics.FONT_XTINY, 
                labelValue.toFloat().format("%.2f").toString(), 
                Graphics.TEXT_JUSTIFY_RIGHT | Graphics.TEXT_JUSTIFY_VCENTER 
            );
        }
    }
}