import Toybox.Math;
import Toybox.System;
import Toybox.Lang;

class HrKineticsAnalyzer {

    // Konfiguration
    private const MIN_STEP_WATTS = 20;    // Watt-Sprung nötig
    private const STABLE_VAR = 30;        // Erlaubte Schwankung
    private const MEASURE_DURATION = 40;  // Sekunden Messdauer

    // Zustand
    public var hasNewResult = false;      // Flag für die View
    public var lastSlope = 0.0f;          // Das Ergebnis

    private var isMeasuring = false;
    private var startTimestamp = 0;
    private var basePower = 0;
    private var targetPower = 0;

    // Daten-Puffer für Regression
    private var timeBuffer as Array<Number> = [];
    private var hrBuffer as Array<Number> = [];

    function initialize() {
        // Puffer initialisieren
    }

    function compute(currentPower, currentHr, currentTime) {
        // 1. Reset Flag
        // hasNewResult bleibt nur für einen Zyklus true, damit wir nicht doppelt speichern
        
        // 2. State Machine
        if (!isMeasuring) {
            // Wir suchen nach einem Sprung
            // Einfache Heuristik: Ist Power plötzlich viel höher als der gleitende Durchschnitt?
            // (Hier vereinfacht: Wir nehmen an, der User drückt eine Lap-Taste oder fährt los)
            // Besser: Du übergibst hier auch einen "avgPower" der letzten 30s.
            
            // Für diesen Code-Schnipsel nutzen wir eine simple "Step Detection":
            // Wenn wir das hier "Greenfield" machen, würde ich eine Methode `detectStep` bauen.
            // Um es simpel zu halten: Wir starten, wenn Power > 20% über dem letzten Wert liegt
            // UND wir vorher stabil waren. 
            // *Implementation Hinweis:* Das ist komplex. 
            // SIMPLER TRIGGER FÜR JETZT: Wenn Power > 150W (oder User FTP) und vorher 0 (Ampelstart).
            
            if (currentPower > 100 && currentHr < 100) { // Beispiel Trigger
                 startMeasurement(currentPower, currentHr, currentTime);
            }

        } else {
            // Wir messen gerade...
            var dt = currentTime - startTimestamp;

            // Abbruchbedingung: Power fällt stark ab
            if (currentPower < (targetPower - STABLE_VAR)) {
                cancelMeasurement();
                return;
            }

            // Datenerfassung (Erst ab Sekunde 10, um die Latenz zu überspringen)
            if (dt >= 10 && dt <= MEASURE_DURATION) {
                timeBuffer.add(dt);
                hrBuffer.add(currentHr);
            }

            // Abschluss
            if (dt > MEASURE_DURATION) {
                finalizeMeasurement();
            }
        }
    }

    private function startMeasurement(pwr, hr, time) {
        isMeasuring = true;
        startTimestamp = time;
        targetPower = pwr;
        timeBuffer = [];
        hrBuffer = [];
        hasNewResult = false;
        // System.println("Kinetik Messung gestartet...");
    }

    private function cancelMeasurement() {
        isMeasuring = false;
        timeBuffer = [];
        hrBuffer = [];
    }

    private function finalizeMeasurement() {
        if (timeBuffer.size() < 10) { 
            cancelMeasurement(); 
            return; 
        }

        // Lineare Regression (Least Squares)
        // Slope = (N * Σ(xy) - Σx * Σy) / (N * Σ(x^2) - (Σx)^2)
        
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
            self.hasNewResult = true;
            // System.println("Messung fertig. Slope: " + slope);
        }

        isMeasuring = false;
    }
}