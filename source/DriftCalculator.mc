import Toybox.Lang;
import Toybox.Math;
import Toybox.System;


import Toybox.Lang;
import Toybox.Math;
import Toybox.System;

class DriftCalculator {
    // --- KONFIGURATION ---
    private const CALIB_WARMUP_SEC = 1200;
    private const CALIB_DURATION_SEC = 1200;
    private const MIN_CALIB_SAMPLES = 300;
    
    // Decoupling Config
    private const WARMUP_MINUTES = 15; // Die ersten 15 Min ignorieren für Decoupling
    private const DECOUPLING_BUCKET_MINUTES = 3; // 3-Minuten Blöcke speichern

    // --- STATUS VARIABLEN ---
    public var isCalibrated as Boolean = false;
    public var isAnaerobic as Boolean = false;
    
    // 1. REALTIME DRIFT (Für das Display)
    public var currentDriftPercent as Float = 0.0f; 
    
    // 2. CARDIAC DECOUPLING (Für FIT Datei)
    public var currentDecoupling as Float = 0.0f; 

    public var activeModel as String = "WAIT";
    public var validSamples as Number = 0;

    // Mathe Variablen (Realtime)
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

    // Buffer für Realtime Glättung (30s)
    private var driftBuffer as Array<Float> = []; 
    private const DRIFT_SMOOTHING_WINDOW = 30;

    // --- BUCKETING SYSTEM (Speichersparend) ---
    // 60-Sekunden Sammler (Wird für beides genutzt)
    var bucketSumPower = 0;
    var bucketSumHr = 0;
    var bucketSamples = 0;
    const BUCKET_SIZE_SEC = 60; 

    // 3-Minuten Sammler (Für Decoupling)
    private var threeMinPwrSum = 0;
    private var threeMinHrSum = 0;
    private var threeMinSamples = 0; // Zählt die 60s Blöcke (max 3)
    
    // Historie der 5-Minuten EF Werte (Efficiency Factor)
    // Bei 5h Fahrt: 60 Einträge -> Sehr wenig Speicherverbrauch
    private var efHistory as Array<Float> = [];

    function initialize(restingHR as Number, ftp as Number) {
        userRestingHR = restingHR;
        userFTP = ftp;
    }

    
    public function updateProfile(restingHR as Number, ftp as Number) {
        userRestingHR = restingHR;
        userFTP = ftp;
    }

    // Hauptfunktion: Wird jede Sekunde aufgerufen
    function process(elapsedTime as Number, power as Number, hr as Number) as Void {
        // Anaerob Check: Wenn zu hart, ignorieren wir es für die Statistik
        if (power > (userFTP * 0.95)) {
            isAnaerobic = true;
            return; 
        }
        isAnaerobic = false;

        var isValidForAlg = (power > 0 && hr > userRestingHR);

        // A) Realtime Kalibrierung (wie bisher)
        if (!isCalibrated && isValidForAlg) {
            handleCalibration(elapsedTime, power, hr);
        } 
        // B) Laufende Berechnung
        else if (isValidForAlg) {
            // Wir füllen den 60s Eimer
            bucketSumPower += power;
            bucketSumHr += hr;
            bucketSamples++;
            
            // IST DER 60s EIMER VOLL?
            if (bucketSamples >= BUCKET_SIZE_SEC) {
                var avgPwr60s = bucketSumPower / bucketSamples;
                var avgHr60s = bucketSumHr / bucketSamples;
            
                // 1. Realtime Drift berechnen (fürs Display)
                if (isCalibrated) {
                    calculateRealtimeDrift(avgPwr60s, avgHr60s);
                }

                // 2. Decoupling Aggregation füttern (Hintergrund)
                processDecouplingBucket(avgPwr60s, avgHr60s, elapsedTime);

                // Reset 60s Eimer
                bucketSumPower = 0;
                bucketSumHr = 0;
                bucketSamples = 0;
            }
        }
    }

    // --- NEU: DECOUPLING LOGIK (TODO 2) ---
    
