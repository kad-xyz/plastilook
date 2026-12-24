# StepLook Stage 2a (multi-format, `.plasticity`, format checkboxes) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** StepLook открывает по пробелу `.plasticity` наравне со STEP, а в окне настроек галочками выбирается, какие форматы оно обслуживает.

**Architecture:** Читатель `.plasticity` — отдельный Swift-пакет `PlasticityFormat` без зависимостей в своём репозитории. Ядро StepLook делится на общий модуль без зависимостей (модель, сцена, реестр форматов) и модуль STEP поверх OpenCascade; `.plasticity` подключается тонким переходником. Механизм галочек выбирает проба.

**Tech Stack:** Swift, SwiftPM, simd, SceneKit, QuickLookUI, XcodeGen, XCTest; Python 3 (только образец `plasticity_reader.py` для сверки).

**Spec:** `docs/superpowers/specs/2026-12-24-multiformat-design.md`

## Global Constraints

- Одно приложение StepLook; отдельного приложения для `.plasticity` нет. Имя приложения не меняется.
- `PlasticityFormat`: репозиторий `~/Personal/tools/plasticity-format`, только Foundation и simd, лицензия MIT («PlasticityFormat contributors»), минимальная macOS 13, сборка arm64 и x86_64, никаких имён и кода StepLook, никаких данных владельца. README и комментарии — на английском, с пометкой «unofficial, reverse-engineered».
- Тип файла: `com.plasticity.document`. Миниатюры для него StepLook не делает.
- Все тесты этапа 1 продолжают проходить; время открытия тяжёлого STEP не хуже записанного в `README.md` StepLook.
- Все строки интерфейса — в `UIStrings`, сразу на английском и русском.
- Файлы владельца (`~/Documents/Modeling/**`) только читаются; их имена и пути не попадают в коммиты, README и отчёты.
- Тяжёлые команды (`swift build`, `swift test`, `xcodebuild`, `make`) — строго по одной во всей системе. Задачи с пометкой **[только код]** пишутся без единой сборки и проверяются позже в общей очереди.
- Задачи 3–7 начинаются только после итоговой проверки этапа 1 (ветка `feat/steplook`).
- Коммиты: одна строка заголовка, без тела и трейлеров. Team ID и имя сертификата — только в неотслеживаемом `Local.xcconfig`.
- Наружу (разработчикам Plasticity) ничего не отправляется.

## Review Focus

1. **Файл-бомба**: заявленные в JSON размеры (число вершин, `byteLength`, число узлов) на порядки больше файла → ошибка `corrupt`, без выделения памяти под заявленное. → Task 1, `testDeclaredSizesBeyondFileAreRejected`.
2. **Цикл в сцене**: группа содержит себя; экземпляр ссылается на себя или на предка → чтение завершается, виновные узлы попадают в `skipped`. → Task 1, `testCyclesAreSkippedNotFollowed`.
3. **Сетка с 65 536 и более вершинами**: индексы читаются с верной шириной, определённой по длине буфера. → Task 1, `testIndexWidthFollowsBufferLength`.
4. **Отражённый экземпляр** (отрицательный определитель матрицы): грани не выворачиваются наизнанку. → Task 5, `testMirroredInstanceKeepsOutwardNormals`.
5. **Выключили формат, пока его файл открыт в Quick Look**: ничего не падает; следующий пробел по такому файлу даёт обычную иконку. → Task 6, приёмка.

---

## File Structure

