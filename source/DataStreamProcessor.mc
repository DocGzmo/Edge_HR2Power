import Toybox.System;
import Toybox.Math;
import Toybox.Lang;

class DataStreamProcessor {
    
    // Konfiguration der Glättung (Fenstergröße in Sekunden)
    private const POWER_WINDOW = 10; // 10 Sekunden Glättung für Power (nimmt Spikes raus)
    private const HR_WINDOW = 3;     // 3 Sekunden Glättung für Puls (gegen Aussetzer)
    
    private var powerBuffer as Array<Number>;
    private var hrBuffer as Array<Number>;
    
    // Die aktuell gültigen, geglätteten Werte
    public var currentCleanPower as Number = 0;
    public var currentCleanHr as Number = 0;
    public var isValid as Boolean = false;

    function initialize() {
        // Dem Compiler explizit sagen, dass dies leere Zahlen-Arrays sind
        powerBuffer = [] as Array<Number>;
        hrBuffer = [] as Array<Number>;
    }

    // Wird jeden Tick (jede Sekunde) von compute() aufgerufen
    function processTick(rawPower as Number?, rawHr as Number?) as Void {
        
        // 1. Ingestion: Null-Checks
        if (rawPower == null || rawHr == null) {
            isValid = false;
            return; // Ohne beide Werte machen wir keine Metrik-Berechnungen
        }
        
        isValid = true;

        // 2. Puffer aktualisieren & trimmen (direkt auf den Instanzvariablen!)
        powerBuffer.add(rawPower);
        if (powerBuffer.size() > POWER_WINDOW) {
            powerBuffer = powerBuffer.slice(1, null) as Array<Number>;
        }
        
        hrBuffer.add(rawHr);
        if (hrBuffer.size() > HR_WINDOW) {
            hrBuffer = hrBuffer.slice(1, null) as Array<Number>;
        }

        // 3. Durchschnitt berechnen
        currentCleanPower = getAverage(powerBuffer);
        currentCleanHr = getAverage(hrBuffer);
    }

    // Reine Hilfsfunktion für den Durchschnitt
    private function getAverage(buffer as Array<Number>) as Number {
        var size = buffer.size();
        if (size == 0) {
            return 0;
        }

        var sum = 0;
        for (var i = 0; i < size; i++) {
            sum += buffer[i];
        }
        
        return Math.round(sum.toFloat() / size).toNumber();
    }
}