import Foundation

/// One reading of a number a project keeps — stars, visits, followers — as a
/// line of `.kiteloop/numbers.jsonl` carries it.
package struct NumberReading: Codable, Equatable, Sendable {
    package var name: String
    package var value: Double
    package var at: Date
    /// Who wrote it down: a credential's name, or nil for a script's own line.
    package var by: String?

    package init(name: String, value: Double, at: Date, by: String? = nil) {
        self.name = name
        self.value = value
        self.at = at
        self.by = by
    }
}

/// What a project says about one of its numbers, in `.kiteloop/numbers.json`:
/// what to call it, where it should get to and what it should not fall under.
package struct NumberDefinition: Codable, Equatable, Sendable {
    /// Which of its two lines the person was last told it crossed.
    package enum Told: String, Codable, Sendable { case goal, floor }

    package var label: String?
    package var goal: Double?
    package var floor: Double?
    package var told: Told?

    package init(label: String? = nil, goal: Double? = nil, floor: Double? = nil, told: Told? = nil) {
        self.label = label
        self.goal = goal
        self.floor = floor
        self.told = told
    }
}

/// A number as a project's page shows it: where it stands, how it moved over
/// the week, and a value a day to draw.
package struct ProjectNumber: Equatable, Sendable, Identifiable {
    package struct Point: Equatable, Sendable {
        /// `yyyy-MM-dd`, the Mac's own day.
        package let day: String
        package let value: Double
    }

    package let name: String
    package let definition: NumberDefinition
    package let value: Double
    package let at: Date
    /// The newest value less the one a week before it; nil with one reading.
    package let change: Double?
    /// The last value of each day that has one, oldest first.
    package let points: [Point]

    package var id: String { name }
    package var label: String { definition.label ?? name }
    package var reachedGoal: Bool { definition.goal.map { value >= $0 } ?? false }
    package var belowFloor: Bool { definition.floor.map { value < $0 } ?? false }

    /// A value as a person reads it: whole when it is whole.
    package static func words(_ value: Double) -> String {
        value == value.rounded() && abs(value) < 1e15
            ? Int(value).formatted()
            : value.formatted(.number.precision(.fractionLength(0...2)))
    }

    /// `+3 this week`, or nil for a number that has not moved or has no week behind it.
    package var changeWords: String? {
        guard let change, change != 0 else { return nil }
        return (change > 0 ? "+" : "−") + Self.words(abs(change)) + " this week"
    }

    package var json: [String: Any] {
        var out: [String: Any] = [
            "name": name, "label": label, "value": value, "at": at.formatted(.iso8601),
            "change": change ?? NSNull(), "reachedGoal": reachedGoal, "belowFloor": belowFloor,
            "points": points.map { ["day": $0.day, "value": $0.value] as [String: Any] }
        ]
        if let goal = definition.goal { out["goal"] = goal }
        if let floor = definition.floor { out["floor"] = floor }
        return out
    }

    /// What the person is told when a number crosses one of its lines, and
    /// the definition as it stands once they have been: told once on the way
    /// over a line, and again only after it has come back.
    package func crossing() -> (text: String?, told: NumberDefinition.Told?) {
        if reachedGoal, let goal = definition.goal {
            let text = "\(label) reached \(Self.words(goal)): now \(Self.words(value))"
            return (definition.told == .goal ? nil : text, .goal)
        }
        if belowFloor, let floor = definition.floor {
            let text = "\(label) fell below \(Self.words(floor)): now \(Self.words(value))"
            return (definition.told == .floor ? nil : text, .floor)
        }
        return (nil, nil)
    }
}

