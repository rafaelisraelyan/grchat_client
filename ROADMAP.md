# GRChat — Roadmap до закрытой беты, Web и Mobile

> **Проектный документ / уточнённая редакция v2, 19.10.2026.**
> Дополнен сверкой с опубликованными GRChat Releases, клиентским `CHANGELOG.md` и серверным `PROTOCOL.md`.
> Репозиторий назначения: `grchat_client/ROADMAP.md`.
> Это **план**, а не акт технической приёмки. Не изменяет `BACKLOG.md`, `AGENTS.md` и серверный протокол.
> **Сверка 09.12.2026:** актуальное состояние исходников и новые приоритеты — §0; октябрьская инвентаризация ниже является исторической.

## 0. Feature Expansion — актуальное продуктовое направление (02.12.2026)

> **Актуализация 09.12.2026 по исходникам GitHub.** Этот раздел — текущий план и карта фактической готовности. Разделы 1–13 сохраняют историческую инвентаризацию и критерии выпуска; при конфликте статусов применяется свежая сверка ниже. Новые функции разрабатываются отдельно от стабильной beta-ветки.

### 0.0. GRChat Architecture 2.0 — следующий этап после приёмки UX/UI (11.12.2026)

**Статус: APPROVED DIRECTION / PLANNED.** Согласованный владельцем порядок: принять текущий интерфейс и затем непосредственно перейти к модернизации серверного транспорта. Сохраняем Flutter/Dart, принятый дизайн и единый backend. React Native не входит в этот этап: обсуждение относилось к **Netty/NIO**.

| Порядок | Этап | Результат |
|---|---|---|
| 1 — сейчас | UX/UI Acceptance | Принять актуальный редизайн GR Design Core на реальной Feature Expansion сборке, сохранить все функции и зафиксировать совместимую пару исходников |
| 2 — следующий | Architecture 2.0 / GR ServerBench | Сравнить текущий Java 21, Java 25 LTS, Virtual Threads, Netty NIO и Linux epoll, включая гибрид Netty + Virtual Threads; выбрать архитектуру по ADR и обеспечить TCP/TLS + WSS |
| 3 | Account & Trust / Universal Client | Реальная SMTP-доставка, регистрация по приглашениям, CAPTCHA/антибот, recovery, сессии, базовый антиспам и модерация; общий transport adapter, чистый login без IP/порта/технической диагностики в beta |
| 4 | GRChat Web & PWA | Единый Flutter-клиент, адаптивная мобильная компоновка, установка PWA, общие аккаунты/история/файлы/сообщества и проверенные звонки |
| 5 | Production & Closed Beta | Домен/VPS, TLS/WSS/TURN, backup/restore, мониторинг, подписанные desktop-сборки, браузерная приёмка и закрытый пилот с друзьями |
| 6 — после беты | Native Mobile / дальнейшее масштабирование | Android/iOS и сложная распределённая инфраструктура только по результатам пилота и измеренным потребностям |

