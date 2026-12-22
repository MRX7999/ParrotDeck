<p align="center"><img src="app/AppIcon.png" width="112" alt="ParrotDeck icon"></p>
<h1 align="center">ParrotDeck</h1>
<p align="center">Your own Parrot OS desktop in the cloud, opened from a Mac or an iPad with a passkey.</p>
<p align="center">
  <img alt="Version 1.0.0" src="https://img.shields.io/badge/version-1.0.0-0A857D">
  <img alt="macOS 14 or later" src="https://img.shields.io/badge/macOS-14%2B-1f2937">
  <img alt="iPadOS 17 or later" src="https://img.shields.io/badge/iPadOS-17%2B-1f2937">
  <img alt="Parrot OS 7.5" src="https://img.shields.io/badge/Parrot%20OS-7.5-0A857D">
</p>
<p align="center"><b>English</b> · <a href="README.ru.md">Русский</a></p>

![Parrot OS desktop in the ParrotDeck window](docs/images/desktop.png)

ParrotDeck creates a server in your DigitalOcean account, turns it into Parrot OS with the Hyprland desktop, and opens that desktop in a native window. There is no ParrotDeck cloud in between: the app talks to DigitalOcean and to your server only. If the direct path is blocked, the same connection goes through Tor.

## What it does

| Area | Details |
|---|---|
| Deployment | One form: size, region, edition, optional domain. Setup runs on the server, so the app can be closed meanwhile |
| Sign-in | Passkey with mandatory user verification. SSH accepts keys only |
| Built-in client | Desktop, sound, clipboard and files over one HTTPS connection |
| RDP | Opened on demand for 10 minutes, for one address, with a one-time password |
| Integration | Shared clipboard for text, images and files, folders from the Mac or iPad inside Parrot, Parrot files in Finder |
| Blocked networks | Automatic switch to a private onion service through WebTunnel, obfs4 or Snowflake bridges |
| Languages | English by default, Russian in Settings → Desktop |

## Screens

| Main window | New server |
|---|---|
| ![Main window](docs/images/main.png) | ![New server form](docs/images/new-server.png) |
| **Setup progress** | **RDP on demand** |
| ![Setup progress](docs/images/progress.png) | ![RDP dialog](docs/images/rdp.png) |

## How it fits together

```mermaid
flowchart LR
  subgraph devices[Your devices]
    M[ParrotDeck<br>Mac / iPad]
    R[RDP client]
  end
  DO[DigitalOcean API]
  subgraph server[Your droplet: Parrot OS]
    G[Gateway<br>HTTPS + passkey]
    H[Hyprland session]
    A[Guest agent<br>clipboard, files, sound]
    P[RDP server]
    O[Onion service]
  end
  M -- create, power, delete --> DO
  M -- "HTTPS 443" --> G
  M -- "SSH 22" --> A
  M -. "bridge + Tor" .-> O
  O --> G
  R -- "3389, 10 minutes" --> P
  G --> H
  G --> A
  P --> H
```

## Quick start

```bash
git clone https://github.com/MRX7999/ParrotDeck.git && cd ParrotDeck
brew install go                       # build dependency
xcode-select --install                # skip if already installed
scripts/build-app.sh --install
```

1. Create a [DigitalOcean token](https://cloud.digitalocean.com/account/api/tokens/new) and paste it into the app.
2. Press **+**, choose a size and a region, press **Create**. Billing starts right away.
3. When setup finishes (usually 15–30 minutes), press **Open** and create a passkey.

Connect the iPad and check the Tor route while the direct path still works. [Getting started](docs/getting-started.md) covers both.

## Documentation

| Guide | For |
|---|---|
| [Getting started](docs/getting-started.md) | Installing on a Mac and an iPad, the token, the first server |
| [User guide](docs/user-guide.md) | Desktop, shortcuts, clipboard, folders, RDP, sound |
| [Network and Tor](docs/network.md) | Routes, bridges, what happens under blocking |
| [Security](docs/security.md) | Trust boundaries, keys, ports, known limits, revoking access |
| [Operations](docs/operations.md) | Updates, logs, recovery, costs, troubleshooting |
| [Architecture](docs/architecture.md) | Components, setup steps, source layout, builds, third-party software |

## Status

Version 1.0.0. What has been checked, and what has not, is listed in [Operations → Verification status](docs/operations.md#verification-status). The Mac app is signed locally and not notarized; the iPad build is unsigned and meant for sideloading.

ParrotDeck is an independent project, not affiliated with Parrot Security, DigitalOcean, the Tor Project or Apple. The repository has no licence file yet, so no rights to reuse the code are granted. Third-party components keep [their own licences](docs/architecture.md#third-party-software).
