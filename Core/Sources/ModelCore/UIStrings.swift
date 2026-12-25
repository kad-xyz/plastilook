import Foundation

/// All interface strings in one language.
public struct UIStrings: Sendable {
    public var wrongFormat, damaged, empty, tooLarge: String
    public var loading: String
    /// Shown under the picture saved in a file, see `savedPreviewNote`.
    public var savedPreviewDamaged, savedPreviewEmpty, savedPreviewTooLarge: String
    /// Millimeters.
    public var unit: String
    public var centimeters, meters, inches: String
    public var partsLabel, trianglesLabel: String
    /// For drawings.
    public var objectsLabel, layersLabel: String
    /// `%d` stands for the number.
    public var unreadParts, unreadObjects: String
    public var groupingSeparator: String
    /// `%@` stands for the names of the formats, see `appHint(for:)`.
    var appHint: String
    /// Between the last two names of a list.
    var and: String
    public var openSettings, showInDock, versionLabel: String
    /// Above the switches of the formats, and below them.
    public var formatsTitle, formatsHint: String

    public static let english = UIStrings(
        wrongFormat: "Not a valid file of this type",
        damaged: "File is damaged or incomplete",
        empty: "No geometry in file",
        tooLarge: "File is too large to preview",
        loading: "Loading model…",
        savedPreviewDamaged: "Saved preview image — geometry could not be read",
        savedPreviewEmpty: "Saved preview image — no geometry in file",
        savedPreviewTooLarge: "Saved preview image — model is too large to draw",
        unit: "mm",
        centimeters: "cm",
        meters: "m",
        inches: "in",
        partsLabel: "Parts",
        trianglesLabel: "Triangles",
        objectsLabel: "Objects",
        layersLabel: "Layers",
        unreadParts: "Parts not read: %d",
        unreadObjects: "Objects not read: %d",
        groupingSeparator: ",",
        appHint: "To preview %@ files with Space, enable both PlastiLook extensions in System Settings → General → Login Items & Extensions → Quick Look.",
        and: "and",
        openSettings: "Open Settings",
        showInDock: "Show in Dock and menu bar",
        versionLabel: "Version",
        formatsTitle: "Formats",
        formatsHint: "Finder keeps icons it has already drawn until the file changes."
    )

    public static let russian = UIStrings(
        wrongFormat: "Содержимое файла не соответствует его типу",
        damaged: "Файл повреждён или не дочитывается",
        empty: "В файле нет геометрии",
        tooLarge: "Файл слишком большой для предпросмотра",
        loading: "Загрузка модели…",
        savedPreviewDamaged: "Сохранённая картинка — геометрию прочитать не удалось",
        savedPreviewEmpty: "Сохранённая картинка — в файле нет геометрии",
        savedPreviewTooLarge: "Сохранённая картинка — модель слишком велика для отрисовки",
        unit: "мм",
        centimeters: "см",
        meters: "м",
        inches: "дюйм",
        partsLabel: "Деталей",
        trianglesLabel: "Треугольников",
        objectsLabel: "Объектов",
        layersLabel: "Слоёв",
        unreadParts: "Не прочитано деталей: %d",
        unreadObjects: "Не прочитано объектов: %d",
        groupingSeparator: "\u{00A0}",
        appHint: "Чтобы файлы %@ открывались по пробелу, включите оба расширения PlastiLook: Системные настройки → Основные → Объекты входа и расширения → Quick Look.",
        and: "и",
        openSettings: "Открыть настройки",
        showInDock: "Показывать в Dock и строке меню",
        versionLabel: "Версия",
        formatsTitle: "Форматы",
        formatsHint: "Уже показанные значки Finder обновит, только когда файл изменится."
    )

    /// How to turn the extensions on, with the names of the formats they handle.
    public func appHint(for formats: [ModelFormat]) -> String {
        let names = formats.map(\.shortName)
        return appHint.replacingOccurrences(of: "%@", with: list(names))
    }

    private func list(_ names: [String]) -> String {
        guard names.count > 1, let last = names.last else { return names.joined() }
        return "\(names.dropLast().joined(separator: ", ")) \(and) \(last)"
    }

    /// Why the picture is shown and not the model.
    public func savedPreviewNote(_ reason: FallbackReason) -> String {
        switch reason {
        case .damaged: savedPreviewDamaged
        case .empty: savedPreviewEmpty
        case .tooLarge: savedPreviewTooLarge
        }
    }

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
