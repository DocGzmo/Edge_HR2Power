import Toybox.Activity;
import Toybox.Graphics;
import Toybox.Lang;
import Toybox.WatchUi;
import Toybox.FitContributor;
import Toybox.UserProfile;
import Toybox.Position;
import Toybox.Application.Properties;

class MyDataField extends WatchUi.DataField {

    // --- Module ---
    private var driftCalc as DriftCalculator;
    private var reactivityManager as ReactivityManager;
    private var kineticsAnalyzer as HrKineticsAnalyzer;
    private var painter as GraphPainter;
    
    // --- Datenhaltung ---
    private var hrHistory as Array<Float> = [];
    private var powerHistory as Array<Float> = [];
    private var graphHistory as Array<Float> = [];
    
    // --- Live Werte ---
    private var currentRatio as Float = 0.0f;
    private var overallAvgRatio as Float = 0.0f;

    private var curAbsRatio as Float = 0.0f;  // W/HR
    private var curNormRatio as Float = 0.0f; // IF/%HRR
    
    private var avgAbsRatio as Float = 0.0f;
    private var avgNormRatio as Float = 0.0f;
    
    private var totalPowerSum as Float = 0.0f;
    private var totalHrSum as Float = 0.0f;
    private var sampleCount as Number = 0;
    private var elapsedTime as Number = 0;

    // --- Member Variablen für Layout ---
    hidden var totalScreenWidth as Number = 0;
    hidden var totalScreenHeight as Number = 0;

    // --- Layout Konstanten ---
    enum {
        LAYOUT_LARGE,  // Grosses Feld (Graph + Details)
        LAYOUT_MEDIUM, // Breites Feld (Details, kein Graph)
        LAYOUT_SMALL   // Kleines Feld (Nur Wert + Status-Balken)
    }

    private var isCoasting as Boolean = false; // Neuer Status

    // --- Session Drift Tracking (für den Gesamtschnitt) ---
    private var sessionDriftSum as Float = 0.0f;
    private var sessionDriftCount as Number = 0;

    // --- VARIABLEN FÜR EFFICIENCY ---
    private var totalWorkJoule as Double = 0.0d; // Double für Präzision bei langen Fahrten
    private var totalHeartBeats as Double = 0.0d;
    private var currentEfficiency as Float = 0.0f; // Für den Graphen

    // --- FIT Felder ---
    hidden var fitGraphField as FitContributor.Field?; // ID 0
    hidden var fitAvgField as FitContributor.Field?; // ID 1
    hidden var fitDriftField as FitContributor.Field?; // ID 2
    hidden var fitReactivityField as FitContributor.Field?; // ID 3
    hidden var fitDecouplingField as FitContributor.Field?; // ID 4
    hidden var fitNormGraphField as FitContributor.Field?; // ID 5
    hidden var fitNormAvgField as FitContributor.Field?;   // ID 6
    hidden var fitHrrField as FitContributor.Field?; // ID 7#
    hidden var fitEffField as FitContributor.Field?; // ID 8
    hidden var fitTauField as FitContributor.Field?; // ID 9

    // 1. Konstante für deine Version (Hier änderst du, wenn du den Code anpasst)
    const ALGO_VERSION = 1.1; 
    
    // 2. Variable für das Feld
    hidden var fitVersionField as FitContributor.Field?; // ID 10
    private var versionWritten = false; // Damit wir es nur 1x schreiben



    // --- SETTINGS ---
    private var useNormalized as Boolean = false; // false = Absolut, true = Relativ
    
    // Effektive Werte (Entweder aus Profil oder Manuell)
    private var effectiveFtp as Number = 250;
    private var effectiveMaxHr as Number = 190;
    private var effectiveRestHr as Number = 60;