```
~/Personal/tools/plasticity-format/            # отдельный репозиторий
  Package.swift
  LICENSE, README.md, FORMAT.md, plasticity_reader.py
  Sources/PlasticityFormat/
    PlasticityDocument.swift     # публичные типы
    PlasticityFile.swift         # read(url/data)
    Container.swift              # заголовок и блоки, проверки границ
    SceneJSON.swift              # Decodable-структуры JSON
    SceneWalker.swift            # обход узлов, экземпляры, циклы, скрытие, материалы
    MeshDecoder.swift            # bufferViews → сетки
  Tests/PlasticityFormatTests/
    PlasticityWriter.swift       # сборка тестовых файлов в памяти
    ReaderTests.swift, CorruptionTests.swift, RealFilesTests.swift

~/Personal/tools/steplook/
  StepCore/Package.swift                       # цели ModelCore, StepFormat, PlasticityAdapter
  StepCore/Sources/ModelCore/                  # Model, ModelInfo, UIStrings, SceneBuilder, ThumbnailRenderer, FormatRegistry
  StepCore/Sources/StepFormat/                 # StepLoader, StepBackend
  StepCore/Sources/PlasticityAdapter/          # PlasticityLoader
  App/FormatsView.swift, App/FormatSetting.swift
  Preview/…, Thumbnail/…, project.yml          # по решению пробы
```

---

### Task 1: Пакет `PlasticityFormat` [только код]

Можно начинать сразу: другой репозиторий, ни с чем не пересекается. Сборка и тесты — в Task 2.

**Files:**
- Create: всё под `~/Personal/tools/plasticity-format/` из списка выше, кроме `FORMAT.md` и `plasticity_reader.py` (они есть; не менять), `.gitignore`
- Образец поведения: `plasticity_reader.py` и `FORMAT.md` — читать целиком перед началом.

**Interfaces:**
- Produces:

```swift
public struct PlasticityDocument: Sendable {
    public var generator: String?            // asset.generator, e.g. "Plasticity 26.2.10"
    public var formatVersion: String?        // asset.version
    public var lengthUnit: String?           // units.length as stored (display unit)
    public var meshes: [PlasticityMesh]      // one per mesh definition actually used
    public var instances: [PlasticityInstance]   // visible drawable occurrences, scene order
    public var camera: PlasticityCamera?     // viewports[0].camera
    public var thumbnailPNG: Data?           // THMB chunk, unvalidated bytes
    public var skipped: [PlasticitySkipped]  // what could not be read, and why
}
public struct PlasticityMesh: Sendable {
    public var positions: [SIMD3<Float>]     // metres, Z up
    public var normals: [SIMD3<Float>]       // same count as positions
    public var indices: [UInt32]             // triangles
    public var edgeVertices: [SIMD3<Float>]  // mode-1 primitive positions, raw order
}
public struct PlasticityInstance: Sendable {
    public var name: String                  // node name; "" if none
    public var meshIndex: Int                // into document.meshes
    public var transform: simd_float4x4      // world, metres
    public var baseColor: SIMD4<Float>?      // baseColorFactor as stored; nil if no material
}
public struct PlasticityCamera: Sendable {
    public var isOrthographic: Bool
    public var position: SIMD3<Float>
    public var rotation: simd_quatf
    public var target: SIMD3<Float>?
}
public struct PlasticitySkipped: Sendable, Equatable { public var name: String?; public var reason: String }
public enum PlasticityError: Error, Equatable {
    case notPlasticity                       // magic mismatch
    case truncated                           // file shorter than header/JSON chunk needs
    case unsupportedContainerVersion(UInt32)
    case corrupt(String)                     // JSON unusable, no scene root, limits exceeded
    case cancelled
}
public struct PlasticityLimits: Sendable {
    public var maxFileBytes: Int64           // 2 GiB
    public var maxNodes: Int                 // 1_000_000
    public var maxDepth: Int                 // 64
    public var maxInstances: Int             // 1_000_000
    public var maxTotalTriangles: Int        // 20_000_000
    public static let `default`: PlasticityLimits
}
public enum PlasticityFile {
    public static func read(_ url: URL, limits: PlasticityLimits = .default,
                            isCancelled: () -> Bool = { false }) throws -> PlasticityDocument
    public static func read(_ data: Data, limits: PlasticityLimits = .default,
                            isCancelled: () -> Bool = { false }) throws -> PlasticityDocument
}
```

