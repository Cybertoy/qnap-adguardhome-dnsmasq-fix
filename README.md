# QNAP QTS + AdGuardHome: fixing the dnsmasq port 53 conflict

When running AdGuardHome in Docker on a QNAP NAS, every reboot or firmware update leaves AdGuardHome unable to start because QNAP's built-in `dnsmasq` process already owns port 53. This repository contains a persistent, battle-tested fix for QNAP QTS systems.

---

## The problem

QNAP QTS starts its own `dnsmasq` daemon early in the boot sequence. Docker attempts to start AdGuardHome and bind to port 53, but the port is already in use. Docker marks the container as failed and begins exponential backoff — by the time a human notices, the wait can be several minutes long and DNS filtering is completely broken.

Making things worse:

- Firmware updates frequently wipe custom init scripts in `/etc/init.d/`.
- QNAP has a watchdog that **restarts dnsmasq** if it is killed, so a single kill is not enough.
- The QNAP shell is BusyBox — standard Linux tools like `pkill`, `pidof`, `ss`, and `nohup` may not be available.
- Docker's binary lives inside the Container Station package path (`/share/CACHEDEV1_DATA/...`), which is **not mounted** when early boot scripts run.
- Background subprocesses spawned from `autorun.sh` get killed when QNAP cleans up the init process group — unless `setsid` is used to detach them.

---

## Root cause analysis

QNAP's `/etc/init.d/init_nas.sh` mounts a small ext2 flash partition (`/dev/mmcblk0p6` on the TS-464, may vary by model) at `/tmp/config`, runs `autorun.sh` if present, and then unmounts the partition. The full execution flow looks like this:

```
init_nas.sh
  └─ mounts /dev/mmcblk0pX → /tmp/config
  └─ checks /sbin/getcfg Misc Autorun == TRUE
  └─ executes /tmp/config/autorun.sh  (synchronous)
  └─ unmounts /dev/mmcblk0pX
```

The challenge: `autorun.sh` runs **before** `/share` is mounted and **before** Docker is ready. Any long-running work must be fully detached from the init process group, or it will be killed when `init_nas.sh` finishes.

---

## The solution

The fix consists of a single file — `autorun.sh` — placed on the persistent flash partition. When executed by QNAP at boot, it:

1. Writes a worker script to `/tmp` (RAM-based, always available).
2. Launches the worker with `setsid`, which creates a new session and fully detaches it from QNAP's init process group.
3. Exits immediately — `init_nas.sh` is not blocked.

The detached worker then:

1. Continuously kills `dnsmasq` on every loop iteration (handling QNAP's watchdog restarts).
2. Polls until the Docker daemon is reachable (waits up to 5 minutes).
3. Performs one final `dnsmasq` kill immediately before starting AdGuardHome.
4. Runs `docker start adguardhome`.
5. Writes a timestamped log to `/tmp/autorun_dns.log` for diagnostics.

---

## Requirements

- QNAP NAS running QTS (tested on TS-464)
- AdGuardHome running as a Docker container named `adguardhome`
- Container Station installed
- SSH access to the NAS

> This fix was developed and tested on a **QNAP TS-464** running QTS. The config partition device (`/dev/mmcblk0p6`) may differ on other models — see [Finding your config partition](#finding-your-config-partition) below.

---

## Installation

### 1. Enable autorun in QTS

```sh
/sbin/setcfg Misc Autorun TRUE
```

Verify:

```sh
/sbin/getcfg Misc Autorun
# Expected output: TRUE
```

This setting is stored in `/etc/config/uLinux.conf` and **survives firmware updates**.

### 2. Find and mount the config partition

```sh
/sbin/hal_app --get_boot_pd port_id=0
```

This returns the boot device prefix, e.g. `/dev/mmcblk0p`. Append `6` to get the config partition: `/dev/mmcblk0p6`.

Mount it:

```sh
mount /dev/mmcblk0p6 -t ext2 /tmp/config
mount | grep tmp/config   # confirm it's mounted
```

### 3. Deploy the script

```sh
cat > /tmp/config/autorun.sh << 'EOF'
[paste the contents of autorun.sh here]
EOF

chmod +x /tmp/config/autorun.sh
sync
```

**The `sync` is mandatory.** Without it, the write may not be flushed to the flash partition before reboot.

### 4. Verify

```sh
cat /tmp/config/autorun.sh
```

Reboot and check the log:

```sh
cat /tmp/autorun_dns.log
```

A successful run looks like:

```
[Tue May 12 13:25:05 CEST 2026] autorun.sh started
[Tue May 12 13:25:05 CEST 2026] worker launched PID 26024
[Tue May 12 13:25:05 CEST 2026] worker started
[Tue May 12 13:25:05 CEST 2026] killed dnsmasq PID 11398
[Tue May 12 13:25:08 CEST 2026] dnsmasq not found, moving on
[Tue May 12 13:28:06 CEST 2026] final kill dnsmasq PID 9271
[Tue May 12 13:28:08 CEST 2026] starting adguardhome
[Tue May 12 13:28:09 CEST 2026] done
```

---

## After a firmware update

Firmware updates may reformat the flash partition, wiping `autorun.sh`. The `Misc Autorun TRUE` setting is preserved, but the script itself needs to be redeployed:

```sh
mount /dev/mmcblk0p6 -t ext2 /tmp/config
# redeploy the script as in step 3
sync
```

> **Always mount the partition before writing.** Writing to `/tmp/config` when the partition is not mounted creates a temporary file in RAM that disappears at the next reboot.

---

## Finding your config partition

If `/dev/mmcblk0p6` does not work on your model, find the correct partition:

```sh
# Get the boot device
/sbin/hal_app --get_boot_pd port_id=0

# List ext2 partitions on the flash (mmcblk0)
blkid | grep mmcblk

# Check what init_nas.sh resolves to
grep -n "DEV_NAS_CONFIG" /etc/init.d/init_nas.sh | head -10
```

---

## Key QNAP / BusyBox constraints

| Problem | Wrong approach | Correct approach |
|---|---|---|
| Kill a process by name | `pkill dnsmasq` | `kill $(ps \| grep '[d]nsmasq' \| awk '{print $1}' \| head -1)` |
| Check open ports | `ss -tlnp` | `netstat -tlnp` |
| Detach a background process | `nohup cmd &` | `setsid cmd &` |
| Find PID by name | `pidof dnsmasq` | `ps \| grep '[d]nsmasq' \| awk '{print $1}'` |
| Docker binary | `docker` | `/share/CACHEDEV1_DATA/.qpkg/container-station/usr/bin/docker` |

---

## License

MIT
