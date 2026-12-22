# User guide

[Overview](../README.md) · [Getting started](getting-started.md) · **User guide** · [Network and Tor](network.md) · [Security](security.md) · [Operations](operations.md) · [Architecture](architecture.md) · [Русский](ru/user-guide.md)

## Main window

![Main window in the light appearance](images/main-light.png)

The picture shows the last view of the desktop and is stored on this device only. The strip under the name shows the current route: direct, or through a bridge and Tor.

## Desktop

![Desktop window](images/desktop.png)

The left part of the toolbar controls Parrot, the right part controls the connection. **Super** is held for the next key, which helps on a touch screen.

| Action | Shortcut |
|---|---|
| Application menu | Command+D |
| Terminal | Command+T |
| Files | Command+E |
| Close the window in Parrot | Command+Q |
| Full screen (Mac) | Control+Command+F |

Command works as Super. The ⌘ button in the title bar turns this off, and shortcuts then belong to macOS again.

**Sound** starts with the button on the toolbar. The microphone is not passed to Parrot.

## Clipboard and files

| What | How |
|---|---|
| Text and images | Copy on one side, paste on the other |
| Files to Parrot | Copy in Finder and paste in the Parrot file manager, or drop them onto the window |
| Files from Parrot | Copy in the Parrot file manager, paste in Finder |

| Limit | Mac | iPad |
|---|---|---|
| Automatic clipboard | On | Off; can be turned on in Settings → Desktop |
| Files sent automatically | Up to 20 MB | — |
| Files sent with the Clipboard button | Up to 500 MB | Up to 500 MB |
| Files fetched from Parrot automatically | Up to 50 MB | — |

For anything larger use a shared folder. Items that password managers mark as confidential are not sent automatically.

![Desktop settings](images/settings-desktop.png)

## Shared folders

- **Device to Parrot:** Shared folders → **+**. The folder appears in Parrot under `~/Shared` while ParrotDeck is open. It can be made read-only.
- **Parrot to Mac:** Parrot files in Finder → **Mount disk**. The disk appears in `~/ParrotDeck/<server>`.

On an iPad, shared folders work only while ParrotDeck is on screen.

These are not hypervisor drivers: the server is in the cloud, so an agent inside Parrot and FUSE do the same job over the encrypted connection. Speed depends on your network.

## RDP

![RDP dialog](images/rdp.png)

1. Open the desktop and press **RDP → Open RDP**.
2. Port 3389 opens for 10 minutes, only for the address you pressed the button from.
3. Use **Open RDP** or the `.rdp` file with an RDP client such as Windows App. Copy the password from the dialog.

A new request cancels the old password. A session already in progress is not interrupted when the time runs out. The desktop is resized to the screen the button was pressed on.

Without Tor, connect from the same device and network the button was pressed on. Over Tor, ParrotDeck opens RDP at `127.0.0.1` on this device; on an iPad that lasts only while ParrotDeck is on screen.

## Language

Settings → Desktop → Language switches the app. The desktop page in a browser has its own language button.

<img src="images/settings-ru.png" width="420" alt="Settings in Russian">
