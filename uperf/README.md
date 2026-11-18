# uperf-linux for Iceland

Full userspace port of https://github.com/code002-2/uperf-linux, release 0.1.2,
commit `edfb14a235c3708b4e9627c819dc28c68596d0f1`. The source archive is an
unchanged `git archive` with a SHA256 pin; local changes are in `patches/`.
GPL-3.0-or-later; upstream notices and the full license remain in the archive.

Includes the daemon, `uperfctl`, `uperf-wizard`, GTK4/libadwaita GUI, Polkit,
D-Bus, touch scenes, per-app modes, thread affinity/priority, and the upstream
systemd cgroup backend. No Android HAL, kernel or charging-driver changes.

## Iceland policy

`config/iceland.json` targets the observed SM8850 hardware: SCMI policy0
(CPUs 0–5, 384–3628.8 MHz), policy6 (CPUs 6–7, 768–4396.8 MHz),
`3d00000.gpu` devfreq (160–1200 MHz), 3392×2400 touch panel.
The kernel exposes 4512/4608 MHz separately as CPU boost bins. Default mode
keeps the ordinary frequency ceiling; the existence of boost bins does not
make them daily policy targets.

`stock-policy-reference.json` records data and SHA256s extracted read-only
from the local Android backup. See `STOCK-POLICY.md` for the mapping and gaps.
Background tasks use CPUs 0–5, following Canoe's post-boot cpuset. Foreground
threads retain access to all eight CPUs rather than inheriting a hard two-core
pin from the reference device. The daemon still applies its Linux application
classification and priorities; these are not a reproduction of Android WALT.

`modules.cpu.nativeGovernor=true` keeps load-based frequency selection with
`schedutil`; the daemon applies explicit scene floors/ceilings and temperature
caps. This avoids using SM8750's estimated power/efficiency curve for SM8850.
Idle floors are 787.2/883.2 MHz (stock non-1.x default floors, rounded up to
available OPPs), and the touch scene raises cluster0 to 883.2 MHz for 100 ms,
based on stock's 864 MHz/100 ms input boost. The scene transition after touch-up
can extend this briefly; it is not Android's input-boost implementation.

Balance/performance allow the full normal CPU range. Explicit powersave mode
uses 3033.6/3398.4 MHz caps, chosen from stock thermal level 0; this is a Linux
integration choice, not a claim that Android powersave uses those limits.
The upstream load model remains available with `nativeGovernor=false`, but
its inherited efficiency/watt estimates are not calibrated SM8850 measurements.

Shell policy now uses the existing kernel `shell-back` estimator and the 21
Horae rising/falling temperature rows, joined to Iceland's stock **global**
CPU/GPU tables. `config/iceland.json:modules.thermal.skin` holds the temperatures
in millidegrees C and ceilings in Hz. CPU columns follow `powerModel` order
(Prime, six-core performance), not policy numbering. See `STOCK-POLICY.md`.
For example, rising to 33°C selects status/gear 3, limiting policy0 to
2361.6 MHz and policy6 to 1862.4 MHz. Missing GPU OPPs round down (779 → 726 MHz).
Balanced and power-saver use this global table. Performance uses the stock
category_4 (game) CPU/GPU overrides merged onto the same-gear global row.
Unspecified fields inherit global limits; explicit -1 means no shell cap for
that target. Manual frequency requests remain subject to the selected table
and independent SoC protection. Game detection never changes the system profile.

The separate SoC safeguard retains the configurable 70/80/95°C thresholds and
75°C recovery point. These are Linux integration thresholds, **not** OEM die
calibration. Final limits take the minimum of requested limits, SoC reduction,
and shell table ceilings; the minimum frequency is lowered when necessary.
Kernel thermal protection and charging protections remain active. “Critical”
in uperf means frequency reduction, not emergency shutdown.

Thermal discovery is dynamically sized (the device currently exposes 85 zones),
and selects `shell-back` by type rather than a fixed zone number. Only CPU/QMX,
GPU/SoC and the shell estimate are sampled; unrelated ADC/charging channels are
not read just because they exist. Missing/invalid shell readings select the
strongest per-target caps across the table; missing all die readings selects
critical reduction. Missing sensors are rediscovered every 5 seconds until
available. Recovery uses current valid readings. The shell temperature is a
kernel estimate, not a calibrated measurement of every exposed surface.

Thermal sampling is bounded to once per 250 ms; CPU/input dispatch retains
upstream scene-dependent 10–250 ms polling, and game discovery runs roughly
every 5–6 seconds. This is not a zero-polling implementation. The process is
frozen during normal system suspend and does not arm wake alarms.
`uperfctl status` exposes shell temperature, gear and validity separately from
the die maximum; the same fields are available through read-only D-Bus
`SkinTemperature`, `SkinGear`, and `SkinSensorValid` properties.

## Build and use

Run `bash uperf/build.sh` from the userspace tree. It builds all components and
runs upstream tests plus thermal-cap tests in Ubuntu 26.04 ARM64. The package
lands in `build/userspace/debs`; `DEB_OUT` overrides the destination.
Rootfs integration: select `--addition-presents ubuntu_desktop,uperf`.

Power-profiles-daemon owns the system profile, including GNOME's selector,
profile persistence and application hold arbitration. The package ships a
pinned PPD 0.30 build with an Iceland CPU backend, selected through a systemd
drop-in; it calls uperf to apply limits rather than writing cpufreq itself.
The distribution PPD package continues to provide the service, desktop D-Bus
policy, Polkit rules and powerprofilesctl. No competing profile service is
registered. This is a downstream PPD backend, not stock upstream functionality.

On first installation, enable the integration with:

```sh
sudo systemctl unmask power-profiles-daemon.service
sudo systemctl enable --now uperf-linux.service power-profiles-daemon.service
powerprofilesctl set balanced
```

An upgrade of an already running Iceland uperf service migrates the earlier
masked-PPD setup automatically. Use GNOME, `powerprofilesctl`, or
`uperfctl mode balance|powersave|performance`; uperf's CLI/GUI requests go
through PPD. The old fast mode and per-app profile overrides are unavailable.
The performance profile selects the OEM game thermal exception for the whole
system; it does not automatically enable benchmark boost bins.

If PPD exits, uperf returns to balanced policy. If uperf restarts, PPD reapplies
the accepted profile and reports backend-unavailable while the backend is gone.
The service still conflicts with tuned/TLP/auto-cpufreq to avoid other writers.
Tests use real PPD and the real uperf D-Bus implementation on a private bus;
Python and mocked Polkit are build-time test dependencies only.

Configuration is `/etc/uperf-linux/config.json` (dpkg conffile). Reload with
`sudo systemctl reload uperf-linux`. Per-app rules do not override the system profile. Clean daemon shutdown restores its saved
frequency limits and scheduler state; runtime frequency snapshots support
recovery after daemon crashes. To return control to the desktop, remove the uperf package; its drop-in is removed and the distribution
PPD service is restarted. The explicitly selected
rootfs preset performs the policy-owner selection in the image.
