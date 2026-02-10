import Toybox.Lang;
import Toybox.Application;
import Toybox.Application.Storage;
import Toybox.UserProfile;
import Toybox.Math;
import Toybox.System;

// Dieser Manager ist das "Gehirn" hinter der Kulisse
class ReactivityManager {

    // Speicher-Schlüssel (müssen eindeutig sein)
    private const KEY_BASELINE_SLOPE = "k_base_slope";
    private const KEY_SAMPLES_COUNT = "k_samp_count";
    private const KEY_LAST_UPDATE = "k_last_update_day";

    // Konfiguration für das "Lernen"
    private const LEARNING_PHASE_SAMPLES = 5; // Nach 5 Fahrten zeigen wir Daten
    private const HISTORY_WEIGHT = 0.85;      // 85% Historie, 15% neuer Wert (stabil)

    
    // --- Aerobic Base Score Keys & Config ---
    private const KEY_AEROBIC_BASE_SCORE = "k_abs_z2"; 
    
    // Zone 2 Definition (55% - 75% FTP)
    private const Z2_MIN_PCT = 0.55; 
    private const Z2_MAX_PCT = 0.75;
    private const MIN_DURATION_SAMPLES = 3600; // Erst ab 60 Min wird gewertet

    // Temporäre Sammler für die aktuelle Fahrt
    private var z2PowerSum as Float = 0.0;
    private var z2HrSum as Float = 0.0;
    private var z2SampleCount as Number = 0;
    private var totalSessionSamples as Number = 0;
    
    // Letzter berechneter Score (für Anzeige/FIT)
    public var currentAerobicBaseScore as Float = 0.0;



    // Flüchtige Werte für die aktuelle Session
    public var currentSessionSlopeNormalized as Float = 0.0;
    public var isDataValid as Boolean = false;

    private var pMaxHr as Number = 190;
    private var pRestHr as Number = 60;

    // --- KONFIGURATION RECOVERY ---
    private const WORK_THRESHOLD_PCT = 0.85;   // > 85% FTP = Belastung (Scharfschalten)
    private const RECOVERY_ZONE_PCT = 0.55;    // < 55% FTP = Start Erholung
    private const CANCEL_THRESHOLD_PCT = 0.65; // > 65% FTP = Abbruch der Messung

    // --- STATUS ---
    private var userFTP as Number = 250;       // Standard, wird überschrieben
    private var isSystemArmed = false;         // "Warten auf Erholung"
    private var isRecovering = false;          // "Messung läuft"
    private var recoveryStartTime = 0;
    private var hrAtStart = 0;

    public var lastRecoveryScore = 0;          // Das Ergebnis für die FIT-Datei

// KONSTRUKTOR ERWEITERT
    function initialize(maxHr as Number, restHr as Number, ftp as Number) {
        updateProfile(maxHr, restHr, ftp);
        // Lade den gespeicherten Wert beim Start
        var stored = Storage.getValue(KEY_AEROBIC_BASE_SCORE);
        if (stored != null) {
            currentAerobicBaseScore = stored;
        }
    }

    // Neue Update Funktion
    public function updateProfile(maxHr as Number, restHr as Number, ftp as Number) as Void {
        pMaxHr = maxHr;
        pRestHr = restHr;
        userFTP = ftp; 
    }

    // --- 1. DER PHYSIOLOGISCHE FINGERABDRUCK ---
    private function getHeartRateReserve() as Float {
            // Wir nutzen einfach die gespeicherten Werte
        return (pMaxHr - pRestHr).toFloat();
    }

