import Toybox.Activity;
import Toybox.ActivityRecording;
import Toybox.Application.Storage;
import Toybox.Attention;
import Toybox.Background;
import Toybox.Graphics;
import Toybox.Lang;
import Toybox.Sensor;
import Toybox.System;
import Toybox.Time;
import Toybox.Time.Gregorian;
import Toybox.Timer;
import Toybox.WatchUi;

class SmartWakeView extends WatchUi.View {
    enum {
        STATE_HOME = 0,
        STATE_EDIT = 1,
        STATE_ARMED = 2,
        STATE_RINGING = 3,
        STATE_SUMMARY = 4,
        STATE_SHAKE = 5
    }

    private var _state as Number = STATE_HOME;
    public var store as SmartWakeStore;
    public var detector as SleepDetector;

    // Editor temporary values
    private var _editHour as Number = 7;
    private var _editMin as Number = 0;

    // Active alarm scheduling (DST-safe wall-clock for alarms; relative epoch for naps/snooze)
    private var _isRelativeMode as Boolean = false;
    private var _relTargetEpoch as Number = 0;
    private var _targetY as Number = 0;
    private var _targetM as Number = 0;
    private var _targetD as Number = 0;
    private var _targetH as Number = 7;
    private var _targetMin as Number = 0;
    private var _activeWindowMin as Number = 30;
    private var _modeLabel as String = "Smart Wake";

    // Runtime tracking
    private var _timer as Timer.Timer?;
    private var _timerMs as Number = 30000;
    private var _staySession as ActivityRecording.Session?;
    private var _lastLogHbSec as Number = 0;
    private var _lastWinLogSec as Number = 0;
    private var _armStartBatt as Float = 0.0;
    private var _armStartEpoch as Number = 0;
    private var _inWakeWindow as Boolean = false;
    private var _cancelPromptUntilSec as Number = 0;
    private var _statusFlashUntilSec as Number = 0;
    private var _statusFlashText as String = "";

    // Ringing & snooze
    private var _ringStartSec as Number = 0;
    private var _ringPulses as Number = 0;
    private var _snoozeCount as Number = 0;
    private var _wakeReason as String = "Deadline";
    private var _wakeEarlyMin as Number = 0;
    private var _wakeTimeStr as String = "";

    // Shake-to-dismiss challenge
    private var _shakeCount as Number = 0;
    private var _shakeTarget as Number = 30;
    private var _shakeListenerOn as Boolean = false;
    private var _shakePeakLog as Number = 0;
    private var _shakeCooldownSamples as Number = 0;
    private var _shakeEscapeCount as Number = 0;
    private var _shakeEscapeLastSec as Number = 0;

    // Morning summary display
    private var _sumTitle as String = "";
    private var _sumLine1 as String = "";
    private var _sumLine2 as String = "";
    private var _sumLine3 as String = "";

    // Pre-arm warning banner
    private var _osRecoveredMsg as String? = null;

    function initialize() {
        View.initialize();
        store = new SmartWakeStore();
        detector = new SleepDetector();

        // Check if OS closed the app while armed previously
        var prevArmed = Storage.getValue("sw_armed_flag");
        if (prevArmed instanceof Boolean && (prevArmed as Boolean)) {
            var lastHb = Storage.getValue("sw_fg_alive_str");
            _osRecoveredMsg = "Prev closed @ " + (lastHb != null ? lastHb.toString() : "?");
            Storage.setValue("sw_armed_flag", false);
        }
    }

    function onShow() as Void {
        logMsg("onShow state=" + _state);
    }

    function onHide() as Void {
        logMsg("onHide state=" + _state);
    }

    function getState() as Number {
        return _state;
    }

    // --- HOME ACTIONS ---

    function selectPreset(idx as Number) as Void {
        if (_state != STATE_HOME || idx < 0 || idx >= 3) {
            return;
        }
        store.activePreset = idx;
        store.save();
        tickHaptic();
        WatchUi.requestUpdate();
    }

    function cyclePreset(delta as Number) as Void {
        var next = (store.activePreset + delta + 3) % 3;
        selectPreset(next);
    }

    function cycleWindow() as Void {
        if (_state != STATE_HOME) {
            return;
        }
        store.cycleWindow();
        tickHaptic();
        WatchUi.requestUpdate();
    }

    function openTimeEditor() as Void {
        if (_state != STATE_HOME) {
            return;
        }
        var total = store.getActiveMinutes();
        _editHour = (total / 60).toNumber();
        _editMin = total % 60;
        _state = STATE_EDIT;
        tickHaptic();
        WatchUi.requestUpdate();
    }

    function adjustEditHour(delta as Number) as Void {
        if (_state != STATE_EDIT) { return; }
        _editHour = (_editHour + delta + 24) % 24;
        tickHaptic();
        WatchUi.requestUpdate();
    }

    function adjustEditMin(delta as Number) as Void {
        if (_state != STATE_EDIT) { return; }
        if (delta == 5) {
            var rem = _editMin % 5;
            _editMin = (_editMin + (5 - rem)) % 60;
        } else if (delta == -5) {
            var rem = _editMin % 5;
            var step = (rem == 0) ? 5 : rem;
            _editMin = (_editMin - step + 60) % 60;
        } else {
            _editMin = (_editMin + delta + 60) % 60;
        }
        tickHaptic();
        WatchUi.requestUpdate();
    }

    function saveTimeEditor() as Void {
        if (_state != STATE_EDIT) { return; }
        store.setActiveMinutes((_editHour * 60) + _editMin);
        _state = STATE_HOME;
        tickHaptic();
        WatchUi.requestUpdate();
    }

    function cancelTimeEditor() as Void {
        if (_state != STATE_EDIT) { return; }
        _state = STATE_HOME;
        tickHaptic();
        WatchUi.requestUpdate();
    }

    function showLastReport() as Void {
        _sumTitle = store.lastSummaryTitle;
        _sumLine1 = store.lastSummaryLine1;
        _sumLine2 = store.lastSummaryLine2;
        _sumLine3 = "Tap or press btn";
        _state = STATE_SUMMARY;
        WatchUi.requestUpdate();
    }

