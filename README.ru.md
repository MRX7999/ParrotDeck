<p align="center"><img src="app/AppIcon.png" width="112" alt="Значок ParrotDeck"></p>
<h1 align="center">ParrotDeck</h1>
<p align="center">Собственный рабочий стол Parrot OS в облаке: открывается с Mac и iPad по passkey.</p>
<p align="center">
  <img alt="Версия 1.0.0" src="https://img.shields.io/badge/version-1.0.0-0A857D">
  <img alt="macOS 14 и новее" src="https://img.shields.io/badge/macOS-14%2B-1f2937">
  <img alt="iPadOS 17 и новее" src="https://img.shields.io/badge/iPadOS-17%2B-1f2937">
  <img alt="Parrot OS 7.5" src="https://img.shields.io/badge/Parrot%20OS-7.5-0A857D">
</p>
<p align="center"><a href="README.md">English</a> · <b>Русский</b></p>

![Рабочий стол Parrot OS в окне ParrotDeck](docs/images/desktop.png)

ParrotDeck создаёт сервер в вашем аккаунте DigitalOcean, превращает его в Parrot OS с рабочим столом Hyprland и открывает этот стол в обычном окне. Своего облака у ParrotDeck нет: приложение общается только с DigitalOcean и вашим сервером. Если прямой путь заблокирован, то же соединение идёт через Tor.

## Возможности

| Что | Подробнее |
|---|---|
| Создание сервера | Одна форма: мощность, регион, состав, свой домен по желанию. Установка идёт на сервере, приложение можно закрыть |
| Вход | Passkey с обязательной проверкой пользователя. SSH принимает только ключи |
| Встроенный клиент | Рабочий стол, звук, буфер и файлы по одному HTTPS-соединению |
| RDP | Включается по кнопке на 10 минут, для одного адреса, с одноразовым паролем |
| Связь систем | Общий буфер для текста, картинок и файлов, папки с Mac и iPad внутри Parrot, файлы Parrot в Finder |
| Блокировки | Сам переходит на закрытый onion-сервис через мосты WebTunnel, obfs4 или Snowflake |
| Языки | По умолчанию английский, русский в Settings → Desktop |

## Экраны

Снимки сделаны на английском, он включён по умолчанию.

| Главное окно | Новый сервер |
|---|---|
| ![Главное окно](docs/images/main.png) | ![Форма нового сервера](docs/images/new-server.png) |
| **Ход установки** | **RDP по кнопке** |
| ![Ход установки](docs/images/progress.png) | ![Окно RDP](docs/images/rdp.png) |

## Как всё связано

```mermaid
flowchart LR
  subgraph devices[Ваши устройства]
    M[ParrotDeck<br>Mac / iPad]
    R[Клиент RDP]
  end
  DO[API DigitalOcean]
  subgraph server[Ваш сервер: Parrot OS]
    G[Шлюз<br>HTTPS и passkey]
    H[Сеанс Hyprland]
    A[Агент<br>буфер, файлы, звук]
    P[Сервер RDP]
    O[Onion-сервис]
  end
  M -- создание, питание, удаление --> DO
  M -- "HTTPS 443" --> G
  M -- "SSH 22" --> A
  M -. "мост и Tor" .-> O
  O --> G
  R -- "3389, 10 минут" --> P
  G --> H
  G --> A
  P --> H
```

## Быстрый старт

```bash
git clone https://github.com/MRX7999/ParrotDeck.git && cd ParrotDeck
brew install go                       # нужен для сборки
xcode-select --install                # если ещё не установлено
scripts/build-app.sh --install
```

1. Создайте [токен DigitalOcean](https://cloud.digitalocean.com/account/api/tokens/new) и вставьте его в приложение.
2. Нажмите **+**, выберите мощность и регион, нажмите **«Создать»**. Списания начинаются сразу.
3. Когда установка закончится (обычно 15–30 минут), нажмите **«Открыть»** и создайте passkey.

Подключите iPad и проверьте путь через Tor, пока работает прямое соединение. Порядок описан в [«Начале работы»](docs/ru/getting-started.md).

## Документация

| Раздел | О чём |
|---|---|
| [Начало работы](docs/ru/getting-started.md) | Установка на Mac и iPad, токен, первый сервер |
| [Руководство](docs/ru/user-guide.md) | Рабочий стол, клавиши, буфер, папки, RDP, звук |
| [Сеть и Tor](docs/ru/network.md) | Маршруты, мосты, поведение при блокировках |
| [Безопасность](docs/ru/security.md) | Границы доверия, ключи, порты, ограничения, отзыв доступа |
| [Эксплуатация](docs/ru/operations.md) | Обновления, журналы, восстановление, расходы, неполадки |
| [Устройство](docs/ru/architecture.md) | Компоненты, шаги установки, исходники, сборка, сторонние части |

## Состояние

Версия 1.0.0. Что проверено, а что нет, перечислено в разделе [«Эксплуатация → Что проверено»](docs/ru/operations.md#что-проверено). Приложение для Mac подписано локально и не заверено Apple, сборка для iPad не подписана и ставится через Sideloadly.

ParrotDeck — самостоятельный проект, не связанный с Parrot Security, DigitalOcean, Tor Project и Apple. Файла лицензии в репозитории пока нет, поэтому права на использование кода не предоставляются. У сторонних частей [свои лицензии](docs/ru/architecture.md#сторонние-части).
