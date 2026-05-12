#!/bin/sh
# =============================================================================
# autorun.sh — QNAP QTS: AdGuardHome + dnsmasq port 53 conflict fix
# =============================================================================
# Place this file at /tmp/config/autorun.sh on your QNAP NAS.
# Enable execution via QTS: /sbin/setcfg Misc Autorun TRUE
#
# This script is executed by /etc/init.d/init_nas.sh at boot time.
# It runs early — before /share is mounted and before Docker is ready —
# so all work is delegated to a background worker via setsid.
# =============================================================================

LOG="/tmp/autorun_dns.log"
echo "[$(date)] autorun.sh started" >> $LOG

# Write the worker script to /tmp (available from the very start of boot)
cat > /tmp/_dns_worker.sh << 'WORKER'
#!/bin/sh
LOG="/tmp/autorun_dns.log"
DOCKER="/share/CACHEDEV1_DATA/.qpkg/container-station/usr/bin/docker"
echo "[$(date)] worker started" >> $LOG

# Kill dnsmasq on every iteration while waiting for Docker daemon.
# QNAP has a watchdog that restarts dnsmasq, so a single kill is not enough.
WAIT=0
while [ $WAIT -lt 300 ]; do
    PID=$(ps | grep '[d]nsmasq' | awk '{print $1}' | head -1)
    [ -n "$PID" ] && kill -9 "$PID" && echo "[$(date)] killed dnsmasq PID $PID" >> $LOG

    if "$DOCKER" info > /dev/null 2>&1; then
        # One final kill right before starting AdGuardHome
        PID=$(ps | grep '[d]nsmasq' | awk '{print $1}' | head -1)
        [ -n "$PID" ] && kill -9 "$PID" && echo "[$(date)] final kill dnsmasq PID $PID" >> $LOG
        sleep 2
        echo "[$(date)] starting adguardhome" >> $LOG
        "$DOCKER" start adguardhome >> $LOG 2>&1
        echo "[$(date)] done" >> $LOG
        break
    fi

    sleep 5
    WAIT=$((WAIT + 5))
done
WORKER

chmod +x /tmp/_dns_worker.sh
setsid /tmp/_dns_worker.sh >> $LOG 2>&1 &
echo "[$(date)] worker launched PID $!" >> $LOG
