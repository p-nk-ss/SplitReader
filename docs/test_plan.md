# SplitReader — Test Plan

> Живой документ. Цель — поднять покрытие с ~2% до защиты критичных путей перед релизом и
> держать регрессии под контролем в дальнейшей разработке.

## Текущее состояние (baseline)

Unit (`app/src/test`, JUnit4 + kotlinx-coroutines-test, **ручные фейки, без mock-фреймворков**):
- `HtmlChapterExtractorTest` — очистка boilerplate, Project Gutenberg
- `SynopsisExtractorTest` — нормализация/клэмп текста
- `TranslationPlannerTest` — оконное планирование перевода
- `ChapterTranslationManagerRetentionTest` — удержание перевода при прыжке вперёд
- ✅ **`AddBookToLibraryUseCaseTest`** — free-tier чокпоинт (добавлен; 10 тестов)

Instrumented (`app/src/androidTest`):
- `ParserBeginningTest` — FB2/MOBI/EPUB сохраняют начало текста (на реальных фикстурах)
- `BergamotNativeSmokeTest` (архитектура Offline HQ: `docs/offline_hq.md`) — по требованию (нужен девайс/эмулятор с нужным ABI): `ANDROID_SERIAL=<serial> ./gradlew :app:connectedDebugAndroidTest -Pandroid.testInstrumentationRunnerArguments.class=com.example.splitreader.data.bergamot.BergamotNativeSmokeTest`
- `BergamotEngineDeviceTest` (архитектура Offline HQ: `docs/offline_hq.md`) — по требованию (нужен девайс): `ANDROID_SERIAL=<serial> ./gradlew :app:connectedDebugAndroidTest -Pandroid.testInstrumentationRunnerArguments.class=com.example.splitreader.data.bergamot.BergamotEngineDeviceTest`

**Итого: ~40 unit + instrumented тестов, 0 падений.** Покрыты парсеры/утилиты/планировщик и
теперь лимит библиотеки. ViewModels, репозитории и UI — не покрыты.

## Конвенции

- **Стиль:** ручные фейки, реализующие доменные интерфейсы (см. `AddBookToLibraryUseCaseTest`).
  Не вводим Mockito/MockK без необходимости — фейки явнее и быстрее.
- **Корутины:** `runTest { }` из `kotlinx-coroutines-test` (теперь в `testImplementation`).
- **Именование:** бэктик-имена с описанием поведения (``fun `free user at the limit cannot add`()``).
- **Где живёт тест:** чистая JVM-логика → `src/test`. Нужен Android-фреймворк (SharedPreferences,
  Room, ML Kit) → `src/androidTest`, **или** добавить **Robolectric** (см. ниже) и держать в `src/test`.

### Рекомендация по инструментам
Для ViewModel/SharedPreferences/Room-тестов без эмулятора стоит добавить **Robolectric** —
тогда они гоняются как быстрые JVM-тесты в `src/test`. Альтернатива (без новых зависимостей) —
писать их в `src/androidTest` (медленнее, нужен девайс). Решение принять до P1.

---

## Бэклог (приоритет = риск × лёгкость)

### P0 — критичная бизнес-логика (быстрые, перед релизом)

| # | Цель | Что проверяем | Где | Статус |
|---|------|---------------|-----|--------|
| 1 | `AddBookToLibraryUseCase` | premium-bypass, re-open при лимите, count < limit | `src/test` | ✅ Готово |
| 2 | `EntitlementRepositoryImpl` | persist флага через SharedPreferences, дефолт `false`, эмиссия Flow при `setPremium` | Robolectric/`androidTest` | ⬜ |
| 2b | ✅ `ApiKeyManager` (Keystore) | encrypt round-trip, выживание после рестарта, на диске не плейнтекст, очистка blank/null, диспетч по провайдеру | `androidTest` | ✅ Готово |
| 3 | `TranslateTextUseCase` + кэш | cache-hit не зовёт ML Kit; cache-miss пишет в кэш; ключ по хэшу текста | `src/test` (фейк DAO/repo) | ⬜ |
| 4 | Маппинг ответов переводчиков | DeepL/Azure/GoogleCloud/Libre DTO → доменная строка; пустой/`null` ответ; **(страхует R8 Gson-путь)** | `src/test` | ⬜ |
| 5 | `Language` / детектор | маппинг кодов ML Kit ↔ `Language` enum; неизвестный код | `src/test` (чистая часть) | ⬜ |

