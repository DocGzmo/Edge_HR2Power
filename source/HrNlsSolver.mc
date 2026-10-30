import Toybox.Math;
import Toybox.System;
import Toybox.Lang;

class HrNlsSolver {

    // --- STATES ---
    enum {
        STATE_IDLE,
        STATE_ARMED,
        STATE_MEASURING,
        STATE_CALCULATING,
        STATE_FINISHED
    }

    // --- CONFIG ---
    const WINDOW_SIZE = 120; 
    const CHUNK_SIZE = 120;  
    const MIN_WATTS_JUMP = 50.0;

    // --- OUTPUTS ---
    public var currentState = STATE_IDLE;
    public var feedbackString = "";
    public var feedbackColor = 0xFFFFFF;
    
    public var resultTau = 0.0f;
    public var resultAmp = 0.0f;
    public var resultTD = 0.0f; 
    public var hasNewResult = false;
    public var progress = 0.0f;

    // --- DATEN ---
    private var hrBuffer as Array<Float?>;
    private var timeBuffer as Array<Float?>;
    private var dataCount = 0;
    private var startTime = 0;
    private var baselineWatts = 0.0f;

    // --- SOLVER VARIABLEN (4 Parameter) ---
    // [0]=Base, [1]=Amp, [2]=Tau, [3]=TD
    private var mParams as Array<Double> = [0.0d, 0.0d, 0.0d, 0.0d]; 
    private var mParamsNew as Array<Double> = [0.0d, 0.0d, 0.0d, 0.0d];
    
    // 4x4 Matrix für H und 4x1 Vektor für G
    private var mH as Array<Array<Double>> = [
        [0.0d, 0.0d, 0.0d, 0.0d], 
        [0.0d, 0.0d, 0.0d, 0.0d], 
        [0.0d, 0.0d, 0.0d, 0.0d],
        [0.0d, 0.0d, 0.0d, 0.0d]
    ];
    private var mG as Array<Double> = [0.0d, 0.0d, 0.0d, 0.0d];
    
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

    function armSystem(currentPower, currentTimerTime) {
        reset();
        currentState = STATE_ARMED;
        if (currentPower != null) { baselineWatts = currentPower.toFloat(); }
        else { baselineWatts = 0.0f; }
        feedbackString = "READY (>+" + MIN_WATTS_JUMP.format("%d") + "W)";
        feedbackColor = 0xFFFFFF;
    }

    function compute(currentHr, currentPower, currentTimerTime) {
        if (currentState == STATE_ARMED) {
            if (currentPower == null) { return; }
            var pwr = currentPower.toFloat();
            if (pwr > (baselineWatts + MIN_WATTS_JUMP)) {
                startMeasuring(currentTimerTime);
            } else {
                baselineWatts = (baselineWatts * 0.9) + (pwr * 0.1);
            }
            return;
        }

        if (currentState == STATE_MEASURING) {
            // Abbruchbedingung: Power unter Step-Niveau → Messung ungültig
            if (currentPower != null && currentPower.toFloat() < (baselineWatts + MIN_WATTS_JUMP)) {
                reset();
                return;
            }
            if (currentHr == null) { return; }
            var tRel = (currentTimerTime - startTime) / 1000.0;
            if (dataCount < WINDOW_SIZE) {
                hrBuffer[dataCount] = currentHr.toFloat();
                timeBuffer[dataCount] = tRel.toFloat();
                dataCount++;
                progress = dataCount.toFloat() / WINDOW_SIZE.toFloat();
                feedbackString = "MEASURING " + (120 - dataCount) + "s";
                feedbackColor = 0xFFA500;
            } else {
                startSolver();
            }
            return;
        }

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
        feedbackColor = 0x00FF00;
    }

    private function startSolver() {
        currentState = STATE_CALCULATING;
        feedbackString = "CALCULATING...";
        feedbackColor = 0x00AAFF;
        progress = 0.0f;

        // Initiale Schätzung
        var base = hrBuffer[0].toDouble();
        var endVal = hrBuffer[WINDOW_SIZE-1].toDouble();
        var amp = endVal - base;
        if (amp < 1.0d) { amp = 1.0d; }

        // Startwerte [Base, Amp, Tau, TD]
        // TD Startwert raten wir auf 5.0 Sekunden
        mParams = [base, amp, 15.0d, 15.0d]; 
        
        mLambda = 0.1d;
        mIteration = 0;
        mChi2 = 1.0e9d;
        mSolverSubState = 1;
        mProcessIdx = 0;
        resetMatrices();
    }

