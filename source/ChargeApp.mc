import Toybox.Application;
import Toybox.Lang;
import Toybox.WatchUi;


class ChargeApp extends Application.AppBase {

    function initialize() {
        AppBase.initialize();
    }

    // onStart() is called on application start up
    function onStart(state as Dictionary?) as Void {
    }

    // onStop() is called when your application is exiting
    function onStop(state as Dictionary?) as Void {
    }



    //! Return the initial view of your application here
    function getInitialView() as [Views] or [Views, InputDelegates] {
        return [ new ChargeView() ];
    }

    function onSettingsChanged() {
        
        if (ChargeView != null) {
            ChargeView.loadUserData();
        }
        
        WatchUi.requestUpdate();
    }


}

function getApp() as ChargeApp {
    return Application.getApp() as ChargeApp;
}