    function initialize() {
        DataField.initialize();
        
        // 1. User Profil laden
        loadUserData();

        // 2. Module initialisieren (mit den nun korrekten Werten!)
        driftCalc = new DriftCalculator(effectiveRestHr, effectiveFtp);
        reactivityManager = new ReactivityManager(effectiveMaxHr, effectiveRestHr, effectiveFtp);
        kineticsAnalyzer = new HrKineticsAnalyzer();
        painter = new GraphPainter();

        // 3. FIT Felder (Identisch wie zuvor)
        fitGraphField = createField("watt_hr_graph", 0, FitContributor.DATA_TYPE_FLOAT, {:mesgType=>FitContributor.MESG_TYPE_RECORD, :units=>"W/HR"});
        fitAvgField = createField("watt_hr_avg", 1, FitContributor.DATA_TYPE_FLOAT, {:mesgType=>FitContributor.MESG_TYPE_SESSION, :units=>"W/HR"});
        fitDriftField = createField("hr_pwr_drift", 2, FitContributor.DATA_TYPE_FLOAT, {:mesgType=>FitContributor.MESG_TYPE_RECORD, :units=>"%"});
        fitReactivityField = createField("reactivity_score", 3, FitContributor.DATA_TYPE_FLOAT, {:mesgType=>FitContributor.MESG_TYPE_SESSION, :units=>"%"});
        fitDecouplingField = createField("aerobic_decoupling", 4, FitContributor.DATA_TYPE_FLOAT, {:mesgType=>FitContributor.MESG_TYPE_SESSION, :units=>"%"});
        fitNormGraphField = createField("norm_ratio_graph", 5, FitContributor.DATA_TYPE_FLOAT, {:mesgType=>FitContributor.MESG_TYPE_RECORD, :units=>"Ratio"});
        fitNormAvgField = createField("norm_ratio_avg", 6, FitContributor.DATA_TYPE_FLOAT, {:mesgType=>FitContributor.MESG_TYPE_SESSION, :units=>"Ratio"});
        fitHrrField = createField("hr_recovery", 7, FitContributor.DATA_TYPE_FLOAT, {:mesgType=>FitContributor.MESG_TYPE_RECORD, :units=>"bpm"});
        fitEffField = createField("efficiency_jpb", 8, FitContributor.DATA_TYPE_FLOAT, {:mesgType=>FitContributor.MESG_TYPE_RECORD, :units=>"J/b"});
        fitTauField = createField("kinetics_tau", 9, FitContributor.DATA_TYPE_FLOAT, {:mesgType=>FitContributor.MESG_TYPE_RECORD, :units=>"s"});
        fitVersionField = createField("algo_version", 10, FitContributor.DATA_TYPE_FLOAT, {:mesgType=>FitContributor.MESG_TYPE_SESSION, :units=>"v"});
    }


    // Diese Funktion wird aufgerufen, wenn der User die Einstellungen in der App ändert
    // (Achtung: Bei DataFields während der Aktivität oft erst beim Neustart wirksam, aber gut zu haben)
    function onSettingsChanged() {
        loadUserData();
        // Module updaten, falls nötig
        driftCalc.updateProfile(effectiveRestHr, effectiveFtp);
        reactivityManager.updateProfile(effectiveMaxHr, effectiveRestHr, effectiveFtp);
    }

    // --- NEUE HILFSFUNKTION ---
    private function loadUserData() as Void {
        var profile = UserProfile.getProfile();
        
        // A) Settings lesen (mit Fallback auf 0)
        var setMode = getProp("calc_mode", 0);
        var setFtp = getProp("manual_ftp", 0);
        var setMax = getProp("manual_max_hr", 0);
        var setRest = getProp("manual_rest_hr", 0);
        
        useNormalized = (setMode == 1);

        // B) FTP Bestimmen (Manuell > Profil > Standard)
        if (setFtp > 0) { effectiveFtp = setFtp; }
        else if (profile has :functionalThresholdPower && profile.functionalThresholdPower != null) { effectiveFtp = profile.functionalThresholdPower; }
        else { effectiveFtp = 250; }

        // C) Rest HR Bestimmen
        if (setRest > 0) { effectiveRestHr = setRest; }
        else if (profile has :restingHeartRate && profile.restingHeartRate != null) { effectiveRestHr = profile.restingHeartRate; }
        else { effectiveRestHr = 60; }

        // D) Max HR Bestimmen
        if (setMax > 0) { effectiveMaxHr = setMax; }
        else {
            // Profil-Such-Logik (aus ReactivityManager hierher geholt)
            effectiveMaxHr = 190; 
            if (profile has :heartRateZones && profile.heartRateZones != null) {
                var zones = profile.heartRateZones;
                if (zones.size() > 0) { effectiveMaxHr = zones[zones.size() - 1]; }
            }
        }
        
        // Safety Check
        if (effectiveMaxHr <= effectiveRestHr) { effectiveMaxHr = effectiveRestHr + 10; }
    }
    
    // Wrapper für Properties (kompatibel mit älteren/neueren SDKs)
    private function getProp(key, defaultVal) {
        if (Application has :Properties) {
            try { return Application.Properties.getValue(key); }
            catch(e) { return defaultVal; }
        }
        return Application.getApp().getProperty(key);
    }

