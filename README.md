# CHARGE – Real-time cardiovascular analytics for Garmin Edge

CHARGE is a Garmin Connect IQ **data field** for Edge bike computers. It combines
power and heart rate to compute physiological metrics **live, during the ride**,
that are usually only available in post-hoc analysis tools.

The project was developed as part of the master's thesis
*"Konzeption, Implementierung und Evaluation einer Analysefunktion für
sportmedizinische Anwendungen im Radsport"* (Fabian Sperber, University of
Tübingen, 2026). The data field is also published in the Garmin Connect IQ Store.

---

## 1. What the project does

Every second the data field reads power and heart rate from the Edge, processes
them and shows the results on screen. All metrics are also written to the FIT
file, so they show up in Garmin Connect after the ride.

| Metric | Description |
| --- | --- |
| **Efficiency ratio** | Power-to-heart-rate ratio, either absolute (W/HR) or normalized (IF / %HRR). Live value, session average and a short history graph. |
| **Live drift** | Deviation of the current heart rate from the heart rate predicted by a model that is calibrated between minute 10 and 30 of the ride (cardiac drift in %). |
| **Aerobic decoupling** | Change of the efficiency factor (W/HR) between the first and second half of the Zone 2 data, computed on the fly with a bucketing approach. |
| **Heart rate kinetics (τ)** | Time constant of the heart rate response to a power step, fitted with a native Levenberg–Marquardt solver. Started manually via the lap button. |
| **Heart rate recovery (HRR)** | Heart rate drop in the 60 s after a hard effort (> 85 % FTP), detected automatically. |
| **Aerobic base score** | Long-term Zone 2 efficiency trend, stored across rides on the device. |
| **Efficiency (J/beat)** | Mechanical work per heartbeat over the session. |

User data (FTP, resting and maximum heart rate) is read from the Garmin user
profile and can be overridden in the data field settings.

The layout adapts to the size of the data field: a large layout with graph, a
wide layout with details, and a compact layout with only the main value and a
zone indicator bar.

**Supported devices:** Edge 530, 540, 550, 830, 840, 850, 1030 / 1030 Plus / 1030 Bontrager,
1040, 1050, 1060 and Edge MTB (Connect IQ API level 3.3.0 or newer).

---

## 2. Architecture

The Garmin runtime calls the data field's `compute()` method once per second
(1 Hz). All calculations and the UI update have to finish inside this window,
the memory available to a data field is limited to about 128 kB, and there is
no way to run calculations after the activity has ended. The software is
therefore built as a modular pipeline with one class per processing step and
per metric (separation of concerns).

Because Connect IQ ties `compute()` to the view class, `ChargeView` acts as the
central controller. It does not contain metric logic itself; it only
orchestrates the data flow between the modules.

```mermaid
flowchart LR
    S["Sensor data<br/>(1 Hz)"] --> C

    C["Controller / View<br/>ChargeView.mc"]
    C -- raw data --> P["Preprocessing<br/>DataStreamProcessor.mc"]
    P -- cleaned data --> C

    subgraph L["Logic layer"]
        D["DriftCalculator.mc"]
        R["HrRecoveryCalculator.mc"]
        A["AerobicBaseCalculator.mc"]
        N["HrNlsSolver.mc"]
    end

    C -- cleaned data --> D & R & A
    C -- raw data --> N
    L -- results --> C

    C -- graph --> G["Visualization<br/>GraphPainter.mc"]
    C -- metrics --> F["Persistence<br/>FitLogger.mc"]
```

### Pipeline stages

1. **Preprocessing – `DataStreamProcessor.mc`**
   Validates the raw sensor values (drops `null` samples) and smooths them with
   moving averages: 3 s for heart rate, 10 s for power.

