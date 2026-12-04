import Foundation

/// Why an outcome request was not carried out, with the HTTP status that says
/// so: 400 a malformed field, 404 nothing by that id, 409 a rule refused it.
package struct OutcomeError: Error, Equatable, CustomStringConvertible {
    package let message: String
    package let status: Int

    package init(_ message: String, status: Int = 400) {
        self.message = message
        self.status = status
    }

    package var description: String { message }
}

/// A request body's fields, read with the type each one must have. Every
/// reader answers nil for a field the request does not name, and throws a 400
/// naming the field for one it names with the wrong type.
package struct OutcomeFields {
    package let values: [String: Any]

    package init(_ values: [String: Any]) {
        self.values = values
    }

    package func has(_ key: String) -> Bool { values[key] != nil }

    package func text(_ key: String) throws -> String? {
        guard let value = values[key] else { return nil }
        guard let text = value as? String else { throw OutcomeError("\"\(key)\" must be a string") }
        return text
    }

    /// A string that has to be there and say something.
    package func required(_ key: String) throws -> String {
        guard let text = try text(key)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            throw OutcomeError("Must include \"\(key)\"")
        }
        return text
    }

    /// Optional text, where an empty string or null clears it.
    package func clearable(_ key: String) throws -> String?? {
        guard let value = values[key] else { return nil }
        if value is NSNull { return .some(nil) }
        let trimmed = try text(key)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return .some(trimmed?.isEmpty == false ? trimmed : nil)
    }

    package func strings(_ key: String) throws -> [String]? {
        guard let value = values[key] else { return nil }
        guard let list = value as? [String] else { throw OutcomeError("\"\(key)\" must be an array of strings") }
        return list
    }

    package func number(_ key: String) throws -> Double? {
        guard let value = values[key] else { return nil }
        guard let number = value as? NSNumber, !Self.isBoolean(number), number.doubleValue.isFinite else {
            throw OutcomeError("\"\(key)\" must be a number")
        }
        return number.doubleValue
    }

    package func bool(_ key: String) throws -> Bool? {
        guard let value = values[key] else { return nil }
        guard let number = value as? NSNumber, Self.isBoolean(number) else {
            throw OutcomeError("\"\(key)\" must be true or false")
        }
        return number.boolValue
    }

    /// One of an enumeration's raw values.
    package func choice<T: RawRepresentable & CaseIterable>(_ key: String, _ type: T.Type) throws -> T?
    where T.RawValue == String {
        guard let raw = try text(key) else { return nil }
        guard let value = T(rawValue: raw) else {
            throw OutcomeError("\"\(key)\" must be one of: \(T.allCases.map(\.rawValue).joined(separator: ", "))")
        }
        return value
    }

    /// An object whose every value is a string — a test case's cell.
    package func stringMap(_ key: String) throws -> [String: String]? {
        guard let value = values[key] else { return nil }
        guard let map = value as? [String: String] else {
            throw OutcomeError("\"\(key)\" must be an object of strings")
        }
        return map
    }

    /// An object whose every value is a non-empty array of distinct strings — a test case's axes.
    package func axes(_ key: String) throws -> [String: [String]]? {
        guard let value = values[key] else { return nil }
        guard let axes = value as? [String: [String]],
              axes.values.allSatisfy({ !$0.isEmpty && Set($0).count == $0.count }) else {
            throw OutcomeError("\"\(key)\" must map each axis to a non-empty list of distinct values")
        }
        return axes
    }

    /// `true`/`false` arrive as NSNumber like any number; their type tells them apart.
    private static func isBoolean(_ number: NSNumber) -> Bool {
        CFGetTypeID(number) == CFBooleanGetTypeID()
    }
}