Правила (совпадают с `plasticity_reader.py`, где он что-то решает):
- `read` бросает ошибку, только когда нельзя получить ни сцену, ни картинку: неверный заголовок, версия контейнера не 1, JSON-блок обрезан или не разбирается, нет корневой группы, превышены лимиты, отмена. Во всех остальных случаях возвращает документ, а нечитаемое кладёт в `skipped`. Если ни одна сетка не прочиталась, `instances` пуст, а `thumbnailPNG` заполнен, если блок `THMB` цел.
- Файл читается через отображение в память (`Data(contentsOf:options:.mappedIfSafe)`); массивы вершин копируются одним вызовом, без поштучных циклов.
- Проверки: длина каждого блока ≤ остатка файла; `byteOffset + byteLength` каждого `bufferView` ≤ длины `BIN`; `POSITION` и `NORMAL` кратны 12 байтам и равны по числу вершин; ширина индекса = `byteLength / indexCount`, где это вычислимо из JSON, иначе: 2 байта, если вершин < 65 536, и 4 байта в противном случае — с проверкой кратности; каждый индекс < числа вершин; индексы узлов, материалов, сеток, `bufferViews` — в пределах массивов.
- Обход: корень — группа, не входящая ни в одну группу. `hidden` или `invisible` на узле скрывают его там, где он определён; экземпляры этого узла рисуются. Материал экземпляра: собственный материал исходной детали, иначе материал узла-экземпляра, иначе ближайшего предка с материалом, иначе `nil`. Матрицы перемножаются от корня; у узлов без `transform` — единичная.
- Циклы: узел, уже находящийся на текущем пути обхода, не посещается повторно, а записывается в `skipped` с причиной `cycle`. Глубина больше `maxDepth` → `skipped`, причина `too deep`.
- Детали без `lods` (кривые) в `instances` не попадают и в `skipped` не записываются.
- `isCancelled` опрашивается между сетками и между узлами верхнего уровня.

`PlasticityWriter` (в тестовой цели): собирает в памяти корректный файл из описания сцены (сетки, узлы, материалы, камера, картинка) и умеет выдавать порчу: обрезку до N байт, подмену заголовка, завышенную длину блока.

- [ ] **Step 1: Прочитать `FORMAT.md` и `plasticity_reader.py`; `git init -b main`, `.gitignore` (`.build/`, `.DS_Store`, `.superpowers/`).**

- [ ] **Step 2: Написать тесты** (`ReaderTests.swift`, `CorruptionTests.swift`):

```swift
func testCubeRoundTrip()                         // 8 vertices, 12 triangles, 1 instance, identity transform, generator and unit read back
func testGroupInstancesWithTranslation()         // 1 mesh, part + 2 instances shifted by (1,0,0) and (0,2,0): 3 instances, 1 mesh, exact transforms
func testInstanceOfGroup()                       // instance of a group of 2 parts: 4 instances, 2 meshes
func testHiddenAndInvisibleSourcesStillDrawInstances()   // hidden part + instance of it: 1 instance (the instance)
func testMaterialResolutionOrder()               // part's own beats instance node's; instance node's used when part has none; ancestor's when neither; nil otherwise
func testCurveWithoutLodsIsIgnored()             // 0 instances, 0 skipped
func testThumbnailAndCameraReadBack()
func testIndexWidthFollowsBufferLength()         // mesh with 70_000 vertices and uint32 indices reads back exactly; uint16 mesh too
func testNotPlasticity()                         // .notPlasticity
func testUnsupportedContainerVersion()           // .unsupportedContainerVersion(2)
func testTruncatedAtEveryChunkBoundaryNeverCrashes()   // header, mid-JSON → .truncated; mid-BIN → document with skipped meshes; before THMB → thumbnailPNG nil
func testTruncationAtEveryByteOfSmallFileNeverCrashes()   // loop over all prefixes of the cube file: each either throws PlasticityError or returns
func testChunkLengthBeyondFile()                 // .truncated
func testBufferViewBeyondBin()                   // that mesh in skipped, others read
func testIndexBeyondVertexCount()                // that mesh in skipped
func testCyclesAreSkippedNotFollowed()           // group containing itself; instance of itself; instance of its ancestor
func testDeclaredSizesBeyondFileAreRejected()    // byteLength 4 GiB in a 1 KiB file: skipped or .corrupt, and peak allocation stays small (assert via no crash + elapsed < 1 s)
func testBrokenMeshesButIntactThumbnail()        // instances empty, thumbnailPNG non-nil, skipped non-empty, no throw
func testLimitsAreEnforced()                     // maxNodes = 2 on a 3-node file → .corrupt
func testCancelled()                             // isCancelled { true } → .cancelled
```

