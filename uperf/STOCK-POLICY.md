# Iceland stock policy audit

Source: local `repos/iceland-fw/{vendor,odm,my_product,system_ext,my_stock}.img`.
EROFS was extracted read-only under `build/userspace/stock-policy`; images
were not modified. Source file hashes and numeric tables are recorded in
`stock-policy-reference.json`. This is a mapping of observed configuration,
not a claim that every shipped entry executes on every hardware revision.

| Source | Finding | Linux mapping |
| --- | --- | --- |
| vendor/etc/perf/targetconfig.xml | Canoe SoC IDs 660/661/743; cluster0=6 big, cluster1=2 prime | Device reports SoC 661; match masks 0–5 and 6–7, not model array order |
| vendor/bin/init.kernel.post_boot-canoe.sh | Chooses the 6_2 script for this topology | Read the Canoe 6_2 script, not another SoC's config |
| vendor/bin/init.kernel.post_boot-canoe_default_6_2.sh | Background/system-background cpuset 0–5 | Use all six non-Prime CPUs for background class |
| same | Input boost 864000 kHz, 100 ms, cluster0 | Round requested floor up to available 883200 kHz; short touch hint |
| same | Default floors vary by revision: 614400 or 787200 kHz for cluster0, 864000 for Prime | Current profile selects non-1.x floors, rounds Prime to 883200; not a maximum limit |
| same | WALT input boost, smart-frequency IPC bins, core_ctl, bus DCVS | Do not write nonexistent WALT/core_ctl/bandwidth nodes on mainline; native schedutil controls load response |
| vendor/etc/perf/perfboostsconfig.xml | Enabled Canoe launch type 5: 600 ms, Big 3302/Prime 4070 MHz floors plus WALT/LLCC resources | Record only; Linux uperf window-switch is not an Android app-launch callback, so do not silently equate the events |
| same | Many scroll hint entries are explicitly disabled | Do not enable them merely because the file contains values |
| my_product/etc/power_profile/power_profile.xml | Actual 6+2 OPP/current arrays; Prime includes 4512/4608 MHz | Ordinary range is bounded by SCMI; separate boost table exists. Current values are mA, not W or IPC scores |
| odm/etc/temperature_profile/sys_thermal_control_config.xml | Version 2026051301, 14 CPU and 7 GPU levels plus global, game, screen-off overrides | Preserve as reference; do not mistake a level index for a die temperature |
| system_ext/etc/init/oplus_performance_bench.rc | Separate benchmark property dispatch, cpuset/THP/OpenMP helpers | Do not import benchmark tuning into the daily profile. This file alone does not prove the purpose of each CPU boost bin |

Stock global tempGear 0/1 leaves CPU and GPU unrestricted. At gear 3 it selects
CPU level 3 (2361.6/1862.4 MHz), while game overrides can defer those limits.
CPU level 0 (3033.6/3398.4 MHz) is a thermal ceiling, not a declaration of the
device's normal maximum. GPU level 2 requests 779 MHz, which is absent from
the current mainline GPU OPP table; a future table-based limiter must round a
ceiling down, not above the requested value.

## Recovered temperature classifier and current implementation

The earlier blocker has been resolved: Horae's binary configuration was decoded
in the previous research pass. `research/horae-base.json` and the project 25978
overrides in `horae-iceland-25978.json` produce
`research/horae-effective-25978.json`. Reproduction tool `decode-horae.py` checks
the exact executable SHA before using its build-specific key location;
`research/source-sha256.json` records original sources. This is build/research
material only, not a Python runtime dependency.

`thermal_status_model` has 21 rows: rising temperatures 25, 27, …, 39, 40, 41,
43, …, 63°C, falling thresholds 23, 25, …, 37, 39, 40, 41, …, 61°C, and statuses
-1 through 19. `research/thermal-gears.csv` joins these to the XML global policy
and CPU/GPU levels. The shipped JSON uses those frequency ceilings unchanged;
unsupported GPU frequencies are rounded DOWN at runtime. Stock's nonmonotonic
Prime ceiling at gears 9/10 is deliberately retained.

The recovered `HoraeThermalStatus::onShellTempChanged(int)` is in
`build/userspace/stock-policy/native/horae-decompiled.c:11028` (project root).
It holds the current row between the next rising and current falling boundary,
then searches the rising or falling table according to the last decision
temperature. The falling search selects the highest threshold <= temperature:
at an exact falling boundary it still retains that row, and drops below it.
The Linux helper implements these table semantics at millidegree resolution;
it does not copy Android's whole-degree callback suppression or telemetry.

Current scope is **global/game shell CPU/GPU ceilings + existing SoC protection**.
The consumer uses the kernel's existing `shell-back` fitted estimate. It does
not claim to reproduce the complete Horae multi-surface model, ambient model,
exception filtering, or scene-specific estimator selection. It does not use
battery temperature as a substitute for the shell estimate.

Not ported: screen-off/other per-app thermal overrides, benchmark
exceptions, brightness/refresh-rate restrictions, hotplug/core-count caps,
bandwidth voting, and thermal-framework charge-level votes. In particular
stock CPU level 13 also requests zero Prime cores; this implementation applies
its frequency ceiling but does not offline CPUs. Charger-specific thermal
protection remains in the kernel charging driver. Those are explicit scope
gaps, not proof of full OEM thermal equivalence. The inherited uperf Linux
application scheduler is available but is not Android WALT.

If `shell-back` is absent or unreadable, the strongest frequency ceilings across
all configured rows apply until it returns. No fallback silently replaces the
shell sensor with battery/SoC temperature. Sensor discovery supports more than
64 zones and retries missing sensors without waking the system from suspend.

## System performance profile and OEM game exception

`research/game-category-reference.json` records category_4 rows from the same
Iceland XML. Battery.apk's AppTypeUtils defines TYPE_GAME = 4; its thermal policy
parser clones the same-gear global row and replaces explicitly present category
attributes. We retain that inheritance, including GPU falling back to global
at gear 10, CPU level 5 at gear 12 and level 6 at gear 13. Missing higher rows
use global policy, not the last game exception. CPU frequency columns are
reversed from OEM six-core/Prime order to uperf Prime/six-core order, with kHz
converted to Hz; GPU values are already Hz.

Per user policy, PPD performance selects this exception regardless of process
classification; balanced and power-saver select global. This mapping to desktop
profiles is a Linux integration decision, not Android's app classification.
Faulted shell readings still select the strict global fallback in performance.
No charge, brightness, refresh-rate or core-hotplug attributes are applied by
this integration.
