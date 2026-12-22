# Measurements

[Overview](../../README.md) · [Raw data](2026-12-22-lab.json) · [Picture generator](../visuals/generate.mjs)

Both charts come from one local virtual machine: Debian 13 arm64 converted to Parrot OS 7.5, 4 vCPU, 6 GB, on an Apple Silicon Mac, 22 December 2026.

| Chart | Source | Limits |
|---|---|---|
| Setup time | Timestamps in `/var/log/parrotdeck-install.log`, one run from an empty image to `ready` | One run, home connection. Creating a droplet is not included. The app shows 15–30 minutes as a guide for DigitalOcean |
| Idle memory | `Pss` from `/proc/*/smaps_rollup`, system value from `free -m` | No client connected. Tor was running, but this network blocks it, so it had no circuits. The Security edition adds disk use, not measured here |

To compare your own server, open a shell with **Access → SSH command** and run:

```bash
grep '=== \[' /var/log/parrotdeck-install.log
free -m
for p in /proc/[0-9]*; do
  k=$(awk '/^Pss:/{print $2}' "$p/smaps_rollup" 2>/dev/null) && [ -n "$k" ] && echo "$k $(cat "$p/comm")"
done | sort -rn | head -20
```

Pictures are redrawn from the data with `node docs/visuals/generate.mjs`.
