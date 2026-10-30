import Toybox.Activity;
import Toybox.Graphics;
import Toybox.Lang;
import Toybox.WatchUi;
import Toybox.FitContributor;
import Toybox.UserProfile;
import Toybox.Position;
import Toybox.Application.Properties;
  
class ChargeView extends WatchUi.DataField {

    // --- Module ---
    private var driftCalc as DriftCalculator;
    private var painter as GraphPainter;
    private var nlsSolver as HrNlsSolver;
    
    // Pipeline-Module
    private var mStreamProcessor as DataStreamProcessor;
    private var mAerobicBase as AerobicBaseCalculator;
    private var mHrRecovery as HrRecoveryCalculator;
    private var mFitLogger as FitLogger;
    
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
    // Skalierung fuer feste Pixelmasse (Referenz: Edge 1040, 282px Breite; Edge 1050/1060: 480px)
    private var uiScale as Float = 1.0f;

    // --- Layout Konstanten ---
    enum {
        LAYOUT_LARGE,  // Grosses Feld (Graph + Details)
        LAYOUT_MEDIUM, // Breites Feld (Details, kein Graph)
        LAYOUT_SMALL   // Kleines Feld (Nur Wert + Status-Balken)
    }

    private var isCoasting as Boolean = false; // Neuer Status

    // Timer um Speicherzugriffe zu begrenzen (wir wollen nicht jede Sekunde speichern)
    private var absUpdateTimer = 0;


    // --- Session Drift Tracking (für den Gesamtschnitt) ---
    private var sessionDriftSum as Float = 0.0f;
    private var sessionDriftCount as Number = 0;

    // Lap Trigger Logic
    private var lastLapCount = 0;
    hidden var myLapCount = 0;
    
    // Timer um das Ergebnis kurz anzuzeigen bevor wir zurückschalten (Für Tau)
    private var resultDisplayTimer = 0;

    // --- VARIABLEN FÜR EFFICIENCY ---
    private var totalWorkJoule as Double = 0.0d; // Double für Präzision bei langen Fahrten
    private var totalHeartBeats as Double = 0.0d;
    private var currentEfficiency as Float = 0.0f; // Für den Graphen

    // 1. Konstante für deine Version (Hier änderst du, wenn du den Code anpasst)
    const ALGO_VERSION = 2.0; 
    
    // 2. Variable für das Feld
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
        painter = new GraphPainter();
        nlsSolver = new HrNlsSolver();

        mStreamProcessor = new DataStreamProcessor();
        mAerobicBase = new AerobicBaseCalculator();
        mHrRecovery = new HrRecoveryCalculator();

        // 3. FIT Logger initialisieren (Wir übergeben 'self', also die View, an den Logger)
        mFitLogger = new FitLogger(self);