Каждый тест утверждает конкретные числа и значения, а не только «не упало»; для тестов на порчу — конкретную ошибку или конкретное содержимое `skipped`.

`RealFilesTests.swift`: `testRealFilesMatchPythonReference` — пропускается, если не задана переменная окружения `PLASTICITY_SAMPLES`; иначе для каждого `*.plasticity` в папке запускает `python3 plasticity_reader.py info <файл>` и сравнивает число экземпляров, сеток и треугольников со Swift-читателем.

- [ ] **Step 3: Реализовать пакет** по интерфейсу и правилам выше.

- [ ] **Step 4: `README.md` и `LICENSE`.** README: что это, «unofficial, reverse-engineered, not affiliated with Plasticity», пример использования из 10 строк, что читается и что нет, раздел «Not verified» (перенести из `FORMAT.md`), как запустить тесты, как сверить с реальными файлами.

- [ ] **Step 5: Перечитать код против тестов и `plasticity_reader.py`; в отчёте перечислить места, где нет уверенности, что код компилируется.**

- [ ] **Step 6: Commit** — `feat: PlasticityFormat reader package`

---

### Task 2: Сборка пакета, сверка формата на реальных файлах

**Files:**
- Modify: `~/Personal/tools/plasticity-format/**` (исправления), `FORMAT.md`, `README.md`

**Interfaces:**
- Consumes: Task 1.
- Produces: зелёные тесты; раздел «Verified on real files» в `FORMAT.md` с ответами на четыре вопроса ниже; при необходимости уточнённые правила читателя.

- [ ] **Step 1:** `swift build` и `swift test` в пакете → исправить ошибки компиляции и тестов (утверждения не ослаблять).
- [ ] **Step 2:** `PLASTICITY_SAMPLES=<папка с файлами владельца> swift test --filter RealFilesTests` → совпадение с Python-образцом по всем файлам. Расхождения разобрать: кто прав, показывает сравнение с картинкой `THMB`.
- [ ] **Step 3: Четыре вопроса формата** — ответить по реальным файлам и записать в `FORMAT.md`:
  1. линии рёбер (`mode: 1`): отрезки парами или ломаные, и как делятся (`groups` / `edges`) — отрисовать и сравнить с `THMB`;
  2. `baseColorFactor` — линейный или sRGB (сравнить цвет пикселей `THMB` с цветом материала);
  3. есть ли среди файлов сетки с ≥ 65 536 вершинами, отражённые экземпляры, ортографическая камера, скрытый источник с экземпляром — что из этого удалось проверить;
  4. наследование материала через экземпляры — совпадает ли с правилом читателя.
- [ ] **Step 4:** если ответ меняет поведение читателя — сначала тест, потом правка.
- [ ] **Step 5: Commit** — `fix: …` по сути правок; `docs: verify format against real files`.

---

### Task 3: Проба механизма галочек

Выбрасываемый код в `spike/` (игнорируется, удаляется в конце). Критерий и варианты — раздел «Подходы к галочкам» в описании.

**Files:**
- Modify: этот план, раздел «Решение пробы галочек»

- [ ] **Step 1:** пробное приложение с двумя расширениями предпросмотра (тип STEP и тип STL) и настройкой в группе приложений.
- [ ] **Step 2:** проверить по очереди: (а) расширение отказывается от файла (ошибка из `preparePreviewOfFile`) — что показывает Quick Look для STEP и возвращается ли системный предпросмотр для STL; (б) программное включение и выключение расширения из приложения (`pluginkit -e use|ignore -i <id>` или API ExtensionKit) — из песочницы и без неё; (в) то же для расширения миниатюр.
- [ ] **Step 3:** записать в «Решение пробы галочек»: выбранный механизм для 2a (STEP, Plasticity), что получилось для STL, нужна ли приложению песочница, состав целей расширений, точные команды и права. Удалить пробу из системы и `spike/`.
- [ ] **Step 4: Commit** — `docs: format toggle spike result`

