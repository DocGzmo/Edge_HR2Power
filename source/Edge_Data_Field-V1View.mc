import Toybox.Activity;
import Toybox.Graphics;
import Toybox.Lang;
import Toybox.WatchUi;
import Toybox.FitContributor;
import Toybox.UserProfile;
import Toybox.Position;

class MyDataField extends WatchUi.DataField {

    // --- Module ---
    private var driftCalc as DriftCalculator;
    private var reactivityManager as ReactivityManager;
    private var kineticsAnalyzer as HrKineticsAnalyzer;
    private var painter as GraphPainter;
    
    // --- Datenhaltung ---
    private var hrHistory as Array<Number> = [];
    private var powerHistory as Array<Number> = [];
    private var graphHistory as Array<Float> = [];
    
    // --- Live Werte ---
    private var currentRatio as Float = 0.0f;
    private var overallAvgRatio as Float = 0.0f;
    
    private var totalPowerSum as Float = 0.0f;
    private var totalHrSum as Number = 0;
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

    // --- FIT Felder ---
    hidden var fitGraphField as FitContributor.Field?;
    hidden var fitAvgField as FitContributor.Field?;
    hidden var fitDriftField as FitContributor.Field?;
    hidden var fitReactivityField as FitContributor.Field?; 
    hidden var fitDecouplingField as FitContributor.Field?;

    // --- Session Drift Tracking (für den Gesamtschnitt) ---
    private var sessionDriftSum as Float = 0.0f;
    private var sessionDriftCount as Number = 0;

