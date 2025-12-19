import Toybox.Lang;
import Toybox.Math;
import Toybox.System;

class DriftCalculator {
    // Konfiguration
    private const CALIB_WARMUP_SEC = 300;
    private const CALIB_DURATION_SEC = 1200;
    private const MIN_CALIB_SAMPLES = 300;

    // Status
    public var isCalibrated as Boolean = false;
    public var isAnaerobic as Boolean = false;
    public var currentDriftPercent as Float = 0.0f;
    public var activeModel as String = "WAIT";
    public var validSamples as Number = 0;

    // Mathe Variablen
    private var sumPower as Double = 0.0d;
    private var sumHr as Double = 0.0d;
    private var sumPowerHr as Double = 0.0d;
    private var sumPowerSq as Double = 0.0d;
    private var sumHrSq as Double = 0.0d;
    
    private var sumNetRatio as Double = 0.0d;
    private var baselineNetRatio as Float = 0.0f;
    
    private var slope_m as Float = 0.0f;
    private var intercept_c as Float = 0.0f;

    // User Profil
    private var userRestingHR as Number = 60;
    private var userFTP as Number = 250;

    // Ein Puffer für die letzten 30 Sekunden Drift-Werte
    private var driftBuffer as Array<Float> = [];
    private const DRIFT_SMOOTHING_WINDOW = 30;

    function initialize(restingHR as Number, ftp as Number) {
        userRestingHR = restingHR;
        userFTP = ftp;
    }

    // Hauptfunktion: Wird jede Sekunde aufgerufen
    function process(elapsedTime as Number, power as Number, hr as Number) as Void {
        // 1. Anaerob Check
        if (power > (userFTP * 1.05)) {
            isAnaerobic = true;
            return; // Keine Drift-Berechnung bei Anaerob
        }
        isAnaerobic = false;
        
        var isValidForAlg = (power > 0 && hr > userRestingHR);

        if (!isCalibrated && isValidForAlg) {
            handleCalibration(elapsedTime, power, hr);
        } 
        else if (isCalibrated && isValidForAlg) {
            calculateDrift(power, hr);
        }
    }

    private function handleCalibration(elapsedTime as Number, power as Number, hr as Number) as Void {
        if (elapsedTime > CALIB_WARMUP_SEC) {
            var p = power.toDouble();
            var h = hr.toDouble();

            // Regression Accumulation
            sumPower += p;
            sumHr += h;
            sumPowerHr += (p * h);
            sumPowerSq += (p * p);
            sumHrSq += (h * h);

            // Fallback Accumulation
            var netHr = (h - userRestingHR);
            if (netHr < 5) { netHr = 5; }
            sumNetRatio += (p / netHr);
            validSamples++;

            if (elapsedTime >= CALIB_DURATION_SEC) {
                finalizeCalibration();
            }
        }
    }

    private function finalizeCalibration() as Void {
        if (validSamples < MIN_CALIB_SAMPLES) {
            activeModel = "FBK";
            if (validSamples > 0) {
                baselineNetRatio = (sumNetRatio / validSamples).toFloat();
                isCalibrated = true;
            }
            return;
        }

        var n = validSamples.toDouble();
        var denominator = (n * sumPowerSq) - (sumPower * sumPower);
        var numerator = (n * sumPowerHr) - (sumPower * sumHr);
        
        // R^2 Check (vereinfacht)
        var y_denom = (n * sumHrSq) - (sumHr * sumHr);
        var r_sq = 0.0;
        if (denominator > 0 && y_denom > 0) {
             var r = numerator / Math.sqrt(denominator * y_denom);
             r_sq = r * r;
        }

        if (r_sq > 0.4 && denominator > 5000) {
            activeModel = "REG";
            slope_m = (numerator / denominator).toFloat();
            intercept_c = ((sumHr - (slope_m * sumPower)) / n).toFloat();
        } else {
            activeModel = "FBK";
            baselineNetRatio = (sumNetRatio / n).toFloat();
        }
        isCalibrated = true;
        System.println("Calib Done: " + activeModel);
    }

    private function calculateDrift(power as Number, hr as Number) as Void {
        var expectedHr = 0.0f;

        if (activeModel.equals("REG")) {
            expectedHr = (slope_m * power) + intercept_c;
        } else if (baselineNetRatio > 0) {
            expectedHr = (power.toFloat() / baselineNetRatio) + userRestingHR;
        }

if (expectedHr > 10) {
            var rawDriftVals = hr - expectedHr;
            var rawDriftPct = (rawDriftVals / expectedHr) * 100.0;

            // NEUE GLÄTTUNG: Rolling Average
            driftBuffer.add(rawDriftPct);
            
            // Puffergröße begrenzen (FIFO)
            if (driftBuffer.size() > DRIFT_SMOOTHING_WINDOW) {
                driftBuffer = driftBuffer.slice(1, null);
            }

            // Durchschnitt des Puffers berechnen
            var sum = 0.0;
            for (var i = 0; i < driftBuffer.size(); i++) {
                sum += driftBuffer[i];
            }
            
            // Das ist der Wert, der angezeigt wird (extrem stabil)
            currentDriftPercent = sum / driftBuffer.size(); 
        }
    }
}