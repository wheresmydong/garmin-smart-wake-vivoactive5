import Toybox.Lang;
import Toybox.System;
import Toybox.Time;
import Toybox.WatchUi;

class SmartWakeDelegate extends WatchUi.BehaviorDelegate {
    private var _view as SmartWakeView;
    private var _lastBackPressSec as Number = 0;
    private var _lastTapMs as Number = 0;

    function initialize(view as SmartWakeView) {
        BehaviorDelegate.initialize();
        _view = view;
    }

    function onKey(keyEvent as WatchUi.KeyEvent) as Boolean {
        var key = keyEvent.getKey();
        var state = _view.getState();

        if (key == WatchUi.KEY_ENTER) {
            if (state == SmartWakeView.STATE_HOME) {
                _view.armScheduledAlarm();
                return true;
            } else if (state == SmartWakeView.STATE_EDIT) {
                _view.saveTimeEditor();
                return true;
            } else if (state == SmartWakeView.STATE_ARMED) {
                _view.flashArmedStatus();
                return true;
            } else if (state == SmartWakeView.STATE_RINGING) {
                _view.snoozeAlarm();
                return true;
            } else if (state == SmartWakeView.STATE_SHAKE) {
                return true;
            } else {
                _view.closeSummary();
                return true;
            }
        }

        if (key == WatchUi.KEY_ESC) {
            return handleBack();
        }

        return false;
    }

    function onBack() as Boolean {
        return handleBack();
    }

    function onMenu() as Boolean {
        var state = _view.getState();
        if (state == SmartWakeView.STATE_HOME) {
            pushOptionsMenu();
            return true;
        }
        // Sleep-locked while armed; ignore long-press while ringing so Lock Screen unlock never misfires
        if (state == SmartWakeView.STATE_ARMED) {
            _view.flashArmedStatus();
            return true;
        }
        if (state == SmartWakeView.STATE_RINGING || state == SmartWakeView.STATE_SHAKE) {
            return true;
        }
        return false;
    }

    function onSwipe(swipeEvent as WatchUi.SwipeEvent) as Boolean {
        var state = _view.getState();
        var dir = swipeEvent.getDirection();

        if (state == SmartWakeView.STATE_ARMED) {
            _view.flashArmedStatus();
            return true;
        }
        if (state == SmartWakeView.STATE_RINGING || state == SmartWakeView.STATE_SHAKE) {
            return true;
        }
        if (state == SmartWakeView.STATE_HOME) {
            if (dir == WatchUi.SWIPE_UP) {
                pushOptionsMenu();
                return true;
            } else if (dir == WatchUi.SWIPE_LEFT) {
                _view.cyclePreset(1);
                return true;
            } else if (dir == WatchUi.SWIPE_RIGHT) {
                // Swipe right on Home exits normally if desired, or switches preset
                return false;
            }
        }
        return false;
    }