    // --- Layout Detection Initialisierung ---
    function onLayout(dc as Dc) as Void {
        var settings = System.getDeviceSettings();
        if (settings != null) {
            self.totalScreenWidth = settings.screenWidth;
            self.totalScreenHeight = settings.screenHeight;
        }
    }

    function compute(info as Activity.Info) as Void {

        // Sicherheit: Timer-Status prüfen
        // Wir wollen keine Daten verarbeiten, wenn die Uhr pausiert ist (Auto-Pause oder manuell)
        if (info.timerState != Activity.TIMER_STATE_ON) {
            return; 
        }

        if (info.timerTime != null) { elapsedTime = info.timerTime / 1000; }
        
        // 1. Validierung (Indoor/Outdoor)
        var isValid = hasValidData(info);
        
        if (isValid) {
            var hr = info.currentHeartRate;
            var pwr = info.currentPower;

            var safeHr = hr.toFloat();
            var safePwr = pwr.toFloat();

            // A. Averages updaten & Werte berechnen (Beide!)
            updateAverages(safeHr, safePwr);
            
            // FIT DATEI SCHREIBEN
            
            // Absolut
            if (fitGraphField != null) { fitGraphField.setData(curAbsRatio); }
            if (fitAvgField != null) { fitAvgField.setData(avgAbsRatio); }
            
            // Normiert
            if (fitNormGraphField != null) { fitNormGraphField.setData(curNormRatio); }
            if (fitNormAvgField != null) { fitNormAvgField.setData(avgNormRatio); }

            
            // B. Module füttern
            driftCalc.process(elapsedTime, pwr, hr);
            kineticsAnalyzer.compute(pwr, hr, elapsedTime);
            reactivityManager.checkRecovery(pwr, hr, elapsedTime);
            
            // CHECK: Haben wir ein neues Ergebnis?
            if (kineticsAnalyzer.hasNewResult) {
                // Den rohen Slope an den Manager übergeben
                var slope = kineticsAnalyzer.lastSlope;
                reactivityManager.processNewMeasurement(slope);
                
                // Flag zurücksetzen, damit wir es nicht doppelt senden
                kineticsAnalyzer.hasNewResult = false; 
                
                // Optional: Sofort ins FIT File schreiben (als Session Average oder Event)
                if (fitReactivityField != null) {
                    fitReactivityField.setData(reactivityManager.currentSessionSlopeNormalized);
                }
            }

            // C. Realtime Drift in den Graphen schreiben
            // Wir schreiben jetzt JEDE SEKUNDE (bzw. bei jedem Update), nicht nur am Ende.
            if (driftCalc.isCalibrated && !driftCalc.isAnaerobic) {
                // Wenn wir einen validen Drift haben, schreiben wir ihn in den Graphen
                if (fitDriftField != null) { 
                    fitDriftField.setData(driftCalc.currentDriftPercent); 
                }
            } else {
                // Optional: 0 oder null schreiben, wenn keine Berechnung möglich (z.B. Anaerob)
                // Damit der Graph keine wilden Sprünge macht, kann man den letzten Wert halten oder 0 setzen.
                if (fitDriftField != null) { 
                    fitDriftField.setData(0.0); 
                }
            }
            
            // 2. Aerobic Decoupling (Wissenschaftlicher Wert)
            // Diesen Wert schreiben wir immer, wenn er verfügbar ist.
            // Da er sich nur alle 5min ändert, ist das effizient.
            if (fitDecouplingField != null && driftCalc.currentDecoupling != 0.0f) {
                fitDecouplingField.setData(driftCalc.currentDecoupling);
            }
            
            // D. Graphen-History
            // Welchen Wert schieben wir in den Graphen-Speicher für die Anzeige?
            var valueForGraph = useNormalized ? curNormRatio : curAbsRatio;
    
            if (valueForGraph > 0) {
                graphHistory.add(valueForGraph);
                if (graphHistory.size() > 90) { 
                    graphHistory = graphHistory.slice(1, null); 
                }
            }

            if (fitHrrField != null) {
                fitHrrField.setData(reactivityManager.lastRecoveryScore);
            }


            // --- BERECHNUNG FEATURE 3: JOULE PER BEAT ---
            if (pwr > 10 && hr > 0) {
                // 1. Arbeit addieren (Watt * 1 Sekunde = Joule)
                totalWorkJoule += pwr; 
                
                // 2. Herzschläge addieren (BPM / 60 = Beats pro Sekunde)
                totalHeartBeats += (hr.toFloat() / 60.0);
                
                // 3. Verhältnis berechnen
                if (totalHeartBeats > 10) { // Erst nach ein paar Schlägen rechnen
                    currentEfficiency = (totalWorkJoule / totalHeartBeats).toFloat();
                }
            }
            
            // In FIT schreiben (Graph)
            if (fitEffField != null) {
                fitEffField.setData(currentEfficiency);
            }
            
            // --- BERECHNUNG FEATURE 2: TAU (Daten abholen) ---
            // Wir prüfen, ob der Analyzer einen neuen Tau-Wert hat
            if (kineticsAnalyzer.hasNewTau) {
                if (fitTauField != null) {
                    fitTauField.setData(kineticsAnalyzer.lastTau);
                }
                kineticsAnalyzer.hasNewTau = false; // Reset Flag
            }

            // 4. Einmalig schreiben (sobald die Aktivität läuft)
            if (!versionWritten && fitVersionField != null) {
                fitVersionField.setData(ALGO_VERSION);
                versionWritten = true;
            }

        } else {
            currentRatio = 0.0f; // Reset für Anzeige, aber keine Nullen in History speichern
        }
    }

