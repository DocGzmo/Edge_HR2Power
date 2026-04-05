import Toybox.Lang;
import Toybox.Math;
import Toybox.System;

class DriftCalculator {
    // =====================================================================
    //  KONFIGURATION
    // =====================================================================

    // --- EWMA Drift Modell (optimiert aus Python-Analyse) ---
    private const NUM_EWMA = 3;
    // Spans: [90, 400, 600] Sekunden
    // Alphas: 2 / (span + 1), vorberechnet
    private const EWMA_ALPHA_FAST = 0.125f;    // 2/(15+1)  = schnelle Reaktion
    private const EWMA_ALPHA_MID  = 0.032787f;    // 2/(60+1)  = mittlere Trägheit
    private const EWMA_ALPHA_SLOW = 0.003328f;    // 2/(600+1) = langsame Grundlast


    // Kalibrierung: Minute 10 bis Minute 30
    private const CALIB_START_SEC = 600;
    private const CALIB_END_SEC = 1800;
    private const MIN_CALIB_SAMPLES = 200;

    // Drift-Anzeige Glättung
    private const DRIFT_SMOOTH_WINDOW = 10;

    // Power-Filter: Ignoriere Freilauf/Stillstand
    private const PO_MIN_THRESHOLD = 30;

    // Decoupling Config (korrigiert: EF-first Bucketing)
    private const WARMUP_MINUTES = 15;
    private const Z2_MIN_PCT = 0.55f;       // Zone 2 untere Grenze (% FTP)
    private const Z2_MAX_PCT = 0.75f;       // Zone 2 obere Grenze (% FTP)
    private const BUCKET_SIZE_SEC_DC = 15;  // 30s EF-Sammler (nach Zone-2-Filter)
    private const DECOUPLING_BUCKET_COUNT = 3; // Anzahl Buckets pro EF-Block

    // =====================================================================
    //  DRIFT-ANZEIGE GLÄTTUNG (10-Minuten Rollierender Puffer)
    // =====================================================================

    private var driftBuffer as Array<Float> = [];
    private var minuteDriftSumPct as Float = 0.0f;
    private var minuteDriftSamples as Number = 0;

    // =====================================================================
    //  ÖFFENTLICHE STATUS-VARIABLEN
    // =====================================================================

    public var isCalibrated as Boolean = false;
    public var isAnaerobic as Boolean = false;

    // 1. REALTIME DRIFT (Für Display) – jetzt basierend auf EWMA-3
    public var currentDriftPercent as Float = 0.0f;
    public var currentDriftBpm as Float = 0.0f;

    // 2. CARDIAC DECOUPLING (Für FIT Datei, unverändert)
    public var currentDecoupling as Float = 0.0f;

    // Status-Anzeige
    public var activeModel as String = "WAIT";
    public var calibProgress as Float = 0.0f;  // 0.0 - 1.0 Fortschritt

    // =====================================================================
    //  EWMA-ZUSTÄNDE (laufen ab Sekunde 0)
    // =====================================================================

    // Die drei EWMA-Werte – werden jede Sekunde aktualisiert
    private var ewmaFast as Float = 0.0f;   // EWMA_15s
    private var ewmaMid as Float = 0.0f;    // EWMA_60s
    private var ewmaSlow as Float = 0.0f;   // EWMA_600s
    private var ewmaInitialized as Boolean = false;

    // =====================================================================
    //  KALIBRIERUNGS-AKKUMULATOREN (Minute 10-30)
    // =====================================================================

    // Für 3-Feature lineare Regression via Normalengleichung:
    // y = w1*x1 + w2*x2 + w3*x3 + w0
    // Wir brauchen: X^T X (4x4 symmetrisch → 10 Werte) und X^T y (4 Werte)
    //
    // Features: x1=ewmaFast, x2=ewmaMid, x3=ewmaSlow, x0=1 (Intercept)
    //
    // X^T X Matrix (symmetrisch, obere Dreiecksmatrix gespeichert):
    //   [s11 s12 s13 s1b]     s11 = Σ(x1²)
    //   [    s22 s23 s2b]     s12 = Σ(x1*x2)  ... usw.
    //   [        s33 s3b]     s1b = Σ(x1)
    //   [            sbb]     sbb = n (Anzahl Samples)