---

### Task 4: Разделение ядра и реестр форматов

**Files:**
- Modify: `StepCore/Package.swift`; перенос файлов в `Sources/ModelCore`, `Sources/StepFormat`; `project.yml`; импорты в `App/`, `Preview/`, `Thumbnail/`, тестах
- Create: `StepCore/Sources/ModelCore/FormatRegistry.swift`
- Test: `StepCore/Tests/ModelCoreTests/FormatRegistryTests.swift`; существующие тесты разнести по целям

**Interfaces:**
- Produces:

```swift
// ModelCore
public protocol ModelReader: Sendable {
    func load(_ url: URL, options: MeshOptions, isCancelled: @Sendable () -> Bool) throws -> Model
}
public struct ModelFormat: Sendable, Identifiable {
    public var id: String                    // "step", "plasticity"
    public var displayName: String           // "STEP (.step, .stp)"
    public var contentTypes: [String]
    public var fileExtensions: [String]      // lowercased
    public var providesThumbnails: Bool
    public var enabledByDefault: Bool
    public var reader: any ModelReader
}
public struct FormatRegistry: Sendable {
    public init(_ formats: [ModelFormat])
    public var formats: [ModelFormat] { get }
    public func format(for url: URL, contentType: String?) -> ModelFormat?   // content type first, then extension
}
// Model gains (all optional, defaulted):
//   public var initialView: InitialView?     // direction + up, world space
//   public var sourceLine: String?           // "Plasticity 26.2.10"
//   public var fallbackImage: Data?          // PNG
//   public var unreadPartCount: Int          // default 0
// StepFormat
public struct StepReader: ModelReader        // wraps StepLoader.load
public extension ModelFormat { static let step: ModelFormat }
```

`StepError` переименовывается в `ModelError` (те же случаи и тексты) и живёт в `ModelCore`; `StepLoader` остаётся в `StepFormat`. Приложение и расширения получают реестр из одной функции `AppFormats.registry` (общий файл, компилируется в приложение и оба расширения).

- [ ] **Step 1: Failing tests** — `testLookupByContentTypeThenExtension`, `testUnknownFileReturnsNil`, `testUppercaseExtensionMatches`, `testModelCoreHasNoOpenCascadeSymbols` (цель `ModelCoreTests` зависит только от `ModelCore` — сам факт её сборки без OCCTSwift и есть проверка).
- [ ] **Step 2:** `swift test --package-path StepCore` → FAIL.
- [ ] **Step 3:** разделить цели, перенести файлы, ввести реестр; `PreviewLoader` и `ThumbnailProvider` берут читатель из реестра.
- [ ] **Step 4:** `make test` → все тесты этапа 1 и новые зелёные; `make install`; `qlmanage -p` на `assembly.step` и миниатюра через `scripts/thumb-check.swift` — как раньше; замерить время открытия тяжёлого STEP и сравнить с `README.md`.
- [ ] **Step 5: Commit** — `refactor: split viewer core from STEP reader, add format registry`

---

### Task 5: `.plasticity` в StepLook

**Files:**
- Create: `StepCore/Sources/PlasticityAdapter/PlasticityLoader.swift`, тесты `StepCore/Tests/PlasticityAdapterTests/`
- Modify: `StepCore/Package.swift` (зависимость на `PlasticityFormat` по локальному пути `../../plasticity-format`), `AppFormats`, `Preview/Info.plist` (тип `com.plasticity.document`), `Preview/PreviewViewController.swift`, `ModelCore/SceneBuilder.swift`, `ModelCore/ModelInfo.swift`, `UIStrings`