    function onTap(clickEvent as WatchUi.ClickEvent) as Boolean {
        if (clickEvent.getType() != WatchUi.CLICK_TYPE_TAP) {
            return true;
        }
        var nowMs = System.getTimer();
        if (_lastTapMs > 0 && (nowMs - _lastTapMs) >= 0 && (nowMs - _lastTapMs) < 300) {
            return true;
        }
        _lastTapMs = nowMs;

        var coords = clickEvent.getCoordinates();
        var x = coords[0];
        var y = coords[1];
        var state = _view.getState();

        if (state == SmartWakeView.STATE_HOME) {
            if (y >= 48 && y <= 104) {
                if (x < 142) {
                    _view.selectPreset(0);
                } else if (x < 248) {
                    _view.selectPreset(1);
                } else {
                    _view.selectPreset(2);
                }
                return true;
            } else if (y > 104 && y < 194) {
                _view.openTimeEditor();
                return true;
            } else if (y >= 194 && y < 248) {
                _view.cycleWindow();
                return true;
            } else if (y >= 248 && y <= 340) {
                _view.armScheduledAlarm();
                return true;
            } else if (y > 340) {
                pushOptionsMenu();
                return true;
            }
            return true;
        } else if (state == SmartWakeView.STATE_EDIT) {
            if (y >= 46 && y < 130) {
                if (x < 195) {
                    _view.adjustEditHour(1);
                } else {
                    _view.adjustEditMin(5);
                }
                return true;
            } else if (y >= 216 && y < 294) {
                if (x < 195) {
                    _view.adjustEditHour(-1);
                } else {
                    _view.adjustEditMin(-5);
                }
                return true;
            } else if (y >= 294) {
                _view.saveTimeEditor();
                return true;
            } else if (y >= 130 && y < 216 && x >= 195) {
                // Tap minute digits directly for +1 min fine adjustment
                _view.adjustEditMin(1);
                return true;
            }
            return true;
        } else if (state == SmartWakeView.STATE_ARMED) {
            _view.flashArmedStatus();
            return true;
        } else if (state == SmartWakeView.STATE_RINGING) {
            if (y < 195) {
                _view.snoozeAlarm();
            } else {
                _view.requestDismiss();
            }
            return true;
        } else if (state == SmartWakeView.STATE_SHAKE) {
            return true;
        } else {
            _view.closeSummary();
            return true;
        }
    }

    private function handleBack() as Boolean {
        var state = _view.getState();
        if (state == SmartWakeView.STATE_HOME) {
            return false; // Normal exit
        } else if (state == SmartWakeView.STATE_EDIT) {
            _view.cancelTimeEditor();
            return true;
        } else if (state == SmartWakeView.STATE_ARMED) {
            var nowSec = Time.now().value();
            if ((nowSec - _lastBackPressSec) <= 2) {
                _lastBackPressSec = 0;
                _view.disarmAlarm();
            } else {
                _lastBackPressSec = nowSec;
                _view.showCancelHint();
            }
            return true;
        } else if (state == SmartWakeView.STATE_RINGING) {
            _view.requestDismiss();
            return true;
        } else if (state == SmartWakeView.STATE_SHAKE) {
            _view.handleShakeEscapePress();
            return true;
        } else {
            _view.closeSummary();
            return true;
        }
    }

    private function pushOptionsMenu() as Void {
        var menu = new WatchUi.Menu2({:title => "Smart Wake"});
        menu.addItem(new WatchUi.MenuItem("^ Back to Alarm", "Return to alarm page", :backHome, {}));
        menu.addItem(new WatchUi.MenuItem("Quick Test (2m)", "1m smart window + accel", :test2, {}));
        menu.addItem(new WatchUi.MenuItem("Power Nap (20m)", "Exact 20 min alarm", :nap20, {}));
        menu.addItem(new WatchUi.MenuItem("Full Nap (90m)", "15 min smart window", :nap90, {}));
        menu.addItem(new WatchUi.MenuItem("6h Cycle (30m win)", "4 sleep cycles", :cycle6, {}));
        menu.addItem(new WatchUi.MenuItem("7.5h Cycle (30m win)", "5 sleep cycles", :cycle75, {}));
        menu.addItem(new WatchUi.MenuItem("Test Vibration", "Feel jackhammer buzz now", :testvibe, {}));
        menu.addItem(new WatchUi.MenuItem("Dismiss Mode", _view.store.getDismissModeLabel(), :dismiss, {}));
        menu.addItem(new WatchUi.MenuItem("Snooze Length", _view.store.snoozeMin.toString() + " min", :snooze, {}));
        menu.addItem(new WatchUi.MenuItem("Sensitivity", _view.store.getSensitivityLabel(), :sens, {}));
        menu.addItem(new WatchUi.MenuItem("Vibration Style", _view.store.getVibeStyleLabel(), :vibe, {}));
        menu.addItem(new WatchUi.MenuItem("Stay-Alive Mode", _view.store.getStayAliveLabel(), :stay, {}));
        menu.addItem(new WatchUi.MenuItem("Last Wake Report", _view.store.lastSummaryTitle, :report, {}));
        menu.addItem(new WatchUi.MenuItem("Wake History (5)", _view.store.history.size().toString() + " saved", :history, {}));
        WatchUi.pushView(menu, new SmartWakeMenuDelegate(_view), WatchUi.SLIDE_UP);
    }
}

