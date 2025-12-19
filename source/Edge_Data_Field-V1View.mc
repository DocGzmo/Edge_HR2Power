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
    private var kineticsAnalyzer as HrKineticsAnalyzer; // NEU: Der Rechner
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

    // --- FIT Felder ---
hidden var fitGraphField as FitContributor.Field?;
    hidden var fitAvgField as FitContributor.Field?;
    hidden var fitDriftField as FitContributor.Field?;
    hidden var fitReactivityField as FitContributor.Field?; 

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
        fitDriftField = createField("hr_pwr_drift", 2, FitContributor.DATA_TYPE_FLOAT, {:mesgType=>FitContributor.MESG_TYPE_SESSION, :units=>"%"});
        fitReactivityField = createField("reactivity_score", 3, FitContributor.DATA_TYPE_FLOAT, {:mesgType=>FitContributor.MESG_TYPE_SESSION, :units=>"%"});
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

            // C. Session Drift Durchschnitt sammeln
            if (driftCalc.isCalibrated && !driftCalc.isAnaerobic && pwr > (250 * 0.5)) { // 250 hier idealerweise userFTP
                 sessionDriftSum += driftCalc.currentDriftPercent;
                 sessionDriftCount++;
                 if (fitDriftField != null) { fitDriftField.setData(sessionDriftSum / sessionDriftCount); }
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

    function onUpdate(dc as Dc) as Void {
        var w = dc.getWidth();
        var h = dc.getHeight();
        var bgColor = getBackgroundColor();
        var isDarkMode = (bgColor == Graphics.COLOR_BLACK);
        var fgColor = isDarkMode ? Graphics.COLOR_WHITE : Graphics.COLOR_BLACK;

        dc.setColor(Graphics.COLOR_TRANSPARENT, bgColor);
        dc.clear();
        dc.setColor(fgColor, Graphics.COLOR_TRANSPARENT);

        // Layout Logik vereinfacht (Beispiel für Large Layout)
        // Du kannst hier deine alten If/Else Layout Checks wieder einfügen
        // Ich zeige hier nur den "Happy Path" für Übersichtlichkeit:
        
        var isLarge = (h > 100); // Sehr vereinfachte Annahme

        if (isLarge) {
            // 1. Hauptwert
            dc.drawText(5, 5, Graphics.FONT_NUMBER_MEDIUM, currentRatio.format("%.2f"), Graphics.TEXT_JUSTIFY_LEFT);
            dc.drawText(5, 45, Graphics.FONT_XTINY, "Watt / HR (15s)", Graphics.TEXT_JUSTIFY_LEFT);

            // 2. Drift String bauen
            var dStr = "---";
            var dCol = fgColor;
            
            if (driftCalc.isAnaerobic) {
                dStr = "HI PWR"; dCol = Graphics.COLOR_ORANGE;
            } else if (driftCalc.isCalibrated) {
                dStr = driftCalc.currentDriftPercent.format("%.1f") + "%";
                if (driftCalc.currentDriftPercent < -3) { dCol = Graphics.COLOR_GREEN; }
                else if (driftCalc.currentDriftPercent > 5) { dCol = Graphics.COLOR_RED; }
            } else if (elapsedTime > 300) {
                dStr = "Calib";
            }

            // 3. Stats anzeigen
            var xRight = w - 5;
            dc.setColor(dCol, Graphics.COLOR_TRANSPARENT);
            dc.drawText(xRight, 10, Graphics.FONT_MEDIUM, dStr, Graphics.TEXT_JUSTIFY_RIGHT);
            
            dc.setColor(fgColor, Graphics.COLOR_TRANSPARENT);
            dc.drawText(w/2+10, 10, Graphics.FONT_MEDIUM, "Ø " + overallAvgRatio.format("%.2f"), Graphics.TEXT_JUSTIFY_LEFT);

            // 4. Graph Malen (Delegiert an Painter!)
            painter.draw(dc, graphHistory, 0, h - 55, w, 40, isDarkMode);
        } 
        else {
            // Kleines Layout
            dc.drawText(w/2, h/2 - 20, Graphics.FONT_NUMBER_MEDIUM, currentRatio.format("%.2f"), Graphics.TEXT_JUSTIFY_CENTER);
        }
    }
}