    private var s11 as Double = 0.0d;
    private var s12 as Double = 0.0d;
    private var s13 as Double = 0.0d;
    private var s1b as Double = 0.0d;
    private var s22 as Double = 0.0d;
    private var s23 as Double = 0.0d;
    private var s2b as Double = 0.0d;
    private var s33 as Double = 0.0d;
    private var s3b as Double = 0.0d;
    private var sbb as Double = 0.0d;  // = n

    // X^T y Vektor:
    private var sy1 as Double = 0.0d;  // Σ(x1 * hr)
    private var sy2 as Double = 0.0d;  // Σ(x2 * hr)
    private var sy3 as Double = 0.0d;  // Σ(x3 * hr)
    private var syb as Double = 0.0d;  // Σ(hr)

    private var calibSamples as Number = 0;

    // =====================================================================
    //  REGRESSIONS-KOEFFIZIENTEN (nach Kalibrierung)
    // =====================================================================

    private var w1 as Float = 0.0f;   // Gewicht EWMA_fast
    private var w2 as Float = 0.0f;   // Gewicht EWMA_mid
    private var w3 as Float = 0.0f;   // Gewicht EWMA_slow
    private var w0 as Float = 0.0f;   // Intercept

    // =====================================================================
    //  DRIFT-ANZEIGE GLÄTTUNG
    // =====================================================================

    //private var driftBuffer as Array<Float> = [];

    // =====================================================================
    //  USER PROFIL
    // =====================================================================

    private var userRestingHR as Number = 60;
    private var userFTP as Number = 250;

    // =====================================================================
    //  DECOUPLING (korrigiert: EF-first Bucketing)
    //  - Zone-2-Filter und EF=W/HR pro Sekunde (vor Aggregation)
    //  - Dann Bucketing der EF-Werte (nicht von W und HR separat)
    //  - Vermeidet Jensen-Verzerrung: mean(W/HR) ≠ mean(W)/mean(HR)
    // =====================================================================

    // EF-Block Sammler: Akkumuliert Leistung und HR separat
    private var dcBlockPowerSum as Float = 0.0f;
    private var dcBlockHrSum as Float = 0.0f;
    private var dcBlockSampleCount as Number = 0;

    private var efHistory as Array<Float> = [];

    // =====================================================================
    //  INIT
    // =====================================================================

    function initialize(restingHR as Number, ftp as Number) {
        userRestingHR = restingHR;
        userFTP = ftp;
    }

    public function updateProfile(restingHR as Number, ftp as Number) {
        userRestingHR = restingHR;
        userFTP = ftp;
    }

    // =====================================================================
    //  HAUPTFUNKTION – wird jede Sekunde aufgerufen
    // =====================================================================


    function process(elapsedTime as Number, power as Number, hr as Number) as Void {
        
        // --- EWMA-Update: IMMER, jede Sekunde (auch vor Kalibrierung) ---
        updateEwma(power.toFloat());
        

        var isValidForAlg = (power > 0 && hr > userRestingHR);

        // --- Kalibrierungsphase (Min 10-30): Daten sammeln ---
        if (!isCalibrated && isValidForAlg) {
            handleCalibration(elapsedTime, power, hr);
        }

        // Anaerob-Check
        if (power > (userFTP * 0.9)) {
            isAnaerobic = true;
            return;
        }
        isAnaerobic = false;

        // --- Nach Kalibrierung: Realtime Drift berechnen ---
        if (isCalibrated && isValidForAlg) {
                calculateRealtimeDrift(hr);
            }

        // --- Decoupling: EF-Bucketing pro 45  ---
        if (isValidForAlg) {
            processDecouplingSecond(elapsedTime, power, hr);
        }
    }

