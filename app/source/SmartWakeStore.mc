import Toybox.Application.Storage;
import Toybox.Lang;

class SmartWakeStore {
    // 3 editable presets stored as minutes-from-midnight (default: 6:30, 7:30, 8:00)
    public var presetMins as Array<Number>;
    public var activePreset as Number = 0;

    // Smart wake window: 30, 20, 15, or 0 (exact alarm)
    public var windowMin as Number = 30;
    // Snooze duration: 5, 9, or 3 min
    public var snoozeMin as Number = 5;
    // Sensitivity: 0 = Gentle (earlier), 1 = Normal, 2 = Strict (closer to deadline)
    public var sensitivity as Number = 1;
    // Vibe style: 0 = Jackhammer (100% max immediately), 1 = Ramp (75% -> 100% Jackhammer)
    public var vibeStyle as Number = 0;
    // Stay-alive session: silent no-GPS discarded ActivityRecording session so Garmin OS never kills app overnight
    public var stayAlive as Boolean = true;
    // Dismiss target: 0 = Tap (1 tap), or 30 / 50 / 100 / 200 swings
    public var dismissTarget as Number = 50;

    // Last morning summary + rolling 5-wake history
    public var lastSummaryTitle as String = "No wakes yet";
    public var lastSummaryLine1 as String = "";
    public var lastSummaryLine2 as String = "";
    public var history as Array<String>;

    function initialize() {
        presetMins = [390, 450, 480] as Array<Number>; // 6:30, 7:30, 8:00
        history = [] as Array<String>;
        load();
    }

    function load() as Void {
        var p0 = Storage.getValue("sw_p0");
        var p1 = Storage.getValue("sw_p1");
        var p2 = Storage.getValue("sw_p2");
        if (p0 instanceof Number) { presetMins[0] = clampDayMin(p0 as Number); }
        if (p1 instanceof Number) { presetMins[1] = clampDayMin(p1 as Number); }
        if (p2 instanceof Number) { presetMins[2] = clampDayMin(p2 as Number); }

        var ap = Storage.getValue("sw_ap");
        if (ap instanceof Number && (ap as Number) >= 0 && (ap as Number) < 3) {
            activePreset = ap as Number;
        }

        var w = Storage.getValue("sw_win");
        if (w instanceof Number) { windowMin = w as Number; }

        var sn = Storage.getValue("sw_snz");
        if (sn instanceof Number) { snoozeMin = sn as Number; }

        var se = Storage.getValue("sw_sens");
        if (se instanceof Number) { sensitivity = se as Number; }

        var vs = Storage.getValue("sw_vibe");
        if (vs instanceof Number) { vibeStyle = vs as Number; }

        var sa = Storage.getValue("sw_stay");
        if (sa instanceof Boolean) { stayAlive = sa as Boolean; }

        var dt = Storage.getValue("sw_dism_t");
        if (dt instanceof Number) {
            var v = dt as Number;
            if (v == 0 || v == 30 || v == 50 || v == 100 || v == 200) {
                dismissTarget = v;
            }
        }

        var lt = Storage.getValue("sw_sum_t");
        if (lt instanceof String) { lastSummaryTitle = lt as String; }
        var l1 = Storage.getValue("sw_sum_1");
        if (l1 instanceof String) { lastSummaryLine1 = l1 as String; }
        var l2 = Storage.getValue("sw_sum_2");
        if (l2 instanceof String) { lastSummaryLine2 = l2 as String; }

        history = [] as Array<String>;
        for (var i = 0; i < 5; i++) {
            var h = Storage.getValue("sw_h" + i);
            if (h instanceof String && (h as String).length() > 0) {
                history.add(h as String);
            }
        }
    }

    function save() as Void {
        Storage.setValue("sw_p0", presetMins[0]);
        Storage.setValue("sw_p1", presetMins[1]);
        Storage.setValue("sw_p2", presetMins[2]);
        Storage.setValue("sw_ap", activePreset);
        Storage.setValue("sw_win", windowMin);
        Storage.setValue("sw_snz", snoozeMin);
        Storage.setValue("sw_sens", sensitivity);
        Storage.setValue("sw_vibe", vibeStyle);
        Storage.setValue("sw_stay", stayAlive);
        Storage.setValue("sw_dism_t", dismissTarget);
    }

    function saveSummary(title as String, line1 as String, line2 as String) as Void {
        lastSummaryTitle = title;
        lastSummaryLine1 = line1;
        lastSummaryLine2 = line2;
        Storage.setValue("sw_sum_t", title);
        Storage.setValue("sw_sum_1", line1);
        Storage.setValue("sw_sum_2", line2);

        // Prepend to rolling 5-wake history
        var entry = title + " | " + line2;
        var next = [entry] as Array<String>;
        for (var i = 0; i < history.size() && next.size() < 5; i++) {
            next.add(history[i]);
        }
        history = next;
        for (var j = 0; j < history.size(); j++) {
            Storage.setValue("sw_h" + j, history[j]);
        }
    }

    function getActiveMinutes() as Number {
        return presetMins[activePreset];
    }

    function setActiveMinutes(totalMin as Number) as Void {
        presetMins[activePreset] = clampDayMin(totalMin);
        save();
    }

    function cycleWindow() as Void {
        if (windowMin == 30) {
            windowMin = 20;
        } else if (windowMin == 20) {
            windowMin = 15;
        } else if (windowMin == 15) {
            windowMin = 0;
        } else {
            windowMin = 30;
        }
        save();
    }

    function cycleSnooze() as Void {
        if (snoozeMin == 5) {
            snoozeMin = 9;
        } else if (snoozeMin == 9) {
            snoozeMin = 3;
        } else {
            snoozeMin = 5;
        }
        save();
    }

    function cycleSensitivity() as Void {
        sensitivity = (sensitivity + 1) % 3;
        save();
    }

    function toggleVibeStyle() as Void {
        vibeStyle = (vibeStyle == 0) ? 1 : 0;
        save();
    }

    function toggleStayAlive() as Void {
        stayAlive = !stayAlive;
        save();
    }

    function cycleDismissTarget() as Void {
        if (dismissTarget == 0) {
            dismissTarget = 30;
        } else if (dismissTarget == 30) {
            dismissTarget = 50;
        } else if (dismissTarget == 50) {
            dismissTarget = 100;
        } else if (dismissTarget == 100) {
            dismissTarget = 200;
        } else {
            dismissTarget = 0;
        }
        save();
    }

    function getStayAliveLabel() as String {
        return stayAlive ? "ON (Prevents OS kill)" : "OFF (May close idle)";
    }

    function getSensitivityLabel() as String {
        if (sensitivity == 0) { return "Gentle (Earlier)"; }
        if (sensitivity == 2) { return "Strict (Later)"; }
        return "Normal";
    }

    function getVibeStyleLabel() as String {
        return (vibeStyle == 0) ? "Jackhammer 100%" : "Ramp -> Jackhammer";
    }

    function getDismissModeLabel() as String {
        return (dismissTarget == 0) ? "Tap (1 tap)" : ("Shake " + dismissTarget + "x");
    }

    static function clampDayMin(m as Number) as Number {
        var r = m % 1440;
        if (r < 0) { r += 1440; }
        return r;
    }
}
