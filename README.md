<p align="center"><img src="docs/visuals/banner.svg" alt="ParrotDeck: a Mac and an iPad reach your server over HTTPS, or through a bridge and Tor" width="100%"></p>

<p align="center">
  <a href="https://github.com/MRX7999/ParrotDeck/actions/workflows/ci.yml"><img alt="CI" src="https://github.com/MRX7999/ParrotDeck/actions/workflows/ci.yml/badge.svg?branch=main"></a>
  <a href="https://github.com/MRX7999/ParrotDeck/releases/latest"><img alt="Release" src="https://img.shields.io/github/v/release/MRX7999/ParrotDeck?color=ff9f43"></a>
  <a href="https://github.com/MRX7999/ParrotDeck/releases"><img alt="Downloads across all releases" src="https://img.shields.io/github/downloads/MRX7999/ParrotDeck/total?label=downloads%20%2F%20all&color=4fd1c5"></a>
  <a href="https://github.com/MRX7999/ParrotDeck/releases/latest"><img alt="Latest release downloads" src="https://img.shields.io/github/downloads/MRX7999/ParrotDeck/latest/total?label=downloads%20%2F%20latest&color=6ca0ff"></a>
  <a href="https://github.com/MRX7999/ParrotDeck/stargazers"><img alt="Stars" src="https://img.shields.io/github/stars/MRX7999/ParrotDeck?style=flat&color=facc15"></a>
  <a href="https://github.com/MRX7999/ParrotDeck/commits/main"><img alt="Last commit" src="https://img.shields.io/github/last-commit/MRX7999/ParrotDeck?color=b794f6"></a>
  <img alt="macOS 14+" src="https://img.shields.io/badge/macOS-14%2B%20%C2%B7%20Apple%20Silicon-1f2937">
  <img alt="iPadOS 17+" src="https://img.shields.io/badge/iPadOS-17%2B-1f2937">
  <a href="LICENSE"><img alt="License: MIT" src="https://img.shields.io/badge/license-MIT-f472b6"></a>
</p>

<p align="center">
  <b>Your own Parrot OS desktop in the cloud, opened from a Mac or an iPad with a passkey.</b><br>
  <a href="#quick-start">Quick start</a> · <a href="#how-it-works">How it works</a> · <a href="#measurements">Measurements</a> · <a href="docs/user-guide.md">User guide</a> · <a href="docs/security.md">Security</a><br>
  <b>English</b> · <a href="README.ru.md">Русский</a>
</p>

![Parrot OS desktop in the ParrotDeck window](docs/images/desktop.png)

ParrotDeck creates a server in your DigitalOcean account, turns it into Parrot OS with the Hyprland desktop, and opens that desktop in a native window. There is no ParrotDeck cloud in between: the app talks to DigitalOcean and to your server only. If the direct path is blocked, the same connection goes through Tor.

## Quick start

| Device | File | Downloads |
|---|---|---|
| Mac with Apple Silicon, macOS 14+ | [ParrotDeck-1.0.0-macOS-arm64.zip](https://github.com/MRX7999/ParrotDeck/releases/download/v1.0.0/ParrotDeck-1.0.0-macOS-arm64.zip) | ![Mac downloads](https://img.shields.io/github/downloads/MRX7999/ParrotDeck/v1.0.0/ParrotDeck-1.0.0-macOS-arm64.zip?label=%E2%86%93&color=4fd1c5) |
| iPad, iPadOS 17+ | [ParrotDeck-1.0.0-iPadOS-unsigned.ipa](https://github.com/MRX7999/ParrotDeck/releases/download/v1.0.0/ParrotDeck-1.0.0-iPadOS-unsigned.ipa) | ![iPad downloads](https://img.shields.io/github/downloads/MRX7999/ParrotDeck/v1.0.0/ParrotDeck-1.0.0-iPadOS-unsigned.ipa?label=%E2%86%93&color=4fd1c5) |

Unzip the archive, move **ParrotDeck** to Applications and run this once. It is needed because the app is not notarized by Apple:

```bash
xattr -dr com.apple.quarantine /Applications/ParrotDeck.app
```

1. Create a [DigitalOcean token](https://cloud.digitalocean.com/account/api/tokens/new) and paste it into the app.
2. Press **+**, choose a size and a region, press **Create**. Billing starts right away.
3. When setup finishes (usually 15–30 minutes), press **Open** and create a passkey.

The iPad file is unsigned: install it with Sideloadly or a similar tool and your own Apple ID. Connect the iPad and check the Tor route while the direct path still works. [Getting started](docs/getting-started.md) covers both. Checksums are in [SHA256SUMS.txt](https://github.com/MRX7999/ParrotDeck/releases/download/v1.0.0/SHA256SUMS.txt).

<details>
<summary><b>Build from source</b></summary>

```bash
git clone https://github.com/MRX7999/ParrotDeck.git && cd ParrotDeck
brew install go                       # build dependency
xcode-select --install                # skip if already installed
scripts/build-app.sh --install
```

The script builds the app and installs it in Applications. The iPad build is described in [Architecture](docs/architecture.md#builds).

</details>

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

## How it works

<p align="center"><img src="docs/visuals/workflow.svg" alt="Create, convert, sign in, work, add devices" width="100%"></p>

<p align="center"><img src="docs/visuals/route.svg" alt="Direct route over HTTPS and SSH, or the fallback through a bridge and Tor to an onion service" width="100%"></p>

<details>
<summary><b>Component diagram</b></summary>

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

</details>

## Measurements

<p align="center"><img src="docs/visuals/setup.svg" alt="Setup time by step, 11 minutes 10 seconds in total" width="100%"></p>

<p align="center"><img src="docs/visuals/memory.svg" alt="Idle memory: Hyprland 150 MB, ParrotDeck services 21 MB" width="100%"></p>

[Method](docs/benchmarks/README.md) · [Raw data](docs/benchmarks/2026-12-22-lab.json)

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

ParrotDeck is an independent project, not affiliated with Parrot Security, DigitalOcean, the Tor Project or Apple. [Changelog](CHANGELOG.md) · [Report a vulnerability](SECURITY.md)

## License

The source code is under the [MIT License](LICENSE). The built Mac and iPad apps are distributed under [GPL-3.0](licenses/GPL-3.0.txt), because the obfs4 bridge support linked into them contains GPL code. Third-party components keep their own licences, collected in [THIRD-PARTY-NOTICES.txt](THIRD-PARTY-NOTICES.txt).