    // =====================================================================
    //  EWMA UPDATE – läuft ab Sekunde 0
    // =====================================================================

    private function updateEwma(power as Float) as Void {
        if (!ewmaInitialized) {
            ewmaFast = power;
            ewmaMid = power;
            ewmaSlow = power;
            ewmaInitialized = true;
        } else {
            // EWMA: state = alpha * new_value + (1 - alpha) * state
            ewmaFast = EWMA_ALPHA_FAST * power + (1.0f - EWMA_ALPHA_FAST) * ewmaFast;
            ewmaMid  = EWMA_ALPHA_MID  * power + (1.0f - EWMA_ALPHA_MID)  * ewmaMid;
            ewmaSlow = EWMA_ALPHA_SLOW * power + (1.0f - EWMA_ALPHA_SLOW) * ewmaSlow;
        }
    }

    // =====================================================================
    //  KALIBRIERUNG (Min 10-30): Sammelt Daten für Regression
    // =====================================================================

    private function handleCalibration(elapsedTime as Number, power as Number, hr as Number) as Void {
        // Fortschritt berechnen
        if (elapsedTime < CALIB_START_SEC) {
            calibProgress = elapsedTime.toFloat() / CALIB_START_SEC * 0.33f;
            activeModel = "WARM";
            return;
        }

        if (elapsedTime >= CALIB_END_SEC) {
            calibProgress = 1.0f;
            finalizeCalibration();
            return;
        }

        // Fortschritt: 33% bis 100%
        calibProgress = 0.33f + ((elapsedTime - CALIB_START_SEC).toFloat() /
                        (CALIB_END_SEC - CALIB_START_SEC).toFloat() * 0.67f);
        activeModel = "CAL";

        // Nur gültige Samples akkumulieren (Power > Threshold)
        if (power < PO_MIN_THRESHOLD) {
            return;
        }

        // EWMA-Werte als Features nutzen
        var x1 = ewmaFast.toDouble();
        var x2 = ewmaMid.toDouble();
        var x3 = ewmaSlow.toDouble();
        var y = hr.toDouble();

        // X^T X akkumulieren (obere Dreiecksmatrix)
        s11 += x1 * x1;
        s12 += x1 * x2;
        s13 += x1 * x3;
        s1b += x1;
        s22 += x2 * x2;
        s23 += x2 * x3;
        s2b += x2;
        s33 += x3 * x3;
        s3b += x3;
        sbb += 1.0d;

        // X^T y akkumulieren
        sy1 += x1 * y;
        sy2 += x2 * y;
        sy3 += x3 * y;
        syb += y;

        calibSamples++;
    }

    // =====================================================================
    //  KALIBRIERUNG ABSCHLIESSEN: 4x4 Gleichungssystem lösen
    // =====================================================================