/// A project's numbers on disk. Readings are appended one JSON object a line
/// to `.kiteloop/numbers.jsonl`, so a script can add one with no credential:
///
///     {"name":"stars","value":41,"at":"2027-01-01T20:00:00Z"}
///
/// A line this cannot read is left where it is and counts for nothing.
package struct NumberStore: Sendable {
    package let readingsURL: URL
    package let definitionsURL: URL

    package init(projectRoot: URL) {
        readingsURL = projectRoot.appending(path: ".kiteloop/numbers.jsonl")
        definitionsURL = projectRoot.appending(path: ".kiteloop/numbers.json")
    }

    /// The days a number's line is drawn over.
    package static let daysDrawn = 30

    package static func isValidName(_ name: String) -> Bool {
        !name.isEmpty && name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
    }

    private static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    private static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    // MARK: - Reading

    private func lines() -> [String] {
        ((try? String(contentsOf: readingsURL, encoding: .utf8)) ?? "")
            .split(separator: "\n").map(String.init)
    }

    private static func reading(from line: String) -> NumberReading? {
        try? decoder.decode(NumberReading.self, from: Data(line.utf8))
    }

    package func readings() -> [NumberReading] { lines().compactMap(Self.reading) }

    package func definitions() -> [String: NumberDefinition] {
        guard let data = try? Data(contentsOf: definitionsURL) else { return [:] }
        return (try? Self.decoder.decode([String: NumberDefinition].self, from: data)) ?? [:]
    }

    package func numbers(now: Date, calendar: Calendar) -> [ProjectNumber] {
        Self.numbers(from: readings(), definitions: definitions(), now: now, calendar: calendar)
    }

    /// Each name once, in the order it was first read.
    package static func numbers(from readings: [NumberReading], definitions: [String: NumberDefinition],
                                now: Date, calendar: Calendar) -> [ProjectNumber] {
        var names: [String] = []
        var byName: [String: [NumberReading]] = [:]
        for reading in readings {
            if byName[reading.name] == nil { names.append(reading.name) }
            byName[reading.name, default: []].append(reading)
        }
        return names.compactMap { name in
            number(name, from: (byName[name] ?? []).sorted { $0.at < $1.at },
                   definition: definitions[name] ?? NumberDefinition(), now: now, calendar: calendar)
        }
    }

    private static func number(_ name: String, from readings: [NumberReading], definition: NumberDefinition,
                               now: Date, calendar: Calendar) -> ProjectNumber? {
        guard let latest = readings.last else { return nil }
        let weekBefore = calendar.date(byAdding: .day, value: -7, to: latest.at) ?? latest.at
        let baseline = readings.last { $0.at <= weekBefore } ?? readings[0]
        let firstDrawn = calendar.date(byAdding: .day, value: -daysDrawn, to: now) ?? now
        return ProjectNumber(name: name, definition: definition, value: latest.value, at: latest.at,
                             change: readings.count > 1 ? latest.value - baseline.value : nil,
                             points: points(of: readings.filter { $0.at >= firstDrawn }, calendar: calendar))
    }

    private static func points(of readings: [NumberReading], calendar: Calendar) -> [ProjectNumber.Point] {
        var points: [ProjectNumber.Point] = []
        for reading in readings {
            let parts = calendar.dateComponents([.year, .month, .day], from: reading.at)
            let day = String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
            if points.last?.day == day { points.removeLast() }
            points.append(ProjectNumber.Point(day: day, value: reading.value))
        }
        return points
    }

    // MARK: - Writing

    private func makeFolder() throws {
        try FileManager.default.createDirectory(at: readingsURL.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
    }

    package func record(_ reading: NumberReading) throws {
        try makeFolder()
        let line = try Self.encoder.encode(reading) + Data("\n".utf8)
        guard let handle = try? FileHandle(forWritingTo: readingsURL) else {
            return try line.write(to: readingsURL, options: .atomic)
        }
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: line)
    }

    package func save(_ definitions: [String: NumberDefinition]) throws {
        try makeFolder()
        try Self.encoder.encode(definitions).write(to: definitionsURL, options: .atomic)
    }

    /// Takes a number's readings and what was said about it out of the
    /// files. False for a name neither file holds.
    @discardableResult
    package func remove(_ name: String) throws -> Bool {
        let before = lines()
        let kept = before.filter { Self.reading(from: $0)?.name != name }
        var defined = definitions()
        let wasDefined = defined.removeValue(forKey: name) != nil
        guard kept.count < before.count || wasDefined else { return false }
        try makeFolder()
        try Data((kept.joined(separator: "\n") + (kept.isEmpty ? "" : "\n")).utf8)
            .write(to: readingsURL, options: .atomic)
        try save(defined)
        return true
    }

    /// What the person has not yet been told: each number over its goal or
    /// under its floor that was not there the last time this looked. Writes
    /// down that they were told, so one crossing is said once.
    package func crossings(now: Date, calendar: Calendar) throws -> [String] {
        var defined = definitions()
        var texts: [String] = []
        for number in numbers(now: now, calendar: calendar) {
            let crossing = number.crossing()
            if let text = crossing.text { texts.append(text) }
            if defined[number.name] != nil || crossing.told != nil {
                defined[number.name, default: NumberDefinition()].told = crossing.told
            }
        }
        if defined != definitions() { try save(defined) }
        return texts
    }
}
