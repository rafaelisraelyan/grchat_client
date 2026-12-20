# GRChat Core для Windows

Действующий клиент по умолчанию использует Dart. Параметр сборки `GRCHAT_NATIVE_CORE=true` выбирает Rust до первого подключения. Публичный интерфейс `GrchatConnection` остаётся общим. Автоматического переключения при отказе или неподтверждённой записи нет. Для отката нужна новая сессия приложения со штатной сборкой Dart. Состояние незавершённых операций проверяет их существующий владелец.

- [ADR с границами компонентов, ограничениями и источниками](../docs/adr/0001-native-core.md)
- [Результаты Windows Profile](evidence/README.md)
- [Самостоятельный Rust API](core/src/lib.rs) и [адаптер FRB](bridge/src/api.rs)
- [Адаптер Flutter](../lib/src/native_core/native_connection.dart) и [подключение Riverpod](../lib/src/app/providers.dart)

## Условия

Проверено на Windows x64, MSVC 2022, Rust 1.100.1, Flutter 3.47.6, Dart 3.13.5, FRB 2.13.0 и PowerShell 7. Минимальный Rust по манифесту — 1.95. Нужны Cargo, CMake и инструменты сборки MSVC в окружении. Для Windows используется поддержка готовых объектов NASM из `aws-lc-rs`. Команды выполняются из корня клиентского репозитория.

Для автономной проверки ядра достаточно Rust. Приложение при этом не запускается.

```powershell
cargo test --locked --manifest-path native_core/Cargo.toml -p grchat-core
cargo test --locked --manifest-path native_core/Cargo.toml -p grchat-core --features fixture-ca
cargo bench --locked --manifest-path native_core/Cargo.toml -p grchat-core --bench protocol
```

Команда ниже проверяет форматирование Rust, два набора Cargo, Clippy, статический анализ Dart и тесты адаптера с обработкой медиа. Общий прогон `flutter test` выполняется дополнительно. Опция `-Offline` у сценариев ограничивает Cargo и Pub. Для чистой Windows-сборки плагинам Flutter могут дополнительно потребоваться NuGet и нативные зависимости.

```powershell
flutter pub get --enforce-lockfile
./native_core/tool/verify.ps1
flutter test --no-pub
```

Для регенерации требуется `flutter_rust_bridge_codegen` 2.13.0 и `cargo-expand`. Запускать из каталога `native_core` или с `-Regenerate` у проверочного сценария. Полный `cargo fetch --locked` нужен генератору для метаданных всех целевых платформ. Оба набора сгенерированных файлов должны соответствовать одной версии.

```powershell
Push-Location native_core
cargo fetch --locked
flutter_rust_bridge_codegen generate --config-file flutter_rust_bridge.yaml
cargo fmt --all
Pop-Location
```

## Отдельная сборка приложения с Rust

Собирать в рабочей копии для тестирования. По умолчанию используется доверие ОС. DLL загружается по абсолютному пути рядом с исполняемым файлом. Если задан `CARGO_TARGET_DIR`, библиотека берётся из этого каталога.

```powershell
cargo build --manifest-path native_core/Cargo.toml --locked -p grchat-bridge
flutter build windows --debug --dart-define=GRCHAT_NATIVE_CORE=true
$target = if ($env:CARGO_TARGET_DIR) { $env:CARGO_TARGET_DIR } else { 'native_core/target' }
Copy-Item -LiteralPath (Join-Path $target 'debug/grchat_bridge.dll') -Destination 'build/windows/x64/runner/Debug/'
```

Это подключение приложения ограничено Windows вне Release. Тестовый CA разрешён только при явном выборе отладочной библиотеки с `fixture-ca` и IP-адресом loopback. У штатного приложения загрузка PEM разрешена только в Debug. Приложение не принимает произвольный сертификат при ошибке проверки имени, подписи или доверия.

## Сравнение на живом Java TLS

Сценарий стенда требует Java 21, Maven, PostgreSQL 18 и OpenSSL. Параметры `-Maven`, `-JavaHome`, `-PostgresBin` и `-OpenSsl` позволяют задавать пути без изменений глобального окружения. В первом терминале указывается проверенная копия Java-сервера. Скрипт использует архив ровно указанной ревизии без текущих локальных изменений сервера, отдельную базу SCRAM и временные ключи. Реальные учётные записи и действующие фразы входа не используются.

```powershell
./native_core/tool/fixture.ps1 -Server $serverRoot -Commit 6db587c9a1d2864be7419de458d4beccc9277208 -Minutes 60
```

Во втором терминале переменная `$fixture` содержит путь из строки `READY=`. Сценарий завершится ошибкой при недоступном стенде. Проверяются синтетическая регистрация, подписанные сообщения между клиентами, история с курсором, повторное подключение, отзыв сессии, передача вложений, отмена, SHA-256, ошибки FRB и освобождение дескрипторов. Локальный тест `java_fixture_test.dart` запускается этим сценарием отдельно от штатных тестов Flutter.

```powershell
./native_core/tool/verify.ps1 -Fixture $fixture -Offline
```

Для сравнения времени кадров требуется отдельная новая рабочая папка для Windows Profile. Два сценария разделены, чтобы после сборки можно было дождаться свободного процессора. Сборка `lab` оптимизирована с включёнными проверками отладки. Она предназначена только для теста loopback. Загружать эту DLL в установленный клиент нельзя.

```powershell
$stage = Join-Path $PWD 'build/native-profile'
./native_core/tool/build_profile.ps1 -Destination $stage -Offline
./native_core/tool/run_profile.ps1 -Stage $stage -Fixture $fixture -Pairs 3
```

Остановка стенда выполняется через файл в его собственном каталоге. Процессы Java и PostgreSQL завершаются владельцем стенда. Маркер `stopped.txt` подтверждает завершение. Временный каталог под `build/native-fixture`, база, почта, сертификаты и внутренние журналы не входят в доказательства и не должны публиковаться.

```powershell
New-Item -ItemType File -Path (Join-Path (Split-Path -Parent $fixture) 'stop.request')
```
