# Участие в разработке OpenEZSheet

Спасибо за интерес к проекту. OpenEZSheet — офлайн-приложение с открытым исходным кодом; мы приветствуем исправления ошибок, улучшения парсера DOCX, тесты и локализацию.

## Основные правила

- Документы `.docx` и другие пользовательские материалы нельзя коммитить в репозиторий. Для golden-теста передавайте путь через `EZSHEET_GOLDEN_DOCX`; без переменной тест корректно пропускается.
- Приложение должно оставаться полностью офлайн: не добавляйте сетевые запросы, аккаунты, аналитику и сторонние SDK без явного обсуждения в issue.
- Парсер `DocxKit` обрабатывает недоверенные файлы: новые возможности должны сохранять защиту от XXE/DTD, zip-bomb, path traversal, макросов и чрезмерного расхода памяти.
- Русский язык — основной, английский — дополнительный. При изменении строк обновляйте оба каталога (`ru.lproj` и `en.lproj`) для iPhone, Watch и Share Extension; строки должны быть в Unicode NFC.
- Следуйте стилю окружающего кода и не смешивайте несвязанные изменения в одном pull request.

## Требования к окружению

- macOS с Xcode 27.3 или новее (проект также собирается на Xcode 26.6);
- iOS 17+ / watchOS 10+ deployment targets;
- XcodeGen (`brew install xcodegen`) для перегенерации проекта из `project.yml`;
- iOS simulator runtime; watchOS simulator runtime нужен для запуска Watch UI-тестов и полной схемы `OpenEZSheet`.

## Подготовка и проверка

```bash
# После изменения project.yml
xcodegen generate

# Модульные тесты пакетов
swift test --package-path Packages/EZSheetCore
swift test --package-path Packages/EZSheetStore
swift test --package-path Packages/DocxKit
swift test --package-path Packages/SyncKit

# Golden-тест целевого документа (если файл доступен локально)
EZSHEET_GOLDEN_DOCX="/путь/к/Ответы_к_экзамену.docx" \
  swift test --package-path Packages/DocxKit

# Snapshot-тесты и проверка каталогов локализации
xcodebuild -project OpenEZSheet.xcodeproj \
  -scheme OpenEZSheetSnapshotTests \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  -configuration Debug CODE_SIGNING_ALLOWED=NO test
```

Команды для iOS UI-тестов, сборки отдельных таргетов и Watch UI-тестов приведены в [README.md](README.md).

## Pull request

1. Опишите проблему и предлагаемое решение, укажите связанные issue.
2. Добавьте или обновите тесты для изменённого поведения.
3. Убедитесь, что проходят релевантные тесты и сборки.
4. Не включайте в PR сгенерированные build-артефакты, `xcuserdata`, `.DS_Store` и пользовательские документы.

## Сообщения об уязвимостях

Не публикуйте детали уязвимостей в открытых issue. Порядок ответственного раскрытия описан в [SECURITY.md](SECURITY.md).
