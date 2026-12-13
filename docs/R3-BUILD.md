# Сборка клиента R3

Используй Flutter 3.47.6, Dart 3.13.5, зависимости из pubspec.lock и Windows x64
с Desktop development with C++ и Windows SDK. Maven и серверные инструменты
нужны для подключённой приёмки. Не подставляй рабочие учётные данные в тесты.

```powershell
flutter pub get --enforce-lockfile
dart analyze lib test integration_test
flutter test --no-pub
flutter build windows --debug --no-pub -t lib/main.dart
```

Сохрани содержимое build/windows/x64/runner/Debug и затем собери Demo.

```powershell
flutter build windows --debug --no-pub -t tool/redesign_demo.dart --dart-define=GRCHAT_ATLAS31_DEMO=true
```

Копируй полную папку Debug для каждой точки входа. Для поставки Demo добавь
tool/redesign_media как demo-media. Включай уведомления о лицензиях из
third_party/openmls. Проверка реального Standard требует TLS и подписей
проверенного тестового сервера. Для Stage 2B используй серверный workflow пары.
Тесты Stage 2B без стенда имеют явный пропуск. Упаковка не подразумевает выпуск
в канал обновлений. [Контракт](../PROTOCOL.md).

## Кандидат R3.1 для Windows

Для подписываемого комплекта собери ZIP из чистой зафиксированной ревизии.
Скрипт требует PowerShell 7.3+, проверяет зафиксированные зависимости,
числовые поля и строку версии PE, обязательные DLL, AOT-ресурсы и лицензии.
Он записывает состав и SHA-256 отдельно для каждого варианта.

```powershell
pwsh -NoProfile -File tool/package-windows-release.ps1 -Destination 'C:\staging\GRChat-R3.1'
```

Standard входит через `lib/main.dart` с обычным транспортом и доверием.
Demo Release требует отдельной точки входа `tool/redesign_demo.dart` и
`GRCHAT_ATLAS31_DEMO=true`. Синтетические медиа входят только в ZIP Demo.
Для запуска на чистой Windows x64 проверь наличие Microsoft Visual C++
Redistributable 2015–2022 x64. Проверь извлечённые EXE, экран входа Standard
и вкладки аккаунта Demo. Запуск окна подтверждает нативную загрузку и
первый кадр. Подключённые сценарии выполняются отдельно на тестовом стенде.