### P1 — ViewModels (логика состояния, фейки)

| # | Цель | Что проверяем | Статус |
|---|------|---------------|--------|
| 6 | `HomeViewModel.openBook` | при лимите → событие лимит-диалога, не открывает; `file://` каталог пропускает URI-permission | ⬜ |
| 7 | `CatalogViewModel` | search → loading/result/**error** состояния; download → ParseBook → saveBook; обработка лимита | ⬜ |
| 8 | `ReaderViewModel` | загрузка главы, интеграция планировщика перевода, выбор слова, восстановление прогресса | ⬜ |
| 9 | `AuthViewModel` | валидация формы, маппинг ошибок Firebase в user-facing, состояние верификации email | ⬜ |
| 10 | `SettingsViewModel` | чтение/запись глобальных prefs, синхронизация с ридером | ⬜ |

### P2 — репозитории (in-memory Room / фейки)

| # | Цель | Что проверяем | Статус |
|---|------|---------------|--------|
| 11 | `TranslationRepositoryImpl` | cache hit/miss, `clearAll` | ⬜ |
| 12 | `BookLibraryRepositoryImpl` | saveBook (upsert), `bookCount`, `exists`, `deleteBook` на in-memory Room | ⬜ |
| 13 | `BookmarkRepositoryImpl` / `SavedWordRepositoryImpl` / `NoteRepositoryImpl` | CRUD + Flow-эмиссии | ⬜ |
| 14 | `ReadingProgressManager` | persist глава+скролл per book | ⬜ |

### P3 — instrumented / UI

| # | Цель | Что проверяем | Статус |
|---|------|---------------|--------|
| 15 | Парсеры (расширение `ParserBeginningTest`) | EPUB иллюстрации, FB2 base64, MOBI ошибки HUFF/CDIC/AZW3/DRM | ⬜ |
| 16 | Compose UI smoke | Home (пустая/полная), Reader split-pane, Catalog error+Retry рендерятся | ⬜ |
| 17 | E2E перевод | открыть книгу → ML Kit перевод появляется в правой панели | ⬜ |
| 18 | **Онлайн-переводчики на реальной сети** | закрывает дыру из smoke-теста R8 (эмулятор не дал IPv6) | ⬜ |

---

## Связь с релизом

- **P0** — реализовать до публикации (защищает монетизацию и R8-Gson-путь).
- **#18** — обязательный ручной/инструментальный прогон до релиза: на эмуляторе онлайн-переводчики
  не проверены (IPv6). Либо реальный девайс, либо инструментальный тест с сетью.
- **P1–P3** — наращивать в ходе разработки; каждый новый ViewModel/репозиторий идёт с тестом.

---

## Чтение книг: порядок текста и перенос мест

Парсеры обеих платформ читают каждый текст книги один раз и там, где он стоит в книге, поэтому номера
абзацев во многих книгах другие, чем в версии 32. На Android сохранённые места, закладки, заметки и слова
переносятся при первом открытии книги (`docs/adr/0003`); на iOS переноса нет.

### Автоматические проверки (из корня репозитория)

| Что | Команда |
|-----|---------|
| Все unit-тесты Android (golden, `EarlierLayoutTest`, `CarriedBooksTest`, `CarryPlacesOverTest`, `Migration6To7Test`) | `./gradlew :app:testDebugUnitTest` |
| Миграция БД до v7 (эмулятор) | `ANDROID_SERIAL=<serial> ./gradlew :app:connectedDebugAndroidTest -Pandroid.testInstrumentationRunnerArguments.class=com.example.splitreader.data.local.MigrationTest` |
| Все тесты MirrolitCore | `swift test --package-path ios/Packages/MirrolitCore` |
| **Обязательно в release:** враждебные файлы, порядок текста, FB2, golden | команда под таблицей |
| Корпус реальных книг на обеих платформах | команды в `golden/README.md` |

    swift test -c release --package-path ios/Packages/MirrolitCore --filter 'HtmlStressTests|HtmlTextOrderTests|Fb2EveryTextTests|ParserGoldenTests'

Release-прогон не заменяется обычным: полный размер враждебных файлов (20 000 повторов) включается
только в release, в debug он меньше.

### Ручные проверки (на стороне пользователя, реальные устройства)

**1. Обновление с версии 32 из Play.** Новую сборку ставить через Play (внутренний или закрытый трек)
поверх версии 32, ничего не удаляя. Для трёх книг хватает бесплатной библиотеки.

1. На версии 32 добавить книгу с цитатами или стихами внутри глав («Alice's Adventures in Wonderland» или
   «Don Quijote» из каталога), книгу FB2 и обычный EPUB. В каждой уйти в середину главы и поставить
   3–4 закладки в разных главах; в книге с цитатами одну поставить на цитату. Записать первые слова
   верхнего абзаца и каждой закладки.
2. Обновить и открыть каждую книгу. Ожидается: сверху тот же абзац, все закладки на месте, каждая ведёт к
   записанному тексту. Закладка на цитате ведёт туда, где цитата стоит в книге теперь.
   Исключение: если версия 32 была закрыта на цитате в начале главы, которая теперь стоит дальше, книга
   открывается с начала этой главы.
3. Закрыть и открыть книги ещё раз, затем после перезапуска приложения: места и закладки не сдвигаются.
4. Поставить новую закладку и сохранить слово: обе записи появляются и ведут к своему абзацу.
5. Если на версии 32 книга была удалена без «Also delete my reading progress, bookmarks and notes»,
   добавить её снова: место и закладки вернулись и стоят на своём тексте.

**2. Восстановление из резервной копии.** Копию сделать на версии 32 с теми же местами и закладками
(Настройки Android → Резервное копирование, или `adb shell bmgr backupnow io.mirrolit.app`), удалить
приложение и поставить новую сборку из Play. Ожидается: библиотека восстановлена, при первом открытии места
и закладки на своём тексте, при втором не сдвигаются. Книга, выбранная из файлов, после переустановки может не
открыться, пока её не добавят снова (Android не возвращает доступ к файлу); место и закладки должны вернуться.

**3. Большая иллюстрированная книга на iPhone.** Именно на устройстве: память при чтении измерена только на
Mac. Открыть самую большую иллюстрированную книгу (EPUB), лучше на iPhone с наименьшей памятью и при
нескольких открытых приложениях; пролистать, открыть дальнюю главу, закрыть и открыть снова. Ожидается: книга
открывается, картинки на своих местах, приложение не завершается. Слишком большая книга даёт сообщение
«Book is too large to open safely.», а не закрытие приложения.

`J-RDR-14` и `J-RDR-15` в `docs/e2e/` описывают прежний перенос с версий до 8. Его больше нет: такая книга
открывается с начала главы, а закладки могут стоять на абзац или больше ниже прежнего места.

---

## E2E (Maestro)

Чёрный ящик на эмуляторах: 458 кейсов каталога, 55 журналов, 29 автоматизированы (Maestro) плюс ручной
чеклист. Это дополнение к юнит-тестам выше, а не замена.

- Релизный гейт, теги, добавление журнала, политика флейков: `docs/e2e/README.md`.
- Команды запуска, AVD, отчёты, самотесты: `e2e/README.md` («Commands»).
- Ручной чеклист: `docs/e2e/manual_checklist.md`.

