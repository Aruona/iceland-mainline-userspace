#!/bin/sh
set -eu
# PPD owns the desktop profile; uperf implements the Iceland policies.
systemctl unmask power-profiles-daemon.service
systemctl enable uperf-linux.service power-profiles-daemon.service
