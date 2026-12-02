import Toybox.Application;
import Toybox.Application.Storage;
import Toybox.Background;
import Toybox.Lang;
import Toybox.System;
import Toybox.Time;
import Toybox.WatchUi;

(:background)
class SmartWakeApp extends Application.AppBase {
    private var _view as SmartWakeView?;

    function initialize() {
        AppBase.initialize();
    }

    function onStart(state as Dictionary?) as Void {
        System.println("[SW] onStart");
    }

    (:typecheck(disableBackgroundCheck))
    function onStop(state as Dictionary?) as Void {
        if (_view != null) {
            _view.handleAppStop();
        }
        System.println("[SW] onStop");
    }

    (:typecheck(disableBackgroundCheck))
    function getInitialView() as [Views] or [Views, InputDelegates] {
        var view = new SmartWakeView();
        _view = view;
        var delegate = new SmartWakeDelegate(view);
        return [view, delegate];
    }

    function getServiceDelegate() as [System.ServiceDelegate] {
        return [new WakeBgDelegate()];
    }
}

(:background)
class WakeBgDelegate extends System.ServiceDelegate {
    function initialize() {
        ServiceDelegate.initialize();
    }

    function onTemporalEvent() as Void {
        var armed = Storage.getValue("sw_armed_flag");
        if (!(armed instanceof Boolean) || !(armed as Boolean)) {
            Background.exit(null);
            return;
        }

        // Only wake if the foreground app stopped heartbeating (> 120s stale)
        var lastHb = Storage.getValue("sw_fg_alive_sec");
        var nowSec = Time.now().value();
        var isAlive = false;
        if (lastHb instanceof Number) {
            var age = nowSec - (lastHb as Number);
            if (age >= 0 && age < 120) {
                isAlive = true;
            }
        }

        if (!isAlive) {
            System.println("[SW-BG] stale hb -> requestApplicationWake");
            try {
                Background.requestApplicationWake("Smart Wake Alarm!");
            } catch (e) {}
        } else {
            System.println("[SW-BG] fg alive -> skip");
        }
        Background.exit(null);
    }
}
