<p align="center"><img src="docs/visuals/banner.ru.svg" alt="ParrotDeck: Mac и iPad соединяются с вашим сервером по HTTPS или через мост и Tor" width="100%"></p>

<p align="center">
  <a href="https://github.com/MRX7999/ParrotDeck/actions/workflows/ci.yml"><img alt="Сборка" src="https://github.com/MRX7999/ParrotDeck/actions/workflows/ci.yml/badge.svg?branch=main"></a>
  <a href="https://github.com/MRX7999/ParrotDeck/releases/latest"><img alt="Выпуск" src="https://img.shields.io/github/v/release/MRX7999/ParrotDeck?color=ff9f43"></a>
  <a href="https://github.com/MRX7999/ParrotDeck/releases"><img alt="Все загрузки" src="https://img.shields.io/github/downloads/MRX7999/ParrotDeck/total?label=downloads%20%2F%20all&color=4fd1c5"></a>
  <a href="https://github.com/MRX7999/ParrotDeck/releases/latest"><img alt="Загрузки последнего выпуска" src="https://img.shields.io/github/downloads/MRX7999/ParrotDeck/latest/total?label=downloads%20%2F%20latest&color=6ca0ff"></a>
  <a href="https://github.com/MRX7999/ParrotDeck/stargazers"><img alt="Звёзды" src="https://img.shields.io/github/stars/MRX7999/ParrotDeck?style=flat&color=facc15"></a>
  <a href="https://github.com/MRX7999/ParrotDeck/commits/main"><img alt="Последний коммит" src="https://img.shields.io/github/last-commit/MRX7999/ParrotDeck?color=b794f6"></a>
  <img alt="macOS 14+" src="https://img.shields.io/badge/macOS-14%2B%20%C2%B7%20Apple%20Silicon-1f2937">
  <img alt="iPadOS 17+" src="https://img.shields.io/badge/iPadOS-17%2B-1f2937">
  <a href="LICENSE"><img alt="Лицензия MIT" src="https://img.shields.io/badge/license-MIT-f472b6"></a>
</p>

<p align="center">
  <b>Собственный рабочий стол Parrot OS в облаке: открывается с Mac и iPad по passkey.</b><br>
  <a href="#быстрый-старт">Быстрый старт</a> · <a href="#как-это-работает">Как работает</a> · <a href="#замеры">Замеры</a> · <a href="docs/ru/user-guide.md">Руководство</a> · <a href="docs/ru/security.md">Безопасность</a><br>
  <a href="README.md">English</a> · <b>Русский</b>
</p>

![Рабочий стол Parrot OS в окне ParrotDeck](docs/images/desktop.png)

ParrotDeck создаёт сервер в вашем аккаунте DigitalOcean, превращает его в Parrot OS с рабочим столом Hyprland и открывает этот стол в обычном окне. Своего облака у ParrotDeck нет: приложение общается только с DigitalOcean и вашим сервером. Если прямой путь заблокирован, то же соединение идёт через Tor.

## Быстрый старт

| Устройство | Файл | Загрузок |
|---|---|---|
| Mac с Apple Silicon, macOS 14+ | [ParrotDeck-1.0.0-macOS-arm64.zip](https://github.com/MRX7999/ParrotDeck/releases/download/v1.0.0/ParrotDeck-1.0.0-macOS-arm64.zip) | ![Загрузок для Mac](https://img.shields.io/github/downloads/MRX7999/ParrotDeck/v1.0.0/ParrotDeck-1.0.0-macOS-arm64.zip?label=%E2%86%93&color=4fd1c5) |
| iPad, iPadOS 17+ | [ParrotDeck-1.0.0-iPadOS-unsigned.ipa](https://github.com/MRX7999/ParrotDeck/releases/download/v1.0.0/ParrotDeck-1.0.0-iPadOS-unsigned.ipa) | ![Загрузок для iPad](https://img.shields.io/github/downloads/MRX7999/ParrotDeck/v1.0.0/ParrotDeck-1.0.0-iPadOS-unsigned.ipa?label=%E2%86%93&color=4fd1c5) |

Распакуйте архив, перенесите **ParrotDeck** в «Программы» и один раз выполните команду. Она нужна, потому что приложение не заверено Apple:

```bash
xattr -dr com.apple.quarantine /Applications/ParrotDeck.app
```

1. Создайте [токен DigitalOcean](https://cloud.digitalocean.com/account/api/tokens/new) и вставьте его в приложение.
2. Нажмите **+**, выберите мощность и регион, нажмите **«Создать»**. Списания начинаются сразу.
3. Когда установка закончится (обычно 15–30 минут), нажмите **«Открыть»** и создайте passkey.

IPA для iPad не подписан: установите его через Sideloadly или похожую программу со своим Apple ID. Подключите iPad и проверьте путь через Tor, пока работает прямое соединение. Порядок описан в [«Начале работы»](docs/ru/getting-started.md). Контрольные суммы лежат в [SHA256SUMS.txt](https://github.com/MRX7999/ParrotDeck/releases/download/v1.0.0/SHA256SUMS.txt).

<details>
<summary><b>Сборка из исходников</b></summary>

```bash
git clone https://github.com/MRX7999/ParrotDeck.git && cd ParrotDeck
brew install go                       # нужен для сборки
xcode-select --install                # если ещё не установлено
scripts/build-app.sh --install
```

Скрипт собирает приложение и ставит его в «Программы». Сборка для iPad описана в разделе [«Устройство»](docs/ru/architecture.md#сборка).

</details>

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

## Как это работает

<p align="center"><img src="docs/visuals/workflow.ru.svg" alt="Создание, установка, вход, работа, подключение устройств" width="100%"></p>

<p align="center"><img src="docs/visuals/route.ru.svg" alt="Прямой путь по HTTPS и SSH или запасной через мост и Tor к onion-сервису" width="100%"></p>

<details>
<summary><b>Схема компонентов</b></summary>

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

</details>

## Замеры

<p align="center"><img src="docs/visuals/setup.ru.svg" alt="Время установки по шагам, всего 11 минут 10 секунд" width="100%"></p>

<p align="center"><img src="docs/visuals/memory.ru.svg" alt="Память рабочего стола в простое: Hyprland 150 МБ, службы ParrotDeck 21 МБ" width="100%"></p>

[Как измерялось](docs/benchmarks/README.md) · [Исходные данные](docs/benchmarks/2026-12-22-lab.json)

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

ParrotDeck — самостоятельный проект, не связанный с Parrot Security, DigitalOcean, Tor Project и Apple. [История изменений](CHANGELOG.md) · [Сообщить об уязвимости](SECURITY.md)

## Лицензия

Исходный код открыт под [лицензией MIT](LICENSE). Собранные приложения для Mac и iPad распространяются под [GPL-3.0](licenses/GPL-3.0.txt): в них вшита поддержка мостов obfs4, а в ней есть код под GPL. У сторонних частей свои лицензии, их тексты собраны в [THIRD-PARTY-NOTICES.txt](THIRD-PARTY-NOTICES.txt).
