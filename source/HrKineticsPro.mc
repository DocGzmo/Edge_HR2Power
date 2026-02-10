import Toybox.Math;
import Toybox.System;
import Toybox.Lang;

class HrKineticsPro {

    // --- ZUSTÄNDE ---
    enum {
        STATE_IDLE,         // Inaktiv
        STATE_ARMED,        // Warten auf Trigger (nach Lap-Taste)
        STATE_RISING,       // Puls steigt (Hauptevent)
        STATE_CONFIRMING,   // Wir glauben es ist vorbei, prüfen aber noch
        STATE_FINISHED      // Fertig
    }

    public var lastAmplitude as Float = 0.0f; // <-- NEU

    // --- KONFIGURATION (Aus Grid Search) ---
    private const MIN_WATTS_JUMP = 30;  
    private const CONFIRM_DURATION = 30; // Sekunden stabil bleiben
    private const MIN_DURATION = 60;     // Mindestdauer des Intervalls
    private const PLATEAU_SLOPE_THRESH = 0.3; // bpm/s (aus Grid Search)
    
    // Algorithmus Parameter
    private const SMOOTH_WINDOW = 5;      // 5s Glättung (aus Grid Search)
    private const START_DETECT_ADD = 3.0; // Start = Min + 3bpm (aus Grid Search)

    // --- DATEN (Public Interface - kompatibel gehalten) ---
    public var currentState = STATE_IDLE;
    public var feedbackString = "";
    public var feedbackColor = 0xFFFFFF; 
    public var qualityScore = 0;
    public var lastTau = 0.0f;
    public var hasNewTau = false;

    // Puffer & Timer
    private var hrBuffer as Array<Float?>;   // Speichert GEGLÄTTETE Werte
    private var timeBuffer as Array<Float?>; // Speichert relative Zeit (s)
    
    // Ringbuffer für Live-Glättung (Raw Data)
    private var rawHrWindow as Array<Float?>;
    private var rawWindowIdx = 0;
    
    private var baselineWatts = 0;
    private var startTime = 0;   // Systemzeit Start
    private var bufferIndex = 0; // Anzahl Datenpunkte im Hauptbuffer
    private const MAX_BUFFER_SIZE = 600; 

    private var stabilityTimer = 0;
    private var currentSlope = 0.0f;

    function initialize() {
        // Speicher einmalig reservieren
        hrBuffer = new [MAX_BUFFER_SIZE];
        timeBuffer = new [MAX_BUFFER_SIZE];
        rawHrWindow = new [SMOOTH_WINDOW];
        reset();
    }

    // API: Wird von der View aufgerufen
    function armSystem(currentPower) {
        reset();
        if (currentPower != null) {
            baselineWatts = currentPower;
        }
        currentState = STATE_ARMED;
        feedbackString = "READY (> +" + MIN_WATTS_JUMP + "W)";
        feedbackColor = 0xFFFFFF; 
    }

    function reset() {
        currentState = STATE_IDLE;
        bufferIndex = 0;
        lastTau = 0.0f;
        qualityScore = 0;
        hasNewTau = false;
        stabilityTimer = 0;
        feedbackString = "";
        lastAmplitude = 0.0f;
        
        // Raw Window nullen
        for(var i=0; i<SMOOTH_WINDOW; i++) { rawHrWindow[i] = 0.0f; }
        rawWindowIdx = 0;
    }

