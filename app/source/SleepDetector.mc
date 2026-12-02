import Toybox.Activity;
import Toybox.ActivityMonitor;
import Toybox.Lang;
import Toybox.Sensor;
import Toybox.SensorHistory;
import Toybox.System;
import Toybox.Time;

// Physiology-based light-sleep detector active ONLY during the wake window.
// Uses Garmin's free 3-hour HR + Stress history for overnight baselines,
// plus batched 4-second Sensor.registerSensorDataListener accelerometer data.
class SleepDetector {
    private var _active as Boolean = false;
    private var _sensitivity as Number = 1; // 0=Gentle, 1=Normal, 2=Strict

    // Fixed rolling ring buffer of last 30 four-second motion buckets (= 2 minutes)
    private var _buckets as Array<Number>;
    private var _bucketIdx as Number = 0;
    private var _bucketCount as Number = 0;

    // Diagnostics / baselines
    public var accelBatches as Number = 0;
    public var sampleRateUsed as Number = 0;
    public var baselineHr as Number? = null;
    public var latestHr as Number? = null;
    public var baselineStress as Number? = null;
    public var latestStress as Number? = null;
    public var lastMotionEnergy as Number = 0;
    public var slicePeakEnergy as Number = 0;
    public var lastActiveEpochs as Number = 0;

    private var _lastHistoryPollSec as Number = 0;

    function initialize() {
        _buckets = new Array<Number>[30];
        for (var i = 0; i < 30; i++) {
            _buckets[i] = 0;
        }
    }

    function isActive() as Boolean {
        return _active;
    }

    function start(sensitivity as Number) as Void {
        if (_active) {
            return;
        }
        _sensitivity = sensitivity;
        _bucketIdx = 0;
        _bucketCount = 0;
        accelBatches = 0;
        lastMotionEnergy = 0;
        slicePeakEnergy = 0;
        lastActiveEpochs = 0;
        for (var i = 0; i < 30; i++) {
            _buckets[i] = 0;
        }

        computeOvernightBaselines();
        registerAccelListener();
        _active = true;
        System.println("[SW] Detector ON sr=" + sampleRateUsed + " baseHR=" + optStr(baselineHr) + " baseStr=" + optStr(baselineStress));
    }

    function stop() as Void {
        if (!_active) {
            return;
        }
        try {
            Sensor.unregisterSensorDataListener();
        } catch (e) {
            System.println("[SW] unregisterSensorDataListener err");
        }
        _active = false;
        System.println("[SW] Detector OFF batches=" + accelBatches);
    }

    private function registerAccelListener() as Void {
        var maxSr = 25;
        try {
            if (Sensor has :getMaxSampleRateForSensorType) {
                var r = Sensor.getMaxSampleRateForSensorType(:accelerometer);
                if (r != null && r > 0) {
                    maxSr = r;
                }
            } else if (Sensor has :getMaxSampleRate) {
                var r2 = Sensor.getMaxSampleRate();
                if (r2 != null && r2 > 0) {
                    maxSr = r2;
                }
            }
        } catch (e) {}

        // Try low sample rates first (5 Hz -> 10 Hz -> maxSr) for lowest battery drain
        var candidates = [5, 10, maxSr] as Array<Number>;
        sampleRateUsed = 0;
        for (var i = 0; i < candidates.size(); i++) {
            var sr = candidates[i];
            if (sr > maxSr) {
                sr = maxSr;
            }
            var options = {
                :period => 4,
                :accelerometer => {
                    :enabled => true,
                    :sampleRate => sr
                }
            };
            try {
                Sensor.registerSensorDataListener(method(:onSensorData), options);
                sampleRateUsed = sr;
                return;
            } catch (e) {
                System.println("[SW] accel sr=" + sr + " rejected");
            }
        }
    }

    // Called every 4 seconds by firmware with batched milli-g arrays
    function onSensorData(sensorData as Sensor.SensorData) as Void {
        if (!_active) {
            return;
        }
        if (!(sensorData has :accelerometerData) || sensorData.accelerometerData == null) {
            return;
        }
        var ad = sensorData.accelerometerData as Sensor.AccelerometerData;
        var xs = ad.x;
        var ys = ad.y;
        var zs = ad.z;
        if (xs == null || ys == null || zs == null) {
            return;
        }
        var n = xs.size();
        if (n < 2 || ys.size() < n || zs.size() < n) {
            return;
        }

        // Gravity-independent L1 jerk energy (average step-to-step delta in milli-g)
        var sumDelta = 0;
        for (var i = 1; i < n; i++) {
            sumDelta += absInt(xs[i] - xs[i - 1])
                      + absInt(ys[i] - ys[i - 1])
                      + absInt(zs[i] - zs[i - 1]);
        }
        var avgEnergy = (sumDelta / (n - 1)).toNumber();

        accelBatches += 1;
        lastMotionEnergy = avgEnergy;
        if (avgEnergy > slicePeakEnergy) {
            slicePeakEnergy = avgEnergy;
        }
        _buckets[_bucketIdx] = avgEnergy;
        _bucketIdx = (_bucketIdx + 1) % 30;
        if (_bucketCount < 30) {
            _bucketCount += 1;
        }
    }