    function testVibration() as Void {
        if (Attention has :vibrate) {
            Attention.vibrate([
                new Attention.VibeProfile(100, 220),
                new Attention.VibeProfile(0, 80),
                new Attention.VibeProfile(100, 220),
                new Attention.VibeProfile(0, 80),
                new Attention.VibeProfile(100, 220),
                new Attention.VibeProfile(0, 80),
                new Attention.VibeProfile(100, 680)
            ] as Array<Attention.VibeProfile>);
        }
    }

    // --- ARMING ---

    function armScheduledAlarm() as Void {
        var totalMin = store.getActiveMinutes();
        var th = (totalMin / 60).toNumber();
        var tm = totalMin % 60;
        var nowMom = Time.now();
        var cur = Gregorian.info(nowMom, Time.FORMAT_SHORT);

        var curTotal = (cur.hour * 60) + cur.min;
        var useTomorrow = (totalMin <= curTotal);

        if (useTomorrow) {
            // Noon today + 86400s always lands safely on tomorrow's local calendar date across DST
            var noonToday = Gregorian.moment({
                :year => cur.year,
                :month => (cur.month as Number),
                :day => cur.day,
                :hour => 12,
                :minute => 0,
                :second => 0
            });
            var tom = Gregorian.info(noonToday.add(new Time.Duration(86400)), Time.FORMAT_SHORT);
            _targetY = tom.year;
            _targetM = tom.month as Number;
            _targetD = tom.day;
        } else {
            _targetY = cur.year;
            _targetM = cur.month as Number;
            _targetD = cur.day;
        }

        _targetH = th;
        _targetMin = tm;
        _isRelativeMode = false;
        _activeWindowMin = store.windowMin;
        _modeLabel = (_activeWindowMin > 0) ? "Smart Wake" : "Exact Alarm";
        beginArmedState();
    }

    function armQuickCountdown(totalMin as Number, windowMin as Number, label as String) as Void {
        var nowSec = Time.now().value();
        _isRelativeMode = true;
        _relTargetEpoch = nowSec + (totalMin * 60);
        var tInfo = Gregorian.info(new Time.Moment(_relTargetEpoch), Time.FORMAT_SHORT);
        _targetY = tInfo.year;
        _targetM = tInfo.month as Number;
        _targetD = tInfo.day;
        _targetH = tInfo.hour;
        _targetMin = tInfo.min;
        _activeWindowMin = windowMin;
        _modeLabel = label;
        beginArmedState();
    }

    private function beginArmedState() as Void {
        _osRecoveredMsg = null;
        _armStartBatt = System.getSystemStats().battery;
        _armStartEpoch = Time.now().value();
        _inWakeWindow = false;
        _snoozeCount = 0;
        _cancelPromptUntilSec = 0;
        _state = STATE_ARMED;

        var remMin = computeMinutesRemaining();
        _statusFlashText = "In " + formatDurationMin(remMin);
        _statusFlashUntilSec = _armStartEpoch + 5;

        Storage.setValue("sw_armed_flag", true);
        writeHeartbeat(_armStartEpoch);
        _lastLogHbSec = _armStartEpoch;
        _lastWinLogSec = 0;
        scheduleBackgroundSafetyNet(remMin);
        startStayAliveSession();

        var dev = System.getDeviceSettings();
        var dnd = (dev has :doNotDisturb && dev.doNotDisturb) ? "Y" : "N";
        var vOn = (dev has :vibrateOn && !dev.vibrateOn) ? "N" : "Y";
        var rec = (_staySession != null && _staySession.isRecording()) ? "Y" : "N";
        var memKb = (System.getSystemStats().freeMemory / 1024).toNumber();
        logMsg("ARMED " + _modeLabel + " tgt=" + formatTimeHM(_targetH, _targetMin) + " win=" + _activeWindowMin + "m rem=" + remMin + "m batt=" + _armStartBatt.format("%.0f") + " dnd=" + dnd + " vib=" + vOn + " rec=" + rec + " free=" + memKb + "K");
        tickHaptic();

        // Check if we're already inside the wake window
        if (_activeWindowMin > 0 && remMin <= _activeWindowMin) {
            enterWakeWindow();
            startTimer(5000);
        } else {
            // Ultra-low-power 30s tick until wake window starts (accel stays OFF)
            startTimer(30000);
        }
        WatchUi.requestUpdate();
    }

    function flashArmedStatus() as Void {
        if (_state != STATE_ARMED) { return; }
        var nowSec = Time.now().value();
        var remMin = computeMinutesRemaining();
        _statusFlashText = formatClockNow() + " | -" + formatDurationMin(remMin);
        _statusFlashUntilSec = nowSec + 4;
        WatchUi.requestUpdate();
    }

    function showCancelHint() as Void {
        if (_state != STATE_ARMED) { return; }
        _cancelPromptUntilSec = Time.now().value() + 3;
        WatchUi.requestUpdate();
    }

    function disarmAlarm() as Void {
        if (_state != STATE_ARMED) { return; }
        cleanupActive();
        Storage.setValue("sw_armed_flag", false);
        cancelBackgroundSafetyNet();
        logMsg("DISARMED by user");
        _state = STATE_HOME;
        tickHaptic();
        WatchUi.requestUpdate();
    }

    // --- RINGING & SNOOZE ---

    function snoozeAlarm() as Void {
        if (_state != STATE_RINGING) { return; }
        if (_snoozeCount >= 3) {
            dismissAlarm();
            return;
        }
        _snoozeCount += 1;
        stopTimerOnly();

        var nowSec = Time.now().value();
        var snzMin = store.snoozeMin;
        _isRelativeMode = true;
        _relTargetEpoch = nowSec + (snzMin * 60);
        var tInfo = Gregorian.info(new Time.Moment(_relTargetEpoch), Time.FORMAT_SHORT);
        _targetY = tInfo.year;
        _targetM = tInfo.month as Number;
        _targetD = tInfo.day;
        _targetH = tInfo.hour;
        _targetMin = tInfo.min;
        _activeWindowMin = 0; // Snooze always rings directly at exact snooze time
        _inWakeWindow = false;
        _modeLabel = "Snooze " + _snoozeCount + "/3";
        _state = STATE_ARMED;
        _statusFlashText = "Snoozed " + snzMin + "m";
        _statusFlashUntilSec = nowSec + 4;

        writeHeartbeat(nowSec);
        scheduleBackgroundSafetyNet(snzMin);
        logMsg("SNOOZE #" + _snoozeCount + " for " + snzMin + "m -> " + formatTimeHM(_targetH, _targetMin));
        tickHaptic();
        startTimer(5000);
        WatchUi.requestUpdate();
    }

