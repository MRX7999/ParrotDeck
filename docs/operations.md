# Operations

[Overview](../README.md) · [Getting started](getting-started.md) · [User guide](user-guide.md) · [Network and Tor](network.md) · [Security](security.md) · **Operations** · [Architecture](architecture.md) · [Русский](ru/operations.md)

## Costs

| Situation | Billed by DigitalOcean |
|---|---|
| Server is on | Yes |
| Server is off | Yes, at the same rate |
| Server is deleted | No |

Current prices are shown in the form before a server is created. **Delete server** removes the machine and every file on it for good. If the app cannot reach DigitalOcean, delete the droplet in the [control panel](https://cloud.digitalocean.com/droplets).

## Backups

ParrotDeck makes no backups. Copy important files to your device through a shared folder, or turn on [DigitalOcean Backups](https://docs.digitalocean.com/products/backups/) for the droplet; they are billed separately.

## Updates

| What | How |
|---|---|
| Mac and iPad apps | Install the file from the [latest release](https://github.com/MRX7999/ParrotDeck/releases/latest) over the old one. From source: `git pull && scripts/build-app.sh --install` |
| Gateway and settings on the server | Main window → Server → **Update setup**. Files are kept, the desktop session restarts |
| Parrot packages | In the Parrot terminal: `sudo parrot-upgrade`. Close important work first; restart the server after a kernel update |

Your own Hyprland settings belong in `~/.config/hypr/local.lua`. Updates keep that file.

## Logs and services

Get a shell with **Access → SSH command**.

| Log | Command |
|---|---|
| Setup | `less /var/log/parrotdeck-install.log` |
| Security tools | `less /var/log/parrotdeck-tools.log` |
| Setup state | `cat /var/lib/parrotdeck/status.json` |
| Sign-ins and gateway | `journalctl -u parrotdeck-gateway` |
| Tor on the server | `journalctl -u tor@parrotdeck` |
| Tor on the Mac | `~/Library/Application Support/ParrotDeck/tor/tor.log` |

```bash
systemctl status parrotdeck-gateway parrotdeck-session parrotdeck-helper parrotdeck-firewall tor@parrotdeck
```

## Troubleshooting

| Symptom | What to do |
|---|---|
| Setup stopped | Open the log, then press **Continue setup**. Finished steps are skipped |
| "Waiting for the first boot and SSH" for more than a few minutes | Leave the route on Automatic: after repeated silent handshakes setup continues over Tor |
| The desktop does not open directly | Set the route to **Always Tor**. If that works, the network blocks the direct path |
| Tor stays at a low percentage | Add your own bridges in Settings → Connection, or try another network. In allowlist mode no bridge will help |
| The desktop froze | Toolbar → **Access → Restart session**. Programs in the session are closed |
| The passkey is not offered | It belongs to another address, for example a deleted server. Add one with **Another passkey** |
| RDP does not connect | Press **Open RDP** again from the same device and network: the port is open for one address and 10 minutes |
| Shared folders disappeared on the iPad | Return to ParrotDeck: they work while the app is on screen |
| Certificate error with your own domain | Check that the A record points to the server and port 80 is reachable |

## Verification status

State of version 1.0.0 on 22 December 2026. "Lab" means local virtual machines with a simulated DigitalOcean API.

| Area | Real server | Lab |
|---|---|---|
| Setup from an empty Debian 13 to a ready desktop | Passed on DigitalOcean, amd64 | Passed, amd64 and arm64 |
| Let's Encrypt certificate | Passed | Not applicable |
| Adding a passkey | Passed | Passed with a virtual passkey |
| Switching to Tor by itself | Passed during setup | Passed |
| Sign-in over Tor with the device key | Passed from a Mac | Passed |
| Clipboard: text, images, files | Not checked | Passed both ways |
| Shared folders and the Finder disk | Not checked | Passed |
| RDP | Not checked | Connection handshake passed, directly and over Tor; amd64 only |
| Pairing, revoking, server deletion | Not checked | Passed |

The iPad app builds, and its screens were checked in the simulator with sample data.

Not checked anywhere yet: a physical iPad, a full session in Windows App, Safari on iPad, the Snowflake transport, sound over Tor.