    private function runSolverStep() {
        switch (mSolverSubState) {
            // --- STEP 1: Jacobian für 4 Parameter ---
            case 1: 
                var limit = mProcessIdx + CHUNK_SIZE;
                if (limit > WINDOW_SIZE) { limit = WINDOW_SIZE; }
                
                var c0 = mParams[0]; // Base
                var c1 = mParams[1]; // Amp
                var c2 = mParams[2]; // Tau
                var c3 = mParams[3]; // TD

                // Vorberechnung Inverse Tau für Speed
                var invTau = 1.0d / c2; 
                var invTau2 = invTau * invTau;

                for (var i = mProcessIdx; i < limit; i++) {
                    var tVal = timeBuffer[i].toDouble();
                    var yMeas = hrBuffer[i].toDouble();
                    
                    var dt = tVal - c3; // t - TD
                    var yModel = 0.0d;
                    var j1 = 0.0d; // d/Amp
                    var j2 = 0.0d; // d/Tau
                    var j3 = 0.0d; // d/TD
                    
                    // Fallunterscheidung: TD Logik
                    if (dt <= 0) {
                        // Noch im Delay -> HR = Baseline
                        yModel = c0;
                        // Ableitungen für Amp, Tau, TD sind hier 0
                        // J0 (Base) bleibt 1
                    } else {
                        var expVal = Math.pow(Math.E,-dt * invTau);
                        yModel = c0 + c1 * (1.0d - expVal);
                        
                        j1 = 1.0d - expVal;                 // d/Amp
                        j2 = -c1 * (dt * invTau2) * expVal; // d/Tau
                        j3 = -c1 * invTau * expVal;         // d/TD
                    }

                    var r = yMeas - yModel;
                    
                    // Gradient Update (J^T * r)
                    mG[0] += r;       // r * 1.0
                    mG[1] += r * j1;
                    mG[2] += r * j2;
                    mG[3] += r * j3;
                    
                    // Hesse Update (J^T * J) - Nur oberes Dreieck nötig, aber wir füllen alles
                    // da Gauß-Jordan einfacher ist mit voller Matrix
                    // Zeile 0
                    mH[0][0] += 1.0d;
                    mH[0][1] += j1;
                    mH[0][2] += j2;
                    mH[0][3] += j3;
                    // Zeile 1
                    mH[1][1] += j1*j1;
                    mH[1][2] += j1*j2;
                    mH[1][3] += j1*j3;
                    // Zeile 2
                    mH[2][2] += j2*j2;
                    mH[2][3] += j2*j3;
                    // Zeile 3
                    mH[3][3] += j3*j3;
                }
                
                mProcessIdx = limit;
                progress = (mProcessIdx.toFloat() / WINDOW_SIZE.toFloat()) * 0.5;

                if (mProcessIdx >= WINDOW_SIZE) {
                    // Symmetrie vervollständigen
                    for(var r=0; r<4; r++) {
                        for(var c=r+1; c<4; c++) {
                            mH[c][r] = mH[r][c];
                        }
                    }
                    mSolverSubState = 2;
                }
                break;

            // --- STEP 2: LGS Lösen (4x4) ---
            case 2:
                // Dämpfung addieren
                for(var k=0; k<4; k++) {
                    mH[k][k] += mLambda;
                }
                
                // 4x4 Löser aufrufen
                var delta = solveGaussian(mH, mG, 4);
                
                if (delta == null) {
                    mLambda *= 10.0d;
                    if (mLambda > 1.0e9d) { finish(false); }
                    return; 
                }
                
                // Update
                for(var k=0; k<4; k++) {
                    mParamsNew[k] = mParams[k] + delta[k];
                }
                
                // Constraints
                if (mParamsNew[2] < 1.0d) { mParamsNew[2] = 1.0d; }     // Tau min
                if (mParamsNew[2] > 120.0d) { mParamsNew[2] = 120.0d; } // Tau max
                if (mParamsNew[3] < 0.0d) { mParamsNew[3] = 0.0d; }     // TD nicht negativ
                if (mParamsNew[3] > 60.0d) { mParamsNew[3] = 60.0d; }   // TD max 60s

                mProcessIdx = 0;
                mChi2Temp = 0.0d;
                mSolverSubState = 3;
                break;

            // --- STEP 3: Check (mit 4 Parametern) ---
            case 3:
                var limit2 = mProcessIdx + CHUNK_SIZE;
                if (limit2 > WINDOW_SIZE) { limit2 = WINDOW_SIZE; }
                
                var nc0 = mParamsNew[0];
                var nc1 = mParamsNew[1];
                var nc2 = mParamsNew[2];
                var nc3 = mParamsNew[3];
                var nInvTau = 1.0d / nc2;
                
                for (var i = mProcessIdx; i < limit2; i++) {
                    var tVal = timeBuffer[i].toDouble();
                    var yMeas = hrBuffer[i].toDouble();
                    var dt = tVal - nc3;
                    var yMod = 0.0d;
                    
                    if (dt <= 0) { yMod = nc0; }
                    else { yMod = nc0 + nc1 * (1.0d - Math.pow(Math.E,-dt * nInvTau)); }
                    
                    mChi2Temp += (yMeas - yMod) * (yMeas - yMod);
                }
                
                mProcessIdx = limit2;
                progress = 0.5 + ((mProcessIdx.toFloat() / WINDOW_SIZE.toFloat()) * 0.5);

                if (mProcessIdx >= WINDOW_SIZE) {
                    if (mChi2Temp < mChi2) {
                        // Erfolg
                        mParams = mParamsNew;
                        var diff = mChi2 - mChi2Temp;
                        mChi2 = mChi2Temp;
                        mLambda /= 10.0d;
                        if (mLambda < 1.0e-7d) { mLambda = 1.0e-7d; }
                        
                        mIteration++;
                        if (diff < 0.005d || mIteration > 15) {
                            finish(true);
                        } else {
                            mProcessIdx = 0;
                            resetMatrices();
                            mSolverSubState = 1; 
                        }
                    } else {
                        // Fail
                        mLambda *= 10.0d;
                        if (mLambda > 1.0e5d) {
                            finish(true);
                        } else {
                            // Rückgängig machen der Dämpfung auf Diagonale für nächsten Versuch
                            // (Einfacher: wir gehen zurück zu State 2, aber wir müssen 
                            //  H wiederherstellen. Da wir H in State 2 verändert haben (+= Lambda),
                            //  müssen wir eigentlich H neu bauen oder Lambda abziehen.
                            //  Sauberer: Zurück zu State 1 (Recalculate Jacobian).
                            //  Bei genug Power ist das sicherer.)
                            mProcessIdx = 0;
                            resetMatrices();
                            mSolverSubState = 1; 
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
            resultTD = mParams[3].toFloat(); // TD merken
            hasNewResult = true;
            feedbackString = "T:" + resultTau.format("%.1f") + " TD:" + resultTD.format("%.1f");
            feedbackColor = 0x00FF00;
        } else {
            feedbackString = "FAILED";
            feedbackColor = 0xFF0000;
        }
        currentState = STATE_FINISHED;
    }

    private function resetMatrices() {
        // 4x4 Reset
        for(var i=0; i<4; i++) {
            mG[i] = 0.0d;
            for(var j=0; j<4; j++) {
                mH[i][j] = 0.0d;
            }
        }
    }

    // --- GAUSS- LÖSER (Generisch für N=4) ---
    // A wird zerstört, gibt x zurück.
    private function solveGaussian(A, b, n) {
        // Kopie erstellen, da wir A verändern (Pivoting)
        var mat = new [n] as Array<Array<Double>>;
        for(var i=0; i<n; i++) {
            mat[i] = new [n+1] as Array<Double>; // Augmented Matrix [A|b]
            for(var j=0; j<n; j++) { mat[i][j] = A[i][j]; }
            mat[i][n] = b[i];
        }

        for (var i = 0; i < n; i++) {
            // Pivot Suche
            var maxEl = abs(mat[i][i]);
            var maxRow = i;
            for (var k = i + 1; k < n; k++) {
                if (abs(mat[k][i]) > maxEl) {
                    maxEl = abs(mat[k][i]);
                    maxRow = k;
                }
            }

            // Zeilentausch
            for (var k = i; k < n + 1; k++) {
                var tmp = mat[maxRow][k];
                mat[maxRow][k] = mat[i][k];
                mat[i][k] = tmp;
            }

            // Null check (Singulär)
            if (abs(mat[i][i]) < 1.0e-9d) { return null; }

            // Eliminierung
            for (var k = i + 1; k < n; k++) {
                var c = -mat[k][i] / mat[i][i];
                for (var j = i; j < n + 1; j++) {
                    if (i == j) { mat[k][j] = 0.0d; }
                    else { mat[k][j] += c * mat[i][j]; }
                }
            }
        }

        // Rückwärtseinsetzen
        var x = new [n] as Array<Double>;
        for (var i = n - 1; i >= 0; i--) {
            x[i] = mat[i][n] / mat[i][i];
            for (var k = i - 1; k >= 0; k--) {
                mat[k][n] -= mat[k][i] * x[i];
            }
        }
        return x;
    }
    
    private function abs(v) { return (v < 0) ? -v : v; }
}