    function requestDismiss() as Void {
        if (_state != STATE_RINGING) { return; }
        if (store.dismissTarget > 0) {
            _shakeTarget = store.dismissTarget;
            startShakeChallenge();
        } else {
            dismissAlarm();
        }
    }

    private function startShakeChallenge() as Void {
        stopTimerOnly();
        _state = STATE_SHAKE;
        _shakeCount = 0;
        _shakeCooldownSamples = 0;
        _shakePeakLog = 0;
        _shakeEscapeCount = 0;
        _shakeEscapeLastSec = 0;

        startShakeListener();
        startTimer(2000);
        fireRingPulse();
        logMsg("Shake challenge started (target=" + _shakeTarget + ")");
        WatchUi.requestUpdate();
    }

    private function startShakeListener() as Void {
        if (_shakeListenerOn) { return; }
        var rates = [10, 25, 5] as Array<Number>;
        for (var i = 0; i < rates.size(); i++) {
            var options = {
                :period => 1,
                :accelerometer => {
                    :enabled => true,
                    :sampleRate => rates[i]
                }
            };
            try {
                Sensor.registerSensorDataListener(method(:onShakeData), options);
                _shakeListenerOn = true;
                return;
            } catch (e) {}
        }
        logMsg("Shake listener failed; falling back to normal dismiss");
        dismissAlarm();
    }

    private function stopShakeListener() as Void {
        if (_shakeListenerOn) {
            try {
                Sensor.unregisterSensorDataListener();
            } catch (e) {}
            _shakeListenerOn = false;
        }
    }

    function onShakeData(sensorData as Sensor.SensorData) as Void {
        if (_state != STATE_SHAKE) { return; }
        if (!(sensorData has :accelerometerData) || sensorData.accelerometerData == null) {
            return;
        }
        var ad = sensorData.accelerometerData as Sensor.AccelerometerData;
        var xs = ad.x;
        var ys = ad.y;
        var zs = ad.z;
        if (xs == null || ys == null || zs == null) { return; }
        var n = xs.size();
        if (n < 5 || ys.size() < n || zs.size() < n) { return; }

        // 3-sample moving average low-pass filter to reject vibration-motor buzz (~150-200 Hz)
        var smLen = n - 2;
        var sx = new Array<Number>[smLen];
        var sy = new Array<Number>[smLen];
        var sz = new Array<Number>[smLen];
        for (var i = 1; i < n - 1; i++) {
            var idx = i - 1;
            sx[idx] = ((xs[i - 1] + xs[i] + xs[i + 1]) / 3).toNumber();
            sy[idx] = ((ys[i - 1] + ys[i] + ys[i + 1]) / 3).toNumber();
            sz[idx] = ((zs[i - 1] + zs[i] + zs[i + 1]) / 3).toNumber();
        }

        var added = 0;
        for (var k = 2; k < smLen; k++) {
            if (_shakeCooldownSamples > 0) {
                _shakeCooldownSamples -= 1;
                continue;
            }
            var dx = sx[k] - sx[k - 2];
            var dy = sy[k] - sy[k - 2];
            var dz = sz[k] - sz[k - 2];
            var swing = (dx < 0 ? -dx : dx) + (dy < 0 ? -dy : dy) + (dz < 0 ? -dz : dz);
            if (swing > _shakePeakLog) {
                _shakePeakLog = swing;
            }
            if (swing >= 2200) {
                _shakeCount += 1;
                _shakeCooldownSamples = 3;
                added += 1;
                if (_shakeCount >= _shakeTarget) {
                    break;
                }
            }
        }

        if (added > 0) {
            if (_shakeCount >= _shakeTarget) {
                stopShakeListener();
                if (Attention has :vibrate) {
                    Attention.vibrate([new Attention.VibeProfile(100, 120)] as Array<Attention.VibeProfile>);
                }
                logMsg("Shake done! maxSwing=" + _shakePeakLog);
                dismissAlarm();
                return;
            }
            WatchUi.requestUpdate();
        }
    }

    function handleShakeEscapePress() as Void {
        if (_state != STATE_SHAKE) { return; }
        var nowSec = Time.now().value();
        if (_shakeEscapeLastSec > 0 && (nowSec - _shakeEscapeLastSec) <= 4) {
            _shakeEscapeCount += 1;
        } else {
            _shakeEscapeCount = 1;
        }
        _shakeEscapeLastSec = nowSec;
        if (_shakeEscapeCount >= 5) {
            logMsg("Shake emergency escape maxSwing=" + _shakePeakLog);
            dismissAlarm();
        }
    }

    function dismissAlarm() as Void {
        if (_state != STATE_RINGING && _state != STATE_SHAKE) { return; }
        cleanupActive();
        Storage.setValue("sw_armed_flag", false);
        cancelBackgroundSafetyNet();

        var endBatt = System.getSystemStats().battery;
        var battUsed = _armStartBatt - endBatt;
        if (battUsed < 0.0) { battUsed = 0.0; }

        var earlyStr = (_wakeEarlyMin > 0) ? (_wakeEarlyMin.toString() + "m early") : "On time";
        _sumTitle = _wakeTimeStr + " (" + earlyStr + ")";
        _sumLine1 = _wakeReason;
        _sumLine2 = "Batt: -" + battUsed.format("%.0f") + "% | Acc:" + detector.accelBatches;
        if (detector.baselineHr != null) {
            _sumLine3 = "HR base:" + (detector.baselineHr as Number) + " now:" + (detector.latestHr != null ? (detector.latestHr as Number).toString() : "--");
        } else {
            _sumLine3 = "Tap or press btn";
        }

        store.saveSummary(_sumTitle, _sumLine1, _sumLine2);
        logMsg("DISMISSED " + _sumTitle + " | " + _sumLine1 + " | " + _sumLine2);

        _state = STATE_SUMMARY;
        tickHaptic();
        WatchUi.requestUpdate();
    }

