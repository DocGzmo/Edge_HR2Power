import Toybox.Application.Storage;
import Toybox.Lang;
import Toybox.Time; // WICHTIG: Neues Modul für Timestamps

class AerobicBaseCalculator {

    // --- Aerobic Base Score Keys & Config ---
    private const KEY_AEROBIC_BASE_SCORE = "k_abs_z2";
    private const KEY_LAST_ABS_UPDATE = "k_abs_time"; // NEU: Key für den Timestamp

    // Zone 2 Definition (55% - 75% FTP)
    private const Z2_MIN_PCT = 0.55;
    private const Z2_MAX_PCT = 0.75;
    private const MIN_DURATION_SAMPLES = 3600; // Erst ab 60 Min wird gewertet

    // Alpha Config für EWMA Filter
    private const ALPHA_MAX = 0.90; // Hohes Gewicht für Historie (wenn aktuelles Training)
    private const ALPHA_MIN = 0.10; // Niedriges Gewicht für Historie (nach langer Pause)
    private const MAX_DECAY_DAYS = 30.0; // Nach 30 Tagen fällt Alpha auf das Minimum ab
    private const SECONDS_PER_DAY = 86400;

    // Temporäre Sammler für die aktuelle Fahrt
    private var z2PowerSum as Float = 0.0;
    private var z2HrSum as Float = 0.0;
    private var z2SampleCount as Number = 0;
    private var totalSessionSamples as Number = 0;
    
    // Letzter berechneter Score (für Anzeige/FIT)
    public var currentAerobicBaseScore as Float = 0.0;

    function initialize() {
        // Lade den gespeicherten Wert beim Start
        var stored = Storage.getValue(KEY_AEROBIC_BASE_SCORE);
        if (stored != null) {
            currentAerobicBaseScore = stored.toFloat();
        }
    }

    // --- Z2 DATEN SAMMELN (Wird jede Sekunde von compute() aufgerufen) ---
    public function processTick(pwr as Number, hr as Number, ftp as Number) as Void {
        totalSessionSamples++;

        // Z2 Grenzen mit der aktuellen FTP berechnen
        var minW = ftp * Z2_MIN_PCT;
        var maxW = ftp * Z2_MAX_PCT;
        
        // Prüfen: Sind wir in Z2 und treten wir (kein Rollen)?
        if (pwr >= minW && pwr <= maxW && hr > 0) {
            z2PowerSum += pwr;
            z2HrSum += hr;
            z2SampleCount++;
        }
    }

    // --- UPDATE & SAVE LOGIK (Wird am Ende der Fahrt oder periodisch aufgerufen) ---
    public function evaluateSession(currentDecoupling as Float) as Boolean {
        
        // Kriterium A: Mindestdauer der Fahrt (z.B. 60 Min)
        if (totalSessionSamples < MIN_DURATION_SAMPLES) { return false; }
        
        // Kriterium B: War es eine Z2 Fahrt? (> 65% der Zeit in Z2)
        var z2Percentage = z2SampleCount.toFloat() / totalSessionSamples.toFloat();
        if (z2Percentage < 0.65) { return false; }
        
        // Kriterium C: Stabilität (Decoupling < 5%)
        if (currentDecoupling > 5.0) { return false; }

        // Berechnung der heutigen Effizienz
        var sessionZ2Eff = 0.0;
        if (z2HrSum > 0) {
            sessionZ2Eff = z2PowerSum / z2HrSum;
        } else {
            return false;
        }

        // --- UPDATE DES LANGZEIT-WERTS (EWMA mit dynamischem Alpha) ---
        var storedScore = Storage.getValue(KEY_AEROBIC_BASE_SCORE);
        var lastUpdate = Storage.getValue(KEY_LAST_ABS_UPDATE);
        var now = Time.now().value(); // Aktueller UNIX Timestamp in Sekunden
        
        var newScore = 0.0f;
        
        if (storedScore == null || storedScore == 0) {
            // Erster Wert überhaupt
            newScore = sessionZ2Eff.toFloat();
        } else {
            // Dynamisches Alpha berechnen
            var alpha = ALPHA_MAX;
            
            if (lastUpdate != null) {
                var elapsedSeconds = now - lastUpdate.toNumber();
                if (elapsedSeconds > 0) {
                    var elapsedDays = elapsedSeconds.toFloat() / SECONDS_PER_DAY;
                    
                    // Verfall berechnen: Je mehr Tage, desto kleiner wird Alpha
                    var decayFactor = elapsedDays / MAX_DECAY_DAYS;
                    if (decayFactor > 1.0) { decayFactor = 1.0; } // Auf Max Decay limitieren
                    
                    alpha = ALPHA_MAX - (decayFactor * (ALPHA_MAX - ALPHA_MIN));
                }
            }
            
            // Neue Berechnung mit dynamischem Alpha (Gegenwahrscheinlichkeit: 1.0 - alpha)
            newScore = (storedScore.toFloat() * alpha) + (sessionZ2Eff * (1.0 - alpha));
        }
        
        // Speichern (Persistent)
        Storage.setValue(KEY_AEROBIC_BASE_SCORE, newScore);
        Storage.setValue(KEY_LAST_ABS_UPDATE, now); // Neuen Timestamp speichern
        
        currentAerobicBaseScore = newScore;
        
        return true;
    }
}