    // Ausgelagerte Hilfsfunktion für Validität
    private function hasValidData(info as Activity.Info) as Boolean {
        if (info.currentHeartRate == null || info.currentPower == null) { return false; }
        var isIndoor = (Position.getInfo().accuracy == Position.QUALITY_NOT_AVAILABLE);
        if (!isIndoor) {
            var speed = (info.currentSpeed != null) ? info.currentSpeed : 0.0;
            if (speed <= 1.0) { return false; }
        }
        return true;
    }

    // --- Update Averages (15s Rolling Window) ---
    private function updateAverages(hr as Float, pwr as Float) as Void {
        // A) Rolling Average (15s) für Glättung
        hrHistory.add(hr);
        powerHistory.add(pwr);
        if (hrHistory.size() > 15) {
            hrHistory = hrHistory.slice(1, null);
            powerHistory = powerHistory.slice(1, null);
        }
        
        var sH = 0; 
        var sP = 0;
        for(var i=0; i<hrHistory.size(); i++) { sH+=hrHistory[i]; sP+=powerHistory[i]; }
        
        var smoothHr = safeDiv(sH.toFloat(), hrHistory.size().toFloat());
        var smoothPwr = safeDiv(sP.toFloat(), powerHistory.size().toFloat());

        // B) Berechnung 1: ABSOLUT (W/HR)
        if (smoothHr > 0) {
            curAbsRatio = safeDiv(smoothPwr, smoothHr);
        } else {
            curAbsRatio = 0.0f;
        }

        // C) Berechnung 2: NORMIERT (IF / %HRR)
        // Formel: (Watt / FTP) / ((HR - Rest) / (Max - Rest))
        
        var hrReserve = (effectiveMaxHr - effectiveRestHr).toFloat();
        var hrNet = (smoothHr - effectiveRestHr);
        
        // Sicherheits-Check: Wenn HR <= RuhePuls, vermeiden wir Division durch 0 oder negative Werte
        if (hrNet > 1 && hrReserve > 0 && effectiveFtp > 0) {
            var intensityFactor = safeDiv(smoothPwr, effectiveFtp.toFloat());
            var percentReserve = safeDiv(hrNet, hrReserve);
            
            curNormRatio = safeDiv(intensityFactor, percentReserve);
        } else {
            curNormRatio = 0.0f;
        }

        // D) Gesamtschnitt (Session Average)
        // Wir ignorieren alles unter 10 Watt, um Stillstand zu vermeiden
        if (pwr > 10 && hr > 0) {
            totalPowerSum += pwr;
            totalHrSum += hr;
            sampleCount++;
            isCoasting = false;
        } else {
            // Optional: Coasting erkennen (kein Power Input)
            isCoasting = true;
        }
        
        if (totalHrSum > 0 && sampleCount > 0) {
            var sessAvgPwr = safeDiv(totalPowerSum.toFloat(), sampleCount.toFloat());
            var sessAvgHr = safeDiv(totalHrSum.toFloat(), sampleCount.toFloat());
            
            // Schnitt Absolut
            avgAbsRatio = safeDiv(sessAvgPwr, sessAvgHr);
            
            // Schnitt Normiert
            // Wir berechnen den Schnitt auch hier basierend auf den Durchschnittswerten der Session
            var sessHrNet = (sessAvgHr - effectiveRestHr);
             if (sessHrNet > 1 && hrReserve > 0 && effectiveFtp > 0) {
                var sessIF = safeDiv(sessAvgPwr, effectiveFtp.toFloat());
                var sessPctRes = safeDiv(sessHrNet, hrReserve);
                avgNormRatio = safeDiv(sessIF, sessPctRes);
            }
        }
    }

