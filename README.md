# OpenEZSheet

[![CI](https://github.com/PavelGem-13g/open-ez-sheet/actions/workflows/ci.yml/badge.svg)](https://github.com/PavelGem-13g/open-ez-sheet/actions/workflows/ci.yml)
[![License: Apache 2.0](https://img.shields.io/badge/license-Apache--2.0-blue.svg)](LICENSE)
![Platforms: iOS 17+ / watchOS 10+](https://img.shields.io/badge/platforms-iOS%2017%2B%20%7C%20watchOS%2010%2B-lightgrey.svg)

Открытая офлайн-альтернатива EZSheet для подготовки к экзаменам и чтения учебных материалов на iPhone и Apple Watch.

<p align="center">
  <img src="Tests/ReferenceSnapshots/reader_45mm_light.png" width="200" alt="Читалка вопроса на Apple Watch">
  <img src="Tests/ReferenceSnapshots/table_cards_45mm_light.png" width="200" alt="Таблица в режиме карточек на Apple Watch">
  <img src="Tests/ReferenceSnapshots/code_45mm_light.png" width="200" alt="Блок кода на Apple Watch">
  <img src="Tests/ReferenceSnapshots/reader_45mm_dark.png" width="200" alt="Тёмная тема на Apple Watch">
</p>

- [Спецификация продукта (SPEC.md)](SPEC.md)
- [Руководство для контрибьюторов (CONTRIBUTING.md)](CONTRIBUTING.md)
- [Политика раскрытия уязвимостей (SECURITY.md)](SECURITY.md)
- [Политика конфиденциальности (PRIVACY.md)](PRIVACY.md)
- [Условия использования (TERMS.md)](TERMS.md)
- [Лицензии зависимостей (THIRD_PARTY_LICENSES.md)](THIRD_PARTY_LICENSES.md)
- [Лицензия проекта (Apache License 2.0)](LICENSE)

## Что реализовано

### P0 (MVP)

- **Библиотека**: создание, переименование, удаление предметов с подтверждением; список вопросов с номерами и сортировкой по `ordinal`; ручное создание и редактирование вопросов.
- **Импорт DOCX только на устройстве**: документ-пикер и Share Extension, прогресс, отмена, понятные ошибки с кодом, предпросмотр дерева «документ → вопросы → разделы» и сводки метрик, переключатель «Считать заголовки H1 темами» (по умолчанию включён), переименование предмета, транзакционное сохранение, конфликт по SHA-256/имени файла с выбором «Заменить / Создать копию / Отмена».
- **Парсер `DocxKit`**: OPC/ZIP, `[Content_Types].xml`, основной документ по relationship, стили и `basedOn` с защитой от циклов, `outlineLvl`, нумерация Word, ручные маркеры списков, inline-код и блоки кода, таблицы с `gridSpan`/`vMerge`/`tblHeader`, content controls, отслеживаемые правки, `AlternateContent`, text boxes, поля, гиперссылки, изображения, формулы, сноски и концевые сноски, защита от XXE/DTD, zip-bomb, path traversal, макросов и шифрования, лимиты размеров, отмена через `Task.cancel()`.
- **Чтение на iPhone**: иерархические H2/H3, якорная навигация по разделам, таблицы, списки, горизонтально прокручиваемый код, изображения, формулы, сноски; настройки размера 11–22 pt, прозрачности 30–100 % и темы «Авто / Светлая / Тёмная» (по умолчанию 14 pt).
- **Локализация**: русский — основной язык (`CFBundleDevelopmentRegion = ru`), английский — дополнительный; каталоги `ru.lproj`/`en.lproj` для iPhone, Watch и Share Extension содержат одинаковый набор из 265 ключей, строки в Unicode NFC.
- **Поиск**: FTS5 по названиям и тексту вопросов/разделов, включая inline-код, таблицы и код; нормализация регистра и `ё/е`.
- **Apple Watch**: автономные экраны `Предметы → Вопросы → Читалка`, поиск по вопросам и разделам, переключатель H2-разделов, карточный и матричный режимы таблиц, горизонтальная прокрутка кода, локальные настройки чтения, индикатор «Есть обновление».
- **Синхронизация iPhone → Watch**: ревизии и SHA-256 канонического содержимого, ZIP-бандл `subject-<id>-<revision>` с `manifest.json`, `topics/*.json`, `assets/*`, проверка хешей и лимитов, staging и атомарная установка в транзакции SQLite, подтверждения через `sendMessage` с fallback на `transferUserInfo`, повторные попытки, идемпотентность, обработка устаревших ревизий, нехватки места и обрывов.
- **Хранение**: локальная SQLite с WAL, внешними ключами, FTS5, миграциями, ассетами, историей импортов и состоянием синхронизации; файлы защищены `NSFileProtectionCompleteUntilFirstUserAuthentication`.
- **Приватность**: нет сети, аккаунтов, аналитики и трекинга; Privacy Manifest с `Data Not Collected`; локальный журнал без текста документов, экспорт только по действию пользователя.

### P1 (реализовано в объёме, допускаемом спецификацией)

- Изображения (дедупликация по SHA-256, alt-текст, ограничение 4096 px), гиперссылки `http/https/mailto`, формулы с линейным fallback, сноски и концевые сноски с открытием по нажатию на iPhone и Watch.
- **FR-EDIT-02 — редактирование импортированных блоков**: редактор заголовка вопроса, абзацев, списков, кода, ячеек таблиц, alt-текста, формул и заглушек; изменения обновляют payload и FTS, создают новую ревизию предмета, пересчитывают SHA-256 и помечают предмет к синхронизации с Watch.
- Закладки, продолжение чтения с последнего вопроса/раздела и переход к предыдущему/следующему вопросу на Apple Watch.
- Локальный журнал импорта и синхронизации с экспортом по действию пользователя.

### P2 (не входит в MVP по SPEC)

PDF/OCR и импорт `.doc`, iCloud-резервное копирование, экспорт, редактирование на часах.

## Архитектура

```
App/
  iOS/                 SwiftUI-приложение iPhone, AppModel, импорт, читалка, настройки
  Watch/               SwiftUI-приложение watchOS, автономная читалка, локальные настройки и прогресс
  ShareExtension/      Share Extension: копирует выбранный DOCX в App Group PendingImports
Packages/
  EZSheetCore/         Модель документа, настройки чтения, сетка таблиц, канонический JSON, утилиты
  DocxKit/             Локальный парсер DOCX (OPC/ZIP, OOXML, нормализация, диагностика)
  EZSheetStore/        SQLite + FTS5 + ассеты + импорты + снимки + состояние синхронизации
  SyncKit/             Сборка/валидация/установка бандлов, SyncEngine, WatchConnectivity-транспорт
OpenEZSheet.xcodeproj  Сгенерирован XcodeGen из project.yml
project.yml            Декларация таргетов, схем, entitlements и Info.plist
```

Поток данных:

1. `DocxKit` парсит выбранный DOCX локально и возвращает `ParseResult` (`NormalizedDocument`, диагностику, статистику, SHA-256).
2. До подтверждения показывается предпросмотр; сохранение выполняется одной транзакцией `EZSheetStore.saveImportedDocument`.
3. При изменении предмета пересчитывается SHA-256 канонического содержимого и увеличивается монотонный `revision`.
4. `SyncKit` собирает ZIP-бандл и передаёт его через `WCSession.transferFile`; контекст приложения используется только для лёгкого уведомления о ревизии.
5. Watch проверяет манифест, хеши, лимиты и свободное место, устанавливает снимок транзакцией и отправляет подтверждение.
6. Чтение на часах полностью локальное и не требует iPhone или сети.

## Сборка

Требования: macOS с Xcode (проект проверен на Xcode 27.3, Swift 6.4.4, язык проекта — Swift 5), iOS 17+, watchOS 10+. Для перегенерации проекта используется XcodeGen (`brew install xcodegen`), но готовый `OpenEZSheet.xcodeproj` уже включён в репозиторий.

```bash
# Перегенерировать проект после изменения project.yml
xcodegen generate

# iPhone-приложение (симулятор)
xcodebuild -project OpenEZSheet.xcodeproj \
  -scheme OpenEZSheet \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  -configuration Debug CODE_SIGNING_ALLOWED=NO build

# Share Extension
xcodebuild -project OpenEZSheet.xcodeproj \
  -scheme OpenEZSheetShareExtension \
  -destination 'generic/platform=iOS Simulator' \
  -configuration Debug CODE_SIGNING_ALLOWED=NO build

# Watch-приложение (watchOS SDK)
xcodebuild -project OpenEZSheet.xcodeproj \
  -scheme OpenEZSheetWatch \
  -destination 'generic/platform=watchOS Simulator' \
  -configuration Debug CODE_SIGNING_ALLOWED=NO build
```

Для запуска схем `OpenEZSheet`/`OpenEZSheetWatch` и Watch-симулятора нужен установленный watchOS simulator runtime в Xcode (Settings → Components), поскольку iPhone-приложение встраивает Watch-приложение. Проект проверен с iOS 26.5 и watchOS 26.5 simulator runtime.

Для запуска на устройствах укажите `DEVELOPMENT_TEAM` и подпишите приложение, Watch-приложение и Share Extension. Bundle ID: `com.openezsheet.app`, `com.openezsheet.app.watchkitapp`, `com.openezsheet.app.share`; App Group: `group.com.openezsheet.app`.

## Тесты

Модульные тесты пакетов:

```bash
swift test --package-path Packages/EZSheetCore
swift test --package-path Packages/EZSheetStore
swift test --package-path Packages/DocxKit
swift test --package-path Packages/SyncKit
```

Golden-тест целевого DOCX ищет файл по переменной `EZSHEET_GOLDEN_DOCX`; если переменная не задана или файла нет, тест корректно пропускается. Исходный DOCX в репозиторий не коммитится.

```bash
EZSHEET_GOLDEN_DOCX="/путь/к/Ответы_к_экзамену.docx" \
  swift test --package-path Packages/DocxKit
```

Проверяемые метрики golden-теста: 18 вопросов, 18 исключённых пунктов оглавления, 108 H2, 95 H3, 42 таблицы, 262 строки, 840 ячеек, 1 пустая ячейка, 73 блока кода, 749 пунктов списков (711 `•`, 38 `◦`), 566 абзацев с inline-кодом, 1813 моноширинных run’ов, 275 табличных ячеек с inline-кодом, 19 разрывов страниц, 0 ошибок и предупреждений. Literal-backtick проверяется по фактическому значению исходного XML — 502 (458 вне таблиц + 44 в ячейках таблиц); в SPEC указано 458, расхождение зафиксировано комментарием в тесте.

Покрытие тестами:

- `EZSheetCore` — 4 теста: кодирование/декодирование блоков, нормализация поиска, объединение спанов, поисковый текст.
- `EZSheetStore` — 7 тестов: импорт/замена/поиск/удаление, ручное редактирование, запрет редактирования через API ручных вопросов, FR-EDIT-02 (редактирование импортированного вопроса создаёт ревизию, обновляет FTS и pending-синхронизацию), установка снимка и состояние синхронизации, переоткрытие БД, очистка FTS.
- `DocxKit` — 14 тестов: golden-документ, синтетические DOCX для форматирования, списков, таблиц, объединений, кода, content controls, правок, alternate content, relationship-пути, локализованных стилей, Strict OOXML, совместимости с пакетами LibreOffice Writer и экспортом Google Docs, изображений (дедупликация, alt-текст, повреждённые, уменьшение гигантских изображений и отказ при превышении лимита размера), формул, сносок, безопасности (XXE/DTD, zip-bomb, path traversal, макросы, шифрование), отмены.
- `SyncKit` — 10 тестов: сборка/валидация/раскладка бандла, подмена хешей и лишние файлы, лимиты и path traversal, идемпотентность/устаревшие ревизии/конфликты, повреждённый бандл и нехватка места с сохранением предыдущей ревизии, повторы и контекст `SyncEngine`, отклонённые подтверждения, подтверждения Watch-сервиса, словарь ACK.

Snapshot- и UI-тесты iOS:

```bash
# Snapshot-тесты читалки часов (40/41/45/49 мм, светлая/тёмная тема,
# прозрачность, таблицы card/matrix, код) + проверка каталогов локализации
xcodebuild -project OpenEZSheet.xcodeproj \
  -scheme OpenEZSheetSnapshotTests \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  -configuration Debug CODE_SIGNING_ALLOWED=NO test

# UI-тесты iPhone: импорт синтетического DOCX, конфликт повторного импорта,
# сохранение размера/прозрачности между запусками
xcodebuild -project OpenEZSheet.xcodeproj \
  -scheme OpenEZSheetUITests \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  -configuration Debug CODE_SIGNING_ALLOWED=NO test
```

Snapshot-тесты используют production-представления `WatchReaderContent`/`WatchBlockViews` через `ImageRenderer` на iPhone-симуляторе; эталонные PNG лежат в `Tests/ReferenceSnapshots` (перезапись: `EZSHEET_RECORD_SNAPSHOTS=1` или маркер-файл `Tests/SnapshotTests/.record-snapshots`). UI-тест целевого DOCX запускается, если задать путь через `TEST_RUNNER_EZSHEET_GOLDEN_DOCX` для `xcodebuild` (иначе тест пропускается):

```bash
TEST_RUNNER_EZSHEET_GOLDEN_DOCX="/путь/к/Ответы_к_экзамену.docx" \
  xcodebuild -project OpenEZSheet.xcodeproj \
  -scheme OpenEZSheetUITests \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  -configuration Debug CODE_SIGNING_ALLOWED=NO test
```

Для UI-тестов в Debug-сборке есть launch-hooks сброса состояния и импорта фикстуры, в Release они не компилируются.

Watch UI-тесты (`OpenEZSheetWatchUITests`: офлайн-чтение установленного через sync-бандл предмета из 18 вопросов без iPhone, таблица в режимах карточек/матрицы, блок кода, смена и сохранение размера/прозрачности) и соответствующие Debug-only seed-hooks находятся в `Tests/WatchUITests` и `App/Watch/WatchAppModel.swift`. Seed создаёт и устанавливает настоящий бандл через `SyncBundleCodec`/`WatchBundleInstaller`, поэтому состояние соответствует синхронизированному (`watchRevision == revision`, статус `synced`).

```bash
# Один раз сопрягаем и загружаем Watch-симулятор с iPhone-симулятором
xcrun simctl pair <watch-udid> <iphone-udid>
xcrun simctl boot <watch-udid>
xcrun simctl boot <iphone-udid>
xcrun simctl bootstatus <watch-udid> -b
xcrun simctl bootstatus <iphone-udid> -b

# Watch UI-тесты, включая AC-03: чтение всех 18 вопросов без iPhone
xcodebuild -project OpenEZSheet.xcodeproj \
  -scheme OpenEZSheetWatchUITests \
  -destination 'platform=watchOS Simulator,name=Apple Watch Series 11 (46mm),OS=26.5' \
  -configuration Debug CODE_SIGNING_ALLOWED=NO test
```

### Фактическая проверка

На Xcode 27.3 / iOS 26.5 / watchOS 26.5 выполнены и прошли:

- модульные тесты пакетов: `EZSheetCore` 4/4, `EZSheetStore` 7/7, `DocxKit` 14/14 (включая golden-документ), `SyncKit` 10/10 — всего 35/35;
- snapshot-тесты и проверка каталогов локализации `OpenEZSheetSnapshotTests` — 5/5;
- iOS UI-тесты `OpenEZSheetUITests` — 4/4, включая импорт целевого DOCX;
- Watch UI-тесты `OpenEZSheetWatchUITests` — 3/3, включая последовательное офлайн-чтение всех 18 вопросов установленного sync-бандла без iPhone-приложения;
- сборки полной схемы `OpenEZSheet` (iPhone + встроенное Watch-приложение + Share Extension), а также схем `OpenEZSheetWatch` и `OpenEZSheetShareExtension`.

AC-03 на симуляторе проверяется запуском Watch-приложения без companion-приложения и обращением только к локальному store после установки sync-бандла; системный авиарежим и фактическая передача через `WatchConnectivity` между физическими устройствами требуют проверки на реальных iPhone и Apple Watch.

## Приватность и безопасность

- Документы обрабатываются и хранятся только на устройстве; сетевых запросов нет.
- Share Extension передаёт файл основному приложению через приватный App Group-контейнер.
- Временные каталоги импорта, сборки бандлов и staging очищаются после операций и при следующем запуске.
- Парсер не исполняет макросы, OLE-объекты и внешние связи, не рендерит HTML/JavaScript и не раскрывает сущности XML.
- Локальный журнал содержит только технические события (ревизии, коды ошибок, счётчики) без текста документов.

Подробнее: [PRIVACY.md](PRIVACY.md), [TERMS.md](TERMS.md), [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md).

## Лицензия

Исходный код OpenEZSheet распространяется по Apache License 2.0 (см. [LICENSE](LICENSE)). Сторонние компоненты и их лицензии перечислены в [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md).
