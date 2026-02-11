import Toybox.Math;
import Toybox.System;
import Toybox.Lang;

class HrNlsSolver {

    // --- STATES ---
    enum {
        STATE_IDLE,         // Inaktiv
        STATE_ARMED,        // Scharfgeschaltet (Warten auf Watt-Sprung)
        STATE_MEASURING,    // Daten sammeln (120s)
        STATE_CALCULATING,  // LMA läuft
        STATE_FINISHED      // Ergebnis anzeigen
    }

    // --- CONFIG ---
    const WINDOW_SIZE = 120; // 120 Sekunden Messdauer
    const CHUNK_SIZE = 120;   // Performance Split
    const MIN_WATTS_JUMP = 50.0; // Trigger-Schwelle (Watt über Baseline)

    // --- OUTPUTS ---
    public var currentState = STATE_IDLE;
    public var feedbackString = "";
    public var feedbackColor = 0xFFFFFF;
    
    public var resultTau = 0.0f;
    public var resultAmp = 0.0f;
    public var hasNewResult = false;
    public var progress = 0.0f;

    // --- DATEN ---
    private var hrBuffer as Array<Float?>;
    private var timeBuffer as Array<Float?>;
    private var dataCount = 0;
    private var startTime = 0;
    private var baselineWatts = 0.0f; // Für die Trigger-Erkennung

    // --- SOLVER VARIABLEN ---
    private var mParams as Array<Double> = [0.0d, 0.0d, 0.0d];
    private var mParamsNew as Array<Double> = [0.0d, 0.0d, 0.0d];
    private var mH as Array<Array<Double>> = [[0.0d, 0.0d, 0.0d], [0.0d, 0.0d, 0.0d], [0.0d, 0.0d, 0.0d]];
    private var mG as Array<Double> = [0.0d, 0.0d, 0.0d];
    private var mLambda = 0.01d;
    private var mChi2 = 0.0d;
    private var mChi2Temp = 0.0d;
    private var mSolverSubState = 0;
    private var mProcessIdx = 0;
    private var mIteration = 0;

    function initialize() {
        hrBuffer = new [WINDOW_SIZE];
        timeBuffer = new [WINDOW_SIZE];
        reset();
    }

    function reset() {
        currentState = STATE_IDLE;
        dataCount = 0;
        feedbackString = "READY (Lap)";
        feedbackColor = 0xFFFFFF;
        hasNewResult = false;
        progress = 0.0f;
    }

    // API: Wird durch Lap-Taste aufgerufen -> System "scharfschalten"
    function armSystem(currentPower, currentTimerTime) {
        reset(); // Alles nullen
        currentState = STATE_ARMED;
        
        // Baseline initialisieren
        if (currentPower != null) {
            baselineWatts = currentPower.toFloat();
        } else {
            baselineWatts = 0.0f;
        }
        
        feedbackString = "READY (>+" + MIN_WATTS_JUMP.format("%d") + "W)";
        feedbackColor = 0xFFFFFF; // Weiß
    }

    // API: Hauptlogik (1Hz)
    function compute(currentHr, currentPower, currentTimerTime) {
        
        // 1. SCHARFGESCHALTET: Warten auf Power-Trigger
        if (currentState == STATE_ARMED) {
            if (currentPower == null) { return; }
            var pwr = currentPower.toFloat();

            // Ist der Sprung groß genug?
            if (pwr > (baselineWatts + MIN_WATTS_JUMP)) {
                // TRIGGER AUSGELÖST!
                startMeasuring(currentTimerTime);
            } else {
                // Baseline nachführen (Low Pass Filter), damit wir bei
                // langsamem Rollen nicht falsch triggern.
                // 90% alter Wert, 10% neuer Wert.
                baselineWatts = (baselineWatts * 0.9) + (pwr * 0.1);
            }
            return;
        }

        // 2. MESSEN (120s)
        if (currentState == STATE_MEASURING) {
            if (currentHr == null) { return; }
            
            // Relativer Zeitstempel ab Start des Intervalls
            var tRel = (currentTimerTime - startTime) / 1000.0;
            
            if (dataCount < WINDOW_SIZE) {
                hrBuffer[dataCount] = currentHr.toFloat();
                timeBuffer[dataCount] = tRel.toFloat();
                dataCount++;
                
                progress = dataCount.toFloat() / WINDOW_SIZE.toFloat();
                feedbackString = "MEASURING " + (120 - dataCount) + "s";
                feedbackColor = 0xFFA500; // Orange
            } else {
                startSolver(); // Buffer voll -> Rechnen
            }
            return;
        }

        // 3. BERECHNEN
        if (currentState == STATE_CALCULATING) {
            runSolverStep();
            return;
        }
    }

