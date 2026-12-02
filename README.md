# Smart Wake for Garmin vívoactive 5

An AMOLED-native, battery-frugal **Smart Wake Alarm** built from scratch in Monkey C for the **Garmin vívoactive 5** (390×390 round AMOLED + 2 physical buttons).

Unlike generic Connect IQ store alarms originally written for older MIP button-only watches, this app was engineered around real hardware measurements on vívoactive 5 firmware (`17.05`).

---

## What It Does

* **3-Second Bedtime UI:** Opens straight to 3 editable quick-pick presets (`6:30a`, `7:30a`, `8:00a`), a live sleep-duration preview (`"7h 40m sleep"`), one-tap window toggle (`30m / 20m / 15m / Exact`), and a debounced (`300ms`) time editor that snaps cleanly to 5-minute marks.
* **True Light-Sleep Window Detection:**
  * Keeps high-rate motion sensors **completely off** until your wake window starts (~1.5% battery/hour overnight).
  * Pulls your last **3 hours of Garmin HR + Stress (HRV) history** as personal overnight baselines at window entry (zero extra battery cost).
  * Streams **5 Hz batched accelerometer data** (`:period => 4`) during the wake window and wakes on clustered motion bursts or motion + HR/Stress uptick — with a **guaranteed hard deadline** alarm and DST-safe local wall-clock scheduling.
* **Jackhammer 100% Haptics:** Staccato 100% vibration bursts (`220ms/80ms × 3 + 680ms`) every 2s so your wrist doesn't tune it out, escalating after 15 seconds or 2+ snoozes.
* **Shake-to-Dismiss Anti-Oversleep Challenge:**
  * Configurable challenge: **`Tap (1 tap)`**, **`Shake 30x`**, **`50x`**, **`100x`**, or **`200x`** (default `50x`) with a circular progress ring.
  * Runs a **3-sample moving-average low-pass filter** + `2200` milli-g swing threshold with 300ms cooldown so the 100% vibration motor buzzing on your wrist **never self-counts** fake shakes.
  * Keeps Jackhammer buzzing nonstop while you shake (`5x Back` within 4s emergency escape).
* **Sleep-Cycle Presets & History:** Swipe up for `20m` / `90m` naps, `6h` / `7.5h` sleep cycles, `Test Vibration`, `Wake History (5)`, and scrollable-out Settings.

---

## Real Hardware Lessons Learned (vívoactive 5, fw 17.05)

Building and logging directly on the watch uncovered several undocumented Connect IQ traps that break naive alarm apps:

1. **`Sensor.getInfo().accel` always returns `null` on real hardware** (even though the simulator populates it). Reliable motion detection requires `Sensor.registerSensorDataListener` with `:accelerometer => {:enabled => true}`.
2. **Idle non-recording Device Apps get killed overnight (`onStop`)** by the OS after prolonged inactivity, while `Background.requestApplicationWake()` is silently suppressed by Sleep Mode / Do Not Disturb.
   * **Fix (`Stay-Alive Mode`):** Holding a silent, **no-GPS `ActivityRecording.Session`** that is always **`.discard()`ed** on wake/cancel prevents OS termination and lets `Settings → System → Auto Lock → During Activity` auto-padlock the screen overnight without logging fake workouts (~1.5%/hr measured drain).
3. **Palm-cover exits any unlocked Connect IQ app** back to the watch face and suspends it — even with an active `ActivityRecording` session. Locking the screen (manual padlock or `Auto Lock → During Activity`) blocks palm-cover completely while still letting `Attention.vibrate()` buzz right through the lock.
4. **Sideloading on macOS over USB-C:** Modern Garmin watches speak MTP (`0x091e:0x514a`), which Finder cannot mount natively. `scripts/deploy.py` automates `.prg` deployment and debug log retrieval directly via OpenMTP's `kalam.dylib`.

---

## Project Layout

```text
app/
├── manifest.xml                 # Device App manifest (vivoactive5, API 4.2+)
├── monkey.jungle
├── resources/
│   ├── drawables/               # 56x56 launcher icon
│   └── strings/strings.xml
└── source/
    ├── SmartWakeApp.mc          # AppBase + isolated WakeBgDelegate safety net
    ├── SmartWakeStore.mc        # Persistent presets, settings, and 5-wake history
    ├── SleepDetector.mc         # 3-hr HR/Stress baselines + 5 Hz wake-window detector
    ├── SmartWakeView.mc         # AMOLED UI, Jackhammer haptics, Stay-Alive & Shake DSP
    └── SmartWakeDelegate.mc     # Touch + 2-button input, debounce, scrollable Menu2
scripts/
├── build.sh                     # Compile & optionally launch in Connect IQ Simulator
└── deploy.py                    # Direct macOS USB-C MTP deploy & log puller (OpenMTP Kalam)
```

---

## Build & Sideload (macOS)

### Prerequisites
* Java 21+ (e.g. Eclipse Temurin)
* [Garmin Connect IQ SDK Manager](https://developer.garmin.com/connect-iq/sdk/) with the latest SDK + `vívoactive 5` device downloaded
* A Connect IQ developer key at `~/.garmin-dev/developer_key.der`:
  ```bash
  mkdir -p ~/.garmin-dev
  openssl genrsa -out ~/.garmin-dev/developer_key.pem 4096
  openssl pkcs8 -topk8 -inform PEM -outform DER -in ~/.garmin-dev/developer_key.pem -out ~/.garmin-dev/developer_key.der -nocrypt
  ```
* [OpenMTP](https://openmtp.ganeshrvel.com/) installed in `/Applications/OpenMTP.app` (for `scripts/deploy.py` over USB-C; quit Garmin Express first if installed)

### Compile & Run in Simulator
```bash
./scripts/build.sh app
./scripts/build.sh app --sim
```

### Deploy to vívoactive 5 & Pull Logs
```bash
python3 scripts/deploy.py app    # Pushes builds/SmartWake.prg -> /GARMIN/Apps/
python3 scripts/deploy.py logs   # Downloads /GARMIN/Apps/LOGS/ -> ./logs/
```

### Recommended Watch Settings
* **Settings → System → Sound & Vibe → Vibration:** Set to **High** for maximum motor punch.
* **Settings → System → Auto Lock → During Activity:** Optional — automatically padlocks the screen at bedtime so palm-cover / blankets can't exit the app (hold either button ~2s to unlock when ringing).