    // --- 2. INTELLIGENTE BERECHNUNG ---
    // Wird aufgerufen, wenn dein Algorithmus einen Slope (bpm/s) berechnet hat
    public function processNewMeasurement(rawSlopeBpmPerSecond as Float) as Void {
        if (rawSlopeBpmPerSecond <= 0) { return; }

        var hrr = getHeartRateReserve();
        
        // Wir berechnen: Wieviel Prozent deiner Reserve nutzt du pro Sekunde?
        // Das macht den Wert vergleichbar, egal wer das Gerät nutzt.
        var normalizedSlope = (rawSlopeBpmPerSecond / hrr) * 100.0;
        
        self.currentSessionSlopeNormalized = normalizedSlope;
        self.isDataValid = true;

        // Speichern wir das? Ja, aber smart.
        updateBaseline(normalizedSlope);
    }

// --- 3. DAS GEDÄCHTNIS (STORAGE) ---
    private function updateBaseline(newValue as Float) as Void {
        var app = Application.getApp();
        
        var baseline = Storage.getValue(KEY_BASELINE_SLOPE);
        var count = Storage.getValue(KEY_SAMPLES_COUNT);

        // Initialisierung beim allerersten Start
        if (baseline == null || count == null) {
            baseline = newValue;
            count = 1;
        } else {
            // Update: Unterscheidung zwischen Lern-Phase und Betriebs-Phase
            
            if (count < LEARNING_PHASE_SAMPLES) {
                // PHASE 1: Das Training (Arithmetic Mean)
                // Solange wir lernen, gewichten wir alle Fahrten gleich.
                // Wir rechnen den "echten" Durchschnitt aus:
                // (Summe aller bisherigen + Neuer Wert) / (Anzahl bisher + 1)
                
                var currentSum = baseline * count;
                baseline = (currentSum + newValue) / (count + 1);
                
            } else {
                // PHASE 2: Der Betrieb (Weighted Moving Average)
                // Das Training ist abgeschlossen. Jetzt wollen wir Stabilität.
                // 85% Historie, 15% neuer Wert (Verhindert, dass ein Ausreißer alles zerstört)
                
                baseline = (baseline * HISTORY_WEIGHT) + (newValue * (1.0 - HISTORY_WEIGHT));
            }

            count = count + 1;
        }

        Storage.setValue(KEY_BASELINE_SLOPE, baseline);
        Storage.setValue(KEY_SAMPLES_COUNT, count);

        // Debugging
        //System.println("Neuer Baseline Score: " + baseline);
        //System.println("Anzahl Samples: " + count);
    }

    // --- 4. DAS ERGEBNIS FÜR DIE UI ---
    // Gibt ein einfaches Objekt oder Struct zurück, damit die View nicht rechnen muss
    public function getUserStatus() as Dictionary {
        var app = Application.getApp();
        //var storage = app.getStorage();
        var baseline = Storage.getValue(KEY_BASELINE_SLOPE);
        var count = Storage.getValue(KEY_SAMPLES_COUNT);

        // Fall 1: Wir kennen den Nutzer noch nicht genug
        if (count == null || count < LEARNING_PHASE_SAMPLES) {
            var remaining = LEARNING_PHASE_SAMPLES;
            if (count != null) { remaining = LEARNING_PHASE_SAMPLES - count; }
            
            return {
                "state" => "LEARNING",
                "message" => "Kalibrierung...",
                "subMessage" => remaining + " Fahrten nötig",
                "color" => 0xAAAAAA // Hellgrau
            };
        }

        // Fall 2: Keine Messung in dieser Fahrt bisher
        if (!isDataValid) {
            return {
                "state" => "WAITING",
                "message" => "Warte auf Belastung",
                "subMessage" => "Fahre konstant...",
                "color" => 0xFFFFFF // Weiß
            };
        }

        // Fall 3: Analyse (Vergleich Heute vs. Baseline)
        // Wie stark weichen wir ab?
        var deviation = (currentSessionSlopeNormalized - baseline) / baseline; 
        // z.B. +0.15 = 15% besser als sonst

        if (deviation > 0.10) {
            return {
                "state" => "FRESH",
                "message" => "Form: Top!",
                "subMessage" => "Go for it!",
                "color" => 0x00FF00 // Grün
            };
        } else if (deviation < -0.10) {
            return {
                "state" => "TIRED",
                "message" => "Form: Müde",
                "subMessage" => "Locker fahren",
                "color" => 0xFF0000 // Rot
            };
        } else {
             return {
                "state" => "NORMAL",
                "message" => "Form: Normal",
                "subMessage" => "Training nach Plan",
                "color" => 0x00AAFF // Blau
            };
        }
    }

