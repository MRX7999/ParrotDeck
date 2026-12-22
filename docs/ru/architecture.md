# Устройство

[Обзор](../../README.ru.md) · [Начало работы](getting-started.md) · [Руководство](user-guide.md) · [Сеть и Tor](network.md) · [Безопасность](security.md) · [Эксплуатация](operations.md) · **Устройство** · [English](../architecture.md)

## Компоненты

```mermaid
flowchart TB
  subgraph app[Приложение ParrotDeck, Swift]
    UI[Окна SwiftUI] --> Core[DeckCore<br>DigitalOcean, SSH, SFTP]
    Core --> Router[Router<br>напрямую или Tor]
    Router --> Tor[DeckTor<br>Tor и мосты]
    UI --> Web[Веб-клиент<br>рабочего стола]
  end
  subgraph srv[Сервер, Parrot OS]
    GW[parrotdeck-gateway<br>без прав]
    HP[parrotdeck-helper<br>root]
    subgraph ses[Пользователь рабочего стола]
      HY[Hyprland]
      VNC[wayvnc<br>сокет UNIX]
      RDP[hypr-rdp]
      GA[deck-guest]
    end
    FW[nftables]
    ON[Onion-сервис Tor]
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

| Компонент | Роль |
|---|---|
| `parrotdeck-gateway` | TLS, passkey, сеансы, веб-клиент и мост к рабочему столу. Кроме SSH и RDP, только он обращён в сеть |
| `parrotdeck-helper` | Открывает и закрывает RDP в firewall, выдаёт одноразовый пароль, перезапускает сеанс |
| `parrotdeck-session` | Hyprland на виртуальном экране, без видеокарты |
| `deck-guest` | Буфер, файлы, звук и общие папки внутри сеанса |
| `tor@parrotdeck` | Onion-сервис с авторизацией клиентов, отдельный от другого Tor на сервере |

Поток VNC в чистом виде сервер не покидает: wayvnc слушает сокет UNIX, а шлюз передаёт картинку внутри HTTPS после входа.

## Шаги установки

1. **В DigitalOcean:** приложение создаёт сервер с Debian 13 и заранее подготовленным ключом SSH, ждёт адрес и SSH.
2. **На сервере:** отдельная служба systemd выполняет `server/provision.sh`:

| Шаг | Результат |
|---|---|
| `base` | Проверка Debian 13, файл подкачки |
| `repo`, `core` | Репозитории Parrot, превращение в Parrot OS |
| `kernel` | Полное ядро. В облачном ядре Debian нет DRM, а без него Hyprland не запускается |
| `desktop`, `rdp`, `tor`, `guest` | Рабочий стол и службы |
| `user`, `services` | Пользователь, шлюз, firewall |
| `reboot`, `verify` | Загрузка в Parrot и проверка, что стол и шлюз отвечают |

Готовые шаги запоминаются, повторный запуск продолжает с места остановки.

## Исходники

```
app/        приложение для Mac и iPad: SwiftUI, DeckCore, DeckTor и DeckLab для проверки в консоли
gateway/    шлюз на Go, агент рабочего стола, помощник с правами root, веб-клиент
server/     установщик, службы systemd, firewall, onion-сервис
scripts/    сборка и загрузка закреплённых версий
docs/       документация, русская версия в docs/ru
```

## Сборка

| Что | Команда | Нужно |
|---|---|---|
| Приложение для Mac | `scripts/build-app.sh [--install]` | Go, Command Line Tools |
| Приложение для iPad (IPA без подписи) | `scripts/build-ipad.sh` | Полный Xcode, Go, XcodeGen |
| То же на GitHub | `gh workflow run iPad` | Свободная машина macOS на GitHub |
| Выпуск | Отправить тег, затем `gh workflow run Release --ref v1.0.1` | Локально ничего: GitHub соберёт оба приложения и опубликует их с контрольными суммами |
| Тесты шлюза | `cd gateway && go test ./...` | Go |

## Сторонние части

| Часть | Зачем | Версия |
|---|---|---|
| [noVNC](https://github.com/novnc/noVNC) | Показ рабочего стола, MPL 2.0; копия и лицензии в `gateway/third_party/novnc` | В репозитории |
| [hypr-rdp](https://github.com/MuNeNiCK/hypr-rdp) | Сервер RDP, загружается при установке | 0.1.11 |
| [go-webauthn](https://github.com/go-webauthn/webauthn) | Passkey | 0.18.2 |
| [coder/websocket](https://github.com/coder/websocket) | WebSocket | 1.8.17 |
| [Tor.framework](https://github.com/iCepa/Tor.framework) | Tor в приложении | 409.18.1 |
| [IPtProxy](https://github.com/tladesignz/IPtProxy) | WebTunnel, obfs4, Snowflake | 5.10.0 |
| [SwiftNIO SSH](https://github.com/apple/swift-nio-ssh) | SSH в приложении | 0.15.5 |

Тексты лицензий всего, что вшито в приложения, собраны в [THIRD-PARTY-NOTICES.txt](../../THIRD-PARTY-NOTICES.txt), файл обновляет `scripts/notices.sh`. В IPtProxy входит lyrebird, часть его кода под GPL-3.0 или новее, поэтому собранные приложения распространяются под [GPL-3.0](../../licenses/GPL-3.0.txt), а исходный код в этом репозитории — под [лицензией MIT](../../LICENSE).

Parrot OS, Hyprland, wayvnc, Tor и остальные пакеты сервера приходят из репозиториев Parrot под своими лицензиями.