        // 4. Lap Counts Startwerte Setzen
        myLapCount = 0;
        lastLapCount = 0;
    }

    // 1. Diese Funktion feuert automatisch, wenn eine neue Runde beginnt
    function onTimerLap() {
        myLapCount += 1;
    }

    // 2. Diese Funktion setzt den Zähler zurück, wenn die Aktivität gestoppt/resettet wird
    function onTimerReset() {
        myLapCount = 0;
        lastLapCount = 0;
    }

    // Diese Funktion wird aufgerufen, wenn der User die Einstellungen in der App ändert
    // (Achtung: Bei DataFields während der Aktivität oft erst beim Neustart wirksam, aber gut zu haben)
    function onSettingsChanged() {
        loadUserData();
        // Module updaten, falls nötig
        driftCalc.updateProfile(effectiveRestHr, effectiveFtp);
    }

    // --- NEUE HILFSFUNKTION um Nutzerdaten zu laden und FTP, Rest HR und Max HR zu bestimmen---
    function loadUserData() as Void {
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
            var shortSide = (settings.screenWidth < settings.screenHeight) ? settings.screenWidth : settings.screenHeight;
            uiScale = shortSide.toFloat() / 282.0f;
            if (uiScale < 1.0f) { uiScale = 1.0f; }
        }
    }

    // Skaliert einen Pixelwert passend zur Aufloesung des Geraets
    private function px(v as Number) as Number {
        return (v * uiScale).toNumber();
    }

    function compute(info as Activity.Info) as Void {
            // Sicherheit: Timer-Status prüfen
            if (info.timerState != Activity.TIMER_STATE_ON) { return; }
            if (info.timerTime != null) { elapsedTime = info.timerTime / 1000; }
            if (!hasValidData(info)) { 
                currentRatio = 0.0f; 
                return; 
            }

            // ==========================================
            // PHASE 1: INGESTION (Rohdaten holen)
            // ==========================================
            var rawHr = info.currentHeartRate;
            var rawPwr = (info.currentPower < 0) ? 0 : info.currentPower;

            // --- NLS Solver (LMA) ---
            // Wichtig: Der LMA braucht die harten Rohdaten für die exakte Sprung-Erkennung!
            var currentLaps = (myLapCount != null) ? myLapCount : 0;
            if (currentLaps > lastLapCount) {
                nlsSolver.armSystem(rawPwr, info.timerTime);
                lastLapCount = currentLaps;
            }

            if (nlsSolver.currentState == 4) {
                resultDisplayTimer++;
                if (resultDisplayTimer > 15) { nlsSolver.reset(); resultDisplayTimer = 0; }
            } else if (rawHr != null && info.timerTime != null) {
                nlsSolver.compute(rawHr, rawPwr, info.timerTime);
            }

            if (nlsSolver.hasNewResult) {
                mFitLogger.logTauResult(nlsSolver.resultTau, nlsSolver.resultAmp);
                nlsSolver.hasNewResult = false;
            }

            // ==========================================
            // PHASE 2: PREPROCESSING (Daten filtern)
            // ==========================================
            mStreamProcessor.processTick(rawPwr, rawHr);
            if (!mStreamProcessor.isValid) { return; }
            
            var cleanPwr = mStreamProcessor.currentCleanPower;
            var cleanHr = mStreamProcessor.currentCleanHr;

            // Ab hier arbeiten alle Berechnungen nur noch mit sauberen (geglätteten) Daten!
            updateAverages(cleanHr.toFloat(), cleanPwr.toFloat());

            // ==========================================
            // PHASE 3: ANALYSIS (Business Logic füttern)
            // ==========================================
            
            // A. Drift & Decoupling
            driftCalc.process(elapsedTime, cleanPwr, cleanHr);
            
            // B. Heart Rate Recovery
            mHrRecovery.processTick(cleanPwr, cleanHr, elapsedTime, effectiveFtp);
            mFitLogger.logRecovery(mHrRecovery.lastRecoveryScore);
            

            // C. Aerobic Base Score (Zone 2)
            mAerobicBase.processTick(cleanPwr, cleanHr, effectiveFtp);
            
            absUpdateTimer++;
            if (absUpdateTimer > 60) {
                absUpdateTimer = 0;
                // Wir prüfen alle 60s, ob ein neuer langfristiger Trend-Wert vorliegt
                if (mAerobicBase.evaluateSession(driftCalc.currentDecoupling)) {
                    mFitLogger.logAerobicBase(mAerobicBase.currentAerobicBaseScore);
                }
            }

            // D. Joule Per Beat (Efficiency)
            if (cleanPwr > 10 && cleanHr > 0) {
                totalWorkJoule += cleanPwr; 
                totalHeartBeats += (cleanHr.toFloat() / 60.0);
                if (totalHeartBeats > 10) { 
                    currentEfficiency = (totalWorkJoule / totalHeartBeats).toFloat();
                }
            }

        // ==========================================
        // PHASE 4: PRESENTATION LOGGING (FIT-Files)
        // ==========================================
        
        // 1. Standard-Metriken loggen
        mFitLogger.logTickData(curAbsRatio, avgAbsRatio, curNormRatio, avgNormRatio, currentEfficiency);
        
        // 2. Drift loggen
        var driftVal = (driftCalc.isCalibrated && !driftCalc.isAnaerobic) ? driftCalc.currentDriftPercent : 0.0f;
        mFitLogger.logDrift(driftVal, driftCalc.currentDecoupling);
        
        // 3. Version loggen (der Logger prüft intern, ob schon geschrieben wurde)
        mFitLogger.logVersion(ALGO_VERSION);

        // 4. Graphen-History für die View updaten
        var valueForGraph = useNormalized ? curNormRatio : curAbsRatio;
            if (valueForGraph > 0) {
                graphHistory.add(valueForGraph);
                if (graphHistory.size() > 90) { graphHistory = graphHistory.slice(1, null); }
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

        // 4. DATEN AUSWÄHLEN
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
            displayLabel = "W/HR";
        }

        // Strings formatieren
        var ratioStr = displayValue.format("%.2f");
        var avgStr = "Ø " + displayAvg.format("%.2f");
        
        // A) Drift Info holen
        var driftInfo = getDriftDisplayInfo(fgColor, isDarkMode); 
        
        // B) Reactivity Status holen
        var statusInfo = getCurrentZoneStatus();

        // 5. Zeichnen basierend auf Layout
        dc.setColor(fgColor, Graphics.COLOR_TRANSPARENT);



        if (layoutType == LAYOUT_LARGE) {
        // Nur im großen Layout prüfen wir auf den Test-Status
            if (nlsSolver.currentState != 0) {
                drawTestOverlay(dc);
            } else {
                // Normales großes Layout mit Graph
                drawMainValues(dc, w, ratioStr, displayLabel, avgStr, driftInfo, statusInfo);
                painter.draw(dc, graphHistory, 0, h - px(45), w, px(40), isDarkMode, px(30));
            }

        } else if (layoutType == LAYOUT_MEDIUM) {
            // === MITTEL: Alles OHNE Graph ===
            // ÄNDERUNG: Auch hier 'displayLabel' übergeben
            drawMediumLayout(dc, w, h, ratioStr, displayLabel, avgStr, driftInfo, statusInfo);

        } else {
            // === KLEIN: Nur Hauptwert + Status Balken ===
            // Hier brauchen wir das Label oft nicht aus Platzgründen, oder du passt es auch an.
            drawSmallLayout(dc, w, h, ratioStr, statusInfo, displayLabel);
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

private function drawMainValues(dc as Dc, w as Number, ratioStr as String, labelStr as String, avgStr as String, driftInfo as Dictionary, statusInfo as Dictionary) as Void {
        var h = dc.getHeight();
        var isDarkMode = (getBackgroundColor() == Graphics.COLOR_BLACK);
        var mainColor = isDarkMode ? Graphics.COLOR_WHITE : Graphics.COLOR_BLACK;

        // 1. Schriften definieren und Höhen dynamisch abfragen
        var fontLabel = Graphics.FONT_TINY;
        var fontValue = Graphics.FONT_NUMBER_MEDIUM;
        var fontDetails = Graphics.FONT_TINY; // für Status, Drift & Durchschnitt

        var labelH = dc.getFontHeight(fontLabel);
        var valueH = dc.getFontHeight(fontValue);
        var detailsH = dc.getFontHeight(fontDetails);

        var yTop = px(2); // Leicht vom oberen Rand abgesetzt

        // --- LINKS: LABEL (OBEN) & HAUPTWERT (DARUNTER) ---
        dc.setColor(mainColor, Graphics.COLOR_TRANSPARENT);
        
        // Label (z.B. "W/HR") oben links
        dc.drawText(px(5), yTop, fontLabel, labelStr, Graphics.TEXT_JUSTIFY_LEFT);
        
        // Hauptwert passgenau direkt unter das Label setzen
        dc.drawText(px(5), yTop + labelH, fontValue, ratioStr, Graphics.TEXT_JUSTIFY_LEFT);

        // --- RECHTS: DASHBOARD (Status & Drift) ---
        var xRight = w - px(5);
        
        // A) Reactivity Status (Oben rechts, auf Höhe des Labels)
        var statusText = statusInfo["state"];
        var statusColor = statusInfo["color"];
        
        // Status-Indikator (kleines Rechteck rechts außen)
        var rectW = px(6);
        var rectH = detailsH - 2; // Fast so hoch wie der Text
        dc.setColor(statusColor, Graphics.COLOR_TRANSPARENT);
        dc.fillRectangle(xRight - rectW, yTop + 1, rectW, rectH);
        
        // Status-Text links neben dem Rechteck
        dc.setColor(mainColor, Graphics.COLOR_TRANSPARENT);
        dc.drawText(xRight - rectW - px(4), yTop, fontDetails, statusText, Graphics.TEXT_JUSTIFY_RIGHT);

        // B) Drift Wert (Unter dem Status)
        var driftText = "Drift: " + driftInfo[:text];
        dc.setColor(driftInfo[:color], Graphics.COLOR_TRANSPARENT);
        // Positioniert unter dem Status, zentriert zur Höhe des Hauptwerts
        var driftY = yTop + labelH + (valueH / 4); 
        dc.drawText(xRight, driftY, fontDetails, driftText, Graphics.TEXT_JUSTIFY_RIGHT);

        // --- MITTE/UNTEN: DURCHSCHNITT ---
        dc.setColor(Graphics.COLOR_DK_GRAY, Graphics.COLOR_TRANSPARENT);
        var yAvg;
        
        if (h > 100) { 
            // Im großen Layout ist unten der Graph (ca. 45px hoch).
            // Wir setzen den Durchschnittstext exakt über den Graphen.
            var graphMarginBottom = px(45); 
            yAvg = h - graphMarginBottom - detailsH - 2;
        } else {
            // Fallback
            yAvg = (h * 0.75).toNumber();
        }
        
        dc.drawText(w / 2, yAvg, fontDetails, avgStr, Graphics.TEXT_JUSTIFY_CENTER);
    }


// Zeichnet das minimalistische Layout
    private function drawSmallLayout(dc as Dc, w as Number, h as Number, ratioStr as String, statusInfo as Dictionary, labelStr as String) as Void {
        var isDarkMode = (getBackgroundColor() == Graphics.COLOR_BLACK);
        var mainColor = isDarkMode ? Graphics.COLOR_WHITE : Graphics.COLOR_BLACK;

        // 1. Status-Balken berechnen (unten, max 6px)
        var barHeight = (h * 0.08).toNumber();
        if (barHeight > px(6)) { barHeight = px(6); } 
        if (barHeight < 2) { barHeight = 2; }

        // Balken zeichnen
        var statusColor = statusInfo["color"];
        dc.setColor(statusColor, Graphics.COLOR_TRANSPARENT);
        dc.fillRectangle(0, h - barHeight, w, barHeight);

        // 2. Beschriftung (Label) OBEN zeichnen
        dc.setColor(mainColor, Graphics.COLOR_TRANSPARENT);
        var labelFont = Graphics.FONT_XTINY;
        var labelY = px(2); // Leicht vom oberen Rand abgesetzt
        
        dc.drawText(w / 2, labelY, labelFont, labelStr, Graphics.TEXT_JUSTIFY_CENTER);

        // 3. Hauptwert (Schriftgröße maximieren und im Restplatz zentrieren)
        var labelHeight = dc.getFontHeight(labelFont);
        
        // Der Platz zwischen dem unteren Ende des Labels und dem oberen Ende des Balkens
        var remainingHeight = h - barHeight - labelHeight - labelY;
        var valueCenterY = labelY + labelHeight + (remainingHeight / 2);

        // Schriftgröße anhand der Feldhöhe (h) so groß wie möglich wählen
        var valueFont;
        if (h > 80) {
            valueFont = Graphics.FONT_NUMBER_HOT;
        } else if (h > 60) {
            valueFont = Graphics.FONT_NUMBER_MILD; 
        } else if (h > 45) {
            valueFont = Graphics.FONT_NUMBER_MEDIUM;
        } else {
            valueFont = Graphics.FONT_LARGE; 
        }

        dc.drawText(w / 2, valueCenterY, valueFont, ratioStr, Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);
    }

    // Zeichnet das mittlere Layout (Breit, aber ohne Graph)
    private function drawMediumLayout(dc as Dc, w as Number, h as Number, ratioStr as String, labelStr as String, avgStr as String, driftInfo as Dictionary, statusInfo as Dictionary) as Void {
        var isDarkMode = (getBackgroundColor() == Graphics.COLOR_BLACK);
        var mainColor = isDarkMode ? Graphics.COLOR_WHITE : Graphics.COLOR_BLACK;

        // 1. Status-Balken (unten am Rand, passend zum Small-Layout)
        var barHeight = (h * 0.08).toNumber();
        if (barHeight > px(6)) { barHeight = px(6); } 
        if (barHeight < 2) { barHeight = 2; }
        
        var statusColor = statusInfo["color"];
        dc.setColor(statusColor, Graphics.COLOR_TRANSPARENT);
        dc.fillRectangle(0, h - barHeight, w, barHeight);

        // 2. Beschriftung (Label) OBEN zentriert
        dc.setColor(mainColor, Graphics.COLOR_TRANSPARENT);
        var labelFont = Graphics.FONT_TINY;
        var labelY = px(2);
        dc.drawText(w / 2, labelY, labelFont, labelStr, Graphics.TEXT_JUSTIFY_CENTER);

        var bottomText = Graphics.FONT_SMALL;

        // 3. Sekundär-Werte UNTEN (über dem Balken)
        var bottomTextY = h - barHeight - dc.getFontHeight(bottomText);
        
        // Durchschnitt (Links)
        dc.setColor(Graphics.COLOR_DK_GRAY, Graphics.COLOR_TRANSPARENT);
        dc.drawText(px(5), bottomTextY, bottomText, avgStr, Graphics.TEXT_JUSTIFY_LEFT);

        // Drift (Rechts)
        var driftText = "Drift: " + driftInfo[:text];
        dc.setColor(driftInfo[:color], Graphics.COLOR_TRANSPARENT);
        dc.drawText(w - px(5), bottomTextY, bottomText, driftText, Graphics.TEXT_JUSTIFY_RIGHT);

        // 4. Hauptwert (maximiert und im verbleibenden Platz zentriert)
        var labelHeight = dc.getFontHeight(labelFont);
        var bottomAreaHeight = dc.getFontHeight(Graphics.FONT_TINY) + barHeight;
        
        // Verbleibende Höhe zwischen dem Label oben und den Texten unten
        //var remainingHeight = h - labelY - labelHeight - bottomAreaHeight;
        var remainingHeight = h - labelY - labelHeight;
        var valueCenterY = labelY + labelHeight + (remainingHeight / 2);

        // Schriftgröße anhand der verfügbaren Höhe anpassen
        var valueFont = (h > 70) ? Graphics.FONT_NUMBER_MEDIUM : Graphics.FONT_NUMBER_MILD;
        
        dc.setColor(mainColor, Graphics.COLOR_TRANSPARENT);
        dc.drawText(w / 2, valueCenterY, valueFont, ratioStr, Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);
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

function drawTestOverlay(dc as Dc) {
        var w = dc.getWidth();
        var h = dc.getHeight();
        var state = nlsSolver.currentState;
        
        // Hintergrund
        dc.setColor(Graphics.COLOR_BLACK, Graphics.COLOR_BLACK);
        dc.clear();

        // Status Text (Oben)
        dc.setColor(nlsSolver.feedbackColor, Graphics.COLOR_TRANSPARENT);
        dc.drawText(w/2, 10, Graphics.FONT_MEDIUM, nlsSolver.feedbackString, Graphics.TEXT_JUSTIFY_CENTER);

        // Visualisierung (Mitte)
        if (state == 1) { // STATE_ARMED
            // Großes "READY" oder Blinkendes Symbol
            dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);
            dc.drawText(w/2, h/2 - 20, Graphics.FONT_LARGE, "WAITING", Graphics.TEXT_JUSTIFY_CENTER);
            dc.drawText(w/2, h/2 + 20, Graphics.FONT_MEDIUM, "FOR POWER", Graphics.TEXT_JUSTIFY_CENTER);
            
            // Kleiner Hinweis unten
            dc.setColor(Graphics.COLOR_LT_GRAY, Graphics.COLOR_TRANSPARENT);
            dc.drawText(w/2, h-30, Graphics.FONT_XTINY, "Pedal hard to start!", Graphics.TEXT_JUSTIFY_CENTER);
        }

        // Visualisierung (Mitte)
        if (state == 2) { // STATE_MEASURING
            // Großer Countdown oder Puls
            var progressPct = (nlsSolver.progress * 100).toNumber();
            dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);
            dc.drawText(w/2, h/2 - 20, Graphics.FONT_NUMBER_HOT, progressPct + "%", Graphics.TEXT_JUSTIFY_CENTER);
            
            // Progress Bar Background
            dc.setColor(Graphics.COLOR_DK_GRAY, Graphics.COLOR_TRANSPARENT);
            dc.fillRectangle(10, h/2 + 30, w-20, 10);
            // Progress Bar Fill
            dc.setColor(Graphics.COLOR_ORANGE, Graphics.COLOR_TRANSPARENT);
            dc.fillRectangle(10, h/2 + 30, (w-20) * nlsSolver.progress, 10);
        }
        else if (state == 3) { // STATE_CALCULATING
            dc.setColor(Graphics.COLOR_LT_GRAY, Graphics.COLOR_TRANSPARENT);
            dc.drawText(w/2, h/2 - 10, Graphics.FONT_LARGE, "Math...", Graphics.TEXT_JUSTIFY_CENTER);
            
            // Kleiner Balken unten für Calculation Progress
            dc.setColor(Graphics.COLOR_BLUE, Graphics.COLOR_TRANSPARENT);
            dc.fillRectangle(0, h-5, w * nlsSolver.progress, 5);
        }
        else if (state == 4) { // STATE_FINISHED
            // Ergebnis Groß
            dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);
            var tauStr = nlsSolver.resultTau.format("%.1f");
            dc.drawText(w/2, h/2 - 25, Graphics.FONT_NUMBER_HOT, tauStr + "s", Graphics.TEXT_JUSTIFY_CENTER);
            
            var ampStr = nlsSolver.resultAmp.format("%.0f");
            dc.drawText(w/2, h-40, Graphics.FONT_MEDIUM, "Amp: " + ampStr + " bpm", Graphics.TEXT_JUSTIFY_CENTER);
        }
    }


    // Ersatz für den alten Reactivity-Status
    // Zeigt nun dynamisch deine aktuelle Trainingszone / Belastung an
    private function getCurrentZoneStatus() as Dictionary {
        var pwr = (mStreamProcessor != null && mStreamProcessor.isValid) ? mStreamProcessor.currentCleanPower : 0;
        var z2Min = effectiveFtp * 0.55;
        var z2Max = effectiveFtp * 0.75;
        
        if (pwr > z2Max) {
            return {"state" => "WORK", "color" => Graphics.COLOR_RED};
        } else if (pwr >= z2Min && pwr <= z2Max) {
            return {"state" => "Z2 BASE", "color" => Graphics.COLOR_BLUE};
        } else if (pwr > 0) {
            return {"state" => "REC", "color" => Graphics.COLOR_GREEN};
        } else {
            return {"state" => "COAST", "color" => Graphics.COLOR_LT_GRAY};
        }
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