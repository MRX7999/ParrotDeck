# Security

[Overview](../README.md) · [Getting started](getting-started.md) · [User guide](user-guide.md) · [Network and Tor](network.md) · **Security** · [Operations](operations.md) · [Architecture](architecture.md) · [Русский](ru/security.md)

## Trust boundaries

| Party | What it can do |
|---|---|
| Your Mac | Everything: root over SSH, server deletion through the DigitalOcean token |
| A paired iPad | Root over SSH and the Tor route. It has no DigitalOcean token until you enter one there |
| A browser with a passkey | The desktop, clipboard, files and RDP requests |
| DigitalOcean | Controls the machine and its disk, like any cloud provider |
| Network provider | Sees the server address, or a bridge when Tor is used. Does not see the content |

The desktop user can run `sudo` with the Parrot password. Treat a signed-in desktop as full control of the server.

## Exposed ports

| Port | Purpose | Protection |
|---|---|---|
| 22 | SSH | Keys only; passwords are off |
| 80 | Certificate issue, redirect to HTTPS | No content |
| 443 | Gateway | TLS and passkey |
| 3389 | RDP | Closed; opens for 10 minutes for one address after sign-in |

Everything else is dropped by nftables. The onion service forwards 22, 443 and 3389 to the server itself, and a client without an invited key cannot reach it.

## Authentication

- **Passkey:** discoverable credential with user verification required, bound to the server's address.
- **Session:** 12 hours, in a `Secure`, `HttpOnly`, `SameSite=Strict` cookie. Requests from another origin are refused.
- **Enrolment link:** one use, 15 minutes, issued only over SSH.
- **Unauthenticated calls:** limited to 30 per minute per address.
- **Device key (Tor):** P-256. It lives in the Secure Enclave where available and requires user presence for every signature.
- **SSH host key:** generated on the Mac before the server exists and checked from the first connection, so there is no "trust on first use" step.

## Secrets

| Secret | Location |
|---|---|
| DigitalOcean token | Device keychain, available only while unlocked, not synced |
| SSH key and Tor client key | `~/Library/Application Support/ParrotDeck`, readable by your user only |
| Passkeys | Your passkey provider; the server keeps only public keys |
| Parrot password | On the server, readable by root; shown in the app on request |
| RDP password | On the server until the next request |

A pairing code contains a private SSH key and a Tor key. Anyone who copies it gets full access until it is revoked.

## Server hardening

- The gateway runs as its own unprivileged user in a systemd sandbox. A small separate helper with root rights opens RDP.
- Desktop programs cannot read the cloud metadata service.
- The Parrot keyring, the RDP server, Tor and the bridge transports are pinned by SHA-256.
- Updates are not automatic: `unattended-upgrades` is switched off so that a package change cannot break the desktop unattended. Install updates yourself, see [Operations](operations.md#updates).

## Revoking access

| Situation | Action |
|---|---|
| A passkey is lost or no longer needed | Add another one, then delete the old one in the desktop toolbar → **Access**. The last passkey cannot be deleted there |
| All passkeys are lost | Main window → **Access → Another passkey → Add** issues a new link over SSH |
| The iPad is lost | **Connect iPad → Revoke this code** is available while that code is on screen. Afterwards run the commands below |
| The DigitalOcean token leaked | Delete it in the DigitalOcean panel, create another and save it in Settings |
| The Mac is lost | Delete the token, then delete the server from the DigitalOcean panel |

To remove a paired device later, connect with **SSH command** and run:

```bash
grep -o 'parrotdeck-[^ ]*$' /root/.ssh/authorized_keys          # list invitations
ID=paste-the-part-after-parrotdeck-
sed -i "/ parrotdeck-$ID\$/d" /root/.ssh/authorized_keys /home/*/.ssh/authorized_keys
/opt/parrotdeck/bin/deck-onion remove "deck-$ID"
```

Then open the desktop toolbar → **Access** and delete that device's sign-in key.

## Known limits

- The code has not had an independent security audit.
- The Mac app is not notarized, and the iPad app is signed by your sideloading tool.
- The RDP server is third-party software at an early version; keep it closed when not in use.
- Use the security tools only on systems you own or are authorized to test. [DigitalOcean's acceptable use policy](https://www.digitalocean.com/legal/acceptable-use-policy) also applies to traffic from the server.