    // Nimmt 60s Durchschnittswerte und bündelt sie zu 3-Min Blöcken
    private function processDecouplingBucket(pwr60s as Number, hr60s as Number, elapsedTime) as Void {

        // --- FEATURE 2: Zone 2 Filter ---
        // Decoupling ist nur valid für Steady State (Aerob).
        // Wir definieren Zone 2 grob als 55% bis 75% der FTP.
        
        // 1. Zuerst prüfen: Sind wir noch im zeitlichen Warmup?
        // Falls ja, ignorieren wir die Daten einfach, sammeln sie gar nicht erst.
        if (elapsedTime < (WARMUP_MINUTES * 60)) {
            return; 
        }

        // 2. Zone 2 Filter (Wie gehabt)
        var z2min = userFTP * 0.55;
        var z2max = userFTP * 0.75;
        if (pwr60s < z2min || pwr60s > z2max) {
            return;
        }

        threeMinPwrSum += pwr60s;
        threeMinHrSum += hr60s;
        threeMinSamples++;

        // Sind 3 Minuten voll? (d.h. 3x 60s Blöcke)
        if (threeMinSamples >= DECOUPLING_BUCKET_MINUTES) {
            var pwr3min = threeMinPwrSum / threeMinSamples;
            var hr3min = threeMinHrSum / threeMinSamples;
            
            // Efficiency Factor (EF) = Watts / HR
            // Wir nutzen (HR - RestHR) für genauere Physiologie, oder pur HR je nach Philosophie.
            // Joe Friel nutzt oft Raw HR. Wir nehmen Raw HR für Standard-Konformität.
            if (hr3min > 0) {
                var ef = pwr3min.toFloat() / hr3min.toFloat();
                efHistory.add(ef); // Speichern in Liste
                
                // Jedes mal wenn wir einen neuen Block haben, aktualisieren wir das Ergebnis
                calculateDecouplingResult();
            }

            // Reset 5min Eimer
            threeMinPwrSum = 0;
            threeMinHrSum = 0;
            threeMinSamples = 0;
        }
    }

    // Berechnet EF1 vs EF2
    private function calculateDecouplingResult() as Void {
        var size = efHistory.size();
        
        // Wir brauchen nur noch min. 2 Blöcke (da Warmup schon zeitlich gefiltert wurde)
        if (size < 2) { return; } 
        // Daten ohne Warmup
        var relevantData = efHistory;
        var relevantSize = relevantData.size();
        
        // Hälften bestimmen
        var halfSize = relevantSize / 2; // Integer division (abrunden ist ok)
        
        if (halfSize < 1) { return; }

        var sumEF1 = 0.0;
        var sumEF2 = 0.0;

        // Erste Hälfte summieren
        for (var i = 0; i < halfSize; i++) {
            sumEF1 += relevantData[i];
        }
        
        // Zweite Hälfte summieren (Wir nehmen die letzten halfSize Elemente)
        // Das stellt sicher, dass wir bei ungerader Zahl den mittleren Block ignorieren oder sauber trennen.
        var startSecondHalf = relevantSize - halfSize;
        for (var i = startSecondHalf; i < relevantSize; i++) {
            sumEF2 += relevantData[i];
        }

        var avgEF1 = sumEF1 / halfSize;
        var avgEF2 = sumEF2 / halfSize;

        // Formel: (EF1 - EF2) / EF1
        // Positiver Wert = Entkopplung (Puls steigt bei gleichen Watt -> EF sinkt)
        // Hinweis: Friel Formel ist (EF1 - EF2) / EF1.
        // Wenn EF1 = 2.0 (200w/100hr) und EF2 = 1.8 (180w/100hr), dann (2.0 - 1.8)/2.0 = 10% Decoupling.
        
        if (avgEF1 > 0) {
            currentDecoupling = ((avgEF1 - avgEF2) / avgEF1) * 100.0;
            
            // Debug Ausgabe
            //System.println("Decoupling Update: EF1=" + avgEF1 + " EF2=" + avgEF2 + " -> " + currentDecoupling + "%");
        }
    }

    // --- ALTE LOGIK: KALIBRIERUNG & REALTIME (Minimal angepasst) ---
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

        // R Value von 0.5 -> Checken ob das ok ist!
        if (r_sq > 0.5 && denominator > 5000) {
            activeModel = "REG";
            slope_m = (numerator / denominator).toFloat();
            intercept_c = ((sumHr - (slope_m * sumPower)) / n).toFloat();
        } else {
            activeModel = "FBK";
            baselineNetRatio = (sumNetRatio / n).toFloat();
        }
        isCalibrated = true;
        //System.println("Calib Done: " + activeModel);
    }

    private function calculateRealtimeDrift(avgPwr as Number, avgHr as Number) as Void {
        // Dies ist die "Anzeige"-Berechnung (Realtime Drift)
        // Nutzt die Kalibrierung, um zu schauen "Wo müsste der Puls JETZT sein?"
        
        var expectedHr = 0.0f;
        if (activeModel.equals("REG")) {
            expectedHr = (slope_m * avgPwr) + intercept_c;
        } else if (baselineNetRatio > 0) {
            expectedHr = (avgPwr.toFloat() / baselineNetRatio) + userRestingHR;
        }

        if (expectedHr > 10) {
            var rawDriftVals = avgHr - expectedHr;
            var rawDriftPct = (rawDriftVals / expectedHr) * 100.0;

            driftBuffer.add(rawDriftPct);
            if (driftBuffer.size() > DRIFT_SMOOTHING_WINDOW) {
                driftBuffer = driftBuffer.slice(1, null);
            }

            var sum = 0.0;
            for (var i = 0; i < driftBuffer.size(); i++) {
                sum += driftBuffer[i];
            }
            currentDriftPercent = sum / driftBuffer.size();
        }
    }
}