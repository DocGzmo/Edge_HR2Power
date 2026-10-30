import Toybox.Graphics;
import Toybox.Lang;
import Toybox.Math;

class GraphPainter {
    
    function draw(dc as Dc, history as Array<Float>, x as Number, y as Number, w as Number, h as Number, isDarkMode as Boolean, scaleWidth as Number) as Void {
        if (history.size() < 2) { return; }

        // Farben Setup
        var fgColor = isDarkMode ? Graphics.COLOR_WHITE : Graphics.COLOR_BLACK;
        var gridColor = isDarkMode ? Graphics.COLOR_DK_GRAY : Graphics.COLOR_LT_GRAY;
        var fillColor = isDarkMode ? Graphics.COLOR_DK_BLUE : Graphics.COLOR_BLUE; // Ggf. heller im Tagmodus

        // Layout
        var graphX = x + scaleWidth;
        var graphW = w - scaleWidth;
        var graphBottom = y + h;
        
        if (graphW <= 0) { return; }

        // Min/Max Berechnung (Hybrid)
        var minVal = history[0];
        var maxVal = history[0];
        for(var i=1; i<history.size(); i++) {
            if(history[i] > maxVal) { maxVal = history[i]; }
            if(history[i] < minVal) { minVal = history[i]; }
        }

        var minRange = 1.5; // Mindest-Range damit Flatlines nicht rauschen
        var range = maxVal - minVal;
        var padding = (range < minRange) ? (minRange * 0.1) : (range * 0.1);
        
        var dMax = maxVal + padding;
        var dMin = minVal - padding;
        
        // Fix für kleine Range
        if ((dMax - dMin) < minRange) {
            var center = (dMax + dMin) / 2.0;
            dMax = center + (minRange/2.0);
            dMin = center - (minRange/2.0);
        }
        if (dMin < 0) { dMin = 0.0f; }

        var valRange = dMax - dMin;
        var stepX = graphW.toFloat() / (history.size() - 1);
        var barWidth = Math.ceil(stepX).toNumber() + 1;

        // 1. Füllen
        dc.setColor(fillColor, Graphics.COLOR_TRANSPARENT);
        for(var i=0; i<history.size(); i++) {
            var px = graphX + (i * stepX).toNumber();
            var py = graphBottom - ((history[i] - dMin) / valRange * h);
            dc.fillRectangle(px, py, barWidth, (graphBottom - py).toNumber());
        }

        // 2. Gitter & Labels
        var numLines = 3;
        for(var i=0; i<numLines; i++) {
            var ly = (graphBottom - (i.toFloat()/(numLines-1)*h)).toNumber();
            var lVal = dMin + (valRange * i / (numLines-1));
            
            // Linie
            dc.setColor(gridColor, Graphics.COLOR_TRANSPARENT);
            dc.drawLine(graphX, ly, x+w, ly);

            // Text
            dc.setColor(fgColor, Graphics.COLOR_TRANSPARENT); // Label immer lesbar
            dc.drawText(graphX - 4, ly, Graphics.FONT_XTINY, lVal.format("%.2f"), Graphics.TEXT_JUSTIFY_RIGHT | Graphics.TEXT_JUSTIFY_VCENTER);
        }

        // 3. Kurve
        dc.setColor(fgColor, Graphics.COLOR_TRANSPARENT);
        dc.setPenWidth((h >= 60) ? 3 : 2);
        for(var i=1; i<history.size(); i++) {
            var y1 = graphBottom - ((history[i-1] - dMin) / valRange * h);
            var y2 = graphBottom - ((history[i] - dMin) / valRange * h);
            var x1 = graphX + ((i-1) * stepX);
            var x2 = graphX + (i * stepX);
            dc.drawLine(x1, y1, x2, y2);
        }
        dc.setPenWidth(1);
    }
}