    // --- ZEICHNEN ---
    public function onUpdate(dc as Dc) as Void {
        // 1. Sicherheit: Dimensionen prüfen 
        if (self.totalScreenWidth == 0) { onLayout(dc); }
        
        var w = dc.getWidth();
        var h = dc.getHeight();

        // 2. Farben bestimmen 
        var bgColor = getBackgroundColor();
        var isDarkMode = (bgColor == Graphics.COLOR_BLACK);
        var fgColor = isDarkMode ? Graphics.COLOR_WHITE : Graphics.COLOR_BLACK;
        if (isCoasting) {
            fgColor = Graphics.COLOR_LT_GRAY; //Wenn wir rollen, machen wir die Schrift grau
        }

        dc.setColor(Graphics.COLOR_TRANSPARENT, bgColor);
        dc.clear();

        // 3. Layout Typ bestimmen 
        var layoutType = determineLayoutType(w, h);

        // 4. DATEN AUSWÄHLEN (Das ist neu!)
        var displayValue = 0.0f;
        var displayAvg = 0.0f;
        var displayLabel = "";

        if (useNormalized) {
            // Einstellung: Normiert (IF / %HRR)
            displayValue = curNormRatio; // Diese Variable muss in compute() berechnet worden sein!
            displayAvg = avgNormRatio;
            displayLabel = "IF / %HRR";
        } else {
            // Einstellung: Absolut (W/HR) - Standard
            displayValue = curAbsRatio;
            displayAvg = avgAbsRatio;
            displayLabel = "W/HR (15s)";
        }

        // Strings formatieren
        var ratioStr = displayValue.format("%.2f");
        var avgStr = "Ø " + displayAvg.format("%.2f");
        
        // A) Drift Info holen
        var driftInfo = getDriftDisplayInfo(fgColor, isDarkMode); 
        
        // B) Reactivity Status holen
        var statusInfo = reactivityManager.getUserStatus(); 

        // 5. Zeichnen basierend auf Layout
        dc.setColor(fgColor, Graphics.COLOR_TRANSPARENT);

        if (layoutType == LAYOUT_LARGE) {
            // === GROSS: Alles inkl. Graph ===
            // ÄNDERUNG: Wir übergeben hier jetzt zusätzlich 'displayLabel'
            drawMainValues(dc, w, ratioStr, displayLabel, avgStr, driftInfo, statusInfo);
            
            // Graph zeichnen (Der Graph zeigt immer den Verlauf des Hauptwertes an)
            painter.draw(dc, graphHistory, 0, h - 55, w, 40, isDarkMode);

        } else if (layoutType == LAYOUT_MEDIUM) {
            // === MITTEL: Alles OHNE Graph ===
            // ÄNDERUNG: Auch hier 'displayLabel' übergeben
            drawMainValues(dc, w, ratioStr, displayLabel, avgStr, driftInfo, statusInfo);

        } else {
            // === KLEIN: Nur Hauptwert + Status Balken ===
            // Hier brauchen wir das Label oft nicht aus Platzgründen, oder du passt es auch an.
            drawSmallLayout(dc, w, h, ratioStr, statusInfo);
        }
    }

    // --- HILFSFUNKTIONEN ---

    // Bestimmt das Layout basierend auf der relativen Größe
    private function determineLayoutType(w as Number, h as Number) as Number {
        var widthRatio = (self.totalScreenWidth > 0) ? w.toFloat() / self.totalScreenWidth : 0.0;
        var heightRatio = (self.totalScreenHeight > 0) ? h.toFloat() / self.totalScreenHeight : 0.0;

        // Logik: 
        // Large = Breit (>50%) UND Hoch (>30%) -> Platz für Graph
        if (widthRatio > 0.50 && heightRatio > 0.30) {
            return LAYOUT_LARGE;
        } 
        // Medium = Breit (>80%) aber flach -> Platz für Text Details
        else if (widthRatio > 0.80) {
            return LAYOUT_MEDIUM;
        } 
        // Small = Alles andere
        else {
            return LAYOUT_SMALL;
        }
    }