    // API: Hauptlogik (1Hz)
    function compute(currentPower, currentHr, timerTime) {
        
        if (currentPower == null || currentHr == null || timerTime == null) { return; }
        if (currentState == STATE_IDLE || currentState == STATE_FINISHED) { return; }

        // 1. TRIGGER CHECK
        if (currentState == STATE_ARMED) {
            if (currentPower > (baselineWatts + MIN_WATTS_JUMP)) {
                startTest(timerTime, currentHr, currentPower);
            } else {
                baselineWatts = (baselineWatts * 0.9) + (currentPower * 0.1);
            }
            return;
        }

        // 2. POWER DROP CHECK
        if (currentPower < baselineWatts) {
            abortTest("POWER DROP");
            return;
        }

        // 3. DATEN VERARBEITEN (Live Smoothing)
        // Wir speichern nur den geglätteten Wert in den Hauptpuffer
        var smoothedHr = updateSmoothing(currentHr.toFloat());
        var relTime = (timerTime - startTime) / 1000.0;

        if (bufferIndex < MAX_BUFFER_SIZE) {
            hrBuffer[bufferIndex] = smoothedHr;
            timeBuffer[bufferIndex] = relTime;
            bufferIndex++;
        } else {
            finalizeMeasurement(); // Buffer voll
            return;
        }

        // 4. PLATEAU ERKENNUNG
        // Wir prüfen die Steigung der geglätteten Kurve
        currentSlope = calculateSlope(15);
        
        if (currentState == STATE_RISING) {
            feedbackString = "MEASURING (" + relTime.format("%d") + "s)";
            feedbackColor = 0xFFA500; // Orange

            // Erst nach Mindestdauer auf Plateau prüfen
            if (relTime > MIN_DURATION && abs(currentSlope) < PLATEAU_SLOPE_THRESH) {
                currentState = STATE_CONFIRMING;
                stabilityTimer = 0;
            }
        }
        else if (currentState == STATE_CONFIRMING) {
            stabilityTimer++;
            feedbackString = "CONFIRM... " + (CONFIRM_DURATION - stabilityTimer) + "s";
            feedbackColor = 0x00FF00; // Grün

            // Drift Check: Steigt er doch wieder stark?
            if (currentSlope > (PLATEAU_SLOPE_THRESH * 2.0)) {
                currentState = STATE_RISING;
                stabilityTimer = 0;
                feedbackString = "DRIFT DETECTED";
            }

            if (stabilityTimer >= CONFIRM_DURATION) {
                finalizeMeasurement();
            }
        }
        
        // Timeout
        if (relTime > 240) { finalizeMeasurement(); }
    }
    
    // --- PRIVATE HELPER ---

    private function startTest(time, hr, pwr) {
        currentState = STATE_RISING;
        startTime = time;

        // pwr ist der hohe Wert, baselineWatts der niedrige Wert vor dem Sprung
        if (pwr != null && baselineWatts != null) {
            lastAmplitude = (pwr - baselineWatts).toFloat();
        }

        bufferIndex = 0;
        
        // Raw Window vorfüllen, damit der Filter nicht bei 0 startet
        for(var i=0; i<SMOOTH_WINDOW; i++) { rawHrWindow[i] = hr.toFloat(); }
        
        // Ersten Punkt schreiben
        hrBuffer[0] = hr.toFloat();
        timeBuffer[0] = 0.0; 
        bufferIndex++;
    }

    private function updateSmoothing(newVal) {
        // Ringbuffer Update
        rawHrWindow[rawWindowIdx] = newVal;
        rawWindowIdx = (rawWindowIdx + 1) % SMOOTH_WINDOW;
        
        // Durchschnitt berechnen
        var sum = 0.0;
        for(var i=0; i<SMOOTH_WINDOW; i++) { sum += rawHrWindow[i]; }
        return sum / SMOOTH_WINDOW;
    }

    private function abortTest(reason) {
        currentState = STATE_FINISHED;
        feedbackString = reason;
        feedbackColor = 0xFF0000;
    }
    
    private function calculateSlope(seconds) {
        if (bufferIndex < 5) { return 1.0; }
        var tNow = timeBuffer[bufferIndex-1];
        
        // Index vor X Sekunden finden
        var idxOld = -1;
        // Rückwärts suchen ist effizienter
        for(var i = bufferIndex-2; i >= 0; i--) {
            if ((tNow - timeBuffer[i]) >= seconds) {
                idxOld = i;
                break;
            }
        }
        
        if (idxOld == -1) { return 1.0; }
        
        var dy = hrBuffer[bufferIndex-1] - hrBuffer[idxOld];
        var dt = tNow - timeBuffer[idxOld];
        return (dt > 0) ? (dy / dt) : 0.0;
    }

