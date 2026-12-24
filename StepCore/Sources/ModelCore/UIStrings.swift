/// All interface strings in one language.
public struct UIStrings: Sendable {
    public var wrongFormat, damaged, empty, tooLarge: String
    public var loading: String
    /// Shown under the picture saved in a file whose geometry is not shown, for whatever reason.
    public var savedPreviewNote: String
    /// Millimeters.
    public var unit: String
    public var centimeters, meters, inches: String
    public var partsLabel, trianglesLabel: String
    /// `%d` stands for the number.
    public var unreadParts: String
    public var groupingSeparator: String
    public var appHint, openSettings, showInDock, versionLabel: String

    public static let english = UIStrings(
        wrongFormat: "Not a valid file of this type",
        damaged: "File is damaged or incomplete",
        empty: "No geometry in file",
        tooLarge: "File is too large to preview",
        loading: "Loading model…",
        savedPreviewNote: "Saved preview image — the model itself could not be shown",
        unit: "mm",
        centimeters: "cm",
        meters: "m",
        inches: "in",
        partsLabel: "Parts",
        trianglesLabel: "Triangles",
        unreadParts: "Parts not read: %d",
        groupingSeparator: ",",
        appHint: "To preview STEP and Plasticity files with Space, enable both StepLook extensions in System Settings → General → Login Items & Extensions → Quick Look.",
        openSettings: "Open Settings",
        showInDock: "Show in Dock and menu bar",
        versionLabel: "Version"
    )

    public static let russian = UIStrings(
        wrongFormat: "Содержимое файла не соответствует его типу",
        damaged: "Файл повреждён или не дочитывается",
        empty: "В файле нет геометрии",
        tooLarge: "Файл слишком большой для предпросмотра",
        loading: "Загрузка модели…",
        savedPreviewNote: "Сохранённая картинка — саму модель показать не удалось",
        unit: "мм",
        centimeters: "см",
        meters: "м",
        inches: "дюйм",
        partsLabel: "Деталей",
        trianglesLabel: "Треугольников",
        unreadParts: "Не прочитано деталей: %d",
        groupingSeparator: "\u{00A0}",
        appHint: "Чтобы файлы STEP и Plasticity открывались по пробелу, включите оба расширения StepLook: Системные настройки → Основные → Объекты входа и расширения → Quick Look.",
        openSettings: "Открыть настройки",
        showInDock: "Показывать в Dock и строке меню",
        versionLabel: "Версия"
    )

    public static func forLanguage(_ language: UILanguage) -> UIStrings {
        switch language {
        case .en: .english
        case .ru: .russian
        }
    }
}

extension ModelError {
    /// Empty for `cancelled`: there is nothing to show the user.
    public func message(_ s: UIStrings = .english) -> String {
        switch self {
        case .wrongFormat: s.wrongFormat
        case .damaged: s.damaged
        case .empty: s.empty
        case .tooLarge: s.tooLarge
        case .cancelled: ""
        }
    }
}