    private function finalizeCalibration() as Void {
        if (calibSamples < MIN_CALIB_SAMPLES) {
            // Nicht genug Daten – Fallback auf einfaches Verhältnis
            activeModel = "FBK";
            if (sbb > 0) {
                // Fallback: HR ≈ mittlerer Koeffizient * mittlere Power
                var avgPo = (s1b / sbb).toFloat();
                var avgHr = (syb / sbb).toFloat();
                if (avgPo > 10) {
                    w1 = 0.0f;
                    w2 = 0.0f;
                    w3 = avgHr / avgPo;  // Einfaches Verhältnis über langsamsten EWMA
                    w0 = 0.0f;
                    isCalibrated = true;
                }
            }
            return;
        }

        // --- 4x4 Gleichungssystem lösen: (X^T X) w = X^T y ---
        // Gauss-Elimination mit Pivotisierung

        // Matrix aufbauen als augmentierte Matrix [A | b]
        // A = X^T X (4x4), b = X^T y (4x1)
        var a = new [4];
        a[0] = [s11, s12, s13, s1b, sy1] as Array<Double>;
        a[1] = [s12, s22, s23, s2b, sy2] as Array<Double>;
        a[2] = [s13, s23, s33, s3b, sy3] as Array<Double>;
        a[3] = [s1b, s2b, s3b, sbb, syb] as Array<Double>;

        // Gauss-Elimination mit teilweiser Pivotisierung
        var n = 4;
        for (var col = 0; col < n; col++) {
            // Pivot finden
            var maxVal = 0.0d;
            var maxRow = col;
            for (var row = col; row < n; row++) {
                var absVal = a[row][col];
                if (absVal < 0) { absVal = -absVal; }
                if (absVal > maxVal) {
                    maxVal = absVal;
                    maxRow = row;
                }
            }

            // Pivot zu klein → System ist singulär
            if (maxVal < 1e-10) {
                activeModel = "FBK";
                fallbackCalibration();
                return;
            }

            // Zeilen tauschen
            if (maxRow != col) {
                var temp = a[col];
                a[col] = a[maxRow];
                a[maxRow] = temp;
            }

            // Elimination
            var pivot = a[col][col];
            for (var row = col + 1; row < n; row++) {
                var factor = a[row][col] / pivot;
                for (var j = col; j < n + 1; j++) {
                    a[row][j] = a[row][j] - factor * a[col][j];
                }
            }
        }

        // Rücksubstitution
        var result = new [4] as Array<Double>;
        for (var row = n - 1; row >= 0; row--) {
            var sum = a[row][n];
            for (var j = row + 1; j < n; j++) {
                sum = sum - a[row][j] * result[j];
            }
            if (a[row][row] == 0) {
                activeModel = "FBK";
                fallbackCalibration();
                return;
            }
            result[row] = sum / a[row][row];
        }

        // Koeffizienten speichern
        w1 = result[0].toFloat();
        w2 = result[1].toFloat();
        w3 = result[2].toFloat();
        w0 = result[3].toFloat();

        // Plausibilitäts-Check: erwartete HR bei 150W sollte zwischen 60-200 sein
        var testHr = w1 * 150.0f + w2 * 150.0f + w3 * 150.0f + w0;
        if (testHr < 60 || testHr > 220) {
            activeModel = "FBK";
            fallbackCalibration();
            return;
        }

        activeModel = "EWMA";
        isCalibrated = true;
    }

    private function fallbackCalibration() as Void {
        // Einfacher Fallback: Durchschnittliches HR/PO-Verhältnis
        if (sbb > 0 && s1b > 0) {
            var avgHr = (syb / sbb).toFloat();
            var avgPo = ((s1b + s2b + s3b) / (3.0d * sbb)).toFloat();
            if (avgPo > 10) {
                w1 = 0.0f;
                w2 = 0.0f;
                w3 = avgHr / avgPo;
                w0 = 0.0f;
                isCalibrated = true;
            }
        }
    }

    // =====================================================================
    //  REALTIME DRIFT – nach Kalibrierung, jede Sekunde
    // =====================================================================

