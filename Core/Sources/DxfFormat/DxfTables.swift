import DrawingModel
import Foundation

// Entries of the tables. Without a name an entry is of no use: nil.

extension Layer {
    init?(_ record: DxfEntityRecord, _ encoding: DxfEncoding) {
        guard let name = record.text(2, encoding), !name.isEmpty else { return nil }
        self.init(name: name)
        // A negative color means that the layer is turned off.
        let index = record.integer(62) ?? 7
        if let index = UInt8(exactly: index.magnitude), index != 0 { color = .index(index) }
        if let rgb = record.integer(420).flatMap({ EntityColor(dxfTrueColor: Int64($0)) }) { color = rgb }
        let isFrozen = (record.integer(70) ?? 0) & 1 != 0
        isVisible = index >= 0 && !isFrozen
        if let lineType = record.text(6, encoding), !lineType.isEmpty { self.lineType = lineType }
    }
}

extension LineType {
    init?(_ record: DxfEntityRecord, _ encoding: DxfEncoding) {
        guard let name = record.text(2, encoding), !name.isEmpty else { return nil }
        self.init(name: name)
        for pair in record.pairs where pair.code == 49 {
            if case .real(let length) = pair.value { pattern.append(length) }
        }
    }
}

extension TextStyle {
    init?(_ record: DxfEntityRecord, _ encoding: DxfEncoding) {
        // Files with shapes for line types are in this table too, without a name.
        guard let name = record.text(2, encoding), !name.isEmpty else { return nil }
        self.init(name: name)
        fontFile = record.text(3, encoding)?.trimmingCharacters(in: .whitespaces) ?? ""
        fontFamily = Self.fontFamily(record, encoding)
        if let factor = record.real(41), factor > 0 { widthFactor = factor }
        oblique = record.angle(50)
        fixedHeight = max(0, record.real(40) ?? 0)
        let flags = record.integer(71) ?? 0
        isBackward = flags & 2 != 0
        isUpsideDown = flags & 4 != 0
    }

    /// The first string in the extended data of the application `ACAD`.
    private static func fontFamily(_ record: DxfEntityRecord, _ encoding: DxfEncoding) -> String? {
        var isAcad = false
        for pair in record.pairs {
            if pair.code == 1001 {
                isAcad = record.text(pair.value, encoding)?.uppercased() == "ACAD"
            } else if isAcad, pair.code == 1000 {
                return record.text(pair.value, encoding).flatMap { $0.isEmpty ? nil : $0 }
            }
        }
        return nil
    }
}

extension DrawingUnits {
    /// `$INSUNITS`. An unknown code means no unit.
    init(dxfCode code: Int64) {
        switch code {
        case 1: self = .inches
        case 2: self = .feet
        case 3: self = .miles
        case 4: self = .millimeters
        case 5: self = .centimeters
        case 6: self = .meters
        case 7: self = .kilometers
        case 8: self = .microinches
        case 9: self = .mils
        case 10: self = .yards
        case 11: self = .angstroms
        case 12: self = .nanometers
        case 13: self = .microns
        case 14: self = .decimeters
        case 15: self = .decameters
        case 16: self = .hectometers
        case 17: self = .gigameters
        case 18: self = .astronomicalUnits
        case 19: self = .lightYears
        case 20: self = .parsecs
        case 21: self = .surveyFeet
        case 22: self = .surveyInches
        case 23: self = .surveyYards
        case 24: self = .surveyMiles
        default: self = .unitless
        }
    }
}
