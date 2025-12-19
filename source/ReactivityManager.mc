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
    private const LEARNING_PHASE_SAMPLES = 3; // Nach 3 Fahrten zeigen wir Daten
    private const HISTORY_WEIGHT = 0.85;      // 85% Historie, 15% neuer Wert (stabil)

    // Flüchtige Werte für die aktuelle Session
    public var currentSessionSlopeNormalized as Float = 0.0;
    public var isDataValid as Boolean = false;

    // Konstruktor
    function initialize() {
        // Nichts spezielles hier nötig
    }

    // --- 1. DER PHYSIOLOGISCHE FINGERABDRUCK ---
    // Holt sich MaxHR und RestHR direkt aus dem Garmin Profil
    private function getHeartRateReserve() as Float {
        var profile = UserProfile.getProfile();
        var maxHr = 190; // Fallback
        var restHr = 60; // Fallback

        // Versuch, echte Max HR zu finden (oft in Zone 5 oder maxHeartRate)
        // Hinweis: Monkey C Profile API variiert je nach SDK Version, hier der sicherste Weg:
        if (profile has :heartRateZones && profile.heartRateZones != null) {
            var zones = profile.heartRateZones;
            if (zones.size() > 0) {
                // Das Limit der höchsten Zone ist meist MaxHR
                maxHr = zones[zones.size() - 1]; 
            }
        }
        
        if (profile has :restingHeartRate && profile.restingHeartRate != null) {
            restHr = profile.restingHeartRate;
        }

        // Sicherheits-Check
        if (maxHr <= restHr) { return 130.0; } // Unwahrscheinlich, aber sicher ist sicher
        
        return (maxHr - restHr).toFloat();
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
        //var storage = app.getStorage();
        
        var baseline = Storage.getValue(KEY_BASELINE_SLOPE);
        var count = Storage.getValue(KEY_SAMPLES_COUNT);
        
        // Initialisierung beim allerersten Start
        if (baseline == null || count == null) {
            baseline = newValue;
            count = 1;
        } else {
            // Nur ein Update pro Tag? Oder pro Fahrt? 
            // Für "Apple-Level" nehmen wir jedes gute Event, glätten es aber stark.
            
            // Weighted Moving Average: Verhindert, dass ein Ausreißer die Historie zerstört
            baseline = (baseline * HISTORY_WEIGHT) + (newValue * (1.0 - HISTORY_WEIGHT));
            count = count + 1;
        }

        Storage.setValue(KEY_BASELINE_SLOPE, baseline);
        Storage.setValue(KEY_SAMPLES_COUNT, count);
        
        // Debugging für den Simulator
        System.println("Neuer Baseline Score: " + baseline);
        System.println("Anzahl Samples: " + count);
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
}