    // --- INTERNE LOGIK ---

    private function startMeasuring(timerTime) {
        currentState = STATE_MEASURING;
        startTime = timerTime;
        dataCount = 0;
        progress = 0.0f;
        feedbackString = "GO!";
        feedbackColor = 0x00FF00; // Kurz Grün beim Start
    }

    private function startSolver() {
        currentState = STATE_CALCULATING;
        feedbackString = "CALCULATING...";
        feedbackColor = 0x00AAFF; // Blau
        progress = 0.0f;

        // Initiale Schätzung
        var base = hrBuffer[0].toDouble();
        var endVal = hrBuffer[WINDOW_SIZE-1].toDouble();
        var amp = endVal - base;
        if (amp < 1.0d) { amp = 1.0d; }

        mParams = [base, amp, 30.0d]; 
        mLambda = 0.01d;
        mIteration = 0;
        mChi2 = 1.0e9d;
        mSolverSubState = 1;
        mProcessIdx = 0;
        resetMatrices();
    }


    private function runSolverStep() {
        switch (mSolverSubState) {
            // --- STEP 1: Jacobi Matrix & Gradient (Gesplittet) ---
            case 1: 
                var limit = mProcessIdx + CHUNK_SIZE;
                if (limit > WINDOW_SIZE) { limit = WINDOW_SIZE; }
                
                var p0 = mParams[0];
                var p1 = mParams[1];
                var p2 = mParams[2];
                var invP2 = 1.0d / p2;
                var termP2 = -p1 / (p2 * p2);

                for (var i = mProcessIdx; i < limit; i++) {
                    var tVal = timeBuffer[i].toDouble();
                    var yMeas = hrBuffer[i].toDouble();
                    
                    var expVal = Math.pow(Math.E, -tVal * invP2);
                    var yModel = p0 + p1 * (1.0d - expVal);
                    var r = yMeas - yModel;
                    
                    // Ableitungen
                    // J[0] = d/dBase = 1
                    var j1 = 1.0d - expVal;           // nach Amp
                    var j2 = termP2 * tVal * expVal;  // nach Tau
                    
                    // Gradient (J^T * r)
                    mG[0] += r;
                    mG[1] += r * j1;
                    mG[2] += r * j2;
                    
                    // Hesse (J^T * J) - Nur oberes Dreieck
                    mH[0][0] += 1.0d;
                    mH[0][1] += j1;
                    mH[0][2] += j2;
                    mH[1][1] += j1*j1;
                    mH[1][2] += j1*j2;
                    mH[2][2] += j2*j2;
                }
                
                mProcessIdx = limit;
                // Fortschrittsanzeige für den User (drehendes Symbol o.ä.)
                progress = (mProcessIdx.toFloat() / WINDOW_SIZE.toFloat()) * 0.5; // Erste 50% des Balkens

                if (mProcessIdx >= WINDOW_SIZE) {
                    // Symmetrie herstellen
                    mH[1][0]=mH[0][1]; mH[2][0]=mH[0][2]; mH[2][1]=mH[1][2];
                    mSolverSubState = 2; // Weiter zum Lösen
                }
                break;

            // --- STEP 2: LGS Lösen (3x3) ---
            case 2:
                var A = [
                    [mH[0][0] + mLambda, mH[0][1], mH[0][2]],
                    [mH[1][0], mH[1][1] + mLambda, mH[1][2]],
                    [mH[2][0], mH[2][1], mH[2][2] + mLambda]
                ];
                
                var delta = solve3x3(A, mG);
                
                if (delta == null) {
                    mLambda *= 10.0d; // Matrix singulär -> Lambda hoch
                    if (mLambda > 1.0e9d) { finish(false); } // Not-Aus
                    return; 
                }
                
                mParamsNew[0] = mParams[0] + delta[0];
                mParamsNew[1] = mParams[1] + delta[1];
                mParamsNew[2] = mParams[2] + delta[2];
                
                // Constraints
                if (mParamsNew[2] < 1.0d) { mParamsNew[2] = 1.0d; } // Tau min 1s
                if (mParamsNew[2] > 120.0d) { mParamsNew[2] = 120.0d; } // Tau max 120s

                // Setup Check Phase
                mProcessIdx = 0;
                mChi2Temp = 0.0d;
                mSolverSubState = 3;
                break;

            // --- STEP 3: Prüfen ob besser (Gesplittet) ---
            case 3:
                var limit2 = mProcessIdx + CHUNK_SIZE;
                if (limit2 > WINDOW_SIZE) { limit2 = WINDOW_SIZE; }
                
                var np0 = mParamsNew[0];
                var np1 = mParamsNew[1];
                var np2 = mParamsNew[2];
                var nInvP2 = 1.0d / np2;
                
                for (var i = mProcessIdx; i < limit2; i++) {
                    var tVal = timeBuffer[i].toDouble();
                    var yMeas = hrBuffer[i].toDouble();
                    var yMod = np0 + np1 * (1.0d - Math.pow(Math.E,-tVal * nInvP2));
                    mChi2Temp += (yMeas - yMod) * (yMeas - yMod);
                }
                
                mProcessIdx = limit2;
                progress = 0.5 + ((mProcessIdx.toFloat() / WINDOW_SIZE.toFloat()) * 0.5); // Zweite 50%

                if (mProcessIdx >= WINDOW_SIZE) {
                    // Entscheidung
                    if (mChi2Temp < mChi2) {
                        // Erfolg: Update Params
                        mParams = mParamsNew;
                        var diff = mChi2 - mChi2Temp;
                        mChi2 = mChi2Temp;
                        mLambda /= 10.0d;
                        if (mLambda < 1.0e-7d) { mLambda = 1.0e-7d; }
                        
                        mIteration++;
                        // Konvergenz oder Max Iterations erreicht?
                        if (diff < 0.001d || mIteration > 15) {
                            finish(true);
                        } else {
                            // Nächste Runde
                            mProcessIdx = 0;
                            resetMatrices();
                            mSolverSubState = 1; 
                        }
                    } else {
                        // Fehlschlag: Lambda hoch
                        mLambda *= 10.0d;
                        if (mLambda > 1.0e5d) {
                            finish(true); // Gut genug
                        } else {
                            mSolverSubState = 2; // Zurück zum Lösen mit neuem Lambda
                        }
                    }
                }
                break;
        }
    }

