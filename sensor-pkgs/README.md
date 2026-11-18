# SSC suspend and resume

Iceland uses ADSP SEE sensors through libssc, not physical Linux IIO sensor
drivers. The proxy's synchronous libssc calls dispatch a nested GLib main
context. Claim/Release requests can therefore reenter an unfinished open or
close operation. The proxy overlay serializes those transitions and completes
pending claims when their owner releases them.

The following patches are copied unchanged from
`yzddmr6/onepluspad-2pro-mainline` at
`431b2ac97bb955c3a66ed766d1f0056be10cdaa0`:

* `0002` and `0003`: introduced by `c5165719a2309b487174ccd58e35a9b8109ec66e`.
* `0005`: introduced by `8116a8f93ef6524144b1082223a3902c4fa84c09`.

The sleep helper is adapted from that repository's
`fa5a25c0cd7d8e23ac459b302b9a42c54e610b0c`. It stops only a running proxy,
retains ADSP and adsprpcd, and queues a proxy start when the sleep transaction
ends. It does not boot the DSP again or reimport calibration data. It restores
only the proxy it stopped, leaving an initially inactive or failed service
untouched. The runtime marker is scoped to the sleep service's lifetime.

The package installs a drop-in for the native `systemd-suspend.service`:

* `ExecStartPre` stops the proxy before `systemd-sleep suspend` freezes userspace.
  A failed or timed-out stop prevents this suspend operation.
* `ExecStopPost` queues restoration after resume or a failed/cancelled service
  start. Dependencies failing before the service starts leave the proxy alone.
  `systemctl --no-block start` replaces a pending stop job without blocking
  resume; restoration is queued, not guaranteed to complete if the proxy fails.
* `RuntimeDirectory` bounds the marker lifetime to that suspend operation.

There is no extra sleep service, polling daemon, ADSP restart, or kernel change.
This integration covers `systemctl suspend` (including s2idle); it does not
cover hibernation or a direct write to `/sys/power/state`. Administrators can
disable the drop-in by symlinking
`/etc/systemd/system/systemd-suspend.service.d/80-iceland-sensors.conf` to
`/dev/null`, followed by `systemctl daemon-reload`.

Other sensor clients are not stopped by this helper, so a closed proxy does not
by itself prove the entire DSP has no work. Power savings require measurement.

Build with `DEB_OUT=/absolute/path/debs bash presets/ubuntu_desktop/build-deb.sh`.
The builder retains the proxy build log and matching `.ddeb` debug symbols in
the sibling `sensors-build/staging` directory. Only runtime packages enter
`DEB_OUT`.

Run `python3 sensor-pkgs/tests/test_sleep.py` on the host. On the tablet,
`sudo python3 stress_claims.py --rounds 100` exercises concurrent D-Bus clients
against the real proxy. Cancelled claims are expected; timeouts, other errors,
or a changed D-Bus owner fail the test. Desktop clients can keep a stream open,
so this stress test alone does not prove every operation toggled hardware.

Device-only integration tests (run as root, with no charger attached):

* `tests/reject_suspend.sh` temporarily replaces the native suspend command
  with `/usr/bin/false`, verifies proxy restoration and unchanged suspend/PD
  state, then removes its runtime override. Do not run alongside another
  suspend test.
* `tests/suspend_cycles.sh 20` arms the RTC for 30 seconds per cycle, checks
  suspend counters and elapsed time (at least 20 seconds), then checks live
  proxy light data and raw SSC acceleration. It requires the existing PCIe
  wakeup policy to be disabled and does not change that policy. Run it under
  `systemd-run` with an idle inhibitor so SSH disconnects do not kill the test.
  Results are in `/var/tmp/iceland-sensor-fix/suspend-*`. An unchanged sound
  card list checks enumeration only, not audio playback. A face-up tablet can
  legitimately report undefined screen orientation.

These test scripts use bounded waits; the deployed runtime helper has no
periodic sampling or retry loop.