    function closeSummary() as Void {
        if (_state != STATE_SUMMARY) { return; }
        _state = STATE_HOME;
        WatchUi.requestUpdate();
    }

    function handleAppStop() as Void {
        var wasActive = (_state == STATE_ARMED || _state == STATE_RINGING || _state == STATE_SHAKE);
        if (wasActive) {
            logMsg("onStop while active! state=" + _state + " batt=" + System.getSystemStats().battery.format("%.0f"));
        }
        cleanupActive();
    }

    // --- TIMER LOOP ---

    function onTick() as Void {
        var nowSec = Time.now().value();

        if (_state == STATE_ARMED) {
            writeHeartbeat(nowSec);
            if ((nowSec - _lastLogHbSec) >= 1800) {
                _lastLogHbSec = nowSec;
                var st = System.getSystemStats();
                var rec = (_staySession != null && _staySession.isRecording()) ? "Y" : "N";
                logMsg("HB batt=" + st.battery.format("%.0f") + " rem=" + computeMinutesRemaining() + "m rec=" + rec + " free=" + (st.freeMemory / 1024).toNumber() + "K");
            }
            var remSec = computeSecondsRemaining();
            var remMin = ((remSec + 59) / 60).toNumber();

            // Hard deadline reached -> ALWAYS ring unconditionally
            if (remSec <= 0) {
                triggerRinging("Deadline", 0, nowSec);
                return;
            }

            // Enter smart wake window when inside activeWindowMin
            if (_activeWindowMin > 0 && !_inWakeWindow && remSec <= (_activeWindowMin * 60)) {
                enterWakeWindow();
                if (_timerMs != 5000) {
                    startTimer(5000);
                }
                WatchUi.requestUpdate();
            }

            // Evaluate light sleep while inside wake window
            if (_inWakeWindow && _activeWindowMin > 0) {
                var winSec = (_activeWindowMin * 60).toFloat();
                var progress = 1.0 - (remSec.toFloat() / winSec);
                if (progress < 0.0) { progress = 0.0; }
                if (progress > 1.0) { progress = 1.0; }

                var reason = detector.evaluate(progress, nowSec);
                if (reason != null) {
                    logMsg(detector.consumeWindowTrace(progress));
                    logMsg("SMART TRIGGER: " + reason + " rem=" + remMin + "m");
                    triggerRinging(reason, remMin, nowSec);
                    return;
                }
                if (_lastWinLogSec == 0 || (nowSec - _lastWinLogSec) >= 120) {
                    _lastWinLogSec = nowSec;
                    logMsg(detector.consumeWindowTrace(progress));
                }
            } else if (!_inWakeWindow && remSec <= 90 && _timerMs > 5000) {
                // Tighten timer just before exact deadline or window entry
                startTimer(5000);
            }

            // Clear temporary prompts without doing needless periodic redraws
            if (_cancelPromptUntilSec > 0 && nowSec > _cancelPromptUntilSec) {
                _cancelPromptUntilSec = 0;
                WatchUi.requestUpdate();
            } else if (_statusFlashUntilSec > 0 && nowSec > _statusFlashUntilSec) {
                _statusFlashUntilSec = 0;
                WatchUi.requestUpdate();
            }
        } else if (_state == STATE_RINGING) {
            // Auto-stop after 15 minutes unanswered (nightstand protection)
            if ((nowSec - _ringStartSec) >= 900) {
                _wakeReason = _wakeReason + " (Timeout)";
                dismissAlarm();
                return;
            }
            fireRingPulse();
            WatchUi.requestUpdate();
        } else if (_state == STATE_SHAKE) {
            if ((nowSec - _ringStartSec) >= 900) {
                _wakeReason = _wakeReason + " (Timeout)";
                dismissAlarm();
                return;
            }
            // Keep continuous Jackhammer buzzing until all 30 shakes are completed
            fireRingPulse();
            WatchUi.requestUpdate();
        }
    }

    private function enterWakeWindow() as Void {
        _inWakeWindow = true;
        detector.start(store.sensitivity);
    }

    private function triggerRinging(reason as String, earlyMin as Number, nowSec as Number) as Void {
        detector.stop();
        _inWakeWindow = false;
        _state = STATE_RINGING;
        _wakeReason = reason;
        _wakeEarlyMin = earlyMin;
        _wakeTimeStr = formatClockNow();
        _ringStartSec = nowSec;
        _ringPulses = 0;

        logMsg("RINGING at " + _wakeTimeStr + " reason=" + reason + " early=" + earlyMin + "m");
        startTimer(2000);
        fireRingPulse();
        WatchUi.requestUpdate();
    }

    private function fireRingPulse() as Void {
        _ringPulses += 1;
        var duty = 100;
        if (store.vibeStyle == 1 && _snoozeCount == 0 && _ringPulses <= 2) {
            // Ramp mode: 75% on first 2 pulses of initial wake, then 100% jackhammer
            duty = 75;
        }

        try {
            if (Attention has :backlight) {
                Attention.backlight(1.0);
            }
        } catch (e) {}

        if (Attention has :vibrate) {
            // Staccato jackhammer (7 entries <= Garmin's 8-entry max); relentless after 15s or >= 2 snoozes
            if (_ringPulses >= 7 || _snoozeCount >= 2) {
                Attention.vibrate([
                    new Attention.VibeProfile(100, 300),
                    new Attention.VibeProfile(0, 70),
                    new Attention.VibeProfile(100, 300),
                    new Attention.VibeProfile(0, 70),
                    new Attention.VibeProfile(100, 300),
                    new Attention.VibeProfile(0, 70),
                    new Attention.VibeProfile(100, 750)
                ] as Array<Attention.VibeProfile>);
            } else {
                Attention.vibrate([
                    new Attention.VibeProfile(duty, 220),
                    new Attention.VibeProfile(0, 80),
                    new Attention.VibeProfile(duty, 220),
                    new Attention.VibeProfile(0, 80),
                    new Attention.VibeProfile(duty, 220),
                    new Attention.VibeProfile(0, 80),
                    new Attention.VibeProfile(duty, 680)
                ] as Array<Attention.VibeProfile>);
            }
        }
    }

