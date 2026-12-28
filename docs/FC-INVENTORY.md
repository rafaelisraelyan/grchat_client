# GRChat • Инвентаризация и план до внедрения
12 декабря 2026. Состояние исходных файлов из before/source.zip. Статус относится к указанной функции. Результаты контрольных прогонов отдельно в отчёте.

|Функция|Atlas 3.4|Java 21|JSONL v1|PostgreSQL|Проверка/пробел|Исходно|
|---|---|---|---|---|---|---|
|A1–2 учётная запись|AuthScreen, AuthRepository|AuthService, Jakarta Mail, dev fallback|register, verify, resend_code, password_forgot|V1,V10|Validation, PasswordReset*, нет подтверждения доставки|PARTIAL|
|A3 антибот|форма без challenge|SpamGuard|лимиты запросов и текста|оперативная память|нет теста challenge|PARTIAL|
|A4 настройки|нет списка устройств|сессии в памяти, общий отзыв|login/logout|users, V9 last_seen|PasswordResetRevocation, Presence|PARTIAL|
|B1 ответ|только комментарии|PublicationService|reply_to только post_comment_send|V12|PublicationReplyNotice, Atlas34 live|MISSING|
|B2 реакции|PostReactionPicker|только публикации|post_react|V12|PublicationInteractions|MISSING|
|B3 копия|выбор адресата, один файл|новая отправка|message_send, file_commit|V1,V11|Atlas34 live4, нет атрибуции|PARTIAL|
|B4 история|ChatRepository, MessageListState|ChatService|history before_id, message_new|V1,V2,V5|нет контекста и общего read cursor|PARTIAL|
|C глобальный поиск|UniversalSearchPage, SearchScope|метаданные, post_search|search, post_search|V6,V7, без GIN содержимого|SearchTest, PublicationTools|PARTIAL|
|D SOCIAL-01|HomeData, SocialHome|подписки и коды|myChannels, history|V7,V14|Atlas33/SERVER|IMPLEMENTED|
|D SOCIAL-02–03|нет действий с запросами|нет пар и адресных приглашений|только коды|invites|нет переходов решений|MISSING|
|D SOCIAL-04–05|до 4×10 публикаций|нет персональной страницы|post_comment_reply online|нет журнала прочтения|Atlas33 walkthrough|PARTIAL|
|E1 группы файлов|один файл|одиночный commit|file_commit|V1 attachments 1:N|нет атомарной группы|MISSING|
|E2–3 поток, кэш и запись|FileApi, MediaPlayback, MediaCoordinator|FileService|file_offer/chunk/get, без отмены чтения|V4,V5,V11|MediaAttachment, AttachmentConcurrency, Atlas34|PARTIAL|
|F1 закрепления|PinnedPostBar, список открывает один пост|PublicationService|post_pin, post_get|V12 один на канал|PublicationInteractions|PARTIAL|
|F2 расписание|редактор, локальный черновик|PublicationSchedule, SKIP LOCKED, повторная проверка издателя|post_schedule_*|V13,V18|PublicationTools, нужен рестарт|IMPLEMENTED|
|F2 тихая отправка и уведомления|нет согласованного флага|notify для звонков|отсутствует для поста|нет поля у расписания|нет|MISSING|
|G мастер, адрес, доступность|community_setup_v=1|CommunityService|community_create|V6,V7,V8,V19|CommunityAdministration, Atlas|IMPLEMENTED|
|G категории, порядок, аудит и роли|управление сервером|CommunityLayout, Roles, Audit, ChannelAccess, VoiceAcl|community_*|V3,V14–18|CommunityLayout, ChannelAcl, Roles, BanBoundary, VoiceModeration|IMPLEMENTED|
|G настройки уведомлений|локальные предпочтения|нет общего состояния|нет sync|нет|ручная приёмка открыта|PARTIAL|
|H-I границы|репозитории, подписанные ответы|ClientHandler, сервисы, транзакции|ping/pong и req_id|Flyway|EnvelopeSigner, BoundedJsonlReader|PARTIAL|
|J-K темы и производительность|Atlas, Spatial Depth, camera_windows|вне Java|не применимо|—|Atlas34/profile, нет ETW|PARTIAL|
|Экспорт E2EE и изменение доверия|особый договор не принят|не расшифровывать|—|не индексировать|нет решения|BLOCKED|
|ARCH-01–07, Web/PWA, beta, mobile|следующие этапы|без миграции транспорта|без WSS|—|отдельное решение|DEFERRED|

## Очерёдность
1. Сохранить и восстановить снимок, повторить Maven и Flutter на исходном состоянии. Данные стенда только синтетические.
2. V20 Account — доставка, отзыв, privacy/blocks. V21–22 Messaging — контекст, общий словарь V12, дедупликация, безопасный перенос и группы файлов. V23–24 Social — проверки V20 и ChannelAccess, ограниченные страницы, явные решения, GIN. V25 Pins — сохранить V12, список, транзакции, перечитывание. Независимые возможности в pong. Изменения каждого блока сопровождает свой клиентский путь и тесты.
3. Подтвердить миграции по копии V19, выполнить сквозной прогон с тремя аккаунтами, повторить сборки и проверку после разрыва. Отдельно проверить Windows и историю Project Memory. Провести ограниченный ServerBench и независимую проверку перед упаковкой. Сравнение транспорта вынесено в ARCH.

