# OpenEZSheet

[![CI](https://github.com/PavelGem-13g/open-ez-sheet/actions/workflows/ci.yml/badge.svg)](https://github.com/PavelGem-13g/open-ez-sheet/actions/workflows/ci.yml)
[![License: Apache 2.0](https://img.shields.io/badge/license-Apache--2.0-blue.svg)](LICENSE)
![Platforms: iOS 17+ / watchOS 10+](https://img.shields.io/badge/platforms-iOS%2017%2B%20%7C%20watchOS%2010%2B-lightgrey.svg)

Открытая офлайн-альтернатива EZSheet для подготовки к экзаменам и чтения учебных материалов на iPhone и Apple Watch. Документы импортируются и обрабатываются только на устройстве: без сервера, аккаунтов, аналитики и сетевых запросов.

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

## Возможности

### Импорт документов

- Импорт с iPhone через документ-пикер или Share Extension; прогресс, отмена и понятные ошибки с техническим кодом.
- Единый офлайн-конвейер `FormatKit.DocumentParser`: определение формата по содержимому (магическим байтам и контейнеру), а не только по расширению, с предупреждением при несовпадении расширения.
- Предпросмотр до сохранения: дерево «документ → вопросы → разделы», метрики, диагностика, формат и уровень поддержки, переключатель «Считать заголовки H1 темами», переименование предмета.
- Транзакционное сохранение и обработка конфликтов по SHA-256/имени файла: заменить, создать копию или отмена. При ошибке библиотека не меняется.
- Для PDF: текстовый слой извлекается штатными средствами, сканы распознаются локальным Apple Vision OCR (русский и английский языки по умолчанию). Защищённый PDF запрашивает пароль (хранится только в памяти на время попытки), а документ с запретом извлечения текста требует явного подтверждения.
- Изображения (PNG, JPEG, HEIC/HEIF) импортируются через OCR; исходное изображение после импорта не хранится.
- Неподдерживаемые и опасные файлы отклоняются до разбора: макросы (`docm`, `xlsm`, `pptm`, OOXML/OLE-макросы, ODT/TeX-скрипты), шифрование, DRM EPUB, таблицы Excel, презентации PowerPoint, произвольные ZIP-архивы, внешние включения и ресурсы.

#### Поддерживаемые форматы

| Формат | Расширения | Уровень | Особенности |
|---|---|---|---|
| DOCX | `.docx` | Полная поддержка | Основной парсер `DocxKit`: OPC/ZIP, стили, списки, таблицы, код, формулы, изображения, сноски, гиперссылки и content controls |
| PDF | `.pdf` | Основная поддержка | Текстовый слой и локальный OCR сканов; вёрстка восстанавливается эвристикой, формулы — линейным текстом, активное содержимое игнорируется |
| TeX | `.tex`, `.texz` | Основная поддержка | Безопасное подмножество без компиляции TeX и внешних включений; в `.texz` разрешены только относительные пути внутри архива |
| Word 97–2003 | `.doc` | Базовая поддержка | Чтение OLE/CFB и piece table; рекомендуется пересохранить документ в DOCX |
| Markdown | `.md`, `.markdown`, `.mdown`, `.mkd` | Базовая поддержка | GFM-подмножество: заголовки, списки, таблицы, код, сноски; внешние ресурсы не загружаются |
| Обычный текст | `.txt`, `.text` | Текстовый импорт | Определение UTF-8/UTF-16 и распространённых однобайтовых кодировок; Markdown-разметка не интерпретируется |
| Изображения | `.png`, `.jpg`, `.jpeg`, `.heic`, `.heif` | Только OCR | Распознавание текста на устройстве; формулы, код и таблицы не гарантируются |
| RTF | `.rtf` | Базовая поддержка | Форматирование, списки, простые таблицы и ссылки; изображения и поля объектов — заглушки |
| HTML / XHTML | `.html`, `.htm`, `.xhtml` | Базовая поддержка | Семантика, таблицы, код, ссылки; скрипты, стили, фреймы и внешние ресурсы не исполняются и не загружаются |
| OpenDocument Text | `.odt` | Базовая поддержка | Текст, списки, таблицы, сноски, изображения; MathML — fallback; макросы и шифрование отклоняются |
| EPUB | `.epub` | Базовая поддержка | Книга по spine: главы, заголовки, таблицы, изображения, сноски; DRM отклоняется, CSS/шрифты/скрипты/медиа игнорируются |
| FictionBook | `.fb2`, `.fb2.zip` | Базовая поддержка | Секции, стихотворения, сноски и встроенные изображения; сложные стили упрощаются |

У каждого импорта сохраняются `format`, `parserVersion`, диагностика и статистика. Действуют общие лимиты на размер файла, число блоков и символов, размер и глубину XML, число записей ZIP, степень сжатия и объём изображений.

### Библиотека и редактирование

- Предметы и вопросы: создание, переименование, удаление с подтверждением, ручное создание и редактирование вопросов, сортировка по `ordinal`.
- Редактирование импортированных блоков: заголовки вопросов, абзацы, списки, код, ячейки таблиц, alt-текст, формулы и заглушки. Сохранение обновляет payload и поисковый индекс, создаёт новую ревизию предмета, пересчитывает SHA-256 и помечает предмет к синхронизации.
- Поиск FTS5 по названиям и тексту вопросов и разделов (включая код и таблицы) с нормализацией регистра и `ё/е`.
- Закладки, продолжение чтения с последнего вопроса/раздела, локальный журнал импорта и синхронизации без текста документов.

### Чтение на iPhone и Apple Watch

- **iPhone**: иерархические H2/H3, якорная навигация, таблицы, списки, горизонтально прокручиваемый код, изображения, формулы с линейным fallback, сноски и гиперссылки по allowlist `http/https/mailto`; настройки размера 11–22 pt, прозрачности 30–100 % и темы «Авто / Светлая / Тёмная».
- **Apple Watch**: самостоятельные экраны «Предметы → Вопросы → Читалка», поиск, переключатель H2-разделов, карточный и матричный режимы таблиц, горизонтальная прокрутка кода, локальные настройки чтения, переходы к предыдущему/следующему вопросу и индикатор устаревшей копии. Часы не импортируют и не разбирают документы: контент приходит готовым бандлом с iPhone, после установки чтение полностью локальное.
- **Локализация**: русский — основной язык (`CFBundleDevelopmentRegion = ru`), английский — дополнительный. Каталоги `ru.lproj`/`en.lproj` для iPhone, Watch и Share Extension содержат одинаковый набор из 305 ключей; строки нормализованы в Unicode NFC.

### Синхронизация iPhone → Apple Watch

- Ревизии и SHA-256 канонического содержимого; ZIP-бандл `subject-<id>-<revision>` с `manifest.json`, `topics/*.json` и `assets/*`.
- Передача файла через `WCSession.transferFile`; `updateApplicationContext` используется только для лёгкого уведомления об активной ревизии.
- Watch проверяет манифест, SHA-256, лимиты, относительные пути и свободное место, устанавливает снимок атомарно в транзакции SQLite и сохраняет предыдущую ревизию при ошибке.
- Подтверждение Watch → iPhone отправляется сначала надёжно через `transferUserInfo`, а при доступности дополнительно через `sendMessage`; ACK привязан к ключу `subjectId|revision|contentHash`, поэтому устаревшие и повторные подтверждения не меняют состояние.
- Ошибка копирования или повреждённый бандл тоже возвращают структурированный error ACK с метаданными; `SyncEngine` делает до 3 попыток, объединяет конкурентные запросы одной ревизии и не повторяет неисправимые ошибки (например, Watch-приложение не установлено).
- Идемпотентная установка, обработка устаревших ревизий, нехватки места и обрывов; временные ZIP-файлы получают уникальные имена.

### Хранение и приватность

- Локальная SQLite с WAL, внешними ключами, FTS5, миграциями, ассетами, историей импортов и состоянием синхронизации; файлы защищены `NSFileProtectionCompleteUntilFirstUserAuthentication` на iOS.
- Нет сети, аккаунтов, аналитики и трекинга. Privacy Manifest фиксирует `Data Not Collected`.
- Share Extension передаёт выбранный файл основному приложению только через приватный App Group-контейнер `group.com.openezsheet.app`.
- Временные каталоги импорта, сборки бандлов и staging очищаются после операций и при следующем запуске.
- Локальный журнал содержит только технические события и экспортируется только по явному действию пользователя.

### Что пока не входит

Спроектированные в [SPEC.md](SPEC.md) возможности следующих версий не выдаются за реализованные:

- нативный рендерер математики, преобразование OMML → LaTeX и экспорт TeX (импорт `.tex`/`.texz` уже есть);
- экспорт PDF/Markdown, iCloud-резервное копирование и редактирование на Apple Watch;
- расширенный форматированный редактор с undo/redo и черновиками, tombstone-синхронизация удаления и расширенная диагностика синхронизации из v1.1.

> **Проверка на реальных устройствах.** В headless watch-симуляторе системный `wcd` принимает файл, но не доставляет его в приложение часов, поэтому сквозную передачу `WatchConnectivity` между физическими iPhone и Apple Watch нужно проверять на реальной паре устройств.

## Архитектура

```
App/
  iOS/                 SwiftUI-приложение iPhone: AppModel, импорт, библиотека, читалка, редактор, настройки
  Watch/               SwiftUI-приложение watchOS: автономная читалка, локальные настройки и прогресс
  ShareExtension/      Share Extension: копирует выбранный файл в App Group PendingImports
Packages/
  EZSheetCore/         Модель документа, настройки чтения, сетка таблиц, канонический JSON, утилиты
  DocxKit/             Локальный парсер DOCX (OPC/ZIP, OOXML, нормализация, диагностика)
  FormatKit/           Диспетчер форматов и импортёры PDF, DOC, TXT, Markdown, RTF, HTML, ODT, EPUB, FB2, TeX, OCR
  EZSheetStore/        SQLite + FTS5 + ассеты + импорты + снимки + состояние синхронизации
  SyncKit/             Сборка/валидация/установка бандлов, SyncEngine, WatchConnectivity-транспорт
OpenEZSheet.xcodeproj  Сгенерирован XcodeGen из project.yml
project.yml            Декларация таргетов, схем, entitlements и Info.plist
Tests/                 Snapshot-тесты читалки и локализации, iOS UI-тесты, Watch UI-тесты, эталоны
```

Поток данных:

1. `FormatKit.DocumentParser` определяет формат локально и делегирует разбор: DOCX — в `DocxKit`, остальные форматы — в собственные импортёры `FormatKit`; OCR выполняется через системный Vision без сети.
2. До подтверждения показывается предпросмотр; сохранение выполняется одной транзакцией `EZSheetStore.saveImportedDocument`.
3. При изменении предмета пересчитывается SHA-256 канонического содержимого и увеличивается монотонный `revision`.
4. `SyncKit` собирает ZIP-бандл и передаёт его через `WCSession.transferFile`; контекст приложения используется только для лёгкого уведомления о ревизии.
5. Watch проверяет манифест, хеши, лимиты и свободное место, устанавливает снимок транзакцией и отправляет подтверждение.
6. Чтение на часах полностью локальное и не требует iPhone или сети.

## Сборка

Требования: macOS с Xcode (проект проверен на Xcode 27.3, язык проекта — Swift 5), iOS 17+, watchOS 10+. Для перегенерации проекта используется XcodeGen (`brew install xcodegen`), но готовый `OpenEZSheet.xcodeproj` уже включён в репозиторий.

```bash
# Перегенерировать проект после изменения project.yml
xcodegen generate

# iPhone-приложение (симулятор)
xcodebuild -project OpenEZSheet.xcodeproj \
  -scheme OpenEZSheet \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro,OS=26.5' \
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

> **Важно при установке через SideStore/AltStore с бесплатным Apple ID.** watchOS отклоняет автоматическую установку встроенного Watch-приложения с профилем бесплатной команды через AppConduit (`MIInstallerErrorDomain Code=111`: «authorized by a free provisioning profile, but apps validated by those are not allowed to be installed from this source»). iPhone-приложение при этом устанавливается, а Watch-приложение на часах не появляется. Установите его напрямую из Xcode: откройте проект, выберите Apple Watch как run destination для схемы `OpenEZSheetWatch` и нажмите Run (на часах должен быть включён Developer Mode). Если использовать платный Apple Developer аккаунт, Watch-приложение устанавливается вместе с iPhone-приложением обычным образом.

## Тесты

Модульные тесты пакетов:

```bash
swift test --package-path Packages/EZSheetCore
swift test --package-path Packages/EZSheetStore
swift test --package-path Packages/DocxKit
swift test --package-path Packages/FormatKit
swift test --package-path Packages/SyncKit
```

Покрытие пакетов:

- `EZSheetCore` — 4 теста: кодирование/декодирование блоков, нормализация поиска, объединение спанов, поисковый текст.
- `EZSheetStore` — 7 тестов: импорт/замена/поиск/удаление, ручное редактирование, запрет редактирования через API ручных вопросов, FR-EDIT-02 (редактирование импортированного вопроса создаёт ревизию, обновляет FTS и pending-синхронизацию), установка снимка и состояние синхронизации, переоткрытие БД, очистка FTS.
- `DocxKit` — 14 тестов: golden-документ, форматирование, списки, таблицы, объединения, код, content controls, правки, alternate content, relationship-пути, локализованные стили, Strict OOXML, совместимость с LibreOffice Writer и Google Docs, изображения, формулы, сноски, безопасность (XXE/DTD, zip-bomb, path traversal, макросы, шифрование), отмена.
- `FormatKit` — 21 тест: реестр форматов и версий, определение по магическим байтам и несовпадение расширений, отклонение макросов и неподдерживаемых ZIP-документов, TXT/Windows-1251, Markdown, HTML, RTF, FB2, ODT, EPUB, TeX и `.texz` (включая безопасность include-путей и циклы), PDF (текстовый слой, OCR, пароли/права), OCR изображений, `.doc`, zip-slip/DTD/лимиты.
- `SyncKit` — 13 тестов: сборка/валидация/раскладка бандла, уникальные имена архивов, подмена хешей и лишние файлы, лимиты и path traversal, идемпотентность/устаревшие ревизии/конфликты, повреждённый бандл и нехватка места, повторы и контекст `SyncEngine`, несколько предметов за проход, исчерпание повторов и неисправимые ошибки, отклонённые и устаревшие ACK, Watch-сервис и словарь ACK.

Golden-тест целевого DOCX ищет файл по переменной `EZSHEET_GOLDEN_DOCX`; если переменная не задана или файла нет, тест корректно пропускается. Исходный DOCX в репозиторий не коммитится.

```bash
EZSHEET_GOLDEN_DOCX="/путь/к/Ответы_к_экзамену.docx" \
  swift test --package-path Packages/DocxKit
```

Проверяемые метрики golden-теста: 18 вопросов, 18 исключённых пунктов оглавления, 108 H2, 95 H3, 42 таблицы, 262 строки, 840 ячеек, 1 пустая ячейка, 73 блока кода, 749 пунктов списков (711 `•`, 38 `◦`), 566 абзацев с inline-кодом, 1813 моноширинных run’ов, 275 табличных ячеек с inline-кодом, 19 разрывов страниц, 0 ошибок и предупреждений. Literal-backtick проверяется по фактическому значению исходного XML — 502 (458 вне таблиц + 44 в ячейках таблиц); в SPEC указано 458, расхождение зафиксировано комментарием в тесте.

Snapshot- и UI-тесты iOS:

```bash
# Snapshot-тесты читалки часов (40/41/45/49 мм, светлая/тёмная тема,
# прозрачность, таблицы card/matrix, код) + проверка каталогов локализации
xcodebuild -project OpenEZSheet.xcodeproj \
  -scheme OpenEZSheetSnapshotTests \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro,OS=26.5' \
  -configuration Debug CODE_SIGNING_ALLOWED=NO test

# UI-тесты iPhone: импорт синтетического DOCX, конфликт повторного импорта,
# сохранение размера/прозрачности между запусками
xcodebuild -project OpenEZSheet.xcodeproj \
  -scheme OpenEZSheetUITests \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro,OS=26.5' \
  -configuration Debug CODE_SIGNING_ALLOWED=NO test
```

Snapshot-тесты используют production-представления `WatchReaderContent`/`WatchBlockViews` через `ImageRenderer` на iPhone-симуляторе; эталонные PNG лежат в `Tests/ReferenceSnapshots` (перезапись: `EZSHEET_RECORD_SNAPSHOTS=1` или маркер-файл `Tests/SnapshotTests/.record-snapshots`). UI-тест целевого DOCX запускается, если задать путь через `TEST_RUNNER_EZSHEET_GOLDEN_DOCX` для `xcodebuild` (иначе тест пропускается):

```bash
TEST_RUNNER_EZSHEET_GOLDEN_DOCX="/путь/к/Ответы_к_экзамену.docx" \
  xcodebuild -project OpenEZSheet.xcodeproj \
  -scheme OpenEZSheetUITests \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro,OS=26.5' \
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

### CI и фактическая проверка

GitHub Actions (`.github/workflows/ci.yml`) на `macos-26` запускает все пять пакетных наборов тестов, snapshot- и localization-тесты, а также сборки Share Extension и Watch-приложения.

Локально проверено:

- пакетные тесты: `EZSheetCore` 4/4, `EZSheetStore` 7/7, `DocxKit` 14 (13 passed + 1 golden skipped без `EZSHEET_GOLDEN_DOCX`), `FormatKit` 21/21, `SyncKit` 13/13 — 58 passed, 1 skipped;
- сборки `OpenEZSheet` (iOS Simulator), `OpenEZSheetWatch` (watchOS Simulator) и `OpenEZSheetShareExtension` завершаются успешно;
- snapshot-тесты и проверка каталогов локализации, iOS UI-тесты и Watch UI-тесты проходили на Xcode 27.3 / iOS 26.5 / watchOS 26.5; подробности запуска — в командах выше.

AC-03 на симуляторе проверяется запуском Watch-приложения без companion-приложения и обращением только к локальному store после установки sync-бандла; системный авиарежим и фактическая передача через `WatchConnectivity` между физическими устройствами требуют проверки на реальных iPhone и Apple Watch.

## Приватность и безопасность

- Документы обрабатываются и хранятся только на устройстве; сетевых запросов нет.
- Share Extension передаёт файл основному приложению через приватный App Group-контейнер.
- Временные каталоги импорта, сборки бандлов и staging очищаются после операций и при следующем запуске.
- Парсеры не исполняют макросы, скрипты, OLE-объекты и внешние связи, не рендерят HTML/JavaScript, не раскрывают сущности XML и защищены от zip-bomb, path traversal, циклов include и чрезмерного расхода памяти.
- OCR выполняется локально через Apple Vision; исходные изображения после импорта не сохраняются.
- Локальный журнал содержит только технические события (ревизии, коды ошибок, счётчики) без текста документов.

Подробнее: [PRIVACY.md](PRIVACY.md), [TERMS.md](TERMS.md), [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md).

## Лицензия

Исходный код OpenEZSheet распространяется по Apache License 2.0 (см. [LICENSE](LICENSE)). Сторонние компоненты и их лицензии перечислены в [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md).