    // Evaluate whether current sleep state looks like light sleep.
    // progress: 0.0 (start of window) -> 1.0 (hard deadline)
    // Returns wake reason String if ready to wake, or null to keep sleeping.
    function evaluate(progress as Float, nowSec as Number) as String? {
        if (!_active) {
            return null;
        }

        // Refresh latest HR + Stress from Garmin history every 30s
        if ((nowSec - _lastHistoryPollSec) >= 30) {
            _lastHistoryPollSec = nowSec;
            pollLatestPhysio();
        }

        // Wait at least 3 batches (12s) after window entry to avoid arming/startup noise
        if (accelBatches < 3) {
            return null;
        }

        // Motion energy threshold (milli-g average delta per sample)
        // Rest/deep sleep typically ~8-25 mg; wrist turn/stirring typically ~60-300+ mg
        var baseThresh = 75;
        if (_sensitivity == 0) {
            baseThresh = 55;
        } else if (_sensitivity == 2) {
            baseThresh = 100;
        }

        // Relax threshold slightly as we approach deadline
        var thresh = baseThresh;
        if (progress >= 0.80) {
            thresh = ((baseThresh * 7) / 10).toNumber();
        } else if (progress >= 0.50) {
            thresh = ((baseThresh * 85) / 100).toNumber();
        }

        // Group rolling 2-min buckets into up to 7 distinct 16-sec epochs (4 buckets each)
        var activeEpochs = 0;
        var count = _bucketCount;
        var epochsToCheck = (count / 4).toNumber();
        if (epochsToCheck < 1 && count > 0) {
            epochsToCheck = 1;
        }

        for (var e = 0; e < epochsToCheck; e++) {
            var epochPeak = 0;
            for (var k = 0; k < 4; k++) {
                var offset = (e * 4) + k;
                if (offset >= count) {
                    break;
                }
                var idx = (_bucketIdx - 1 - offset + 30) % 30;
                if (_buckets[idx] > epochPeak) {
                    epochPeak = _buckets[idx];
                }
            }
            if (epochPeak >= thresh) {
                activeEpochs += 1;
            }
        }
        lastActiveEpochs = activeEpochs;

        // Check physiological arousal signals (HR rise / Stress rise) — optional boost, never required
        var hrRise = false;
        if (baselineHr != null && latestHr != null) {
            var hrDelta = (latestHr as Number) - (baselineHr as Number);
            var reqHr = (progress < 0.50) ? 5 : 4;
            if (hrDelta >= reqHr) {
                hrRise = true;
            }
        }
        var stressRise = false;
        if (baselineStress != null && latestStress != null) {
            if (((latestStress as Number) - (baselineStress as Number)) >= 10) {
                stressRise = true;
            }
        }
        var physioUp = hrRise || stressRise;

        // Progressive wake decision
        if (progress < 0.50) {
            // Early window: prevent waking 28 min early on one random rollover
            if (activeEpochs >= 3) {
                return "Light Sleep (Move)";
            }
            if (activeEpochs >= 2 && physioUp) {
                return hrRise ? "Light Sleep (Move+HR)" : "Light Sleep (Move+HRV)";
            }
        } else if (progress < 0.80) {
            // Mid window
            if (activeEpochs >= 2) {
                return "Light Sleep (Move)";
            }
            if (activeEpochs >= 1 && physioUp) {
                return hrRise ? "Light Sleep (Move+HR)" : "Light Sleep (Move+HRV)";
            }
        } else {
            // Final 20% of window (e.g. last 6 min): catch any clear stirring
            if (activeEpochs >= 1) {
                return physioUp ? "Light Sleep (Move+HR)" : "Light Sleep (Move)";
            }
        }

        return null;
    }