Архитектурный контракт и подробные задачи **ARCH-01…ARCH-07**: [Server ROADMAP — Architecture 2.0](https://github.com/rafaelisraelyan/grchat-server/blob/master/ROADMAP.md#00-grchat-architecture-20--следующий-этап-после-приёмки-uxui-11122026). Предпочтительный кандидат — Java 25 LTS + Netty (NIO/epoll) + Virtual Threads; окончательное решение по результатам GR ServerBench, без принудительной миграции.

- [ ] **UNI-01.** После фиксации интерфейса и baseline отделить сетевой транспорт от моделей/репозиториев и Riverpod state. Переиспользовать JSON contract, req_id, авторизацию и reconnect; desktop TCP/TLS и browser WSS подключаются к одному серверу. Не дублировать клиентскую бизнес-логику.
- [ ] **UNI-02.** Убрать IP/порт и техническую диагностику из пользовательского login; Dev/Staging/Beta конфигурации, фиксированный публичный домен в beta, понятные ошибки, проверка TLS без небезопасных fallback. Локальные dev-override не должны переопределять production endpoint.
- [ ] **UNI-03.** Account & Trust: реальные письма с подтверждением/восстановлением, приглашения, минимальные необходимые поля профиля, серверные проверки CAPTCHA/anti-bot/rate limits, отзыв сессий, базовая модерация и privacy. Переиспользовать существующие auth contracts; выбор SMTP/CAPTCHA и детальный security contract отдельной задачей.
- [ ] **UNI-04.** Flutter Web/PWA как обязательный beta gate, не post-beta. Проверить браузерные зависимости, platform adapters для desktop plugins, файлов/кэша/медиа и сессий; manifest/icons, installability, безопасные обновления и адаптивный UI. Проверить Chrome/Android и Safari/iOS, desktop↔web↔mobile, foreground звонки, фоновые ограничения и корректность сессий; не обещать нативный lifecycle.
- [ ] **UNI-05.** Закрытый пилот только после архитектурного ADR, рабочей совместимой пары, реальной регистрации, Web/PWA приёмки и существующих security/production/release gates. Не требовать достижения 1M подключений и не переписывать UI или весь backend ради беты.

При конфликте с историческим порядком в §0.4, §1, §8–13 и F7 применяется настоящий согласованный порядок. F0–F5 не считать повторно незавершёнными без проверки локальной актуальной сборки. Прежние подтверждённые результаты сохраняются; реализация, merge, покупка хостинга и релиз — отдельные задачи.

### 0.1. Источники истины

| Область | Проверенная ревизия / артефакт | Статус |
|---|---|---|
| Клиент, master до этой актуализации | [`8125643`](https://github.com/rafaelisraelyan/grchat_client/commit/81256437f8bbe3d980ade6af9fc3543c156fc564), `1.5.10+3` | Опубликованные исходники; последние коммиты README/Roadmap не добавляют функциональность |
| Сервер, master до этой актуализации | [`f03bc85`](https://github.com/rafaelisraelyan/grchat-server/commit/f03bc85f3bb0a156307afb78feb88909f91855f6) | Историческая реализация до интеграции R1/R2 |
| Клиент, R2 | [`fb5188ba4c2ecf9d5755091de01c180086c66423`](https://github.com/rafaelisraelyan/grchat_client/tree/fb5188ba4c2ecf9d5755091de01c180086c66423) | CI PASS на точном SHA |
| Сервер, R2 | [`e188fec275db04e668696f5acb2851b86fe8062a`](https://github.com/rafaelisraelyan/grchat-server/tree/e188fec275db04e668696f5acb2851b86fe8062a) | CI PASS на точном SHA |
| R3 | По локальному отчёту от 19.11.2026: клиент `935da44ee5bf6ab4f29e862cb8462928e10fdf9f`, сервер `36b1d944be76c76bc6cc41a3b9ad1a81043c248d` | LOCAL VERIFIED / NOT PUBLISHED; эти ветки в списке GitHub не найдены |
| Windows Releases | [v1.5.7, 12.10.2026](https://github.com/rafaelisraelyan/grchat-releases/releases/tag/v1.5.7) | RELEASED; ZIP, SHA-256, подпись |

Проверены списки веток, коммитов и Actions, полные деревья master/R2 обоих репозиториев и ключевые исходники: модели сообщений, chat repository/composer, attachment rendering/transfer/cache, MediaCoordinator/MediaPrefs, signaling, серверные обработчики, ChatService/FileService, CommunityService/ChannelAccess/ModerationService/VoiceService, миграции и CI. В доступных ветках не найдена опубликованная реализация Feature Expansion F0–F4 как завершённого этапа. Локальные checkout и worktrees недоступны этому удалённому ревью. Тесты в ходе актуализации документа не перезапускались.

Статусы: **SOURCE** — код найден в указанной ревизии; **CI VERIFIED** — успешная проверка конкретной пары SHA; **LOCAL VERIFIED** — доказательства в ранее предоставленном локальном отчёте; **PARTIAL** — есть часть реализации/доказательств; **TODO / NOT OBSERVED** — отсутствует в проверенных исходниках или не подтверждено; **RELEASED** — опубликован артефакт. Статусы не взаимозаменяемы.

### 0.2. Стабилизация и закрытая бета

| Этап | Результат | Остаток |
|---|---|---|
| R1 | Реализация обнаружена в R2: PostgreSQL 18, TLS/WSS-конфигурация, bounded JSONL, reconnect ownership, voice leases, потоковая серверная передача файлов, обновление с rollback | Интеграция проверенной пары в release-процесс |
| R2 | [Windows CI](https://github.com/rafaelisraelyan/grchat_client/actions/runs/44398706585) — 501 Flutter success; [Server CI](https://github.com/rafaelisraelyan/grchat-server/actions/runs/44398782286) — 131/131 Maven, Docker persistence/restore; [Cross-repo CI](https://github.com/rafaelisraelyan/grchat-server/actions/runs/44398782363) — Stage 2B 7/7. Эти запуски повторно сверены по GitHub metadata | Не переносить PASS на другие SHA; R3/Feature Expansion CI отдельно |
| R3 | По локальному отчёту: два окна Windows, аудио и повторное видео, C1–C7, включая реальный возврат RTP и слышимого звука после отказа TURN | Единичное исходящее аудио A→B в первом видеозвонке, продуктовый LiveKit, независимая системная проверка камеры, внешний WAN |
| Closed Beta 1 | PLANNED / NOT RELEASED | Безопасное внешнее TLS/WSS/TURN, согласованный backup БД+filestore, точная пара сборок/CI, подписанное обновление/rollback, малый пилот и диагностика |

Владелец проекта дополнительно подтвердил ручные проверки обрывов. **Повторять всю матрицу C1–C7 и прежний аудит R1–R3 без изменения соответствующего кода или нового дефекта не требуется.** Остаточные продуктовые наблюдения ведутся в backlog и проверяются адресно, в том числе в пилоте. Не считать известные критические дефекты безопасности или потери данных допустимыми для беты.

### 0.3. Feature Expansion — карта реализации

| Этап | Приоритет | Фактическое состояние в доступной паре R2 | Следующий результат |
|---|---|---|---|
| F0 GR Media Engine | P0 | PARTIAL / FOUNDATION: MediaCoordinator для direct/group/voice, MediaPrefs, FileApi, серверный filestore; общей записи медиасообщений не найдено | Единый capture/playback/transfer contract, запись и bounded-memory I/O |
| F1 Voice Messages | P0 | TODO / NOT OBSERVED: attachment + Message.kind и аудиозависимости есть, отдельной записи/voice bubble/voice metadata нет в проверенном коде | Рабочая запись → отправка → история → воспроизведение |
| F2 Video Notes | P0 | TODO / NOT OBSERVED: обычные video attachments и камера звонков есть, отдельного video note pipeline нет | Круглая запись и плеер, освобождение устройств |
| F3 Channels 2.0 | P1 | PARTIAL / EXISTING BASE: standalone broadcast, подписки, авторы, публикации, edit/delete, вложения | Реакции, обсуждения, просмотры, pin, черновики, расписание, расширенные права |
| F4 Communities 2.0 | P1 | PARTIAL / EXISTING BASE: сообщества, text/voice, owner/admin/mod/member, инвайты, поиск, moderation, voice leases | Категории, порядок, custom roles/permissions, управление инвайтами и аудит |
| F5 Performance & Cache | P1 | PARTIAL: чанки, серверный streaming и небольшой измеренный R2/R3 baseline; клиент хранит полные buffers | Ограниченный кэш, lazy playback, измерения до/после |
| F6 Universal Core | P2 | TODO / RESEARCH: общий Rust Core не подтверждён | ADR, границы API, изолированные PoC и измерения |
| F7 Web / Mobile | P0 (Web/PWA) / Future (native mobile) | TODO / RESEARCH: платформенные папки Flutter есть; работающий Web/Mobile не подтверждён | Матрица зависимостей, WSS adapter, платформенные lifecycle |

Приоритеты F0–F6 относятся к продуктовой разработке, не являются автоматически новыми beta blockers. Web/PWA (часть F7) — обязательный beta gate с 11.12.2026; нативные Android/iOS остаются будущим этапом.

### F0 — GR Media Engine

- [x] **FOUNDATION / SOURCE (R2):** [MediaCoordinator](https://github.com/rafaelisraelyan/grchat_client/blob/fb5188ba4c2ecf9d5755091de01c180086c66423/lib/src/call/media_session.dart) координирует direct/group/voice; [MediaPrefs](https://github.com/rafaelisraelyan/grchat_client/blob/fb5188ba4c2ecf9d5755091de01c180086c66423/lib/src/media/media_prefs.dart) хранит выбор устройств. Не создавать альтернативное управление камерой и микрофоном.
- [x] **FOUNDATION / SOURCE (R2):** [FileApi](https://github.com/rafaelisraelyan/grchat_client/blob/fb5188ba4c2ecf9d5755091de01c180086c66423/lib/src/chat/file_api.dart) поддерживает offer/chunk/commit/abort и прогресс; [FileService](https://github.com/rafaelisraelyan/grchat-server/blob/e188fec275db04e668696f5acb2851b86fe8062a/src/main/java/com/grchat/server/chat/FileService.java) читает файлы потоком и имеет согласованные транзакции вложений с ChatService. Переиспользовать существующие лимиты и правила доступа.
- [ ] **F0.1** Единая модель владения ресурсами записи/звонка, capture/playback/encoding lifecycle, отмена, обработка ошибки, preview, безопасное переключение чатов. Соблюдать AGENTS.md и действующие native camera contracts.
- [ ] **F0.2** Потоковая передача на клиенте до F1/F2: в R2 `FileApi.upload` принимает полный `Uint8List`, download агрегирует чанки, [FileCache](https://github.com/rafaelisraelyan/grchat_client/blob/fb5188ba4c2ecf9d5755091de01c180086c66423/lib/src/chat/home_state.dart) хранит байты. Добавить file/stream-based upload/download с ограниченной памятью, проверкой целостности, очисткой временных файлов, прогрессом/отменой/повтором. Для retry явно определить гарантии идемпотентности; не расширять JSONL-фрейм ради медиа.
- [ ] **F0.3** Выбрать форматы по реальной поддержке Windows/macOS и будущих платформ. Документировать кодеки, размер, качество, лицензии, зависимости и ограничения; не писать собственный кодек.
- [ ] **F0.4** Расширить [Message/Attachment](https://github.com/rafaelisraelyan/grchat_client/blob/fb5188ba4c2ecf9d5755091de01c180086c66423/lib/src/chat/models.dart), [ChatService](https://github.com/rafaelisraelyan/grchat-server/blob/e188fec275db04e668696f5acb2851b86fe8062a/src/main/java/com/grchat/server/chat/ChatService.java) и протокол. В R2 `kind` используется для text/post/call; metadata специализированных voice/video note не подтверждена. Сохранить историю и fallback старого клиента; отделить вид медиаконтента от контекста broadcast-публикации, определить новые Flyway migrations после актуальной локальной версии (в R2 V1–V10). Сервер валидирует метаданные, принадлежность, доступ и квоты.
- [ ] **F0.5** Общий координатор воспроизведения, безопасное прерывание при звонке, кэш медиа и политика освобождения native handles. ADR/контракты и адресные тесты до интеграции F1/F2.

### F1 — Голосовые сообщения (после F0)

- [ ] **F1.1** В [chat_view.dart](https://github.com/rafaelisraelyan/grchat_client/blob/fb5188ba4c2ecf9d5755091de01c180086c66423/lib/src/chat/widgets/chat_view.dart) сейчас composer текста/вложений; добавить запись, паузу/продолжение, отмену, таймер, реальную waveform и предпрослушивание.
- [ ] **F1.2** В [message_list.dart](https://github.com/rafaelisraelyan/grchat_client/blob/fb5188ba4c2ecf9d5755091de01c180086c66423/lib/src/chat/widgets/message_list.dart) есть image/video/file rendering, но отдельного voice player в проверенном R2 нет. Добавить voice bubble: play/pause, seek, длительность, скорость с сохранением pitch где поддерживается, последовательное воспроизведение.
- [ ] **F1.3** Отправка и история через существующие repository/attachment services; отдельные метаданные длительности, waveform, формата; выбор микрофона; защита от отправки в другой диалог при переключении.
- [ ] **F1.4** Реальная короткая приёмка двух аккаунтов: записать, отправить, получить, воспроизвести, отменить, проверить повтор и освобождение микрофона.

### F2 — Видеокружочки (после F0/F1)

- [ ] **F2.1** Запись видео со звуком из composer, круглый live preview, выбор доступной камеры, таймер, отмена, просмотр результата. Предварительный лимит 60 с; профиль качества и размер определить по измерениям.
- [ ] **F2.2** Переиспользовать существующий video player там, где он подходит, но реализовать отдельный video-note UX: круг, кольцевой progress, pause, развернуть, thumbnail, bounded decoding, sound policy.
- [ ] **F2.3** Общий transfer/cache и metadata; запись и отправка без загрузки всего видео в память; гарантированная остановка capture по завершении/отмене/ошибке.
- [ ] **F2.4** Реальная запись и доставка двум аккаунтам, A/V sync и адресная проверка совместимости захвата со звонками.

### F3 — Каналы 2.0

- [x] **FOUNDATION / SOURCE (R2):** [channel_feed.dart](https://github.com/rafaelisraelyan/grchat_client/blob/fb5188ba4c2ecf9d5755091de01c180086c66423/lib/src/chat/widgets/channel_feed.dart), [ChatRepository](https://github.com/rafaelisraelyan/grchat_client/blob/fb5188ba4c2ecf9d5755091de01c180086c66423/lib/src/chat/chat_repository.dart), [CommunityService](https://github.com/rafaelisraelyan/grchat-server/blob/e188fec275db04e668696f5acb2851b86fe8062a/src/main/java/com/grchat/server/community/CommunityService.java), [V7](https://github.com/rafaelisraelyan/grchat-server/blob/e188fec275db04e668696f5acb2851b86fe8062a/src/main/resources/db/migration/V7__broadcast_channels.sql) — standalone broadcast, подписки, публикации и права owner/admin/member. Не реализовывать повторно.
- [ ] **F3.1** Реакции и их идемпотентные счётчики; обсуждения post_id с пагинацией и серверной модерацией.
- [ ] **F3.2** Семантика просмотров, приватность, закрепления, улучшенный header и post composer; интеграция F1/F2.
- [ ] **F3.3** Черновики, серверные отложенные публикации с устойчивостью после рестарта, настройки уведомлений и unread state.
- [ ] **F3.4** Расширение прав редакторов и модераторов с общей моделью F4. Не смешивать broadcast с community text/voice. Для новых операций — миграции, protocol docs, права, совместимость и короткая реальная приёмка.

### F4 — Серверы / сообщества 2.0

- [x] **FOUNDATION / SOURCE (R2):** [CommunityService](https://github.com/rafaelisraelyan/grchat-server/blob/e188fec275db04e668696f5acb2851b86fe8062a/src/main/java/com/grchat/server/community/CommunityService.java), [ModerationService](https://github.com/rafaelisraelyan/grchat-server/blob/e188fec275db04e668696f5acb2851b86fe8062a/src/main/java/com/grchat/server/community/ModerationService.java) и [ChannelAccess](https://github.com/rafaelisraelyan/grchat-server/blob/e188fec275db04e668696f5acb2851b86fe8062a/src/main/java/com/grchat/server/community/ChannelAccess.java) — базовые роли, публичные/закрытые сообщества, инвайты с TTL/maxUses на сервере, поиск, kick/ban/mute и ограничения доступа.
- [ ] **F4.1** Категории, порядок и drag-and-drop с сохранением на сервере. [ContextSidebar](https://github.com/rafaelisraelyan/grchat_client/blob/fb5188ba4c2ecf9d5755091de01c180086c66423/lib/src/chat/widgets/context_sidebar.dart) уже разделяет text/voice, использовать существующую навигацию. Миграция без потери истории.
- [ ] **F4.2** Гибкие роли и централизованные effective permissions: наследование/overrides, иерархия, совместимость существующих owner/admin/mod/member. Серверный enforcement для истории, вложений, push, voice; доступ не определяется только видимостью UI.
- [ ] **F4.3** UI настройки и управления участниками/ролями. Расширить существующие приглашения: отображение TTL/лимита, атомарное применение и корректная идемпотентность, список и отзыв. Не дублировать уже реализованные TTL/maxUses.
- [ ] **F4.4** Журнал административных действий без приватного контента и секретов. Улучшить voice UX, сохранив [VoiceService](https://github.com/rafaelisraelyan/grchat-server/blob/e188fec275db04e668696f5acb2851b86fe8062a/src/main/java/com/grchat/server/voice/VoiceService.java) и проверенные lease/mute контракты.
- [ ] **F4.5** Сквозная приёмка категории/порядка/ролей/приглашений двумя аккаунтами; целевые регрессии прав и согласованности voice при затрагивании этих контрактов.

### F5–F7 — дальнейшее развитие

- [ ] **F5:** bounded disk cache с квотой/LRU, account isolation, очистка; lazy rendering/thumbnail/decoder lifecycle; измерения release/profile startup, RAM, CPU и UI latency до/после. Проверить реальные PostgreSQL запросы, fanout и latency новых функций. Базовые bounded media I/O входят в F0, не откладываются до F5.
- [ ] **F6:** исследовать общий низкоуровневый Core (Rust — кандидат): protocol, sync, queues, state, platform boundaries. ADR/изолированные PoC/benchmark; не переписывать текущие Java и Flutter ради языка.
- [ ] **F7:** Web требует браузерно-совместимого WSS gateway/adapter вместо `SecureSocket` raw TCP (см. [GrchatConnection](https://github.com/rafaelisraelyan/grchat_client/blob/fb5188ba4c2ecf9d5755091de01c180086c66423/lib/src/transport/grchat_connection.dart)); Android/iOS — совместимые capture, permissions, lifecycle и push. Web/PWA реализовать до закрытой беты после Architecture 2.0; F6/Rust и нативные Android/iOS не являются зависимостями.

### 0.4. Исторический порядок Feature Expansion (до 11.12.2026; актуальный порядок — §0.0)

1. Сверить локальные рабочие деревья и сохранить наиболее актуальную совместимую пару R2/R3/Feature Expansion; не откатывать рабочие изменения к master. Подтвердить локальный прогресс до повторной реализации.
2. F0.1–F0.5 → F1 → F2: закончить работающий вертикальный срез медиа. Приоритет — реальная запись, отправка и воспроизведение.
3. F3 и F4: сначала общий контракт ролей/прав и согласованные миграции; независимые задачи делегировать субагентам с непересекающимися областями файлов. Использовать релевантные Dart/Flutter skills при доступности, не считать установку подтверждённой без проверки.
4. F5: оптимизация по измерениям. F6/F7: проектирование и проверка осуществимости, не принудительная миграция.
5. Параллельно — отдельная стабильная ветка закрытой беты: закрыть внешнее развёртывание, signed release/rollback и минимальный пилот. Адресные тесты затронутых компонентов; полный CI на интеграционной границе, не после каждой мелкой правки.

### 0.5. GR Theme Engine — авторские темы и персонализация (09.12.2026)

**Статус: PLANNED / DESIGN CANDIDATES.** Владелец одобрил направление нескольких выразительных тем вместо одной базовой тёмной палитры. Это отдельный продуктовый этап после выбора и приёмки текущего экспериментального редизайна на GR Design Core; не означает интеграцию этого редизайна в master, не является новым обязательным блокером закрытой беты. Приоритет P2 (предложенный; уточнить при планировании релиза). Сохранить исходную зелёную тему экспериментальной сборки как дополнительный вариант, но более глубокие, тёмные и менее однородные поверхности предпочтительны для нефритового направления.

**Палитры — исходные HEX-значения без изменения цвета:**

| Тема | Canvas | Surface | Elevated | Selection | Accent | Text |
|---|---|---|---|---|---|---|
| Black Jade | `#0B1210` | `#101D18` | `#182A23` | `#294139` | `#9EDEC3` | `#E1EEE7` |
| Black Cherry | `#130D13` | `#1E141E` | `#2C1E2B` | `#432B40` | `#DBA0BD` | `#F0E2E9` |
| Deep Petrol | `#0B1118` | `#111E28` | `#192B36` | `#263E4B` | `#8DD5D9` | `#E0ECF0` |
| Ember | `#14110F` | `#1E1915` | `#2B231E` | `#423329` | `#E8B88B` | `#F1E7DB` |

- **Black Jade** — глубокий нефрит, холодная мята.
- **Black Cherry** — чёрная вишня, пыльная роза.
- **Deep Petrol** — чернильный сине-зелёный, бирюза.
- **Ember** — тёплый графит, медь.
- Дополнительный вариант из интерактивного конструктора — **Graphite Rose**: графитовая основа, глубина 100%, акцент `#DBA0BD`; canvas `#0A0A0B`, sidebar `#111113`, surface `#161618`, elevated `#232225` (округление из HSL 250°, S 3,84%, L 4/7/9/14%). Это зафиксированный вариант предпросмотра, не назначенная тема по умолчанию.
- Машиночитаемый источник палитр и дополнительных акцентов: [GRCHAT_THEME_PALETTES.json](./docs/design/GRCHAT_THEME_PALETTES.json). Остальные семантические токены и конкретную тему по умолчанию выбрать по результатам визуальной приёмки.

**План реализации:**

- [ ] **THEME-01 — Semantic Theme Foundation.** Изучить реальные токены и архитектуру актуальной принятой Flutter-ветки; переиспользовать ThemeData/ColorScheme, ThemeExtension и существующие примитивы. Отделить семантические цвета canvas, rail/sidebar, surface, elevated, selection, text, muted, border, accent/onAccent, focus, status, danger/warning/success от композиции, геометрии и бизнес-логики. Не создавать альтернативное дерево UI для каждой темы.
- [ ] **THEME-02 — Presets.** Реализовать четыре авторские тёмные палитры из таблицы, отдельно проверить Graphite Rose и сохранить исходный зелёный вариант, если он доступен в принятом редизайне. Сохранить штатную светлую/тёмную темы и системный режим; не заменять фирменный логотип автоматически. Привести все экраны к согласованным токенам.
- [ ] **THEME-03 — Appearance & Theme Editor.** Экран выбора темы с наглядными превью, регулируемые акцент, цветовая основа и глубина тёмного фона, доступные состояния preview/apply/cancel/reset. Без перезапуска, потери черновика, позиции истории, медиасессии или навигации. Сохранение локальной настройки по действующей модели профиля/устройства с безопасным fallback.
- [ ] **THEME-04 — Custom Themes.** Версионируемый декларативный формат JSON, валидация полей/цветов/размеров входного файла, импорт/экспорт, восстановление стандартной темы при ошибке. Только данные; никаких скриптов, удалённых ресурсов или обязательного backend. Синхронизация настроек между устройствами — отдельное решение.
- [ ] **THEME-05 — Accessibility & Visual QA.** Проверить контраст текста и интерактивных элементов (ориентир WCAG AA: 4,5:1 для обычного текста, 3:1 для крупного текста и существенных нетекстовых границ/индикаторов), состояния hover/focus/selected/disabled/error, видимость статусов, обе темы и системное отключение анимации. Не предполагать, что все исходные палитры или комбинации произвольных акцентов автоматически проходят контраст. Предусмотреть корректировку производных токенов, предупреждения и безопасный fallback.
- [ ] **THEME-06 — Product acceptance.** С GR Design Core в режиме разработки, не runtime-зависимостью приложения: дизайн-контракты, снимки настоящего Flutter-приложения с синтетическими данными, адресные golden/interaction-тесты и проверка разных размеров/DPI. Покрыть ЛС, серверы, публикации/обсуждения, голосовые/видеокружочки, звонки, поиск, настройки и overlays. Проверить мгновенное переключение, восстановление после запуска, контраст и отсутствие регрессий. Владелец выбирает конечный набор и тему по умолчанию. Не выдавать HTML-макет за реализацию.

**Границы:** это локальная клиентская функциональность. Не изменять сервер, протокол, кодеки, права, release-версию или активные экспериментальные worktrees только ради тем. Не начинать реализацию до согласования базового визуального направления; сохранить все возможности Feature Expansion / Polish. Не повторять историческую стабилизацию без затронутого контракта.


### 0.6. Live Welcome Canvas — живой экран входа и первого запуска (09.12.2026)

**Статус: PLANNED / VISUAL CONCEPT.** Идея владельца: сохранить асимметричную композицию экспериментального редизайна и превратить левую декоративную область экрана входа в живую демонстрацию возможностей GRChat. Пользователь должен почувствовать жизнь продукта до авторизации. Предварительный приоритет P2, после принятия базового редизайна, согласованно с GR Theme Engine; не новый блокер закрытой беты. Создан визуальный референс и GIF-концепция вне репозитория; это не реализация Flutter.

- [ ] **WELCOME-01 — Ambient geometry.** Сохранить узнаваемые контурные линии и скруглённые геометрические формы. Плавное медленное расширение, сжатие и перетекание («дыхание»), мягкие световые акценты. Декоративное движение не должно конкурировать с формой входа. Зафиксировать композицию, логотип и безопасные границы левой панели.
- [ ] **WELCOME-02 — Product micro-scenes.** По очереди показывать небольшие всплывающие карточки переписки, печатающийся ответ, голосовое сообщение с waveform, входящий звонок, видеокружок, реакцию и активность голосовой комнаты. Карточки появляются, мягко перемещаются и исчезают; не загромождать экран одновременно всеми событиями. Предложенный ориентир — бесшовная последовательность 12–20 с, уточнить на прототипе. Все события вымышленные, декоративные, без доступа к реальным чатам, микрофону, камере, сети и данным аккаунта; без звука и ложных системных уведомлений.
- [ ] **WELCOME-03 — Theme integration.** Подключить семантические токены GR Theme Engine, обеспечить гармонию со всеми принятыми палитрами и светлой темой. Референс с глубоким нефритом и мягким свечением — пример, не обязательная единственная тема. Не менять существующую форму входа и контракты авторизации ради декоративной части.
- [ ] **WELCOME-04 — Adaptive rendering.** Исследовать Flutter CustomPainter/AnimationController и готовые локальные средства анимации по принципу Reuse First. Предпочитать масштабируемую процедурную геометрию и настоящие стилизованные компоненты вместо тяжёлого растрового GIF в продукте; GIF служит визуальным ориентиром. При узкой ширине упростить или скрыть hero-зону. Учитывать DPR, Reduce Motion, отключение анимации, сворачивание окна, отсутствие фокуса и освобождение ресурсов при уходе с auth-экрана. Декоративные карточки не перехватывают мышь, клавиатуру или фокус и исключены из дерева доступности.
- [ ] **WELCOME-05 — Design contract & acceptance.** Подготовить сценарий, утверждённые визуальные эталоны и контракт GR Design Core. Проверить реальные Windows-сборки, несколько размеров окна и тем, плавность цикла, CPU/GPU и память, отсутствие сетевого/медиа-захвата, отсутствие задержек ввода и регрессий login/register/password reset/email verification. Замеры до/после; бюджеты установить по baseline на целевых устройствах. Не выдавать GIF/HTML за работающую функцию. Продуктовая приёмка владельцем отдельно.

**Границы:** клиентская декоративная функция. Не менять backend, протокол, security contracts, релизную версию и активный экспериментальный worktree без отдельного согласования.

## 1. Цель и принципы

**Ближайшая цель:** выдать небольшой группе друзей рабочую **закрытую Desktop + Web/PWA Beta** после приёмки UX/UI, Architecture 2.0 и подготовки аккаунтов/инфраструктуры; нативные Android/iOS — после беты.

**Продукт:** личные и групповые сообщения; сообщества и каналы; личные и групповые звонки; постоянные голосовые комнаты; удобный интерфейс. Новые крупные функции реализуются в отдельной Feature Expansion ветке, стабильная бета сохраняет фиксированный scope.

**Приоритеты:** безопасность и сохранность пользовательских данных → базовая функциональность → корректное завершение при сбое → наблюдаемость и восстановление → удобство → расширение возможностей.

**Архитектура:** на этапе беты сохранить модульный Java 21 сервер + PostgreSQL, самостоятельный TCP/TLS JSONL transport, LiveKit SFU для групп/voice, P2P WebRTC для 1:1. Не переходить на микросервисы без измеренных причин. Заранее отделять клиентскую бизнес-логику от транспорта для будущего WSS/Web.

### Обозначения

- **P0 / Beta blocker:** без выполнения не приглашать внешних тестировщиков.
- **P1:** желательно закончить до беты; допускается известное ограничение с понятным обходом и диагностикой.
- **P2:** после начала закрытого тестирования.
- `TODO` — задача, требующая реализации или доказательной проверки; `VERIFY` — не утверждаем, что функция отсутствует; `DONE LOCAL / NOT MERGED` — подтверждено локальным отчётом, но отсутствует или не подтверждено в опубликованном `master`.
- Для закрытия каждого пункта хранить ссылку на commit/PR или тест/отчёт, дату и критерий PASS. Само наличие кода не означает PASS.

## 2. Источники истины и состояние на 19.10.2026

> Исторический снимок. Текущие GitHub SHA и результаты R2/R3 приведены в §0.

**Опубликовано в GitHub** (проверено на `master`):

- Клиент: `rafaelisraelyan/grchat_client`, HEAD `d5e778b08fc0eac9e8696c7ece53ca2d100da215`, версия `1.5.10+3`. Есть `BACKLOG.md`, `AGENTS.md`, `CHANGELOG.md`, Windows updater с подписанными релизами и ручной macOS CI; отдельного `ROADMAP.md` нет.
- Сервер: `rafaelisraelyan/grchat-server` (private), HEAD `e1cfd6ef44718ab473135d2a13fb83f2168a8778`. Содержит `PROTOCOL.md`, Docker Compose, PostgreSQL/coturn/LiveKit. В `PROTOCOL.md` всё ещё описано «обрыв соединения = hangup всех звонков» — это **устаревшее описание относительно локального Stage 2A**.

**По локальным отчётам разработчика**, которые ещё не следует считать объединёнными в GitHub:

- Stage 1.1: серверная корректность звонков/сессий, 100/100 тестов в момент отчёта — `DONE LOCAL / NOT MERGED`.
- Stage 2A: 10-секундный server call recovery и session-aware `call_resume`, 113/113 тестов — `DONE LOCAL / NOT MERGED`.
- Stage 2B: ordered signaling и `SignalRecovery`, 7/7 TLS integration tests, 408 клиентских тестов на этапе отчёта — `DONE LOCAL / NOT MERGED`.
- Stage 2C: native ICE/DataChannel/rollback исследованы; native RTP и SDP glare **ещё не приняты**, production `CallState` не менялся; на R5.3 baseline audio A↔B/video A→B 3/3, но старый glare-тест падает — `IN PROGRESS LOCAL`.
- Позднее локально отмечалось **427 passed + 7 skipped** в обычном Flutter test suite; не путать это число с проверками опубликованной ветки. Проверить точный набор тестов после интеграции.

**Важное правило:** до синхронизации локальных изменений с обоими репозиториями не ставить знак «готово» на соответствующей задаче выпуска. **Не делать commit/push без отдельного согласия**, см. `AGENTS.md`.

## 2A. Фактическая инвентаризация реализованного (релизы + исходники + локальные тесты)

> Историческая инвентаризация на 19.10.2026; не переносить старые статусы Stage 2C на R2/R3 без учёта §0.

> **Важное различие:** здесь используется три независимых уровня доказательства: **RELEASED** = доступен опубликованный релизный артефакт с release notes; **IN MASTER** = заявлен в опубликованных исходниках/`CHANGELOG.md`, но пользовательская сборка в репозитории Releases не подтверждена; **LOCAL VERIFIED / NOT MERGED** = подтверждён локальным отчётом агента, отсутствует в опубликованном `master`; **PROTO DOCUMENTED / E2E TODO** = контракт описан серверным протоколом, но сквозная приёмка реального клиента не доказана. Наличие функции ≠ проверенная защищённость и готовность к beta.
>
> Проверка GitHub Releases **19.10.2026**: API `rafaelisraelyan/grchat-releases/releases?per_page=100` вернул **12 релизов** с опубликованными заметками; последний доступный — **v1.5.7 (12.10.2026)**. В `grchat_client/CHANGELOG.md` уже есть **v1.5.9 и v1.5.10**, а опубликованная ветка клиента имеет версию `1.5.10+3`. **Не считать их доступными в Releases**, пока не будут подтверждены соответствующие артефакты. Страница: https://github.com/rafaelisraelyan/grchat-releases/releases .

### 2A.1. Уже выпущенные возможности Windows-клиента

| Возможность | Доказательство | Состояние | Что проверить до beta |
|---|---|---|---|
| Универсальное окно прямого звонка и голосового канала, сетка участников, переход в текстовые каналы без разрыва | [v1.2.0-beta.1](https://github.com/rafaelisraelyan/grchat-releases/releases/tag/v1.2.0-beta.1) | **RELEASED** | Группы на внешнем LiveKit, macOS, возврат из мини-режима |
| Кольцо активного говорящего, плавное сворачивание окна звонка в pill | [v1.3.0-beta.1](https://github.com/rafaelisraelyan/grchat-releases/releases/tag/v1.3.0-beta.1) | **RELEASED** | Корректность на нескольких источниках и при смене фокуса |
| Одна активная медиасессия, безопасное переключение прямых/групповых вызовов, ожидание входящего без второго захвата | [v1.4.0-beta.1](https://github.com/rafaelisraelyan/grchat-releases/releases/tag/v1.4.0-beta.1) | **RELEASED** | Межсессионные гонки, timeout у MediaCoordinator, реальный звонок поверх звонка |
| Mini Call Card, live preview, перетаскивание и docking, память режима, ожидание одного участника | [v1.5.0-beta.1](https://github.com/rafaelisraelyan/grchat-releases/releases/tag/v1.5.0-beta.1) | **RELEASED** | Положение и управление на разных DPI/разрешениях |
| Ringback/end tones P2P и групповых звонков, сценарий третьего вызывающего | [v1.5.5-beta.1](https://github.com/rafaelisraelyan/grchat-releases/releases/tag/v1.5.5-beta.1) | **RELEASED** | Мультидевайс/повторные вызовы |
| TLS-only signaling, адаптивное качество видео, camera probe/lock и выбор устройств | [v1.5.6](https://github.com/rafaelisraelyan/grchat-releases/releases/tag/v1.5.6) | **RELEASED** | TLS-периметр публичного сервера, реальные камеры/TURN, качество в нестабильной сети |
| Позднее включение камеры в P2P, video-capable входящий с выключенной камерой, 3 действия в карточке входящего | [v1.5.7](https://github.com/rafaelisraelyan/grchat-releases/releases/tag/v1.5.7) | **RELEASED** | SDP renegotiation одновременно у обоих участников (открытый Stage 2C/R5) |
| Self-preview drag/dock/resize за углы, 16:9, защита от выхода за viewport | [v1.5.7](https://github.com/rafaelisraelyan/grchat-releases/releases/tag/v1.5.7) | **RELEASED** | Проверить feel и жесты в живом UI (открытый пункт BACKLOG) |
| Обновление Windows-клиента, ZIP integrity, проверка Ed25519-подписи release asset (fail-closed) | [v1.5.6](https://github.com/rafaelisraelyan/grchat-releases/releases/tag/v1.5.6), [v1.5.7](https://github.com/rafaelisraelyan/grchat-releases/releases/tag/v1.5.7) | **RELEASED** | Тест установки/rollback на чистой системе, release-channel filtering; старые сборки требуют ручного bootstrap |
| Изоляция server write path, ограничения одновременных звонков и оптимизация ICE без БД в критическом пути | [v1.1.1-beta.1](https://github.com/rafaelisraelyan/grchat-releases/releases/tag/v1.1.1-beta.1) | **RELEASE NOTES CLAIM** (клиентский релиз описывает серверные изменения) | Сверить фактический прод-сервер, нагрузочные тесты, не считать отсутствие регрессий доказанным по заметке |

**Ограничения публикации:** проверенные релизные артефакты перечислены для Windows x64. В репозитории есть ручной macOS build workflow, но **публичный macOS-релиз не подтверждён**. Не переносить статус RELEASED автоматически на macOS/Web/Mobile.

### 2A.2. Реализовано или описано, но требуется проверка на beta-стенде

| Область | Подтверждающий источник | Статус | Beta gate |
|---|---|---|---|
| Регистрация, email verification, login, forgot/reset, сессии | [`grchat-server/PROTOCOL.md`](https://github.com/rafaelisraelyan/grchat-server/blob/master/PROTOCOL.md) | **PROTO DOCUMENTED / E2E TODO** | Реальная SMTP-доставка, reset/revocation на двух устройствах, защита от перебора |
| Личные и групповые DM, сообщения, история, edit/delete, typing, системные записи звонков | `PROTOCOL.md`; код клиента в `master` | **PROTO DOCUMENTED / E2E TODO** | Два аккаунта, доставка/reconnect, dedupe, порядок, права |
| Сообщества, роли, текстовые и voice-каналы, инвайты, поиск, standalone broadcast-каналы | `PROTOCOL.md`; `BACKLOG.md` | **PROTO DOCUMENTED / E2E TODO** | Авторизация private/roles, синхронизация roster на нескольких устройствах |
| Передача и загрузка файлов, индексы вложений, лимиты и квоты | `PROTOCOL.md` | **PROTO DOCUMENTED / E2E TODO** | Большие файлы, прерванный transfer, path/MIME/ACL, целостность файлов и backup |
| Временные TURN credentials, LiveKit room tokens, голосовые каналы и групповые звонки | `PROTOCOL.md`; release notes v1.2–v1.5 | **PARTLY RELEASED / SERVER CONFIG TODO** | Публичные WSS/TURN и реальные две сети; отсутствие ghost-участников |
| Элементы UX: пустые чаты, общий toast, скроллбар, страница автообновления | [v1.1.0-beta.1](https://github.com/rafaelisraelyan/grchat-releases/releases/tag/v1.1.0-beta.1) | **RELEASED** | Регрессии состояния/редактирования, пользовательская приёмка |

**Принцип:** серверный `PROTOCOL.md` подтверждает **задекларированный контракт**, а не автоматически успешную реализацию и эксплуатационную готовность каждого действия. Перед beta нужна сквозная матрица клиента/сервера.

### 2A.3. После последнего найденного опубликованного релиза (ветка клиента `master`)

| Функция | Источник | Статус |
|---|---|---|
| Защита типа видеозвонка через SDP `m=video` даже при занятой камере; последующее подключение | [`CHANGELOG.md` v1.5.9](https://github.com/rafaelisraelyan/grchat_client/blob/master/CHANGELOG.md), `BACKLOG.md` | **IN MASTER / RELEASE ARTIFACT NOT CONFIRMED** |
| RemoteVideoWatch: аватар вместо зависшего кадра при выключенной удалённой камере | `CHANGELOG.md` v1.5.9 | **IN MASTER / RELEASE ARTIFACT NOT CONFIRMED** |
| Обход проблемных камер, правильный выбор sourceId, освобождение устройства при off/switch, ограничение 60 fps | `CHANGELOG.md` v1.5.9 и v1.5.10, `BACKLOG.md` | **IN MASTER / RELEASE ARTIFACT NOT CONFIRMED** |
| CameraLock от второго экземпляра, late-callback epoch guards, 10-секундный ReconnectWatch и debug-хуки обрыва | [`CHANGELOG.md` v1.5.10](https://github.com/rafaelisraelyan/grchat_client/blob/master/CHANGELOG.md) | **IN MASTER / RELEASE ARTIFACT NOT CONFIRMED** |

**Отдельно LOCAL VERIFIED / NOT MERGED:** серверные Stage 1.1/2A (113 тестов, `call_resume`), клиентский Stage 2B (408 тестов на этапе приёмки, TLS PART F 7/7). Stage 2C (R5.3) доказал native RTP baseline 3/3, но **glare test остаётся падающим**, recovery не интегрирован. Это не статус пользовательского релиза.

### 2A.4. Что релизные заметки НЕ доказывают

- Безопасность внешнего production-периметра, отсутствие plaintext listener и корректность боевых секретов.
- Проверенные бэкапы PostgreSQL **и** файлов с успешным restore.
- Полную E2EE с проверенным key management (не обещать функцию без отдельной проверки).
- Стабильность на разных сетях, через NAT/TURN, непрерывность реального RTP при ICE restart и glare.
- Безопасный multi-device voice reconnect, отсутствие ghost participants, готовность LiveKit WSS.
- Готовность браузерного/мобильного клиентов и доступность macOS-артефактов.

**Практический вывод:** не нужно заново реализовывать Mini Call, базовое окно звонков, адаптивное качество или проверку подписей. Нужно довести их до beta quality, синхронизировать ветки и закрыть P0 безопасность/восстановление данных/инфраструктуру/реальные сетевые проверки.

## 3. Этап B0 — консолидация и заморозка объёма (P0)

> **09.12.2026:** R2 зафиксирован и CI пройден; выпускная интеграция и актуальная локальная пара остаются открытыми.

- [ ] **B0-01** Сверить локальные рабочие деревья, `master`, backup и отчёты Stage 1.1/2A/2B/2C. Составить список файлов, не попавших в GitHub (включая untracked). Ничего не потерять при интеграции.
  - PASS: список различий + работающая сборка клиента и сервера, включая тесты; отдельные согласованные коммиты **после разрешения**.
- [ ] **B0-02** На основании §2A зафиксировать beta scope и explicit feature freeze: сообщения/DM, серверы и каналы, вложения, поиск/инвайты, базовые 1:1 и SFU-звонки, voice. Всё остальное — кандидат на post-beta.
  - PASS: матрица «готово / ограничено / отложено» и отсутствие новых незапланированных функций в beta branch.
- [ ] **B0-03** Установить единый release convention. Текущий клиент `1.5.10+3`; **не сбрасывать** версию клиента до `0.1.0`: для новой закрытой беты рассмотреть `v1.6.0-beta.1` после проверки updater и prerelease precedence. Серверная версия ведётся независимо.
- [x] **B0-04a** README клиента обновлён ([8125643](https://github.com/rafaelisraelyan/grchat_client/commit/81256437f8bbe3d980ade6af9fc3543c156fc564)).
- [ ] **B0-04b** `PROTOCOL.md` актуализирован в R2; перенести согласованную версию в выпускную пару и документировать расширения F0–F4.

## 4. Этап B1 — защита периметра и сервера (P0)

> **09.12.2026:** в R2 исправлена конфигурация TLS/WSS, PostgreSQL и зависимости; CI прошёл. Оставшиеся проверки относятся к фактическому внешнему развёртыванию и новой release-паре, а не к повторной реализации R1.

- [ ] **SEC-01** **Подтвердить TLS-only периметр в целевом окружении.** В R2 конфигурация исправлена, но production master и фактический внешний деплой не приняты. Проверить эффективную конфигурацию и сертификаты перед пилотом.
  - PASS: внешний negative test plaintext + успешный TLS test; отсутствие незапланированного публичного listener.
- [ ] **SEC-02** Threat model: аккаунты, reset/login, session token, DM/channel access, files, invites, signaling calls, LiveKit grants, coturn, обновления; границы доверия и типичные злоупотребления. Не объявлять E2EE включённым без аудита фактического протокола и ключей.
  - PASS: threat model с владельцами рисков; устранены P0-нарушения авторизации и выдачи приватных данных.
- [ ] **SEC-03** Пройти все серверные verbs и push-события: проверка session identity, владения ресурсом, членства/ролей, доступа к вложениям, прав в голосовых каналах; тесты cross-user, multi-device, revoked session.
- [ ] **SEC-04** Проверить rate limits, bounded queues, пределы JSONL и вложений, timeouts, медленные соединения, авторизацию до ресурсоёмких операций, допустимую конкуренцию bcrypt/DB. Нагрузочные тесты и отрицательные сценарии вместо предположений.
- [ ] **SEC-05** Проверить хранение и ротацию секретов (SMTP, Postgres, TURN, LiveKit, TLS, ключи подписи); не оставлять production dev credentials, не попадать секретами в логи, образы и CI artifacts. Принять политику доверия к подписанным/неподписанным server envelopes для production.
- [ ] **SEC-06** **Подтвердить внешние WSS/TURN.** В R2 разделены публичный WSS и внутренний LiveKit API; внешняя сеть не принята. Проверить доступ с двух независимых сетей.
- [ ] **SEC-07** Аудит зависимостей и контейнеров, CVE/scanning, закрепление версий образов (в R2 есть закреплённые версии/digests; проверить целевой bundle), минимальные права контейнеров, ограничения доступа к PostgreSQL/админ-портам.

## 5. Этап B2 — сохранность данных и восстановление после внутренних сбоев (P0)

> **09.12.2026:** контейнерная сохранность PostgreSQL 18 и restore прошли R2 CI; отдельно требуется согласованный backup/restore БД + filestore для целевого развёртывания.

- [ ] **DATA-01** Регулярный backup PostgreSQL **и** хранилища файлов, включая согласованность метаданных/объектов. Шифрование и ограничение доступа к backup, хранение копии вне одного сервера.
- [ ] **DATA-02** Проверенный restore на чистом окружении: автоматизированный runbook, миграции Flyway, тест реальной истории сообщений и файлов после восстановления. Утвердить измеряемые RPO/RTO для беты (целевые значения определяются после пробного восстановления).
- [ ] **DATA-03** Тесты повторной доставки и дедупликации: reconnect, двойное нажатие Send, обрыв после записи сообщения, но до ответа; идемпотентность важна, если клиент повторяет запрос. Согласовать request IDs с server-side semantics.
- [ ] **DATA-04** Проверка транзакций для сообщений, вложений, инвайтов, ролей, удаления, reset-сессий; конкуренция двух устройств; безопасные миграции с планом отката/backup.
- [ ] **OPS-01** Мониторинг PostgreSQL pool, JVM memory/threads/GC, writer queues, active connections, error rates, reconnect counts, LiveKit participant/room counts, disk space и upload errors. Логи структурированы, с correlation ID, без паролей/токенов/полного SDP.
- [ ] **OPS-02** Health/readiness probes, graceful shutdown, ограничение ресурсов/рестарт-политика, реакция на заполненный диск/недоступную БД/SMTP/SFU; сервис должен отказать предсказуемо, а не портить состояние.
- [ ] **OPS-03** Нагрузочная и chaos-матрица для закрытой беты: медленный клиент, burst из сообщений/файлов, серверный restart, обрыв DB, падение LiveKit, перегрузка voice, отключение TURN. Зафиксировать безопасные лимиты числа участников и подключений.

## 6. Этап B3 — завершение базовых пользовательских сценариев (P0/P1)

- [ ] **APP-01 / P0** Регистрация и верификация почты, login/logout, password reset, отзыв сессий, понятные ошибки; тест со свежими двумя пользователями.
- [ ] **APP-02 / P0** DM и групповые беседы: отправка, получение, история, редактирование, удаление, восстановление после reconnect, порядок отображения без дублей.
- [ ] **APP-03 / P0** Создание/вступление в сообщества, текстовые/voice-каналы, standalone broadcast, роли, права, инвайты, поиск; проверка доступа к приватным данным.
- [ ] **APP-04 / P0** Вложения: upload/download больших файлов, отмена, ограничения, авторизация, безопасные имена, повтор после потери сети, предсказуемый отказ при нехватке места.
- [ ] **APP-05 / P1** UX-polish: ошибки без технических текстов, статус соединения, непрочитанное/пустые состояния, окно звонка/Mini Call, настройки устройств, вложения на macOS.
- [ ] **APP-06 / P1** Изоляция нескольких окон и устройств одного аккаунта, отсутствие двойного вызова, согласованная маршрутизация событий.

## 7. Этап B4 — звонки и voice для первой беты (P0)

> **09.12.2026:** Stage 2B 7/7 подтверждён CI R2, C1–C7 локально приняты в R3; исторические задачи восстановления ниже уточнены. Не повторять принятые проверки без изменений или нового дефекта.

**Принцип:** для беты не обязателен идеальный ICE restart во всех сетях, но обязательно отсутствие зависших звонков, потери управления, неправомерного восстановления и утечек устройств. Если восстановление не удалось — корректное завершение.

- [ ] **CALL-01** **CI VERIFIED R2.** Stage 2A/2B, call_resume и reconnect реализованы; закрепить совместимую пару при выпускной интеграции, проверить затронутые контракты при изменениях.
- [ ] **CALL-02** **LOCAL VERIFIED R3 / R2 native tests.** Perfect Negotiation/renegotiation и native RTP имеют подтверждения; исходный единичный дефект аудио A→B в первом видеозвонке остаётся наблюдением. Адресное расследование при повторении.
- [ ] **CALL-03** **LOCAL VERIFIED R3 для C1–C7.** Восстановление после отказа TURN подтверждено. Не повторять матрицу; открыты независимая системная проверка освобождения камеры и внешняя сеть.
- [ ] **CALL-04** **PARTIAL / R2 SOURCE + native verification.** Voice leases, ownership и SFU moderation реализованы; остаётся продуктовый LiveKit-сценарий в двух окнах и внешнее развёртывание.
- [ ] **CALL-05** Проверить минимальный пилот на двух внешних сетях: TLS/WSS/TURN, 1:1 и SFU, реальная слышимость и корректное завершение. Остальные продуктовые наблюдения вести в backlog по риску.

## 8. Этап B5 — CI, сборки и запуск закрытой беты (P0)

> **09.12.2026:** три CI R2 подтверждены GitHub. Не считать их проверкой будущей версии; повторный CI нужен на точной выпускной паре.

- [ ] **REL-01** **CI VERIFIED R2.** Java 21, Maven verify, PostgreSQL 18, Flyway, Compose/persistence и OSV прошли. Перенести workflow в целевую ветку и проверить точную выпускную пару.
- [ ] **REL-02** **CI VERIFIED R2 (Windows + TLS).** Windows build, Dart analyze/unit/widget и строгий межрепозиторный Stage 2B 7/7 прошли. Облачный CI R3/новой пары и macOS smoke остаются отдельными проверками.
- [ ] **REL-03** Подписанный desktop beta release и verified update/rollback (проверить весь путь v1.5.7 → новая бета; публичный v1.5.9/v1.5.10 release asset в проверенном списке отсутствовал). В релизе нет dev CA/debug secrets; проверить установку на чистой Windows и macOS (если macOS входит в первую бету); release number **строго выше** опубликованной версии клиента.
- [ ] **REL-04** Режим закрытого набора тестировщиков: аккаунты/инвайты, канал обратной связи, краткая инструкция, privacy notice, срок хранения логов и диагностика только с согласия, процесс сообщения об уязвимостях.
- [ ] **REL-05** Бета-план: 5–20 друзей (предложенный начальный масштаб), разные компьютеры/провайдеры; 1–2 недели наблюдения до расширения. Это не гарантия нагрузки, а первая ступень rollout.
- [ ] **REL-06** Incident playbook: кто получает сигнал, как выключить регистрацию/новую функцию, восстановить backup, откатить релиз, уведомить тестировщиков; проверить хотя бы одну репетицию.

### Release GO / NO-GO (закрытая beta)

**GO только когда:**

1. P0 периметр закрыт, TLS проверен извне, доступы/сессии авторизованы.
2. Backup БД и файлов + проверенный restore работают.
3. Критические пользовательские сценарии двух независимых аккаунтов пройдены.
4. При любых известных сбоях звонок не зависает навсегда, камеры освобождаются, voice presence согласован.
5. Сервер/клиент прошли regression CI, сборки подписаны, мониторинг и rollback готовы.
6. Все известные P0 дефекты закрыты; P1 ограничения задокументированы и объяснены тестировщикам.
7. Architecture 2.0 принят по ADR, TCP/TLS и WSS совместимы; реальная регистрация/SMTP и защита аккаунтов проверены, Web/PWA прошла приёмку на телефонах и компьютерах (см. §0.0).

**NO-GO:** незашифрованный публичный transport; нарушение изоляции аккаунтов; потеря/порча сообщений; невосстановимые базы/вложения; безусловный crash loop; известный невосстановимый capture/device leak; невалидные обновления; невозможность расследовать инцидент.

## 9. После запуска — Beta Stabilization (P1/P2)

- [ ] Собирать баг-репорты, воспроизводимость и статистику ошибок без содержимого личной переписки.
- [ ] Исправлять первыми блокирующие ошибки сообщений/логина, затем реальные проблемы звонков и устройств, далее UX.
- [ ] Улучшить ощущения Mini Call/self-preview (открытый пункт `BACKLOG.md`), уведомления, поиск, медиа/файлы, производительность. Не смешивать UI-polish с серверными P0.
- [ ] По результатам пилота адресно улучшать сетевую устойчивость и Stage 2D voice. C1–C7 локально приняты; не повторять старую матрицу без причины.
- [ ] Выработать метрики качества по фактической нагрузке: доступность/ошибки запросов, доставки сообщений, доля успешных звонков, время reconnect, шумные клиенты, дисковая емкость, SLO только после измерения baseline.

## 10. Web / PWA — обязательный этап до закрытой беты (после Architecture 2.0)

- [ ] **WEB-01** Transport abstraction: отделить JSONL messages/request ID/signature/auth от `dart:io Socket`; добавить WebSocket/WSS gateway/adaptor, совместимый с серверной бизнес-логикой. Браузер не умеет произвольный raw TCP.
- [ ] **WEB-02** Безопасный браузерный auth/session: CSRF/origin/cookie/storage model, CORS, CSP, reconnect, revocation, file upload, ограничения браузера. Не переносить desktop session-token storage механически.
- [ ] **WEB-03** Flutter Web/PWA feasibility с приоритетом единой кодовой базы: проверить совместимость и ограничения `flutter_webrtc`, LiveKit, desktop plugins, файлов, уведомлений, захвата устройств. Ограничения принять по прототипу, производительности и размеру web bundle; отдельный web shell только при доказанной необходимости.
- [ ] **WEB-04** Функциональный паритет сначала для auth/DM/history/channels/files, затем WebRTC и LiveKit; тесты совместимости одного сервера с Desktop и Web.
- [ ] **WEB-05** Web deployment с HTTPS/WSS, CDN/cache и security headers; manifest/installability, безопасное обновление PWA, end-to-end Chrome/Android и Safari/iOS, desktop↔web. Объяснить ограничения фоновых звонков.

## 11. Android / iOS — после закрытой Web/PWA беты

- [ ] **MOB-01** Общие модели/protocol contracts и единственный backend; Flutter mobile как кандидат, но lifecycle звонков исследовать отдельно.
- [ ] **MOB-02** Push notifications, APNs/FCM, фоновые состояния, разрешения, системный звонковый UI только после проверки platform policies; экономия батареи и reconnect в мобильной сети.
- [ ] **MOB-03** Multi-device sessions, безопасное хранение учётных данных, синхронизация истории/непрочитанных, смена сети Wi-Fi↔LTE, экранные размеры/навигация.
- [ ] **MOB-04** TestFlight / internal testing, staged rollout, crash analytics с защитой приватности, затем публичный релиз.

## 12. Что специально НЕ делаем до beta

- Не переписываем весь сервер на микросервисы.
- Не переписываем транспорт без benchmark/ADR; исследование Architecture 2.0 и совместимый WSS выполняются до закрытой Desktop + Web/PWA beta.
- Не внедряем непроверенные SDP glare/ICE recovery механизмы.
- Не обещаем end-to-end encryption, если нет доказанного ключевого обмена и threat model.
- Не добавляем Bot API, широкий каталог функций, монетизацию и сложный маркетплейс до обратной связи с друзьями.
- Не ставим «идеальное восстановление медиапотока на любой сети» условием закрытой beta; ставим **безопасное и конечное** поведение.

## 13. Следующие 5 инженерных действий (актуально 11.12.2026)

1. Принять текущий UX/UI с GR Design Core и сохранить актуальную локальную Feature Expansion/R2/R3 пару; проверить остаточные продуктовые сценарии.
2. **Architecture 2.0 — непосредственно следующий этап:** Java 25, Netty/NIO/epoll, Virtual Threads, GR ServerBench, ADR, общий TCP/TLS + WSS транспорт.
3. Account & Trust, чистая авторизация, универсальный клиентский адаптер без дублирования бизнес-логики.
4. Flutter Web/PWA, адаптивная компоновка, межплатформенные сценарии и браузерная приёмка.
5. Production, backup/restore, CI и signed release/rollback, затем закрытая Desktop + Web/PWA beta. Принятые C1–C7 не повторять без причины.

Связанный серверный план: [Server ROADMAP](https://github.com/rafaelisraelyan/grchat-server/blob/master/ROADMAP.md).

---

### Связанные документы

- Клиент: [`BACKLOG.md`](./BACKLOG.md) — технические контракты и история дефектов; [`AGENTS.md`](./AGENTS.md) — правила работы; [`CHANGELOG.md`](./CHANGELOG.md) — история версий в исходниках; [GRChat Releases](https://github.com/rafaelisraelyan/grchat-releases/releases) — опубликованные артефакты и release notes.
- Сервер: [`PROTOCOL.md`](https://github.com/rafaelisraelyan/grchat-server/blob/master/PROTOCOL.md), [`docker-compose.prod.yml`](https://github.com/rafaelisraelyan/grchat-server/blob/master/docker-compose.prod.yml), [`.env.example`](https://github.com/rafaelisraelyan/grchat-server/blob/master/.env.example).
- Локальные отчёты Stage 1.1/2A/2B/2C — **не источник факта о состоянии GitHub master** до отдельной интеграции.

_Редакция ROADMAP.md опубликована в репозитории grchat_client. Ключевые технические статусы остаются предметом отдельной проверки._