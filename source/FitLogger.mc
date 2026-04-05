import Toybox.FitContributor;
import Toybox.WatchUi;
import Toybox.Lang;

class FitLogger {

    // --- FIT Felder ---
    private var fitGraphField as FitContributor.Field?;     // ID 0
    private var fitAvgField as FitContributor.Field?;       // ID 1
    private var fitDriftField as FitContributor.Field?;     // ID 2
    private var fitDecouplingField as FitContributor.Field?;// ID 4
    private var fitNormGraphField as FitContributor.Field?; // ID 5
    private var fitNormAvgField as FitContributor.Field?;   // ID 6
    private var fitHrrField as FitContributor.Field?;       // ID 7
    private var fitEffField as FitContributor.Field?;       // ID 8
    private var fitTauField as FitContributor.Field?;       // ID 9
    private var fitStepAmpField as FitContributor.Field?;   // ID 10
    private var fitAbsField as FitContributor.Field?;       // ID 11
    private var fitVersionField as FitContributor.Field?;   // ID 12

    private var versionWritten as Boolean = false;

    // Bekommt die Referenz auf das DataField (ChargeView) übergeben, 
    // um die Felder erstellen zu können.
    function initialize(dataField as WatchUi.DataField) {
        fitGraphField = dataField.createField("watt_hr_graph", 0, FitContributor.DATA_TYPE_FLOAT, {:mesgType=>FitContributor.MESG_TYPE_RECORD, :units=>"W/HR"});
        fitAvgField = dataField.createField("watt_hr_avg", 1, FitContributor.DATA_TYPE_FLOAT, {:mesgType=>FitContributor.MESG_TYPE_SESSION, :units=>"W/HR"});
        fitDriftField = dataField.createField("hr_pwr_drift", 2, FitContributor.DATA_TYPE_FLOAT, {:mesgType=>FitContributor.MESG_TYPE_RECORD, :units=>"%"});
        fitDecouplingField = dataField.createField("aerobic_decoupling", 4, FitContributor.DATA_TYPE_FLOAT, {:mesgType=>FitContributor.MESG_TYPE_SESSION, :units=>"%"});
        fitNormGraphField = dataField.createField("norm_ratio_graph", 5, FitContributor.DATA_TYPE_FLOAT, {:mesgType=>FitContributor.MESG_TYPE_RECORD, :units=>"Ratio"});
        fitNormAvgField = dataField.createField("norm_ratio_avg", 6, FitContributor.DATA_TYPE_FLOAT, {:mesgType=>FitContributor.MESG_TYPE_SESSION, :units=>"Ratio"});
        fitHrrField = dataField.createField("hr_recovery", 7, FitContributor.DATA_TYPE_FLOAT, {:mesgType=>FitContributor.MESG_TYPE_RECORD, :units=>"bpm"});
        fitEffField = dataField.createField("efficiency_jpb", 8, FitContributor.DATA_TYPE_FLOAT, {:mesgType=>FitContributor.MESG_TYPE_RECORD, :units=>"J/b"});
        fitTauField = dataField.createField("kinetics_tau", 9, FitContributor.DATA_TYPE_FLOAT, {:mesgType=>FitContributor.MESG_TYPE_RECORD, :units=>"s"});
        fitStepAmpField = dataField.createField("kinetics_step_amp", 10, FitContributor.DATA_TYPE_FLOAT, {:mesgType=>FitContributor.MESG_TYPE_RECORD, :units=>"W"});
        fitAbsField = dataField.createField("aerobic_base_score", 11, FitContributor.DATA_TYPE_FLOAT, {:mesgType=>FitContributor.MESG_TYPE_SESSION, :units=>"W/HR"});
        fitVersionField = dataField.createField("algo_version", 12, FitContributor.DATA_TYPE_FLOAT, {:mesgType=>FitContributor.MESG_TYPE_SESSION, :units=>"v"});
    }

    // --- LOGGING FUNKTIONEN ---

    // Wird jede Sekunde aufgerufen
    public function logTickData(curAbs as Float, avgAbs as Float, curNorm as Float, avgNorm as Float, eff as Float) as Void {
        if (fitGraphField != null) { fitGraphField.setData(curAbs); }
        if (fitAvgField != null) { fitAvgField.setData(avgAbs); }
        if (fitNormGraphField != null) { fitNormGraphField.setData(curNorm); }
        if (fitNormAvgField != null) { fitNormAvgField.setData(avgNorm); }
        if (fitEffField != null) { fitEffField.setData(eff); }
    }

    // Für Drift & Decoupling
    public function logDrift(driftPct as Float, decoupling as Float) as Void {
        if (fitDriftField != null) { fitDriftField.setData(driftPct); }
        if (fitDecouplingField != null && decoupling != 0.0f) { fitDecouplingField.setData(decoupling); }
    }

    // Event-basierte Aufrufe (werden nur aufgerufen, wenn neue Werte da sind)
    public function logRecovery(score as Number) as Void {
        if (fitHrrField != null && score > 0) { fitHrrField.setData(score); }
    }

    public function logTauResult(tau as Float, amp as Float) as Void {
        if (fitTauField != null) { fitTauField.setData(tau); }
        if (fitStepAmpField != null) { fitStepAmpField.setData(amp); }
    }

    public function logAerobicBase(score as Float) as Void {
        if (fitAbsField != null && score > 0) { fitAbsField.setData(score); }
    }

    public function logVersion(version as Float) as Void {
        if (!versionWritten && fitVersionField != null) {
            fitVersionField.setData(version);
            versionWritten = true;
        }
    }
}