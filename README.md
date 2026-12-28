<div align="center">

## GRChat 1.5.11+1 · Atlas 4.0

В переписке доступны переход к непрочитанному, быстрый ответ и цитата по выделению.
Видеокружок управляется с поверхности и кольца. Короткие подтверждения GR Toast
появляются над полем ввода. [Обзор изменений](INTERACTION_REVIEW.md).

Для экспериментов на синтетических данных предусмотрен вариант Research.
Откройте личный диалог, выберите «Создать секретный чат», примите приглашение
на втором клиенте и независимо сверьте отпечатки. Меню звонка доступно после
проверки. Обе стороны должны держать этот чат открытым.
См. [ограничения](E2EE_QUALIFICATION.md) и [порядок приёмки](MANUAL_ACCEPTANCE.md).
В [выпуск Windows Standard](CHANGELOG.md) исследовательские функции не входят.

Клиент Windows Release для работы с Java 21, PostgreSQL 18,
TCP/TLS JSONL v1 и Ed25519. Обычная сборка сохраняет локальный архив MLS.
Обмен MLS доступен в исследовательской сборке личной переписки Windows с
одним устройством на участника и требует независимого криптографического аудита.

- [Матрица функций и ограничения](docs/R3-MATRIX.md)
- [Инструкция сборки и проверок](docs/R3-BUILD.md)
- [Контракт обновления Windows](docs/R3.1-UPDATER.md)
- [Изменения](CHANGELOG.md)
  <img src="assets/logo-icon.png" alt="GRChat logo" width="112" />

  <h1>GRChat</h1>

  <p><strong>Общайся. Созванивайся. Создавай сообщества.</strong></p>
  <p>Современный desktop-first мессенджер с личными чатами, звонками,<br />
  голосовыми комнатами и собственными серверами-сообществами.</p>

  <p>
    <a href="https://github.com/rafaelisraelyan/grchat-releases/releases/latest"><img alt="Windows release v1.5.11+1" src="https://img.shields.io/badge/Download-v1.5.11-5865F2?style=for-the-badge&amp;logo=windows&amp;logoColor=white" /></a>
    <a href="ROADMAP.md"><img alt="Development roadmap" src="https://img.shields.io/badge/Roadmap-Feature%20Expansion-394150?style=for-the-badge" /></a>
  </p>

  <p>
    <img alt="Flutter" src="https://img.shields.io/badge/Flutter-02569B?style=flat-square&amp;logo=flutter&amp;logoColor=white" />
    <img alt="Dart" src="https://img.shields.io/badge/Dart-0175C2?style=flat-square&amp;logo=dart&amp;logoColor=white" />
    <img alt="WebRTC" src="https://img.shields.io/badge/WebRTC-273746?style=flat-square" />
    <img alt="LiveKit" src="https://img.shields.io/badge/LiveKit-SFU-00A99D?style=flat-square" />
    <img alt="Java 21" src="https://img.shields.io/badge/Java-21-E76F00?style=flat-square" />
    <img alt="PostgreSQL" src="https://img.shields.io/badge/PostgreSQL-316192?style=flat-square&amp;logo=postgresql&amp;logoColor=white" />
  </p>

  <p>
    <a href="#возможности">Возможности</a> ·
    <a href="#скачать">Скачать</a> ·
    <a href="#архитектура">Архитектура</a> ·
    <a href="#roadmap">Roadmap</a> ·
    <a href="#разработка">Разработка</a>
  </p>
</div>

---

## О проекте

**GRChat** — самостоятельный мессенджер, объединяющий личное общение и пространство для сообществ в одном приложении. Идея проекта — совместить простоту привычных мессенджеров, удобство голосового общения и гибкость организации серверов, сохранив собственный дизайн и независимую техническую архитектуру.

В центре проекта — отзывчивый desktop-интерфейс, надёжная доставка сообщений, работа с медиа и устойчивость звонков при нестабильном соединении.

## Возможности