class SmartWakeMenuDelegate extends WatchUi.Menu2InputDelegate {
    private var _view as SmartWakeView;

    function initialize(view as SmartWakeView) {
        Menu2InputDelegate.initialize();
        _view = view;
    }

    function onSelect(item as WatchUi.MenuItem) as Void {
        var id = item.getId();
        if (id == :backHome) {
            WatchUi.popView(WatchUi.SLIDE_DOWN);
        } else if (id == :test2) {
            WatchUi.popView(WatchUi.SLIDE_DOWN);
            _view.armQuickCountdown(2, 1, "Quick Test");
        } else if (id == :nap20) {
            WatchUi.popView(WatchUi.SLIDE_DOWN);
            _view.armQuickCountdown(20, 0, "Power Nap");
        } else if (id == :nap90) {
            WatchUi.popView(WatchUi.SLIDE_DOWN);
            _view.armQuickCountdown(90, 15, "Full Nap");
        } else if (id == :cycle6) {
            WatchUi.popView(WatchUi.SLIDE_DOWN);
            _view.armQuickCountdown(360, 30, "6h Cycle");
        } else if (id == :cycle75) {
            WatchUi.popView(WatchUi.SLIDE_DOWN);
            _view.armQuickCountdown(450, 30, "7.5h Cycle");
        } else if (id == :testvibe) {
            _view.testVibration();
        } else if (id == :dismiss) {
            _view.store.cycleDismissTarget();
            item.setSubLabel(_view.store.getDismissModeLabel());
        } else if (id == :snooze) {
            _view.store.cycleSnooze();
            item.setSubLabel(_view.store.snoozeMin.toString() + " min");
        } else if (id == :sens) {
            _view.store.cycleSensitivity();
            item.setSubLabel(_view.store.getSensitivityLabel());
        } else if (id == :vibe) {
            _view.store.toggleVibeStyle();
            item.setSubLabel(_view.store.getVibeStyleLabel());
        } else if (id == :stay) {
            _view.store.toggleStayAlive();
            item.setSubLabel(_view.store.getStayAliveLabel());
        } else if (id == :report) {
            WatchUi.popView(WatchUi.SLIDE_DOWN);
            _view.showLastReport();
        } else if (id == :history) {
            var hMenu = new WatchUi.Menu2({:title => "Last 5 Wakes"});
            var hist = _view.store.history;
            if (hist.size() == 0) {
                hMenu.addItem(new WatchUi.MenuItem("No wakes yet", "Complete an alarm first", :empty, {}));
            } else {
                for (var i = 0; i < hist.size(); i++) {
                    hMenu.addItem(new WatchUi.MenuItem((i + 1).toString() + ". " + hist[i], "", :histItem, {}));
                }
            }
            WatchUi.pushView(hMenu, new SmartWakeSubMenuDelegate(), WatchUi.SLIDE_LEFT);
        }
    }

    function onBack() as Void {
        WatchUi.popView(WatchUi.SLIDE_DOWN);
    }

    function onWrap(key as WatchUi.Key) as Boolean {
        if (key == WatchUi.KEY_UP) {
            WatchUi.popView(WatchUi.SLIDE_DOWN);
            return false;
        }
        return true;
    }
}

class SmartWakeSubMenuDelegate extends WatchUi.Menu2InputDelegate {
    function initialize() {
        Menu2InputDelegate.initialize();
    }

    function onSelect(item as WatchUi.MenuItem) as Void {
        WatchUi.popView(WatchUi.SLIDE_RIGHT);
    }

    function onBack() as Void {
        WatchUi.popView(WatchUi.SLIDE_RIGHT);
    }

    function onWrap(key as WatchUi.Key) as Boolean {
        if (key == WatchUi.KEY_UP) {
            WatchUi.popView(WatchUi.SLIDE_RIGHT);
            return false;
        }
        return true;
    }
}
