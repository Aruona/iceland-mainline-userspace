#!/bin/bash
set -euo pipefail
# Device-only test; launch as a root systemd service, outside the SSH session.
count=${1:-1}
base=/var/tmp/iceland-sensor-fix/suspend-$(date +%Y%m%d-%H%M%S)
mkdir -p "$base"
echo "$base" > /var/tmp/iceland-sensor-fix/latest-suspend-test
exec > >(tee "$base/summary.log") 2>&1
finish() {
    rc=$?
    trap - EXIT
    journalctl -b -k --since "@$test_start" --no-pager > "$base/kernel.log"
    journalctl -b -u systemd-suspend -u iio-sensor-proxy --since "@$test_start" --no-pager > "$base/services.log"
    cat /proc/interrupts > "$base/interrupts-final"
    cat /sys/kernel/debug/wakeup_sources > "$base/wakeup-sources-final" 2>/dev/null || true
    if [ "$rc" -ne 0 ]; then echo "FAIL cycle=${cycle:-0}; inspect $base"; fi
    exit "$rc"
}
test_start=$(date +%s)
trap finish EXIT
pd_pid=$(systemctl show iceland-adsprpcd-sensorspd -p MainPID --value)
cat /proc/asound/cards > "$base/sound-before"
for ((cycle=1;cycle<=count;cycle++)); do
    dir="$base/$cycle"
    mkdir "$dir"
    before=$(cat /sys/power/suspend_stats/success)
    failed=$(cat /sys/power/suspend_stats/fail)
    proxy_pid=$(systemctl show iio-sensor-proxy -p MainPID --value)
    systemctl is-active --quiet iio-sensor-proxy
    test "$(cat /sys/class/power_supply/qcom-battmgr-usb/online)" = 0
    test "$(cat /sys/bus/pci/devices/0000:00:00.0/power/wakeup)" = disabled
    cat /proc/interrupts > "$dir/interrupts-before"
    start=$(date +%s)
    echo "cycle=$cycle START $(date -Is) proxy=$proxy_pid pd=$pd_pid success=$before"
    rtcwake -m no -s 30 > "$dir/rtc.log" 2>&1
    systemctl suspend
    # systemctl/logind may return after queuing; also wait for sleep.target
    # to finish, so the helper has had a chance to queue proxy restoration.
    for ((i=0;i<90;i++)); do
        after=$(cat /sys/power/suspend_stats/success)
        if ((after > before)) && ! systemctl is-active --quiet sleep.target; then break; fi
        sleep 1
    done
    elapsed=$(( $(date +%s)-start ))
    test "$after" -eq "$((before+1))"
    test "$(cat /sys/power/suspend_stats/fail)" = "$failed"
    test "$elapsed" -ge 20
    for ((i=0;i<30;i++)); do
        if systemctl is-active --quiet iio-sensor-proxy; then break; fi
        sleep 1
    done
    systemctl is-active --quiet iio-sensor-proxy
    resumed_pid=$(systemctl show iio-sensor-proxy -p MainPID --value)
    test "$resumed_pid" != "$proxy_pid"
    test "$(systemctl show iceland-adsprpcd-sensorspd -p MainPID --value)" = "$pd_pid"
    test "$(cat /sys/class/remoteproc/remoteproc1/state)" = running
    rc=0
    timeout 5 monitor-sensor > "$dir/proxy-data.log" 2>&1 || rc=$?
    test "$rc" = 0 -o "$rc" = 124
    grep -q 'Has accelerometer' "$dir/proxy-data.log"
    grep -q 'Light changed:' "$dir/proxy-data.log"
    # A face-up tablet has no defined in-plane orientation; validate raw acceleration below.
    timeout 5 ssccli --sensor accelerometer --timeout 1 > "$dir/ssc-accel.log" 2>&1
    grep -q 'm/s' "$dir/ssc-accel.log"
    cat /proc/interrupts > "$dir/interrupts-after"
    journalctl -b -k --since "@$start" --no-pager > "$dir/kernel.log"
    journalctl -b -u iio-sensor-proxy -u systemd-suspend --since "@$start" --no-pager > "$dir/services.log"
    if grep -Eq 'status=11/SEGV|core-dump|refusing sleep|Failed to start' "$dir/services.log"; then exit 1; fi
    echo "cycle=$cycle PASS elapsed=${elapsed}s proxy=$proxy_pid->$resumed_pid success=$after"
done
cat /proc/asound/cards > "$base/sound-after"
diff -u "$base/sound-before" "$base/sound-after"
echo "PASS $count/$count cycles; unchanged ADSP sensors PD PID $pd_pid; sound cards unchanged"