    // Zeichnet die Textelemente für Groß und Mittel (Kompromiss-Lösung)
    private function drawMainValues(dc as Dc, w as Number, ratioStr as String, labelStr as String, avgStr as String, driftInfo as Dictionary, statusInfo as Dictionary) as Void {
        
        // 1. Hauptwert (Links oben)
        dc.setColor(getBackgroundColor() == Graphics.COLOR_WHITE ? Graphics.COLOR_BLACK : Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);
        
        // Der Wert selbst
        dc.drawText(5, 5, Graphics.FONT_NUMBER_MEDIUM, ratioStr, Graphics.TEXT_JUSTIFY_LEFT); 
        
        // ÄNDERUNG: Hier nutzen wir jetzt die Variable 'labelStr' statt des festen Textes "W/HR (15s)" 
        dc.drawText(5, 45, Graphics.FONT_XTINY, labelStr, Graphics.TEXT_JUSTIFY_LEFT);

        // 2. DASHBOARD (Rechte Seite) - Bleibt gleich
        var xRight = w - 5;

        // A) Reactivity Status
        var statusText = statusInfo["state"];
        var statusColor = statusInfo["color"];
        
        dc.setColor(statusColor, Graphics.COLOR_TRANSPARENT);
        dc.fillRectangle(w - 12, 8, 8, 20); 
        dc.drawText(w - 18, 5, Graphics.FONT_MEDIUM, statusText, Graphics.TEXT_JUSTIFY_RIGHT);

        // B) Drift Wert
        var driftText = "Drift: " + driftInfo[:text];
        var driftColor = driftInfo[:color];
        
        dc.setColor(driftColor, Graphics.COLOR_TRANSPARENT);
        dc.drawText(w - 5, 35, Graphics.FONT_SMALL, driftText, Graphics.TEXT_JUSTIFY_RIGHT);

        // 3. Durchschnitt (Mittig / Unten)
        dc.setColor(Graphics.COLOR_LT_GRAY, Graphics.COLOR_TRANSPARENT);
        dc.drawText(w/2, 55, Graphics.FONT_XTINY, avgStr, Graphics.TEXT_JUSTIFY_CENTER);
    }

    // Zeichnet das minimalistische Layout
    private function drawSmallLayout(dc as Dc, w as Number, h as Number, ratioStr as String, statusInfo as Dictionary) as Void {
        var xPos = w / 2;
        var yPos = (h / 2) - 20; 
        
        // Fix für sehr flache Felder
        if (h > 90) { yPos -= 5; } 

        dc.setColor(getBackgroundColor() == Graphics.COLOR_WHITE ? Graphics.COLOR_BLACK : Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);
        dc.drawText(xPos, yPos, Graphics.FONT_NUMBER_MEDIUM, ratioStr, Graphics.TEXT_JUSTIFY_CENTER);
        
        // STATT TEXT: Farbiger Balken unten für den Status
        // Das ist super clean und informativ ohne Platz zu verbrauchen
        var statusColor = statusInfo["color"];
        
        // Balken am unteren Rand (5 Pixel hoch)
        dc.setColor(statusColor, Graphics.COLOR_TRANSPARENT);
        dc.fillRectangle(0, h - 6, w, 6);
    }

    // --- LOGIK HELPER ---

    private function getDriftDisplayInfo(fgColor as Number, isDarkMode as Boolean) as Dictionary {
        var text = "---";
        var color = fgColor;

        if (driftCalc.isAnaerobic) {
            text = "HI-Z"; // Kurzform für High Zone
            color = Graphics.COLOR_ORANGE; 
        } 
        else if (driftCalc.isCalibrated) {
            text = driftCalc.currentDriftPercent.format("%.1f") + "%";
            
            if (driftCalc.currentDriftPercent < -3.0) {
                color = isDarkMode ? Graphics.COLOR_GREEN : Graphics.COLOR_DK_GREEN; 
            } else if (driftCalc.currentDriftPercent > 5.0) {
                color = Graphics.COLOR_RED;
            }
        } 
        else if (elapsedTime > 300) { 
            text = "Calib";
        }
        
        return {:text => text, :color => color};
    }


    // Sichere Division: Verhindert "Divide by Zero" Abstürze
    private function safeDiv(numerator as Float, denominator as Float) as Float {
        // Prüfung auf Null oder fast Null
        if (denominator == null) {
            return 0.0f;
        }
        var absDen = (denominator >= 0.0) ? denominator : -denominator;
        if (absDen < 0.000001) {
            return 0.0f;
        }
        return numerator / denominator;
    }
}