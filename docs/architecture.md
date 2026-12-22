# Architecture

[Overview](../README.md) · [Getting started](getting-started.md) · [User guide](user-guide.md) · [Network and Tor](network.md) · [Security](security.md) · [Operations](operations.md) · **Architecture** · [Русский](ru/architecture.md)

## Components

```mermaid
flowchart TB
  subgraph app[ParrotDeck app, Swift]
    UI[SwiftUI windows] --> Core[DeckCore<br>DigitalOcean, SSH, SFTP]
    Core --> Router[Router<br>direct or Tor]
    Router --> Tor[DeckTor<br>Tor and bridges]
    UI --> Web[Web view<br>desktop client]
  end
  subgraph srv[Server, Parrot OS]
    GW[parrotdeck-gateway<br>unprivileged]
    HP[parrotdeck-helper<br>root]
    subgraph ses[Desktop user]
      HY[Hyprland]
      VNC[wayvnc<br>UNIX socket]
      RDP[hypr-rdp]
      GA[deck-guest]
    end
    FW[nftables]
    ON[Tor onion service]
  end
  Web -- HTTPS, WebSocket --> GW
  Core -- SSH --> GA
  ON --> GW
  GW --> VNC --> HY
  GW --> GA
  GW --> HP
  HP --> FW
  HP --> RDP --> HY
```

| Component | Role |
|---|---|
| `parrotdeck-gateway` | TLS, passkeys, sessions, the web client, a bridge to the desktop. It is the only part facing the network besides SSH and RDP |
| `parrotdeck-helper` | Opens and closes RDP in the firewall, issues the one-time password, restarts the session |
| `parrotdeck-session` | Hyprland on a virtual display, without a graphics card |
| `deck-guest` | Clipboard, files, sound and shared folders inside the desktop session |
| `tor@parrotdeck` | Onion service with client authorization, separate from any other Tor on the server |

The VNC stream never leaves the server in its own form: wayvnc listens on a UNIX socket, and the gateway passes it on inside HTTPS after sign-in.

## Setup steps

1. **On DigitalOcean:** the app creates a Debian 13 droplet with a prepared SSH host key and waits for its address and SSH.
2. **On the server:** a detached systemd unit runs `server/provision.sh`:

| Step | Result |
|---|---|
| `base` | Checks Debian 13, adds swap |
| `repo`, `core` | Parrot repositories, conversion to Parrot OS |
| `kernel` | Full kernel. Debian's cloud kernel has no DRM, and Hyprland needs it |
| `desktop`, `rdp`, `tor`, `guest` | Desktop and services |
| `user`, `services` | Desktop user, gateway, firewall |
| `reboot`, `verify` | Boot into Parrot and a check that the desktop and the gateway answer |

Finished steps are recorded, so a repeated run continues where it stopped.

## Source layout

```
app/        Mac and iPad app: SwiftUI, DeckCore, DeckTor, and DeckLab for console checks
gateway/    Go gateway, guest agent, privileged helper, web client
server/     Installer, systemd units, firewall, onion service
scripts/    Builds and pinned downloads
docs/       This documentation, Russian version in docs/ru
```

## Builds

| Target | Command | Needs |
|---|---|---|
| Mac app | `scripts/build-app.sh [--install]` | Go, Command Line Tools |
| iPad app (unsigned IPA) | `scripts/build-ipad.sh` | Full Xcode, Go, XcodeGen |
| iPad app in CI | `gh workflow run iPad` | A free GitHub macOS runner |
| Release | Push a tag, then `gh workflow run Release --ref v1.0.1` | Nothing locally: GitHub builds both apps and publishes them with checksums |
| Gateway tests | `cd gateway && go test ./...` | Go |

## Third-party software

| Component | Use | Version |
|---|---|---|
| [noVNC](https://github.com/novnc/noVNC) | Desktop view, MPL 2.0; copy and licence texts in `gateway/third_party/novnc` | Bundled |
| [hypr-rdp](https://github.com/MuNeNiCK/hypr-rdp) | RDP server, downloaded during setup | 0.1.11 |
| [go-webauthn](https://github.com/go-webauthn/webauthn) | Passkeys | 0.18.2 |
| [coder/websocket](https://github.com/coder/websocket) | WebSocket | 1.8.17 |
| [Tor.framework](https://github.com/iCepa/Tor.framework) | Tor in the app | 409.18.1 |
| [IPtProxy](https://github.com/tladesignz/IPtProxy) | WebTunnel, obfs4, Snowflake | 5.10.0 |
| [SwiftNIO SSH](https://github.com/apple/swift-nio-ssh) | SSH in the app | 0.15.5 |

Licence texts of everything linked into the apps are in [THIRD-PARTY-NOTICES.txt](../THIRD-PARTY-NOTICES.txt), rebuilt by `scripts/notices.sh`. IPtProxy includes lyrebird, parts of which are under GPL-3.0 or later; this is why the built apps are distributed under [GPL-3.0](../licenses/GPL-3.0.txt), while the source code in this repository is under the [MIT License](../LICENSE).

Parrot OS, Hyprland, wayvnc, Tor and other server packages come from the Parrot repositories under their own licences.
