import Foundation

/// Tolerant access to `JSONSerialization` output: a value of the wrong type reads as nil.
enum JSONValue {
    /// The value, or nil if it is absent or null.
    static func present(_ value: Any?) -> Any? {
        guard let value, !(value is NSNull) else { return nil }
        return value
    }

    static func object(_ value: Any?) -> [String: Any]? {
        value as? [String: Any]
    }

    static func array(_ value: Any?) -> [Any]? {
        value as? [Any]
    }

    static func string(_ value: Any?) -> String? {
        value as? String
    }

    /// A string, or a number written out as one.
    static func text(_ value: Any?) -> String? {
        string(value) ?? number(value)?.stringValue
    }

    /// An integer, also when it is written as 3.0. Larger values than a Double holds exactly are rejected.
    static func int(_ value: Any?) -> Int? {
        guard let double = number(value)?.doubleValue,
              abs(double) <= 9_007_199_254_740_992 else {
            return nil
        }
        return Int(exactly: double)
    }

    static func isTrue(_ value: Any?) -> Bool {
        (value as? NSNumber)?.boolValue ?? false
    }

    /// Exactly `count` finite numbers.
    static func doubles(_ value: Any?, count: Int) -> [Double]? {
        guard let elements = array(value), elements.count == count else { return nil }
        var result: [Double] = []
        result.reserveCapacity(count)
        for element in elements {
            guard let double = number(element)?.doubleValue, double.isFinite else { return nil }
            result.append(double)
        }
        return result
    }

    /// Exactly `count` numbers that are finite as `Float`.
    static func floats(_ value: Any?, count: Int) -> [Float]? {
        guard let result = doubles(value, count: count)?.map({ Float($0) }),
              result.allSatisfy({ $0.isFinite }) else {
            return nil
        }
        return result
    }

    private static func number(_ value: Any?) -> NSNumber? {
        guard let number = value as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID() else {
            return nil
        }
        return number
    }
}