    // --- HELPERS ---

    private function computeSecondsRemaining() as Number {
        var nowMom = Time.now();
        if (_isRelativeMode) {
            return _relTargetEpoch - nowMom.value();
        }
        var cur = Gregorian.info(nowMom, Time.FORMAT_SHORT);
        var curDateKey = (cur.year * 10000) + ((cur.month as Number) * 100) + cur.day;
        var tgtDateKey = (_targetY * 10000) + (_targetM * 100) + _targetD;
        var curSecOfDay = (cur.hour * 3600) + (cur.min * 60) + cur.sec;
        var tgtSecOfDay = (_targetH * 3600) + (_targetMin * 60);

        if (curDateKey > tgtDateKey) {
            return 0;
        } else if (curDateKey == tgtDateKey) {
            return tgtSecOfDay - curSecOfDay;
        } else {
            // Target is tomorrow in local wall-clock time
            return (86400 - curSecOfDay) + tgtSecOfDay;
        }
    }

    private function computeMinutesRemaining() as Number {
        var s = computeSecondsRemaining();
        if (s <= 0) { return 0; }
        return ((s + 59) / 60).toNumber();
    }

    private function writeHeartbeat(nowSec as Number) as Void {
        Storage.setValue("sw_fg_alive_sec", nowSec);
        Storage.setValue("sw_fg_alive_str", formatClockNow());
    }

    private function scheduleBackgroundSafetyNet(remMin as Number) as Void {
        if (!(Toybox has :Background)) {
            return;
        }
        try {
            // Connect IQ requires temporal event >= 5 minutes in the future
            var delaySec = remMin * 60;
            if (delaySec < 310) {
                return;
            }
            Background.registerForTemporalEvent(Time.now().add(new Time.Duration(delaySec)));
        } catch (e) {
            System.println("[SW] bg register skipped");
        }
    }

    private function cancelBackgroundSafetyNet() as Void {
        if (!(Toybox has :Background)) {
            return;
        }
        try {
            Background.deleteTemporalEvent();
        } catch (e) {}
    }

    private function startTimer(ms as Number) as Void {
        stopTimerOnly();
        _timerMs = ms;
        var t = new Timer.Timer();
        t.start(method(:onTick), ms, true);
        _timer = t;
    }

    private function stopTimerOnly() as Void {
        if (_timer != null) {
            _timer.stop();
            _timer = null;
        }
    }

    private function cleanupActive() as Void {
        detector.stop();
        stopShakeListener();
        stopTimerOnly();
        stopStayAliveSession();
    }

    private function startStayAliveSession() as Void {
        if (!store.stayAlive || _staySession != null) {
            return;
        }
        if (Toybox has :ActivityRecording) {
            try {
                var s = ActivityRecording.createSession({
                    :name => "SmartWake",
                    :sport => Activity.SPORT_GENERIC,
                    :subSport => Activity.SUB_SPORT_GENERIC
                });
                if (s != null) {
                    s.start();
                    _staySession = s;
                    logMsg("StayAlive session started (no-GPS, will discard)");
                }
            } catch (e) {
                logMsg("StayAlive session err");
            }
        }
    }

    private function stopStayAliveSession() as Void {
        if (_staySession != null) {
            try {
                if (_staySession.isRecording()) {
                    _staySession.stop();
                }
                _staySession.discard();
                logMsg("StayAlive session discarded");
            } catch (e) {
                logMsg("StayAlive discard err");
            }
            _staySession = null;
        }
    }

    private function logMsg(msg as String) as Void {
        var c = Gregorian.info(Time.now(), Time.FORMAT_SHORT);
        var ts = c.hour.format("%02d") + ":" + c.min.format("%02d") + ":" + c.sec.format("%02d");
        System.println("[SW " + ts + "] " + msg);
    }

    private function tickHaptic() as Void {
        if (Attention has :vibrate) {
            Attention.vibrate([new Attention.VibeProfile(50, 25)] as Array<Attention.VibeProfile>);
        }
    }

    private function computePreviewMinutesRemaining(targetTotalMin as Number) as Number {
        var cur = Gregorian.info(Time.now(), Time.FORMAT_SHORT);
        var curTotal = (cur.hour * 60) + cur.min;
        if (targetTotalMin <= curTotal) {
            return (1440 - curTotal) + targetTotalMin;
        }
        return targetTotalMin - curTotal;
    }

    private function formatClockNow() as String {
        var c = Gregorian.info(Time.now(), Time.FORMAT_SHORT);
        return formatTimeHM(c.hour, c.min);
    }

    private function formatTimeHM(h24 as Number, m as Number) as String {
        var dev = System.getDeviceSettings();
        if (dev.is24Hour) {
            return h24.format("%02d") + ":" + m.format("%02d");
        }
        var suffix = (h24 >= 12) ? "PM" : "AM";
        var h12 = h24 % 12;
        if (h12 == 0) { h12 = 12; }
        return h12.toString() + ":" + m.format("%02d") + " " + suffix;
    }

    private function formatShortHM(totalMin as Number) as String {
        var h24 = (totalMin / 60).toNumber();
        var m = totalMin % 60;
        var dev = System.getDeviceSettings();
        if (dev.is24Hour) {
            return h24.format("%02d") + ":" + m.format("%02d");
        }
        var h12 = h24 % 12;
        if (h12 == 0) { h12 = 12; }
        var p = (h24 >= 12) ? "p" : "a";
        return h12.toString() + ":" + m.format("%02d") + p;
    }

    private function formatDurationMin(mins as Number) as String {
        var h = (mins / 60).toNumber();
        var m = mins % 60;
        if (h > 0) {
            return h.toString() + "h " + m.format("%02d") + "m";
        }
        return m.toString() + "m";
    }

    // --- RENDERING (390x390 Round AMOLED) ---