| Личное общение | Сообщества |
| :--- | :--- |
| Личные и групповые чаты, история сообщений, вложения | Серверы-сообщества, текстовые и голосовые каналы, роли и приглашения |
| **Аудио и видео** | **Каналы публикаций** |
| P2P-аудио- и видеозвонки, выбор устройств, управление камерой, компактное окно звонка | Отдельные broadcast-каналы, подписки, публикации авторов |
| **Голосовые комнаты** | **Desktop UX** |
| Групповое общение на базе LiveKit SFU, отображение участников и активного говорящего | Системный трей, уведомления, настройки устройств, автоматические обновления Windows |

> Перечень описывает возможности существующей кодовой базы и выпущенных сборок. Степень готовности отдельных сценариев и платформ различается; подробности — в [ROADMAP.md](ROADMAP.md) и [CHANGELOG.md](CHANGELOG.md).

## Скачать

**Windows 10 / 11 · x64**

| Канал | Версия |
| :--- | :--- |
| Последний опубликованный Windows-релиз | **v1.5.11+1** |
| Версия исходников клиента в `master` | `1.5.11+1` |
| Текущий этап | Atlas 4.0 · Windows Standard |

[**↓ Скачать GRChat для Windows (ZIP)**](https://github.com/rafaelisraelyan/grchat-releases/releases/latest/download/grchat_client-windows.zip) · [Все релизы](https://github.com/rafaelisraelyan/grchat-releases/releases)

Распакуйте архив в отдельную папку, сохранив все файлы сборки вместе, и запустите приложение. Для работы требуется доступный совместимый сервер GRChat.

Начиная с v1.5.6 обновления Windows предусматривают проверку подписи Ed25519. SHA-256 и файл подписи доступны на [странице релиза v1.5.11+1](https://github.com/rafaelisraelyan/grchat-releases/releases/latest). Для более ранних сборок первоначальное обновление необходимо выполнить вручную.

### Платформы

| Платформа | Статус |
| :--- | :--- |
| Windows | Опубликованные сборки x64 |
| macOS | Платформенный код и workflow сборки; публичный релиз не подтверждён |
| Web | Запланировано |
| Android / iOS | Запланировано |
| Linux | Платформенный каркас; продуктовая поддержка не подтверждена |

## Архитектура

GRChat использует собственный сервер приложений, а не зависимость от стороннего сервиса обмена сообщениями. Сигналинг, хранение данных и медиатранспорт имеют разные зоны ответственности.

```mermaid
flowchart TD
    UI["GRChat · Flutter / Dart"] --> STATE["Riverpod · Domain / Repositories"]
    STATE -->|"TCP / TLS · JSONL"| SERVER["GRChat Server · Java 21"]
    SERVER --> DB[("PostgreSQL")]
    SERVER --> FILES[("Filestore")]
    UI <-->|"WebRTC · 1:1 media"| PEER["GRChat peer"]
    UI <-->|"Group media"| SFU["LiveKit SFU"]
    UI <-->|"Media relay when needed"| TURN["STUN / TURN"]
    TURN <-->|"Relay path"| PEER
```

| Слой | Технологии |
| :--- | :--- |
| Client & UI | Flutter, Dart, Riverpod |
| Signaling | TCP/TLS, JSONL, request correlation |
| Backend | Java 21 |
| Persistence | PostgreSQL, Flyway, файловое хранилище |
| Real-time media | WebRTC, LiveKit, STUN/TURN |
| Windows distribution | GitHub Releases, SHA-256, Ed25519 |

**Безопасность.** TLS защищает сигналинг при передаче, сервер проверяет права доступа к данным, а Windows-клиент проверяет подписи обновлений. TLS не равнозначен сквозному шифрованию переписки; полное E2EE не заявляется как готовая функция.

### Надёжность и развитие

В рамках Stabilization R1–R3 проект прошёл этапы исправления архитектурных и эксплуатационных дефектов, проверки воспроизводимых сборок и локальной приёмки восстановления звонков.

[R2: проверенная клиентская ветка](https://github.com/rafaelisraelyan/grchat_client/tree/codex/grchat-stabilization-r2) · [Windows CI](https://github.com/rafaelisraelyan/grchat_client/actions/runs/44398706585)

Это результаты конкретной ревизии, а не гарантия готовности любой последующей сборки к production. Подготовка внешнего развёртывания и закрытой беты продолжается.

## Roadmap

### GRChat Feature Expansion

Следующее поколение продукта развивает общую медиаархитектуру, личное общение, публикации и сообщества.

| Этап | Направление | Цель |
| :--- | :--- | :--- |
| **F0** | GR Media Engine | Общий захват, обработка, передача и воспроизведение медиа |
| **F1** | Голосовые сообщения | Запись, waveform, предпрослушивание, перемотка и скорость |
| **F2** | Видеокружочки | Круглые видеосообщения с записью и предпросмотром |
| **F3** | Каналы 2.0 | Реакции, обсуждения, просмотры, закрепления и публикации по расписанию |
| **F4** | Серверы 2.0 | Категории каналов, гибкие роли, права и инструменты модерации |
| **F5** | Performance | Кэширование, потребление памяти и плавность интерфейса |
| **F6** | GRChat Core | Исследование общего низкоуровневого ядра |
| **F7** | Web & Mobile | Подготовка браузерной и мобильных платформ |

Эти пункты — планы развития, а не перечень уже выпущенных возможностей. Rust рассматривается как кандидат для будущего общего ядра; действующие Flutter-клиент и Java-сервер сохраняются.

Закрытая бета развивается отдельно от незавершённых новых функций.

[**Полная дорожная карта →**](ROADMAP.md#0-feature-expansion--актуальное-продуктовое-направление-02122026)

## Разработка

### Требования

- Flutter SDK с поддержкой целевой платформы.
- Dart, совместимый с ограничениями в [pubspec.yaml](pubspec.yaml) (SDK ^3.13.5 на момент этой редакции).
- Для Windows — инструменты сборки Flutter Desktop и Visual Studio с workload Desktop development with C++.
- Для полноценной работы приложения — совместимый тестовый GRChat Server и медиасервисы.

### Получение исходников

```bash
git clone https://github.com/rafaelisraelyan/grchat_client.git
cd grchat_client
flutter pub get
```

### Анализ и тесты

```bash
dart analyze
flutter test
```

### Сборка для Windows

```bash
flutter build windows --debug
```

Команда собирает клиент. Настройку тестового сервера, сертификатов и специальных параметров окружения следует выполнять согласно контрактам проекта; без совместимого серверного стенда полноценная интеграционная проверка не гарантируется. Не отключайте проверку TLS для обхода ошибок подключения.

### Структура клиента

```text
lib/
├── main.dart
└── src/
    ├── app/          # Оболочка приложения
    ├── auth/         # Авторизация
    ├── chat/         # Диалоги, сообщения и сообщества
    ├── call/         # P2P и управление звонками
    ├── voice/        # Голосовые комнаты
    ├── media/        # Медиа
    ├── transport/    # Сетевое соединение
    ├── desktop/      # Desktop-интеграция
    ├── notify/       # Уведомления
    ├── search/       # Поиск
    ├── settings/     # Настройки
    ├── update/       # Обновления клиента
    └── widgets/      # UI-компоненты

assets/               # Ресурсы приложения
test/                 # Автоматические тесты
tool/                 # Инженерные инструменты
```

## Репозитории и документация

| Ресурс | Назначение |
| :--- | :--- |
| [grchat_client](https://github.com/rafaelisraelyan/grchat_client) | Flutter-клиент |
| [grchat-server](https://github.com/rafaelisraelyan/grchat-server) | Java backend (ограниченный доступ) |
| [grchat-releases](https://github.com/rafaelisraelyan/grchat-releases) | Дистрибутивы и release notes |
| [Roadmap](ROADMAP.md) | План развития |
| [Changelog](CHANGELOG.md) | История изменений |
| [Backlog](BACKLOG.md) | Технические задачи и контракты |
| [Issues](https://github.com/rafaelisraelyan/grchat_client/issues) | Ошибки и предложения |

При описании ошибки укажите версию клиента, операционную систему, шаги воспроизведения и ожидаемое поведение. Не прикладывайте токены, пароли, личную переписку и другие конфиденциальные данные.

---

<div align="center">
  <img src="assets/logo-icon.png" alt="" width="42" />
  <p><strong>GRChat</strong><br />Built for conversations. Designed for communities.</p>
  <sub>Проект в активной разработке.</sub>
</div>
