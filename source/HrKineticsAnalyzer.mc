import Toybox.Math;
import Toybox.System;
import Toybox.Lang;

class HrKineticsAnalyzer {

    // --- KONFIGURATION (Tuning) ---
    private const MIN_STEP_WATTS = 50;     // Mindestens 50 Watt Sprung nötig (verhindert Trigger beim langsamen Rollen)
    private const STEP_INCREASE_PCT = 1.30;// +30% Leistungsanstieg nötig (Faktor 1.3)
    private const BASELINE_DURATION = 30;  // Wir schauen uns die letzten 30s an
    private const MEASURE_DURATION = 40;   // Dauer der Analyse-Phase
    private const MAX_BASELINE_VAR = 60;   // Erlaubte Schwankung VOR dem Sprung (max - min in Watt)

    // --- ZUSTAND ---
    public var hasNewResult = false;       // Flag für die View
    public var lastSlope = 0.0f;           // Das Ergebnis (bpm/s)

    private var isMeasuring = false;
    private var startTimestamp = 0;
    private var targetPower = 0;           // Die Ziel-Leistung des Intervalls

    // --- DATEN-PUFFER ---
    private var baselineBuffer as Array<Number> = []; // Die letzten 30s Leistung (Ring Buffer wäre besser, Array slice tut's auch)
    
    // Puffer für die eigentliche Berechnung (Regression)
    private var timeBuffer as Array<Number> = [];
    private var hrBuffer as Array<Number> = [];

    // Output Variablen
    public var lastTau = 0.0f;
    public var hasNewTau = false;

    // Interne Hilfsvariablen
    private var hrAtStart = 0; // Puls beim Start der Messung

    function initialize() {
        // Puffer initialisieren
    }

    // Diese Funktion wird jede Sekunde von compute() aufgerufen
    function compute(currentPower, currentHr, currentTime) {
        // 1. Reset Flag (nur für einen Zyklus gültig)
        hasNewResult = false; 
        
        // 2. Baseline Puffer pflegen (immer!)
        updateBaselineBuffer(currentPower);

        // 3. State Machine
        if (!isMeasuring) {
            // --- SUCH-MODUS ---
            // Wir prüfen jede Sekunde: Ist DAS der Start eines Intervalls?
            if (detectStep(currentPower)) {
                 startMeasurement(currentPower, currentHr, currentTime);
            }

        } else {
            // --- MESS-MODUS ---
            var dt = currentTime - startTimestamp;

            // Abbruchbedingung: Power bricht ein (Fahrer hört auf zu treten)
            // Wir erlauben 20% Abweichung nach unten vom Ziel
            if (currentPower < (targetPower * 0.8)) {
                cancelMeasurement();
                return;
            }

            // Datenerfassung (Erst ab Sekunde 10, um die erste "Schrecksekunde" des Herzens zu ignorieren)
            // Wir messen von Sekunde 10 bis 40 (Bellenger Standard)
            if (dt >= 10 && dt <= MEASURE_DURATION) {
                timeBuffer.add(dt);
                hrBuffer.add(currentHr);
            }

            // Abschluss nach 40 Sekunden
            if (dt >= MEASURE_DURATION) {
                finalizeMeasurement();
            }
        }
    }

    // --- GREENFIELD LOGIK: STEP DETECTION ---
    
    // Pflegt die Historie der letzten 30 Sekunden
    private function updateBaselineBuffer(pwr) {
        baselineBuffer.add(pwr);
        // Wenn wir mehr als 30 Sekunden haben, altes wegwerfen
        if (baselineBuffer.size() > BASELINE_DURATION) {
            baselineBuffer = baselineBuffer.slice(1, null); 
        }
    }