**Interfaces:**
- Consumes: `PlasticityFile.read`, `ModelReader`, решения Task 2 (рёбра, цвет).
- Produces: `public struct PlasticityReader: ModelReader`, `ModelFormat.plasticity` (`providesThumbnails: false`, `enabledByDefault: true`).

Преобразование: метры → миллиметры (×1000) в позициях и сдвигах матриц; позиции и нормали переводятся в мировые координаты; при отрицательном определителе матрицы меняется порядок обхода треугольников; цвет — в sRGB по решению Task 2; рёбра — по раскладке из Task 2; `initialView` — направление взгляда и «верх» из камеры файла; `sourceLine` = `generator`; `fallbackImage` = `thumbnailPNG`; `unreadPartCount` = `skipped.count`. `partCount` = число экземпляров. Потолок треугольников `MeshOptions.maxTriangles` для этого формата не огрубляет сетку (она готовая): при превышении модель рисуется как есть, `isApproximate` = false.

Окно: если `parts` пуст и есть `fallbackImage` — картинка по центру и подпись `UIStrings.savedPreviewNote` («Saved preview image — geometry could not be read» / «Сохранённая картинка — геометрию прочитать не удалось»); если `unreadPartCount > 0` — строка плашки `UIStrings.unreadParts` («%d parts could not be read» / «Не прочитано деталей: %d»); `sourceLine` — последняя строка плашки. Габариты `.plasticity`: в единицах документа, если это mm, cm, m или in, иначе в мм.

- [ ] **Step 1: Failing tests** (файлы собираются тестовым `PlasticityWriter` — подключить его исходник в тестовую цель):

```swift
func testCubeInMillimetres()                       // 1 m cube → bounds 0…1000 mm, partCount 1, 12 triangles
func testInstancesPlacedInWorldSpace()
func testMirroredInstanceKeepsOutwardNormals()     // for every triangle: dot(faceNormal, vertexNormal) > 0
func testColorConvertedToSRGB()
func testInitialViewFromCamera()
func testBrokenMeshesGiveFallbackImageAndNoParts()
func testPartialFileReportsUnreadPartCount()
func testNotPlasticityMapsToModelErrorNotStep()    // ModelError case used for "wrong format"
func testInfoLinesIncludeSourceAndUnread()
```

- [ ] **Step 2:** `swift test --package-path StepCore --filter PlasticityAdapterTests` → FAIL.
- [ ] **Step 3:** реализовать.
- [ ] **Step 4:** `make test` → PASS; `make install`; сгенерировать тестовый `.plasticity` во временную папку, `qlmanage -p` → модель; испорченный файл с целой картинкой → картинка с подписью.
- [ ] **Step 5: Commit** — `feat: preview .plasticity files`

---

### Task 6: Галочки форматов

**Files:**
- Create: `App/FormatSetting.swift`, `App/FormatsView.swift`, `AppTests/FormatSettingTests.swift`
- Modify: `App/ContentView.swift`, расширения и `project.yml` — по «Решению пробы галочек», `UIStrings`, `README.md`

**Interfaces:**
- Consumes: `FormatRegistry`, группа приложений (`LanguageSetting.suiteName` из задачи 8 этапа 1), «Решение пробы галочек».
- Produces:

```swift
enum FormatSetting {
    static func isEnabled(_ format: ModelFormat, _ defaults: UserDefaults) -> Bool   // no value → format.enabledByDefault
    static func set(_ format: ModelFormat, enabled: Bool, _ defaults: UserDefaults)
}
```

Окно: раздел `UIStrings.formatsTitle` («Formats» / «Форматы») со строкой на каждый формат реестра: название и переключатель; высота окна растёт по содержимому. Выключенный формат: предпросмотр и миниатюры StepLook для него не работают (механизм — из пробы). Переключение действует без переустановки.

