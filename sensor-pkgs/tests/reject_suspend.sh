#!/bin/bash
set -euo pipefail
conf=/run/systemd/system/systemd-suspend.service.d/99-iceland-sensor-test.conf
cleanup() {
 rm -f "$conf"
 systemctl daemon-reload
 systemctl reset-failed systemd-suspend.service || true
}
trap cleanup EXIT
systemctl is-active --quiet iio-sensor-proxy
before=$(cat /sys/power/suspend_stats/success)
pid=$(systemctl show iio-sensor-proxy -p MainPID --value)
pd=$(systemctl show iceland-adsprpcd-sensorspd -p MainPID --value)
mkdir -p "$(dirname "$conf")"
cat > "$conf" <<'CONF'
[Service]
ExecStart=
ExecStart=/usr/bin/false
CONF
systemctl daemon-reload
start=$(date +%s)
if systemctl start systemd-suspend.service; then
 echo 'FAIL: forced suspend failure unexpectedly succeeded'; exit 1
fi
for ((i=0;i<30;i++)); do
 systemctl is-active --quiet iio-sensor-proxy && break
 sleep 1
done
systemctl is-active --quiet iio-sensor-proxy
afterpid=$(systemctl show iio-sensor-proxy -p MainPID --value)
test "$pid" != "$afterpid"
test "$(cat /sys/power/suspend_stats/success)" = "$before"
test "$(systemctl show iceland-adsprpcd-sensorspd -p MainPID --value)" = "$pd"
test ! -e /run/iceland-sensors-sleep/proxy-stopped
journalctl -u systemd-suspend -u iio-sensor-proxy --since "@$start" --no-pager
echo "PASS: rejected suspend restored proxy $pid->$afterpid; suspend count=$before, sensors PD=$pd unchanged"