    private function computeOvernightBaselines() as Void {
        baselineHr = null;
        baselineStress = null;

        // 3-hour HR history -> 25th percentile resting sleep HR
        var hrVals = [] as Array<Number>;
        if (ActivityMonitor has :getHeartRateHistory) {
            try {
                var hrIt = ActivityMonitor.getHeartRateHistory(new Time.Duration(10800), true);
                if (hrIt != null) {
                    var s = hrIt.next();
                    while (s != null && hrVals.size() < 90) {
                        var hr = s.heartRate;
                        if (hr != null && hr != ActivityMonitor.INVALID_HR_SAMPLE && hr > 30 && hr < 140) {
                            hrVals.add(hr);
                        }
                        s = hrIt.next();
                    }
                }
            } catch (e) {}
        }
        if (hrVals.size() == 0 && (Toybox has :SensorHistory) && (SensorHistory has :getHeartRateHistory)) {
            try {
                var shIt = SensorHistory.getHeartRateHistory({
                    :period => new Time.Duration(10800),
                    :order => SensorHistory.ORDER_NEWEST_FIRST
                });
                if (shIt != null) {
                    var hs = shIt.next();
                    while (hs != null && hrVals.size() < 90) {
                        if (hs.data != null) {
                            var hv = (hs.data as Number or Float).toNumber();
                            if (hv > 30 && hv < 140) {
                                hrVals.add(hv);
                            }
                        }
                        hs = shIt.next();
                    }
                }
            } catch (e) {}
        }
        if (hrVals.size() >= 1) {
            sortNums(hrVals);
            baselineHr = hrVals[(hrVals.size() / 4).toNumber()];
            latestHr = hrVals[hrVals.size() / 2];
        }

        // 3-hour Stress history -> median overnight stress
        if ((Toybox has :SensorHistory) && (SensorHistory has :getStressHistory)) {
            try {
                var stIt = SensorHistory.getStressHistory({
                    :period => new Time.Duration(10800),
                    :order => SensorHistory.ORDER_NEWEST_FIRST
                });
                if (stIt != null) {
                    var svals = [] as Array<Number>;
                    var st = stIt.next();
                    while (st != null && svals.size() < 60) {
                        if (st.data != null) {
                            var v = (st.data as Number or Float).toNumber();
                            if (v >= 0 && v <= 100) {
                                svals.add(v);
                            }
                        }
                        st = stIt.next();
                    }
                    if (svals.size() >= 3) {
                        sortNums(svals);
                        baselineStress = svals[(svals.size() / 2).toNumber()];
                    }
                }
            } catch (e) {}
        }

        pollLatestPhysio();
    }

    private function pollLatestPhysio() as Void {
        var gotHr = false;
        var aInfo = Activity.getActivityInfo();
        if (aInfo != null && aInfo.currentHeartRate != null) {
            var chr = aInfo.currentHeartRate as Number;
            if (chr > 30 && chr < 180) {
                latestHr = chr;
                gotHr = true;
            }
        }
        if (!gotHr && (ActivityMonitor has :getHeartRateHistory)) {
            try {
                var hrIt = ActivityMonitor.getHeartRateHistory(1, true);
                if (hrIt != null) {
                    var s = hrIt.next();
                    if (s != null && s.heartRate != null && s.heartRate != ActivityMonitor.INVALID_HR_SAMPLE) {
                        latestHr = s.heartRate;
                        gotHr = true;
                    }
                }
            } catch (e) {}
        }
        if (!gotHr && (Toybox has :SensorHistory) && (SensorHistory has :getHeartRateHistory)) {
            try {
                var shIt = SensorHistory.getHeartRateHistory({
                    :period => 1,
                    :order => SensorHistory.ORDER_NEWEST_FIRST
                });
                if (shIt != null) {
                    var hs = shIt.next();
                    if (hs != null && hs.data != null) {
                        latestHr = (hs.data as Number or Float).toNumber();
                    }
                }
            } catch (e) {}
        }
        if (baselineHr == null && latestHr != null) {
            baselineHr = latestHr;
        }

        if ((Toybox has :SensorHistory) && (SensorHistory has :getStressHistory)) {
            try {
                var stIt = SensorHistory.getStressHistory({
                    :period => 1,
                    :order => SensorHistory.ORDER_NEWEST_FIRST
                });
                if (stIt != null) {
                    var st = stIt.next();
                    if (st != null && st.data != null) {
                        latestStress = (st.data as Number or Float).toNumber();
                    }
                }
            } catch (e) {}
        }
    }

    private function sortNums(arr as Array<Number>) as Void {
        var n = arr.size();
        for (var i = 1; i < n; i++) {
            var key = arr[i];
            var j = i - 1;
            while (j >= 0 && arr[j] > key) {
                arr[j + 1] = arr[j];
                j -= 1;
            }
            arr[j + 1] = key;
        }
    }

    private function absInt(v as Number) as Number {
        return v < 0 ? -v : v;
    }

    function consumeWindowTrace(progress as Float) as String {
        var pct = (progress * 100.0).toNumber();
        var peak = slicePeakEnergy;
        slicePeakEnergy = 0;
        return "WIN p=" + pct + "% e=" + lastMotionEnergy + " pk=" + peak + " ep=" + lastActiveEpochs
            + " hr=" + optStr(latestHr) + "/" + optStr(baselineHr)
            + " st=" + optStr(latestStress) + "/" + optStr(baselineStress)
            + " b=" + accelBatches;
    }

    private function optStr(v as Number?) as String {
        return v != null ? v.toString() : "--";
    }
}