    function onUpdate(dc as Dc) as Void {
        var w = dc.getWidth();
        var h = dc.getHeight();
        var cx = w / 2;

        dc.setColor(Graphics.COLOR_BLACK, Graphics.COLOR_BLACK);
        dc.clear();

        if (_state == STATE_HOME) {
            drawHome(dc, w, h, cx);
        } else if (_state == STATE_EDIT) {
            drawEditor(dc, w, h, cx);
        } else if (_state == STATE_ARMED) {
            drawArmed(dc, w, h, cx);
        } else if (_state == STATE_RINGING) {
            drawRinging(dc, w, h, cx);
        } else if (_state == STATE_SHAKE) {
            drawShake(dc, w, h, cx);
        } else {
            drawSummary(dc, w, h, cx);
        }
    }

    private function drawHome(dc as Dc, w as Number, h as Number, cx as Number) as Void {
        var stats = System.getSystemStats();
        var batt = stats.battery.toNumber();
        var dev = System.getDeviceSettings();
        var vibeOn = (dev has :vibrateOn) ? dev.vibrateOn : true;

        // Top warning or status bar (y=28, chord ~200px)
        if (!vibeOn) {
            dc.setColor(Graphics.COLOR_RED, Graphics.COLOR_TRANSPARENT);
            dc.drawText(cx, 28, Graphics.FONT_XTINY, "VIBE IS OFF!", Graphics.TEXT_JUSTIFY_CENTER);
        } else if (_osRecoveredMsg != null) {
            dc.setColor(Graphics.COLOR_ORANGE, Graphics.COLOR_TRANSPARENT);
            dc.drawText(cx, 28, Graphics.FONT_XTINY, _osRecoveredMsg as String, Graphics.TEXT_JUSTIFY_CENTER);
        } else if (batt < 20) {
            dc.setColor(Graphics.COLOR_ORANGE, Graphics.COLOR_TRANSPARENT);
            dc.drawText(cx, 28, Graphics.FONT_XTINY, "LOW BATT " + batt + "%", Graphics.TEXT_JUSTIFY_CENTER);
        } else {
            dc.setColor(Graphics.COLOR_LT_GRAY, Graphics.COLOR_TRANSPARENT);
            dc.drawText(cx, 28, Graphics.FONT_XTINY, formatClockNow() + " | " + batt + "%", Graphics.TEXT_JUSTIFY_CENTER);
        }

        // Crisp round bezel accent when Smart Window is active
        if (store.windowMin > 0) {
            dc.setPenWidth(4);
            dc.setColor(0x0369A1, Graphics.COLOR_TRANSPARENT);
            dc.drawArc(cx, h / 2, 190, Graphics.ARC_CLOCKWISE, 130, 50);
            dc.setPenWidth(1);
        }

        // 3 Preset Pills (y: 62..102, total width 258px fits inside 285px chord)
        var pillW = 82;
        var gap = 6;
        var startX = cx - ((pillW * 3 + gap * 2) / 2);
        for (var i = 0; i < 3; i++) {
            var px = startX + (i * (pillW + gap));
            var isSel = (i == store.activePreset);
            dc.setColor(isSel ? 0x0284C7 : 0x1E293B, Graphics.COLOR_TRANSPARENT);
            dc.fillRoundedRectangle(px, 62, pillW, 40, 16);
            dc.setColor(isSel ? Graphics.COLOR_WHITE : Graphics.COLOR_LT_GRAY, Graphics.COLOR_TRANSPARENT);
            dc.drawText(px + (pillW / 2), 69, Graphics.FONT_XTINY, formatShortHM(store.presetMins[i]), Graphics.TEXT_JUSTIFY_CENTER);
        }

        // Giant Alarm Time (tap y: 106..196 to edit)
        // Note: FONT_NUMBER_MEDIUM only has digits/colon, so draw AM/PM in FONT_XTINY!
        var activeMin = store.getActiveMinutes();
        var ah = (activeMin / 60).toNumber();
        var am = activeMin % 60;
        var numStr = "";
        var ampmStr = "";
        if (dev.is24Hour) {
            numStr = ah.format("%02d") + ":" + am.format("%02d");
        } else {
            var h12 = ah % 12;
            if (h12 == 0) { h12 = 12; }
            numStr = h12.toString() + ":" + am.format("%02d");
            ampmStr = (ah >= 12) ? "PM" : "AM";
        }
        dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);
        if (dev.is24Hour) {
            dc.drawText(cx, 110, Graphics.FONT_NUMBER_MEDIUM, numStr, Graphics.TEXT_JUSTIFY_CENTER);
        } else {
            dc.drawText(cx - 18, 110, Graphics.FONT_NUMBER_MEDIUM, numStr, Graphics.TEXT_JUSTIFY_CENTER);
            dc.setColor(0x7DD3FC, Graphics.COLOR_TRANSPARENT);
            dc.drawText(cx + 84, 134, Graphics.FONT_SMALL, ampmStr, Graphics.TEXT_JUSTIFY_LEFT);
        }

        // Window pill (tap y: 196..244 to cycle 30m/20m/15m/Exact)
        var winLabel = "Exact Alarm (0m)";
        if (store.windowMin > 0) {
            var winStart = SmartWakeStore.clampDayMin(activeMin - store.windowMin);
            winLabel = "Win " + formatShortHM(winStart) + " (" + store.windowMin + "m)";
        }
        dc.setColor(0x1E293B, Graphics.COLOR_TRANSPARENT);
        dc.fillRoundedRectangle(cx - 126, 198, 252, 42, 18);
        dc.setColor(0x7DD3FC, Graphics.COLOR_TRANSPARENT);
        dc.drawText(cx, 206, Graphics.FONT_XTINY, winLabel, Graphics.TEXT_JUSTIFY_CENTER);