    // --- DER KERN: SIMPLE 63% METHODE ---

    private function finalizeMeasurement() {
        currentState = STATE_FINISHED;
        
        if (bufferIndex < 30) {
            abortTest("TOO SHORT");
            return;
        }

        // 1. START-PUNKT FINDEN (Minimum Suche)
        // Wir suchen das Minimum in den ersten 15s (gegen Dips)
        var searchIdxLimit = 15; 
        if (searchIdxLimit >= bufferIndex) { searchIdxLimit = bufferIndex - 1; }
        
        var minVal = 999.0;
        var minIdx = 0;
        
        // Suche Min im geglätteten Buffer
        for(var i=0; i<=searchIdxLimit; i++) {
            if (hrBuffer[i] < minVal) {
                minVal = hrBuffer[i];
                minIdx = i;
            }
        }
        
        // Der "Trigger" für den Anstieg ist Min + Threshold (3bpm)
        var startThreshold = minVal + START_DETECT_ADD;
        var idxRise = -1;
        
        for(var i=minIdx; i<bufferIndex; i++) {
            if (hrBuffer[i] >= startThreshold) {
                idxRise = i;
                break;
            }
        }
        
        if (idxRise == -1) {
            abortTest("NO RISE");
            return;
        }
        
        var tStart = timeBuffer[idxRise]; // Zeit am Startpunkt
        var hBase = hrBuffer[idxRise];    // Puls am Startpunkt

        // 2. END-WERT (PLATEAU)
        // Durchschnitt der letzten 30s
        var winSize = 30;
        var sumPlat = 0.0;
        var cntPlat = 0;
        var tEnd = timeBuffer[bufferIndex-1];
        
        for(var i=bufferIndex-1; i>=0; i--) {
            if ((tEnd - timeBuffer[i]) > winSize) { break; }
            sumPlat += hrBuffer[i];
            cntPlat++;
        }
        var hFinal = (cntPlat > 0) ? (sumPlat / cntPlat) : hrBuffer[bufferIndex-1];

        // TODO Amplitude von mind 10?
        // 3. ZIELWERT (63.2%) 
        var amplitude = hFinal - hBase;
        if (amplitude < 10.0) {
            abortTest("LOW AMP (" + amplitude.format("%.0f") + ")");
            return;
        }
        
        var targetHr = hBase + (0.632 * amplitude);
        
        // 4. ZEITPUNKT FINDEN
        var idx63 = -1;
        for(var i=idxRise; i<bufferIndex; i++) {
            if (hrBuffer[i] >= targetHr) {
                idx63 = i;
                break;
            }
        }
        
        if (idx63 == -1) {
            // Sollte nicht passieren, wenn Endwert Average ist
            // Fallback: wir nehmen das Ende
            idx63 = bufferIndex - 1;
            qualityScore = 0; // Damit wird der Wert als "Müll" markiert und nicht gespeichert!
        }
        
        var t63 = timeBuffer[idx63];
        
        // 5. TAU BERECHNEN
        var tau = t63 - tStart;
        
        if (tau < 5.0) { tau = 0.0; } // Rauschen
        
        lastTau = tau;
        hasNewTau = true;
        
        // Qualitätsscore berechnen
        calculateQualityScore(tau, amplitude);

        feedbackString = "TAU: " + lastTau.format("%.1f") + "s";
        feedbackColor = 0x00AAFF; // Garmin Blau
    }
    
    private function calculateQualityScore(tau, amp) {
        qualityScore = 100;
        // Abzüge für untypische Werte
        if (amp < 5.0) { qualityScore -= 30; }
        if (tau < 15 || tau > 90) { qualityScore -= 20; }
        if (qualityScore < 0) { qualityScore = 0; }
    }
    
    private function abs(val) {
        return (val < 0) ? -val : val;
    }
}