    private function calculateRealtimeDrift(hr as Number) as Void {
        // Erwartete HR aus dem EWMA-Modell
        var expectedHr = w1 * ewmaFast + w2 * ewmaMid + w3 * ewmaSlow + w0;

        // Clipping
        if (expectedHr < 60.0f) { expectedHr = 60.0f; }
        if (expectedHr > 220.0f) { expectedHr = 220.0f; }

        if (expectedHr > 10.0f) {
            // Drift in bpm
            var rawDriftBpm = hr.toFloat() - expectedHr;

            // Drift in Prozent
            var rawDriftPct = (rawDriftBpm / expectedHr) * 100.0f;
            
            // Aktuellen Roh-Wert für bpm direkt setzen (optional auch glättbar)
            currentDriftBpm = rawDriftBpm;

            // 1. Sekündliche Werte im Minuten-Bucket akkumulieren
            minuteDriftSumPct += rawDriftPct;
            minuteDriftSamples++;

            // 2. Sobald 60 Sekunden (1 Minute) gesammelt wurden:
            if (minuteDriftSamples >= 60) {
                // Durchschnittliche Abweichung der letzten Minute berechnen
                var avgMinuteDriftPct = minuteDriftSumPct / minuteDriftSamples.toFloat();

                // Dem rollierenden 10-Minuten-Puffer hinzufügen
                driftBuffer.add(avgMinuteDriftPct);

                // Puffer auf exakt 10 Einträge limitieren (DRIFT_SMOOTH_WINDOW = 10)
                if (driftBuffer.size() > DRIFT_SMOOTH_WINDOW) {
                    driftBuffer = driftBuffer.slice(1, null);
                }

                // 3. Arithmetisches Mittel des Puffers für den finalen Wert berechnen
                var sumPct = 0.0f;
                for (var i = 0; i < driftBuffer.size(); i++) {
                    sumPct += driftBuffer[i];
                }

                currentDriftPercent = sumPct / driftBuffer.size().toFloat();

                // Minuten-Bucket für die nächste Minute zurücksetzen
                minuteDriftSumPct = 0.0f;
                minuteDriftSamples = 0;
            }
        }
    }

    // =====================================================================
    //  DECOUPLING – Korrigiert: EF-first, dann Bucketing
    //  Wird jede Sekunde aufgerufen. Filter identisch zur klassischen Methode.
    // =====================================================================

    private function processDecouplingSecond(elapsedTime as Number, power as Number, hr as Number) as Void {
        // Warmup-Filter (pro Sekunde)
        if (elapsedTime < (WARMUP_MINUTES * 60)) {
            return;
        }

        // Zone-2-Filter (pro Sekunde)
        var z2min = userFTP * Z2_MIN_PCT;
        var z2max = userFTP * Z2_MAX_PCT;
        if (power < z2min || power > z2max) {
            return;
        }

        // RICHTIG: Leistung und HR separat aufsummieren!
        dcBlockPowerSum += power.toFloat();
        dcBlockHrSum += hr.toFloat();
        dcBlockSampleCount++;

        // Ziel-Größe des Blocks berechnen (z.B. 15s * 3 = 45 Samples)
        var targetSamples = BUCKET_SIZE_SEC_DC * DECOUPLING_BUCKET_COUNT;

        if (dcBlockSampleCount >= targetSamples) {
            // ERST HIER dividieren: Makro-Wirkungsgrad des gesamten 45s-Blocks
            var blockEf = dcBlockPowerSum / dcBlockHrSum;
            
            efHistory.add(blockEf);
            calculateDecouplingResult();

            // Reset für den nächsten Block
            dcBlockPowerSum = 0.0f;
            dcBlockHrSum = 0.0f;
            dcBlockSampleCount = 0;
        }
    }

    private function calculateDecouplingResult() as Void {
        var size = efHistory.size();
        if (size < 2) { return; }

        var relevantData = efHistory;
        var relevantSize = relevantData.size();
        var halfSize = relevantSize / 2;

        if (halfSize < 1) { return; }

        var sumEF1 = 0.0;
        var sumEF2 = 0.0;

        for (var i = 0; i < halfSize; i++) {
            sumEF1 += relevantData[i];
        }

        var startSecondHalf = relevantSize - halfSize;
        for (var i = startSecondHalf; i < relevantSize; i++) {
            sumEF2 += relevantData[i];
        }

        var avgEF1 = sumEF1 / halfSize;
        var avgEF2 = sumEF2 / halfSize;

        if (avgEF1 > 0) {
            currentDecoupling = ((avgEF1 - avgEF2) / avgEF1) * 100.0;
        }
    }
}