        // Giant START SLEEP button with live sleep-duration preview (y: 254..328)
        var previewMin = computePreviewMinutesRemaining(activeMin);
        dc.setColor(0x15803D, Graphics.COLOR_TRANSPARENT);
        dc.fillRoundedRectangle(cx - 125, 254, 250, 74, 30);
        dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);
        dc.drawText(cx, 260, Graphics.FONT_SMALL, "START SLEEP", Graphics.TEXT_JUSTIFY_CENTER);
        dc.setColor(0xBBF7D0, Graphics.COLOR_TRANSPARENT);
        dc.drawText(cx, 296, Graphics.FONT_XTINY, formatDurationMin(previewMin) + " sleep", Graphics.TEXT_JUSTIFY_CENTER);

        // Subtle footer hint for Menu2 (y=338, chord ~258px)
        dc.setColor(Graphics.COLOR_DK_GRAY, Graphics.COLOR_TRANSPARENT);
        dc.drawText(cx, 338, Graphics.FONT_XTINY, "Swipe up: Options", Graphics.TEXT_JUSTIFY_CENTER);
    }

    private function drawEditor(dc as Dc, w as Number, h as Number, cx as Number) as Void {
        dc.setColor(Graphics.COLOR_LT_GRAY, Graphics.COLOR_TRANSPARENT);
        dc.drawText(cx, 24, Graphics.FONT_XTINY, "SET ALARM", Graphics.TEXT_JUSTIFY_CENTER);

        var leftX = cx - 68;
        var rightX = cx + 68;

        // Giant + buttons (y: 60..118, total width 240px fits inside 282px chord)
        dc.setColor(0x1E293B, Graphics.COLOR_TRANSPARENT);
        dc.fillRoundedRectangle(leftX - 52, 60, 104, 58, 20);
        dc.fillRoundedRectangle(rightX - 52, 60, 104, 58, 20);
        dc.setColor(0x38BDF8, Graphics.COLOR_TRANSPARENT);
        dc.drawText(leftX, 68, Graphics.FONT_MEDIUM, "+", Graphics.TEXT_JUSTIFY_CENTER);
        dc.drawText(rightX, 68, Graphics.FONT_MEDIUM, "+", Graphics.TEXT_JUSTIFY_CENTER);

        // Current edit time (y: 126..196)
        var dev = System.getDeviceSettings();
        var hDisp = _editHour;
        var ampm = "";
        if (!dev.is24Hour) {
            ampm = (_editHour >= 12) ? "PM" : "AM";
            hDisp = _editHour % 12;
            if (hDisp == 0) { hDisp = 12; }
        }
        dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);
        dc.drawText(leftX, 128, Graphics.FONT_NUMBER_MEDIUM, hDisp.format("%02d"), Graphics.TEXT_JUSTIFY_CENTER);
        dc.drawText(cx, 128, Graphics.FONT_NUMBER_MEDIUM, ":", Graphics.TEXT_JUSTIFY_CENTER);
        dc.drawText(rightX, 128, Graphics.FONT_NUMBER_MEDIUM, _editMin.format("%02d"), Graphics.TEXT_JUSTIFY_CENTER);
        if (!dev.is24Hour) {
            dc.setColor(0x7DD3FC, Graphics.COLOR_TRANSPARENT);
            dc.drawText(cx, 198, Graphics.FONT_XTINY, ampm, Graphics.TEXT_JUSTIFY_CENTER);
        }

        // Giant - buttons (y: 226..284)
        dc.setColor(0x1E293B, Graphics.COLOR_TRANSPARENT);
        dc.fillRoundedRectangle(leftX - 52, 226, 104, 58, 20);
        dc.fillRoundedRectangle(rightX - 52, 226, 104, 58, 20);
        dc.setColor(0x38BDF8, Graphics.COLOR_TRANSPARENT);
        dc.drawText(leftX, 232, Graphics.FONT_MEDIUM, "-", Graphics.TEXT_JUSTIFY_CENTER);
        dc.drawText(rightX, 232, Graphics.FONT_MEDIUM, "-", Graphics.TEXT_JUSTIFY_CENTER);

        // Giant SAVE button (y: 298..354, width 200px fits inside 220px chord)
        dc.setColor(0x15803D, Graphics.COLOR_TRANSPARENT);
        dc.fillRoundedRectangle(cx - 100, 298, 200, 56, 24);
        dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);
        dc.drawText(cx, 310, Graphics.FONT_SMALL, "SAVE", Graphics.TEXT_JUSTIFY_CENTER);
    }

    private function drawArmed(dc as Dc, w as Number, h as Number, cx as Number) as Void {
        // Ultra-dim night screen on pure black AMOLED — never looks dead when checked!
        var nowSec = Time.now().value();
        var titleColor = _inWakeWindow ? 0xB45309 : 0x991B1B;
        var titleText = _inWakeWindow ? "WAKE WINDOW" : "ARMED";

        dc.setColor(titleColor, Graphics.COLOR_TRANSPARENT);
        dc.drawText(cx, 72, Graphics.FONT_SMALL, titleText, Graphics.TEXT_JUSTIFY_CENTER);

        // Target wake window (dim slate — readable in the dark, zero glare)
        dc.setColor(0x64748B, Graphics.COLOR_TRANSPARENT);
        var tgtStr = formatTimeHM(_targetH, _targetMin);
        if (_activeWindowMin > 0) {
            var winStart = SmartWakeStore.clampDayMin((_targetH * 60) + _targetMin - _activeWindowMin);
            dc.drawText(cx, 134, Graphics.FONT_MEDIUM, formatShortHM(winStart) + " - " + tgtStr, Graphics.TEXT_JUSTIFY_CENTER);
        } else {
            dc.drawText(cx, 134, Graphics.FONT_MEDIUM, tgtStr, Graphics.TEXT_JUSTIFY_CENTER);
        }

        // Dynamic prompt line (cancel confirm or tap-to-check flash)
        if (_cancelPromptUntilSec > 0 && nowSec <= _cancelPromptUntilSec) {
            dc.setColor(0xEF4444, Graphics.COLOR_TRANSPARENT);
            dc.drawText(cx, 210, Graphics.FONT_XTINY, "Press Back again to cancel", Graphics.TEXT_JUSTIFY_CENTER);
        } else if (_statusFlashUntilSec > 0 && nowSec <= _statusFlashUntilSec) {
            dc.setColor(0x94A3B8, Graphics.COLOR_TRANSPARENT);
            dc.drawText(cx, 210, Graphics.FONT_XTINY, _statusFlashText, Graphics.TEXT_JUSTIFY_CENTER);
        } else {
            dc.setColor(0x475569, Graphics.COLOR_TRANSPARENT);
            dc.drawText(cx, 210, Graphics.FONT_XTINY, _modeLabel, Graphics.TEXT_JUSTIFY_CENTER);
        }

        dc.setColor(0x334155, Graphics.COLOR_TRANSPARENT);
        dc.drawText(cx, 272, Graphics.FONT_XTINY, "Hold top -> Lock screen", Graphics.TEXT_JUSTIFY_CENTER);
        dc.drawText(cx, 304, Graphics.FONT_XTINY, "2x Back to cancel", Graphics.TEXT_JUSTIFY_CENTER);
    }

    private function drawRinging(dc as Dc, w as Number, h as Number, cx as Number) as Void {
        // Giant Top Half: SNOOZE
        dc.setColor(0x1D4ED8, Graphics.COLOR_TRANSPARENT);
        dc.fillRectangle(0, 0, w, (h / 2) - 4);
        dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);
        var snzTitle = (_snoozeCount < 3) ? ("SNOOZE " + store.snoozeMin + "m") : "LAST RING";
        dc.drawText(cx, 54, Graphics.FONT_MEDIUM, snzTitle, Graphics.TEXT_JUSTIFY_CENTER);
        dc.drawText(cx, 114, Graphics.FONT_XTINY, "Top btn or tap  (" + _wakeTimeStr + ")", Graphics.TEXT_JUSTIFY_CENTER);

        // Giant Bottom Half: I'M AWAKE
        dc.setColor(0x15803D, Graphics.COLOR_TRANSPARENT);
        dc.fillRectangle(0, (h / 2) + 4, w, (h / 2) - 4);
        dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);
        dc.drawText(cx, (h / 2) + 40, Graphics.FONT_MEDIUM, "I'M AWAKE", Graphics.TEXT_JUSTIFY_CENTER);
        var dismHint = (store.dismissTarget > 0) ? ("Bottom btn (Shake " + store.dismissTarget + "x)") : "Bottom btn or tap";
        dc.drawText(cx, (h / 2) + 102, Graphics.FONT_XTINY, dismHint, Graphics.TEXT_JUSTIFY_CENTER);

        // Pulsing outer bezel ring so ringing is unmistakable in a dark room
        dc.setPenWidth(6);
        dc.setColor((_ringPulses % 2 == 0) ? Graphics.COLOR_WHITE : Graphics.COLOR_YELLOW, Graphics.COLOR_TRANSPARENT);
        dc.drawCircle(cx, h / 2, 190);
        dc.setPenWidth(1);
    }

    private function drawShake(dc as Dc, w as Number, h as Number, cx as Number) as Void {
        var cy = h / 2;

        // Track background ring
        dc.setPenWidth(14);
        dc.setColor(0x1E293B, Graphics.COLOR_TRANSPARENT);
        dc.drawCircle(cx, cy, 180);

        // Thick green progress arc clockwise from 12 o'clock (90 deg)
        if (_shakeCount > 0) {
            dc.setColor(0x22C55E, Graphics.COLOR_TRANSPARENT);
            if (_shakeCount >= _shakeTarget) {
                dc.drawCircle(cx, cy, 180);
            } else {
                var sweep = (_shakeCount * 360) / _shakeTarget;
                if (sweep > 0) {
                    var endDeg = (90 - sweep + 360) % 360;
                    if (endDeg == 90) { endDeg = 91; }
                    dc.drawArc(cx, cy, 180, Graphics.ARC_CLOCKWISE, 90, endDeg);
                }
            }
        }
        dc.setPenWidth(1);

        dc.setColor(0xFACC15, Graphics.COLOR_TRANSPARENT);
        dc.drawText(cx, 78, Graphics.FONT_SMALL, "SHAKE TO STOP", Graphics.TEXT_JUSTIFY_CENTER);

        // FONT_NUMBER_MEDIUM only supports digits/colon — stack "/ Target" cleanly underneath for 3-digit counts
        dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);
        dc.drawText(cx, 124, Graphics.FONT_NUMBER_MEDIUM, _shakeCount.toString(), Graphics.TEXT_JUSTIFY_CENTER);
        dc.setColor(Graphics.COLOR_LT_GRAY, Graphics.COLOR_TRANSPARENT);
        dc.drawText(cx, 204, Graphics.FONT_SMALL, "/ " + _shakeTarget.toString(), Graphics.TEXT_JUSTIFY_CENTER);

        dc.setColor(0x4ADE80, Graphics.COLOR_TRANSPARENT);
        dc.drawText(cx, 258, Graphics.FONT_XTINY, "Swing watch hard!", Graphics.TEXT_JUSTIFY_CENTER);
    }

    private function drawSummary(dc as Dc, w as Number, h as Number, cx as Number) as Void {
        dc.setColor(0x38BDF8, Graphics.COLOR_TRANSPARENT);
        dc.drawText(cx, 52, Graphics.FONT_SMALL, "GOOD MORNING", Graphics.TEXT_JUSTIFY_CENTER);

        dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);
        dc.drawText(cx, 118, Graphics.FONT_SMALL, _sumTitle, Graphics.TEXT_JUSTIFY_CENTER);

        dc.setColor(0x4ADE80, Graphics.COLOR_TRANSPARENT);
        dc.drawText(cx, 168, Graphics.FONT_XTINY, _sumLine1, Graphics.TEXT_JUSTIFY_CENTER);

        dc.setColor(Graphics.COLOR_LT_GRAY, Graphics.COLOR_TRANSPARENT);
        dc.drawText(cx, 206, Graphics.FONT_XTINY, _sumLine2, Graphics.TEXT_JUSTIFY_CENTER);
        dc.drawText(cx, 242, Graphics.FONT_XTINY, _sumLine3, Graphics.TEXT_JUSTIFY_CENTER);

        dc.setColor(0x475569, Graphics.COLOR_TRANSPARENT);
        dc.drawText(cx, 310, Graphics.FONT_XTINY, "Tap or press btn -> Home", Graphics.TEXT_JUSTIFY_CENTER);
    }
}
