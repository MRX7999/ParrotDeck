# Network and Tor

[Overview](../README.md) · [Getting started](getting-started.md) · [User guide](user-guide.md) · **Network and Tor** · [Security](security.md) · [Operations](operations.md) · [Architecture](architecture.md) · [Русский](ru/network.md)

## Routes

![Connection settings](images/settings-connection.png)

| Mode | Behaviour |
|---|---|
| Automatic | Direct first. The app switches to Tor when the server does not answer or the connection keeps dropping |
| Direct only | Tor is never started |
| Always Tor | Desktop, SSH, RDP and folders all go through Tor. Noticeably slower |

The automatic check downloads a whole file from the server, because some filters let a connection start and choke it later. During setup, three SSH handshakes that go silent also trigger the switch. A change of network starts the choice from the beginning.

```mermaid
sequenceDiagram
  participant App
  participant Direct as Direct path
  participant Bridge as Bridge
  participant Onion as Onion service on the server
  App->>Direct: test download
  alt works
    Direct-->>App: file received
    App->>Direct: desktop over HTTPS
  else blocked or stalled
    App->>Bridge: WebTunnel, then obfs4, then Snowflake
    Bridge->>Onion: Tor circuit, client key required
    Onion-->>App: desktop over HTTPS inside Tor
  end
```

## Bridges

Bridges hide from the network provider that Tor is in use. The app requests them from the Tor Project and refreshes them once Tor works; working ones are kept next to new ones. The order is:

1. your own bridges;
2. the type that worked last time;
3. WebTunnel, obfs4, Snowflake.

To add your own, paste one line per bridge in Settings → Connection. Lines from Tor Browser and the Tor Project's bridge bot are accepted as they are:

```
webtunnel [2001:db8::1]:443 0123456789ABCDEF0123456789ABCDEF01234567 url=https://bridge.example/path
```

The app currently requests the bridge set the Tor Project publishes for Russia. In other countries it may be a poor fit, so add your own bridges there. The Tor Project [describes WebTunnel as the most universal option in Russia](https://support.torproject.org/ru/tor-browser/circumvention/connecting-from-censored-regions/).

## Sign-in over Tor

Passkeys are not used on this route. The app signs in with a separate device key, confirmed by Touch ID, Face ID or the device passcode. Its key was registered over SSH, so it works even if the direct address never opens.

## What Tor does not solve

- **Allowlist mode.** When a carrier lets through only approved addresses, bridges do not work either.
- **Creating servers.** The app has to reach the DigitalOcean API.
- **Anonymity of the server.** The onion service uses a single-hop circuit for speed. It hides neither the server's location nor the fact that it is yours. The device still uses a full Tor circuit.