- [ ] **Step 1: Failing tests** — `testDefaultsFollowRegistry`, `testSetAndReadBack`, `testUnknownStoredKeyIsIgnored`.
- [ ] **Step 2:** `make test` → FAIL.
- [ ] **Step 3:** реализовать настройку, окно и механизм из пробы.
- [ ] **Step 4:** `make test` → PASS.
- [ ] **Step 5: Приёмка.** Выключить STEP → `qlmanage -p` на `box.step` показывает обычную иконку, `scripts/thumb-check.swift` не даёт миниатюры StepLook; включить → модель. То же для `.plasticity` (только предпросмотр); расширение миниатюр Plasticity при этом работает (`thumb-check` на `.plasticity` даёт картинку). Открыть STEP в Quick Look, выключить STEP, пока окно открыто → ничего не падает (`log show` без crash).
- [ ] **Step 6: Commit** — `feat: choose formats in settings`

---

### Task 7: Приёмка на реальных `.plasticity`, документация

**Files:**
- Modify: `README.md` (StepLook), `~/Personal/tools/plasticity-format/README.md`, `FORMAT.md`

- [ ] **Step 1:** три файла владельца (с экземплярами групп; со сдвинутыми экземплярами и флагом `invisible`; с кривой без сетки и флагом `hidden`) и самый тяжёлый `.plasticity`: `qlmanage -p`, снимок, сравнение с картинкой из блока `THMB` — состав деталей, цвета, ракурс; время до модели и пик памяти.
- [ ] **Step 2:** светлая и тёмная темы; исходную тему вернуть.
- [ ] **Step 3:** README StepLook — раздел про форматы и галочки; README и `FORMAT.md` пакета — что проверено и что нет.
- [ ] **Step 4:** `make test` → PASS; тесты пакета → PASS.
- [ ] **Step 5: Commit** — `docs: formats and .plasticity notes`

---

## Решение пробы галочек

**Выбор для 2a (STEP, Plasticity): отказ в момент запроса.** Настройка лежит в группе приложений, расширение читает её на каждый запрос и для выключенного формата отказывается от файла. Одно расширение предпросмотра и одно расширение миниатюр на все форматы, песочница у приложения остаётся, `pluginkit` не нужен.

**Полного «как будто не установлен» не даёт ни один механизм.** Отказ — ближайший: обычная иконка для форматов, которые больше никто не показывает. Если тот же тип заявляет расширение другого приложения, после нашего отказа Quick Look к нему не переходит.

**STL и OBJ: перехватить системный предпросмотр не удалось.** Включённое пробное расширение система не вызвала ни разу, файл показала сама. Выключать там нечего, но и включённая галочка ничего не изменит. **Владельцу нужно решить это до начала 2c.**

Проверено на macOS 27.2.1 (arm64) пробным приложением с четырьмя расширениями: предпросмотр и миниатюры, «STEP» и STL. Чтобы не спорить с установленным StepLook, вместо настоящего STEP взяты свои типы: `.spikestep` (`public.data`) и `.spikestep3d` (ещё и `public.3d-content`, как у `local.steplook.step`).

### Что сделать в Task 6

- **Предпросмотр:** в начале `preparePreviewOfFile` определить формат и прочитать настройку. Выключен — `handler(CocoaError(.featureUnsupported))` и выход, без `startLoading`. Сейчас метод сразу отвечает `handler(nil)`; после такого ответа панель с иконкой уже не получить.
- **Миниатюры:** выключен — `handler(nil, nil)` до постановки в `SerialJobs`.
- **Расширению миниатюр добавить** право `com.apple.security.application-groups` = `$(DEVELOPMENT_TEAM).local.steplook` и ключ `StepLookAppGroup` в `Info.plist`: сейчас их там нет. В пробе чтение группы из расширения миниатюр работало без профиля.
- **Цели:** `StepLookPreview` (к типам STEP добавить `com.plasticity.document`) и `StepLookThumbnail` (только STEP). Новых целей нет.
- **Если значения нет или группа недоступна** — брать значение по умолчанию из реестра.
- **В README:** уже показанные Finder миниатюры меняются не сразу (см. «в»).

### Наблюдения

**(а) Отказ в момент запроса**

