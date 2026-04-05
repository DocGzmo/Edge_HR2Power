import Toybox.Lang;

class HrRecoveryCalculator {

    // --- KONFIGURATION RECOVERY ---
    private const WORK_THRESHOLD_PCT = 0.85;   // > 85% FTP (als 30s-Average!) = Scharfschalten
    private const RECOVERY_ZONE_PCT = 0.55;    // < 55% FTP (momentan) = Start Erholung
    private const CANCEL_THRESHOLD_PCT = 0.65; // > 65% FTP (momentan) = Abbruch der Messung
    
    // --- RINGBUFFER (30 Sekunden Moving Average) ---
    private const BUFFER_SIZE = 30;
    private var pwrBuffer as Array<Number?> = new [BUFFER_SIZE];
    private var bufferIdx as Number = 0;
    private var bufferCount as Number = 0;
    private var pwrSum as Number = 0;

    // --- STATUS ---
    private var isSystemArmed as Boolean = false;         // "Warten auf Erholung"
    private var isRecovering as Boolean = false;          // "Messung läuft"
    private var recoveryStartTime as Number = 0;
    private var hrAtStart as Number = 0;

    public var lastRecoveryScore as Number = 0;           

    // Berechnet den gleitenden Durchschnitt der Leistung
    private function getAveragePower(currentPwr as Number) as Number {
        // Alten Wert abziehen, falls der Buffer voll ist
        if (bufferCount == BUFFER_SIZE) {
            var oldPwr = pwrBuffer[bufferIdx];
            if (oldPwr != null) {
                pwrSum -= oldPwr;
            }
        } else {
            bufferCount++;
        }

        // Neuen Wert eintragen
        pwrBuffer[bufferIdx] = currentPwr;
        pwrSum += currentPwr;
        
        // Index weiterrücken (Ring-Logik)
        bufferIdx = (bufferIdx + 1) % BUFFER_SIZE;

        return pwrSum / bufferCount;
    }

    // Wird jede Sekunde von compute() aufgerufen
    public function processTick(pwr as Number, hr as Number, time as Number, ftp as Number) as Void {
        
        // 1. Moving Average aktualisieren
        var avgPwr = getAveragePower(pwr);
        
        // Zonen berechnen
        var workWatts = ftp * WORK_THRESHOLD_PCT;
        var recWatts = ftp * RECOVERY_ZONE_PCT;
        var cancelWatts = ftp * CANCEL_THRESHOLD_PCT;

        // 2. MESSUNG LÄUFT
        if (isRecovering) {
            // Abbruchbedingung: Hier nehmen wir die MOMENTANE Leistung (pwr), 
            // denn wenn er wieder antritt, wollen wir sofort abbrechen!
            if (pwr > cancelWatts) { 
                isRecovering = false; 
                isSystemArmed = false; 
                return; 
            }

            // 60 Sekunden sind vergangen -> Auswerten
            if ((time - recoveryStartTime) >= 60) {
                var diff = hrAtStart - hr;
                if (diff > 0) { 
                    lastRecoveryScore = diff; 
                }
                isRecovering = false; 
                isSystemArmed = false; 
            }
        } 
        // 3. SCHARF (Wir warten auf den Drop in der Leistung)
        else if (isSystemArmed) {
            // Startbedingung für HRR: Wir nehmen MOMENTANE Leistung (pwr), damit der
            // Timer exakt in der Sekunde startet, in der der Athlet aufhört zu treten.
            if (pwr < recWatts && hr > 120) { 
                isRecovering = true;
                recoveryStartTime = time;
                hrAtStart = hr;
            }
        } 
        // 4. IDLE / AUFBAU
        else {
            // Wir prüfen den 30-Sekunden-DURCHSCHNITT (avgPwr)
            if (avgPwr > workWatts) { 
                isSystemArmed = true; 
            }
        }
    }
}