    function initialize() {
        DataField.initialize();
        
        // 1. User Profil laden
        var rhr = 60;
        var ftp = 250;
        var profile = UserProfile.getProfile();
        if (profile != null) {
            if (profile.restingHeartRate != null && profile.restingHeartRate > 30) { rhr = profile.restingHeartRate; }
            if (profile has :functionalThresholdPower && profile.functionalThresholdPower != null) { ftp = profile.functionalThresholdPower; }
        }

        // 2. Module initialisieren
        driftCalc = new DriftCalculator(rhr, ftp);
        reactivityManager = new ReactivityManager();
        kineticsAnalyzer = new HrKineticsAnalyzer();
        painter = new GraphPainter();

        // 3. FIT Felder (Identisch wie zuvor)
        fitGraphField = createField("watt_hr_graph", 0, FitContributor.DATA_TYPE_FLOAT, {:mesgType=>FitContributor.MESG_TYPE_RECORD, :units=>"W/HR"});
        fitAvgField = createField("watt_hr_avg", 1, FitContributor.DATA_TYPE_FLOAT, {:mesgType=>FitContributor.MESG_TYPE_SESSION, :units=>"W/HR"});
        fitDriftField = createField("hr_pwr_drift", 2, FitContributor.DATA_TYPE_FLOAT, {:mesgType=>FitContributor.MESG_TYPE_RECORD, :units=>"%"});
        fitReactivityField = createField("reactivity_score", 3, FitContributor.DATA_TYPE_FLOAT, {:mesgType=>FitContributor.MESG_TYPE_SESSION, :units=>"%"});
        fitDecouplingField = createField("aerobic_decoupling", 4, FitContributor.DATA_TYPE_FLOAT, {:mesgType=>FitContributor.MESG_TYPE_SESSION, :units=>"%"});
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
        if (info.timerTime != null) { elapsedTime = info.timerTime / 1000; }
        
        // 1. Validierung (Indoor/Outdoor)
        var isValid = hasValidData(info);
        
        if (isValid) {
            var hr = info.currentHeartRate;
            var pwr = info.currentPower;

            // A. Statistiken (15s und Gesamt)
            updateAverages(hr, pwr);
            
            // B. Module füttern
            driftCalc.process(elapsedTime, pwr, hr);
            kineticsAnalyzer.compute(pwr, hr, elapsedTime);
            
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
            if (currentRatio > 0) {
                graphHistory.add(currentRatio);
                if (graphHistory.size() > 90) { graphHistory = graphHistory.slice(1, null); }
            }
            
            // E. FIT schreiben
            if (fitGraphField != null) { fitGraphField.setData(currentRatio); }
            if (fitAvgField != null) { fitAvgField.setData(overallAvgRatio); }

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

    private function updateAverages(hr as Number, pwr as Number) as Void {
        // 15s Fenster
        hrHistory.add(hr);
        powerHistory.add(pwr);
        if (hrHistory.size() > 15) {
            hrHistory = hrHistory.slice(1, null);
            powerHistory = powerHistory.slice(1, null);
        }
        
        var sH = 0; var sP = 0;
        for(var i=0; i<hrHistory.size(); i++) { sH+=hrHistory[i]; sP+=powerHistory[i]; }
        if (sH > 0) { currentRatio = (sP.toFloat() / hrHistory.size()) / (sH.toFloat() / hrHistory.size()); }

        // Gesamtschnitt
        totalPowerSum += pwr;
        totalHrSum += hr;
        sampleCount++;
        if (totalHrSum > 0) {
            overallAvgRatio = (totalPowerSum / sampleCount) / (totalHrSum.toFloat() / sampleCount);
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

        // Screen clearen
        dc.setColor(Graphics.COLOR_TRANSPARENT, bgColor);
        dc.clear();
        
        // 3. Layout Typ bestimmen
        var layoutType = determineLayoutType(w, h);

        // 4. Alle Daten vorbereiten (Zentrale Datenbeschaffung)
        var ratioStr = currentRatio.format("%.2f");
        var avgStr = "Ø " + overallAvgRatio.format("%.2f");
        
        // A) Drift Info holen (Text + Farbe)
        var driftInfo = getDriftDisplayInfo(fgColor, isDarkMode); 
        
        // B) Reactivity Status holen (Text + Farbe) - DAS NEUE FEATURE
        var statusInfo = reactivityManager.getUserStatus();
        
        // 5. Zeichnen basierend auf Layout
        dc.setColor(fgColor, Graphics.COLOR_TRANSPARENT); // Reset

        if (layoutType == LAYOUT_LARGE) {
            // === GROSS: Alles inkl. Graph ===
            drawMainValues(dc, w, ratioStr, avgStr, driftInfo, statusInfo);
            
            // Graph zeichnen (Unten angedockt)
            painter.draw(dc, graphHistory, 0, h - 55, w, 40, isDarkMode);

        } else if (layoutType == LAYOUT_MEDIUM) {
            // === MITTEL: Alles OHNE Graph ===
            // Wir nutzen die gleiche Funktion, der Graph fehlt einfach
            drawMainValues(dc, w, ratioStr, avgStr, driftInfo, statusInfo);

        } else {
            // === KLEIN: Nur Hauptwert + Status Balken ===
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
    private function drawMainValues(dc as Dc, w as Number, ratioStr as String, avgStr as String, driftInfo as Dictionary, statusInfo as Dictionary) as Void {
        
        // 1. Hauptwert (Links oben) - Der wichtigste Wert
        dc.setColor(getBackgroundColor() == Graphics.COLOR_WHITE ? Graphics.COLOR_BLACK : Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);
        dc.drawText(5, 5, Graphics.FONT_NUMBER_MEDIUM, ratioStr, Graphics.TEXT_JUSTIFY_LEFT); 
        dc.drawText(5, 45, Graphics.FONT_XTINY, "W/HR (15s)", Graphics.TEXT_JUSTIFY_LEFT); 

        // 2. DASHBOARD (Rechte Seite)
        var xRight = w - 5;
        
        // A) Reactivity Status (Der "Eyecatcher" oben rechts)
        var statusText = statusInfo["state"]; // "FRESH", "TIRED"
        var statusColor = statusInfo["color"];
        
        // Kleiner farbiger Indikator (Rechteck) neben dem Text
        dc.setColor(statusColor, Graphics.COLOR_TRANSPARENT);
        dc.fillRectangle(w - 12, 8, 8, 20); // Vertikaler Streifen am Rand
        
        // Status Text
        dc.drawText(w - 18, 5, Graphics.FONT_MEDIUM, statusText, Graphics.TEXT_JUSTIFY_RIGHT);
        
        // B) Drift Wert (Direkt darunter, kleiner)
        var driftText = "Drift: " + driftInfo[:text];
        var driftColor = driftInfo[:color];
        
        dc.setColor(driftColor, Graphics.COLOR_TRANSPARENT);
        dc.drawText(w - 5, 35, Graphics.FONT_SMALL, driftText, Graphics.TEXT_JUSTIFY_RIGHT);

        // 3. Durchschnitt (Mittig / Unten)
        // Wir setzen ihn mittig unter den Hauptwert, wenn Platz ist, oder zentral
        dc.setColor(Graphics.COLOR_LT_GRAY, Graphics.COLOR_TRANSPARENT);
        // Positionierung etwas angepasst, damit es nicht mit Drift kollidiert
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
}