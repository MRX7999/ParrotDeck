# Changelog

## 1.0.0

First public release. [Русский ниже](#русский)

### Download

| File | For |
|---|---|
| `ParrotDeck-1.0.0-macOS-arm64.zip` | Mac with Apple Silicon, macOS 14 or later |
| `ParrotDeck-1.0.0-iPadOS-unsigned.ipa` | iPad, iPadOS 17 or later. Sign it with your own Apple ID in a sideloading tool |
| `SHA256SUMS.txt` | Checksums: `shasum -a 256 -c SHA256SUMS.txt --ignore-missing` |
| `THIRD-PARTY-NOTICES.txt` | Licences of the bundled components |
| `GPL-3.0.txt` | Licence of the built apps; the source code is under MIT |

The Mac app is signed ad hoc and not notarized by Apple. After moving it to Applications, run once:

```bash
xattr -dr com.apple.quarantine /Applications/ParrotDeck.app
```

### What it does

- Creates a DigitalOcean droplet and turns it into Parrot OS 7.5 with Hyprland; setup resumes where it stopped.
- Passkey sign-in, a built-in client with sound, RDP opened for 10 minutes on demand.
- Shared clipboard, files and folders between the Mac or iPad and Parrot.
- Switches to a private onion service through WebTunnel, obfs4 or Snowflake when the direct path fails.
- English by default, Russian in Settings → Desktop.

### Not checked yet

A physical iPad, a full Windows App session, Snowflake, and sound over Tor. The full list is in [Verification status](https://github.com/MRX7999/ParrotDeck/blob/main/docs/operations.md#verification-status).

### Русский

Первый публичный выпуск. Для Mac с Apple Silicon скачайте `ParrotDeck-1.0.0-macOS-arm64.zip`, для iPad — `ParrotDeck-1.0.0-iPadOS-unsigned.ipa` и установите его через Sideloadly со своим Apple ID. Приложение для Mac не заверено Apple: перенесите его в «Программы» и один раз выполните команду `xattr` выше. На настоящем iPad сборка ещё не проверялась. [Документация на русском](https://github.com/MRX7999/ParrotDeck/blob/main/README.ru.md).