    public function checkRecovery(pwr as Number, hr as Number, time as Number) as Void {
        var workWatts = userFTP * WORK_THRESHOLD_PCT;
        var recWatts = userFTP * RECOVERY_ZONE_PCT;
        var cancelWatts = userFTP * CANCEL_THRESHOLD_PCT;

        // 1. MESSUNG LÄUFT
        if (isRecovering) {
            if (pwr > cancelWatts) { isRecovering = false; isSystemArmed = false; return; }

            if ((time - recoveryStartTime) >= 60) {
                var diff = hrAtStart - hr;
                if (diff > 0) { lastRecoveryScore = diff; }
                isRecovering = false; isSystemArmed = false; // Reset
            }
        } 
        // 2. SCHARF (Wir kommen von hoher Last)
        else if (isSystemArmed) {
            if (pwr < recWatts && hr > 120) { // Startbedingung
                isRecovering = true;
                recoveryStartTime = time;
                hrAtStart = hr;
            }
        } 
        // 3. IDLE (Beobachten)
        else {
            if (pwr > workWatts) { isSystemArmed = true; }
        }
    }

    // --- Z2 DATEN SAMMELN (Wird jede Sekunde aufgerufen) ---
    public function collectZone2Stats(pwr as Number, hr as Number) as Void {
        totalSessionSamples++;
        
        // Z2 Grenzen berechnen
        var minW = userFTP * Z2_MIN_PCT;
        var maxW = userFTP * Z2_MAX_PCT;
        
        // Prüfen: Sind wir in Z2 und treten wir (kein Rollen)?
        if (pwr >= minW && pwr <= maxW && hr > 0) {
            z2PowerSum += pwr;
            z2HrSum += hr;
            z2SampleCount++;
        }
    }

    // --- UPDATE & SAVE LOGIK (Wird regelmäßig geprüft) ---
    // Return: true wenn ein Update stattgefunden hat
    public function updateAerobicBaseScore(currentDecoupling as Float) as Boolean {
        
        // Kriterium A: Mindestdauer der Fahrt (z.B. 60 Min)
        if (totalSessionSamples < MIN_DURATION_SAMPLES) { return false; }
        
        // Kriterium B: War es eine Z2 Fahrt? (> 70% der Zeit in Z2)
        var z2Percentage = z2SampleCount.toFloat() / totalSessionSamples.toFloat();
        if (z2Percentage < 0.70) { return false; }
        
        // Kriterium C: Stabilität (Decoupling < 5%)
        // Hinweis: Decoupling ist am Anfang 0, daher erst prüfen wenn DriftCalc valide Werte liefert.
        // Wir lassen hier milde Werte zu, um Daten zu sammeln.
        if (currentDecoupling > 5.0) { return false; }

        // Berechnung der heutigen Effizienz (Session Average NUR in Zone 2)
        var sessionZ2Eff = 0.0;
        if (z2HrSum > 0) {
            sessionZ2Eff = z2PowerSum / z2HrSum;
        } else {
            return false;
        }

        // UPDATE DES LANGZEIT-WERTS (EWMA)
        // Wir holen den gespeicherten Wert
        var storedScore = Storage.getValue(KEY_AEROBIC_BASE_SCORE);
        var newScore = 0.0f;
        
        if (storedScore == null || storedScore == 0) {
            newScore = sessionZ2Eff.toFloat(); // Erster Wert überhaupt
        } else {
            // 90% Historie, 10% Heute (Langsame Anpassung = Langzeittrend)
            // Je höher der Historien-Anteil, desto träger/stabiler der Wert.
            newScore = (storedScore * 0.90) + (sessionZ2Eff * 0.10);
        }
        
        // Speichern (Persistent)
        Storage.setValue(KEY_AEROBIC_BASE_SCORE, newScore);
        
        // Member Variable updaten für FIT File und Anzeige
        currentAerobicBaseScore = newScore.toFloat();
        
        // Debug
        // System.println("ABS Updated: Session=" + sessionZ2Eff + " NewTrend=" + newScore);
        
        return true;
    }

}