2. **Logic layer** – each metric lives in its own class:
   - **`DriftCalculator.mc`** – Live drift and aerobic decoupling.
     Three EWMAs of power (fast / medium / slow) are used as features of a
     linear regression that predicts heart rate. The model is calibrated between
     minute 10 and 30 by solving the normal equations (4×4 Gaussian elimination
     with pivoting); a simple HR/power ratio is used as fallback. The drift is
     averaged per minute and smoothed over 10 minutes.
     Aerobic decoupling only uses Zone 2 data (55–75 % FTP) after a 15 min
     warm-up and aggregates it into 45 s blocks (3 × 15 s buckets) instead of
     storing every second.
   - **`HrRecoveryCalculator.mc`** – State machine *idle → armed → recovering*.
     It arms when the 30 s average power exceeds 85 % FTP, starts measuring when
     power drops below 55 % FTP, and reports the heart rate drop after 60 s.
     A new effort above 65 % FTP cancels the measurement.
   - **`AerobicBaseCalculator.mc`** – Collects Zone 2 power and heart rate.
     Rides of at least 60 min update a persistent score (Application Storage)
     with an EWMA whose weight decays with the number of days since the last
     update.
   - **`HrNlsSolver.mc`** – Fits the mono-exponential heart rate model
     `HR(t) = base + amp · (1 − e^(−(t − TD)/τ))` (with `HR = base` for `t ≤ TD`)
     to 120 s of heart rate data after a power step of at least 50 W.
     It is the only module that receives unsmoothed data. The
     Levenberg–Marquardt iterations are split into small steps of a state
     machine and spread over several `compute()` calls so that the system
     watchdog does not abort the calculation.

3. **Visualization – `GraphPainter.mc`**
   `ChargeView` chooses the layout; drawing of the history graph is delegated
   to `GraphPainter`. Pixel sizes are scaled with the screen resolution, so the
   layout also works on the 480 × 800 displays of the Edge 1050 / 1060.

4. **Persistence – `FitLogger.mc`**
   Creates the FIT developer fields and writes all metrics to the activity file
   (record fields for graphs, session fields for summary values).

### Repository layout

```
manifest.xml             App id, supported devices, permissions
monkey.jungle            Build configuration (source/ and resources/ only)
source/                  Monkey C sources (see above)
resources/
  settings.xml           User settings (display mode, FTP, max/rest HR)
  properties.xml         Default values of the settings
  fit_contributions.xml  Labels, units and charts of the FIT fields
  strings/               UI strings
```

### Building

Requires the [Connect IQ SDK](https://developer.garmin.com/connect-iq/sdk/) and a
developer key. In VS Code with the Monkey C extension use *Run App*, or build
from the command line:

```bash
monkeyc -f monkey.jungle -d edge1050 -o bin/CHARGE.prg -y /path/to/developer_key
```

---

## 3. Key results

The Monkey C algorithms were ported to Python and run on recorded FIT files
from real rides to compare them against established post-hoc reference
methods ("gold standard"). The main findings of the thesis:

| Metric | Result |
| --- | --- |
| **τ (heart rate kinetics)** | Native LMA vs. reference LMA on 142 valid intervals from several athletes: **MAE 1.28 s**, median absolute error 0.09 s, **CCC = 0.979**, bias −0.21 s (not significant, p = 0.558). The solver converged in 100 % of the intervals (9.8 ± 5.3 iterations). Heuristic alternatives were clearly worse (best MAE 10.69 s). |
| **Live drift** | The EWMA-3 model could be calibrated in 76 of 77 rides (simple linear regression: 8 of 77). Heart rate prediction error dropped from **12.05 bpm to 2.56 bpm** MAE (RMSE 3.34 bpm inside, 6.64 bpm outside the calibration window). |
| **Aerobic decoupling** | Bucketing vs. post-hoc split-half method on 29 outdoor rides (38 min – 12.2 h): **R = 0.996**, mean deviation **0.29 %**, maximum 1.14 %. Zone 2 data is compressed to about 2.2 % of its original size. |
| **Heart rate recovery** | Valid measurements in 16 of 17 interval sessions, 56 recoveries in total, mean HRR 18.5 ± 5.8 bpm. All relevant recovery phases were detected; the one session without a value never exceeded the 85 % FTP trigger. |
| **Aerobic base score** | 11 of 56 rides met the strict input criteria (all indoor); the score stayed stable between 0.999 and 1.127. |
| **Resources** | In the Connect IQ simulator a 2 h recording needed at most **33.8 kB** of memory (of 124.4 kB available). Without bucketing the peak was 68.9 kB; the dynamic memory growth was reduced from 37.8 kB to 2.7 kB. |

**Conclusion:** A standard bike computer can calculate these metrics in real
time with an accuracy close to the post-hoc reference while staying within the
128 kB memory limit. Cardiac drift and aerobic decoupling are robust for
outdoor rides and trend analysis, whereas τ and the aerobic base score need
controlled (indoor) test conditions to be valid.

**Limitations:** The evaluation is based on a small sample (1–4 athletes), so
a larger field study is needed to generalize the results.