| Случай | Что видно |
|---|---|
| Предпросмотр «STEP», ошибка из `preparePreviewOfFile` | обычная панель: иконка, имя, размер, дата; текста ошибки нет. Так в `qlmanage -p` и по пробелу в Finder; в Finder вид установился за 0.8 с вместе с анимацией окна |
| Миниатюра, `handler(nil, nil)` или ошибка | `QLThumbnailGenerator`: «Could not generate a thumbnail»; в Finder у нового файла обычная иконка |
| Смена настройки | действует со следующего запроса, даже в уже запущенном процессе расширения |
| Тот же тип заявляет второе расширение, первое отказалось | второе не вызывается: для предпросмотра — панель с иконкой, для миниатюр — ничего |
| STL | не проверить: наше расширение не вызывается (см. «г») |

**(б) `pluginkit -e use|ignore -i <id>` для предпросмотра**

- Без песочницы: код 0, около 0.07 с, действует сразу, без перезапуска Finder и `qlmanage -r`. Выбор пережил удаление, повторную установку и `lsregister -f -R -trusted`.
- Из приложения в песочнице: код 1, `match: unauthorized discovery flag (PKDiscoverAll)`, выбор не меняется.
- Системные настройки показывают такое расширение выключенным.
- После `ignore` файл получает следующее расширение на этот тип. Это единственное преимущество перед отказом.
- Подвох: тип, совместимый с `public.3d-content`, после `ignore` забирает системный просмотрщик SceneKit, и в панели появляется «The document … could not be opened». При отказе этого текста нет.
- Публичного API для переключения в SDK не нашлось: `AppExtensionIdentity.Availability` и `AppExtensionPoint.Monitor` дают только счётчики.

**(в) Миниатюры**

- `pluginkit -e ignore` на них **не действует**: `pluginkit -m` показывает `-`, а расширение вызывается и отдаёт картинку, в том числе после `qlmanage -r`, `qlmanage -r cache` и перезапуска его процесса. В Системных настройках переключатель при этом остаётся включённым.
- Одно расширение на все форматы годится: отказ работает по каждому файлу отдельно.
- Finder помнит иконки в обе стороны. После выключения старая миниатюра осталась и после `qlmanage -r`, `qlmanage -r cache`, нового окна и `touch`. После включения файлы, увиденные при выключенном формате, остались с обычной иконкой. Перезапуск Finder ничего не изменил. Иконка обновилась, когда файл перезаписали; у новых файлов она сразу верная.

**(г) Системные форматы**

- STL (`public.standard-tesselated-geometry-format`): предпросмотр и миниатюру делает система, хотя наши расширения включены, в том числе после явного `use` и `qlmanage -r`. OBJ (`public.geometry-definition-format`): то же для предпросмотра, миниатюру не проверяли.
- С выключенным расширением STL системный предпросмотр, следовательно, тоже на месте: он и не пропадал.
- `.spikestep` после `ignore` — обычная панель с иконкой; `.spikestep3d` — панель с текстом ошибки (см. «б»).

**(д) Цена расширения на каждый формат** (оценка)

- Пустое расширение — около 0.1 МБ. Нынешние расширения StepLook — по 61 МБ, почти всё это статически слинкованный OpenCascade.
- Форматы без OpenCascade стоили бы мало, каждая лишняя копия с ним — около 60 МБ. Общий framework не проверялся.
- Каждое расширение — отдельная строка в Системных настройках, которую можно выключить независимо от нашей галочки.

### Подводные камни

- `xcodebuild` сам ставит собранное приложение на учёт: расширения работают ещё до установки. Копию из папки сборки снимать `lsregister -u`.
- Включённая галочка не включит расширение, выключенное в Системных настройках.

### Не проверено

- Отказ на настоящих `.step` и `.plasticity`: проверит приёмка Task 6.
- Выключение, пока окно предпросмотра этого файла открыто.
- Действует ли на миниатюры переключатель в Системных настройках.
- Получит ли наше расширение STL, если выключить системное `com.apple.SceneKitQLPreviewExtension`: системные расширения не трогали. Остальные форматы 2b и 2c, включая 3MF, тоже не проверены.