## После интеграции · итоговая матрица
Проверки относятся к экспериментальному экземпляру. Статус IMPLEMENTED относится к названию строки, приёмка продукта учитывается отдельно.

|Функция|Клиент|Сервер|Протокол|Хранение|Доказательства|Статус|
|---|---|---|---|---|---|---|
|A1 ник, email, пароль, необязательное имя, приглашённые адреса|AuthScreen|AuthService, RegistrationGate|register, verify_email|V1,V20|AccountFlow, TLS, почта|IMPLEMENTED|
|A2 SMTP, повтор, восстановление, срок и попытки|AuthRepository|Mailer|resend_code, password_forgot/reset|V1,V10|MailerTest, SMTP loopback, password reset|IMPLEMENTED|
|Доставка во внешний ящик|форма кода|SMTP STARTTLS|те же команды|внешний провайдер|нет предоставленной конфигурации|BLOCKED|
|A3 CAPTCHA и антиспам|диалог авторизации|RegistrationGate, SpamGuard, CryptGuard|captcha_v|challenge одного соединения|RegistrationGateTest, fc_account_test. Нет доступной альтернативы картинке|PARTIAL|
|A4 профиль, блокировки, приватность|AccountPanel|AccountService|account_get/set/block|V20,V23|AccountFlow, UI|PARTIAL — аватар из набора, обновление настроек по запросу|
|A4 отзыв устройства|AccountPanel|AuthService, Hub|session_list/revoke|оперативная память|AccountFlow, CallRenegotiate|IMPLEMENTED в пределах 100 сеансов|
|B1 ответ и контекст|MessageList, ReplyPreview|MessageActions|message_context/send|V21|MessageActionsTest, TLS|IMPLEMENTED для обычных текстовых ответов|
|B2 реакции|PostReactionPicker|MessageActions|message_react/changed|V12,V21|гонка, снятие, повторы|IMPLEMENTED, после пропуска событий обновить историю|
|B3 пересылка|выбор адресата|MessageActions, FileService|message_forward|V21,V22|текст TLS, независимые файлы после удаления источника|PARTIAL — автором копии указан переславший|
|B4 непрочитанное|HomeState, меню строки|MessageActions|read_state/mark/changed|V27|две сессии, поздний повтор, чужой scope|PARTIAL — явная граница, загрузка истории не отмечает её|
|C текст и публикации|UniversalSearchPage, SearchScope|DiscoveryService|content_search|V24,V26|SocialDiscovery, TLS RU/EN|PARTIAL — по словам, подсветка в нижнем регистре, до 128 мест на коллекцию|
|D1 друзья|SocialHome|SocialService|social_send/decide|V20,V23|SocialDiscovery, TLS|IMPLEMENTED|
|D2 группа и сообщество|форма приглашений|SocialService, CommunityService|social_send/decide, прежние коды|V23,V14|истечение, отзыв, конкуренция, третья сторона|IMPLEMENTED|
|D3–4 события и материалы|ServerSocialFeed|DiscoveryService|social_feed/read/changed|V23,V24|фильтры, обновление, курсор|PARTIAL — профиль активности ограничен доступными постами, крупный архив не квалифицирован|
|E1 группы вложений|FileApi, композер|FileService|file_commit_many|V22|неполный набор, повтор, три клиента|IMPLEMENTED для 2–5 обычных файлов|
|E2 адресная отмена|медиапросмотр|FileService|file_get/read/cancel|прежний filestore|отмена, байты после рестарта|PARTIAL — сохранение документов по legacy, RTT на чанк|
|E3 метаданные|MediaPlayback, MediaCoordinator|MediaMetadata|media_v|V4,V5,V11|MediaAttachment|PARTIAL — расширенные миниатюры обычных видео не добавлены|
|F1 закрепления|PinnedPostBar|PublicationService|post_pin/state/get|V25|PublicationInteractions, post_engagement|IMPLEMENTED для публикаций|
|F2 очередь, правка, роли|PublicationQueueDialog|PublicationSchedule|post_schedule_*|V13,V18|перезапуск JVM, отзыв роли|IMPLEMENTED для текста|
|F2 отключение уведомления|BroadcastComposer, HomeState|ChatService|message_send silent|событие|TLS с подписчиком|PARTIAL — только немедленный текст, индивидуальный mute локален|
|G сообщества|сохранены мастер и управление|Community*, VoiceService|community_setup_v и ACL|V14–19|Community*, Voice*, TLS|PARTIAL — нет синхронизации настроек уведомлений и новой проверки живой комнаты LiveKit|
|H–I нейтральные сервисы|репозитории|доменные операции отделены от сокета|pong, req_id, request_id|V20–27|Maven, Ed25519|PARTIAL — маршрутизация по-прежнему в ClientHandler|
|J–K визуальная приёмка и камера|Windows Debug|вне Java|—|Core|кадры, независимое ревью и K4|PARTIAL|
|L ServerBench|Node 26|JDK 21, TLS|реальные команды|PostgreSQL 18|сырые samples и jcmd|PARTIAL — короткая нагрузка|
|Дополнительная криптография|локальный поиск пока только предложение|нет экспорта шифротекста|нужен отдельный договор|сервер не индексирует неизвестные форматы|нет согласования|BLOCKED|
|Architecture 2.0|дальнейший этап|Java 25, Netty, Virtual Threads не применялись|—|—|ARCH-01–07|DEFERRED|
