# Getting started

[Overview](../README.md) · **Getting started** · [User guide](user-guide.md) · [Network and Tor](network.md) · [Security](security.md) · [Operations](operations.md) · [Architecture](architecture.md) · [Русский](ru/getting-started.md)

## Requirements

| Item | Requirement |
|---|---|
| Mac | Apple Silicon, macOS 14 or later |
| iPad | iPadOS 17 or later, and a sideloading tool such as Sideloadly |
| Cloud | A DigitalOcean account with billing enabled |
| Server size | At least 2 vCPU and 4 GB of memory; 4 vCPU and 8 GB is the default choice |

## Install on a Mac

1. Download the Mac archive from the [latest release](https://github.com/MRX7999/ParrotDeck/releases/latest) and unzip it.
2. Move **ParrotDeck** to Applications.
3. Run once, because the app is not notarized by Apple:

```bash
xattr -dr com.apple.quarantine /Applications/ParrotDeck.app
```

### Build it yourself

You need Go and the Xcode Command Line Tools; the full Xcode is not required.

```bash
git clone https://github.com/MRX7999/ParrotDeck.git && cd ParrotDeck
brew install go
xcode-select --install     # skip if already installed
scripts/build-app.sh --install
```

The script builds the app and places it in `/Applications`, or in `~/Applications` if the former is not writable. A running ParrotDeck is asked to quit first. The signature is local (ad hoc).

## Create a DigitalOcean token

[Create a personal access token](https://cloud.digitalocean.com/account/api/tokens/new) with full access, or with these scopes: `droplet`, `ssh_key`, `regions`, `sizes`, `actions`, `domain`. Paste it on the first screen or in Settings → DigitalOcean. The token stays in the device's keychain and is never sent to the server.

![First screen](images/welcome.png)

## Create a server

![New server form](images/new-server.png)

| Field | Meaning |
|---|---|
| Performance | The desktop is drawn by the processor, so more cores mean a smoother picture. The price is loaded from DigitalOcean |
| Contents | **Hyprland** is a clean desktop. **Hyprland Security** adds the full Parrot toolset in the background after the desktop is ready |
| Domain | Optional. Without it the address is `<ip>.sslip.io`. If DigitalOcean hosts the zone, the A record is created for you; otherwise create it yourself |

Billing starts when you press **Create**. Setup has 14 steps and usually takes 15–30 minutes. It runs on the server, so the app can be closed. If a step fails, open the log and press **Continue setup**: finished steps are not repeated.

![Setup progress](images/progress.png)

## Sign in for the first time

Press **Open**. The app opens a system window where you create a passkey for this server. Later sign-ins use the same passkey.

![Sign-in](images/sign-in.png)

A passkey belongs to the server's address. A recreated server without your own domain gets a new address and needs a new passkey. With your own domain the address stays, but passkeys are stored on the server, so a recreated server still needs a new one.

## Connect an iPad

1. Download the iPad file (`.ipa`) from the [latest release](https://github.com/MRX7999/ParrotDeck/releases/latest).
2. Open the file in Sideloadly, choose the iPad and your Apple ID, press Start.
3. On the Mac press **Connect iPad** and point the iPad camera at the code.

<p><img src="images/ipad-main.png" width="360" alt="ParrotDeck on iPad: main screen"> <img src="images/ipad-main-light.png" width="360" alt="ParrotDeck on iPad: light appearance"></p>

The code gives full access to the server, including SSH and the Tor route. Do not show it to anyone. **Revoke this code** in the same window cancels its SSH and Tor access.

**Without the app:** choose **Just Safari** in the same window. The link works once, expires in 15 minutes, and works over the direct connection only.

## Before you travel

Creating a server and pairing an iPad need more of the network than using them does. While the connection is free:

- [ ] Sign in once on every device.
- [ ] Set the route to **Always Tor** in Settings → Connection, open the desktop, then switch back to **Automatic**.
- [ ] Add a second passkey: **Access → Another passkey → Add**.