    // Die "Intelligenz": Ist das ein echter Sprung?
    private function detectStep(currentPower) as Boolean {
        // 1. Haben wir genug Daten? (Erst nach 30s Fahrt möglich)
        if (baselineBuffer.size() < BASELINE_DURATION) { return false; }

        // 2. Berechne Durchschnitt der letzten 30s (Baseline)
        var sum = 0;
        var min = 2000;
        var max = 0;


        // FIX: Loop läuft nicht bis zum Ende, sondern stoppt früher!
        // Wir ignorieren die letzten 2 Einträge im Puffer (die den Sprung enthalten könnten).
        // baselineBuffer.size() - 2
        
        var safeSize = baselineBuffer.size() - 2;
        if (safeSize < 1) { return false; } // Sicherheitshalber
        
        for (var i = 0; i < safeSize; i++) {
            var val = baselineBuffer[i];
            sum += val;
            if (val < min) { min = val; }
            if (val > max) { max = val; }
        }
        var avgBase = sum / safeSize;

        // 3. STABILITÄTS-CHECK (Greenfield Requirement)
        // War das Fahren vorher ruhig? Wenn Max und Min zu weit auseinander liegen (z.B. wildes Beschleunigen),
        // dann ist das keine saubere Baseline.
        if ((max - min) > MAX_BASELINE_VAR) { 
            return false; // Zu unruhig vorher
        }

        // 4. TRIGGER-CHECK
        // Kriterium A: Mindestens X Watt mehr als Durchschnitt (z.B. +50W)
        // Kriterium B: Mindestens Y Prozent mehr als Durchschnitt (z.B. +30%)
        
        var diff = currentPower - avgBase;
        
        if (diff > MIN_STEP_WATTS && currentPower > (avgBase * STEP_INCREASE_PCT)) {
            // System.println("Step Detected! Base: " + avgBase + " -> Jump: " + currentPower);
            return true;
        }

        return false;
    }

    // --- STANDARD LOGIK (Wie zuvor) ---

    private function startMeasurement(pwr, hr, time) {
        isMeasuring = true;
        startTimestamp = time;
        targetPower = pwr; // Das ist unser Zielwert für die Abbruch-Prüfung

        hrAtStart = hr; // WICHTIG: Start-Puls merken!
        
        // Puffer leeren für neue Messung
        timeBuffer = [];
        hrBuffer = [];
    }

    private function cancelMeasurement() {
        isMeasuring = false;
        timeBuffer = [];
        hrBuffer = [];
        // System.println("Messung abgebrochen (Power Drop)");
    }

    private function finalizeMeasurement() {
        // Sicherheitscheck: Haben wir genug Datenpunkte gesammelt?
        if (timeBuffer.size() < 10) { 
            cancelMeasurement(); 
            return; 
        }

        // --- LINEARE REGRESSION (Least Squares) ---
        // Wir berechnen die Steigung (Slope) der HF Kurve
        
        var n = timeBuffer.size();
        var sumX = 0.0;
        var sumY = 0.0;
        var sumXY = 0.0;
        var sumXX = 0.0;

        for (var i = 0; i < n; i++) {
            var x = timeBuffer[i].toFloat();
            var y = hrBuffer[i].toFloat();
            
            sumX += x;
            sumY += y;
            sumXY += (x * y);
            sumXX += (x * x);
        }

        var denominator = (n * sumXX) - (sumX * sumX);
        
        if (denominator != 0) {
            var slope = ((n * sumXY) - (sumX * sumY)) / denominator;
            
            self.lastSlope = slope;
            self.hasNewResult = true; // Signal an die View!
        }

        // --- 2. NEU: TAU BERECHNUNG ---
        
        // A) Finde den höchsten Puls im Buffer (HR_End)
        // Wir nehmen an, dass der Puls steigt (Intervall).
        var maxHrInBuffer = -1;
        for(var i=0; i<hrBuffer.size(); i++) {
            if (hrBuffer[i] > maxHrInBuffer) {
                maxHrInBuffer = hrBuffer[i];
            }
        }
        
        var totalDelta = maxHrInBuffer - hrAtStart;

        // Nur berechnen, wenn der Anstieg signifikant war (z.B. > 5 Schläge),
        // sonst ist das Rauschen zu groß für eine Tau-Berechnung.
        if (totalDelta > 5) {
            
            // B) Das 63% Ziel berechnen
            // Formel: Start + 0.63 * Delta
            var targetHr = hrAtStart + (0.63 * totalDelta);
            
            // C) Wann wurde dieses Ziel erreicht?
            // Wir suchen im Buffer nach dem ersten Punkt >= targetHr
            var tauSeconds = 0.0f;
            var found = false;
            
            for(var i=0; i<hrBuffer.size(); i++) {
                if (hrBuffer[i] >= targetHr) {
                    // timeBuffer speichert "dt" (Sekunden seit Start)
                    tauSeconds = timeBuffer[i].toFloat(); 
                    found = true;
                    break; 
                }
            }
            
            // Fallback: Falls wir es im Buffer knapp nicht erreicht haben, nehmen wir die max Zeit
            if (!found) {
                tauSeconds = timeBuffer[timeBuffer.size()-1].toFloat();
            }

            // Ergebnis speichern
            self.lastTau = tauSeconds;
            self.hasNewTau = true;
            
            // System.println("Tau Calculated: " + tauSeconds + "s (Delta: " + totalDelta + ")");
        }

        isMeasuring = false;
    }
}