    private function finish(success) {
        if (success) {
            resultTau = mParams[2].toFloat();
            resultAmp = mParams[1].toFloat();
            hasNewResult = true;
            feedbackString = "TAU: " + resultTau.format("%.1f") + "s";
            feedbackColor = 0x00FF00; // Grün
        } else {
            feedbackString = "FAILED";
            feedbackColor = 0xFF0000;
        }
        currentState = STATE_FINISHED;
    }

    private function resetMatrices() {
        mH = [[0.0d, 0.0d, 0.0d], [0.0d, 0.0d, 0.0d], [0.0d, 0.0d, 0.0d]];
        mG = [0.0d, 0.0d, 0.0d];
    }

    private function solve3x3(A, b) {
        var det = A[0][0]*(A[1][1]*A[2][2] - A[1][2]*A[2][1]) -
                  A[0][1]*(A[1][0]*A[2][2] - A[1][2]*A[2][0]) +
                  A[0][2]*(A[1][0]*A[2][1] - A[1][1]*A[2][0]);

        if (abs(det) < 1.0e-9d) { return null; }
        var invDet = 1.0d / det;
        var res = [0.0d, 0.0d, 0.0d];
        
        res[0] = (b[0]*(A[1][1]*A[2][2] - A[1][2]*A[2][1]) + 
                  b[1]*(A[0][2]*A[2][1] - A[0][1]*A[2][2]) + 
                  b[2]*(A[0][1]*A[1][2] - A[0][2]*A[1][1])) * invDet;

        res[1] = (b[0]*(A[1][2]*A[2][0] - A[1][0]*A[2][2]) + 
                  b[1]*(A[0][0]*A[2][2] - A[0][2]*A[2][0]) + 
                  b[2]*(A[0][2]*A[1][0] - A[0][0]*A[1][2])) * invDet;

        res[2] = (b[0]*(A[1][0]*A[2][1] - A[1][1]*A[2][0]) + 
                  b[1]*(A[0][1]*A[2][0] - A[0][0]*A[2][1]) + 
                  b[2]*(A[0][0]*A[1][1] - A[0][1]*A[1][0])) * invDet;
        return res;
    }
    
    private function abs(v) { return (v < 0) ? -v : v; }
}