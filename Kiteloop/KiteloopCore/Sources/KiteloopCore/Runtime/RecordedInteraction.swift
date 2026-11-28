import Foundation

/// A complete recorded session — all interactions with one agent, serializable to disk.
package struct RecordedSession: Codable {
    package let agentID: String
    package let sessionID: String
    package let recordedAt: Date
    package let interactions: [RecordedInteraction]

    /// The memberwise init, spelled out: a `package` type's synthesised one is
    /// internal to the package, and the app constructs this.
    package init(agentID: String, sessionID: String, recordedAt: Date, interactions: [RecordedInteraction]) {
        self.agentID = agentID
        self.sessionID = sessionID
        self.recordedAt = recordedAt
        self.interactions = interactions
    }
}

/// One request/response pair: a send() or sendToolResult() call and the resulting stream.
package struct RecordedInteraction: Codable {
    package enum RequestType: String, Codable {
        case send
        case sendToolResult
    }

    package let requestType: RequestType
    package let timestamp: Date
    package let message: String
    package let attachments: [RecordedAttachment]
    package let toolCallID: String?
    package let events: [TimestampedEvent]

    /// The memberwise init, spelled out: a `package` type's synthesised one is
    /// internal to the package, and the app constructs this.
    package init(requestType: RequestType, timestamp: Date, message: String, attachments: [RecordedAttachment], toolCallID: String?, events: [TimestampedEvent]) {
        self.requestType = requestType
        self.timestamp = timestamp
        self.message = message
        self.attachments = attachments
        self.toolCallID = toolCallID
        self.events = events
    }
}

package struct RecordedAttachment: Codable {
    package let filename: String
    package let mimeType: String
    package let dataBase64: String

    /// The memberwise init, spelled out: a `package` type's synthesised one is
    /// internal to the package, and the app constructs this.
    package init(filename: String, mimeType: String, dataBase64: String) {
        self.filename = filename
        self.mimeType = mimeType
        self.dataBase64 = dataBase64
    }
}

/// A StreamEvent captured with its relative offset from the start of the interaction.
package struct TimestampedEvent: Codable {
    package let offsetMs: Int
    package let event: CodableStreamEvent

    /// The memberwise init, spelled out: a `package` type's synthesised one is
    /// internal to the package, and the app constructs this.
    package init(offsetMs: Int, event: CodableStreamEvent) {
        self.offsetMs = offsetMs
        self.event = event
    }
}

/// Codable mirror of StreamEvent — preserves exact event data for faithful replay.
package enum CodableStreamEvent: Codable {
    case system(subtype: String, payloadJSON: String)
    /// A recording made before subagent text was forwarded decodes with no
    /// parent, as the agent's own.
    case thinking(String, parentToolUseID: String? = nil)
    case assistantText(String, parentToolUseID: String? = nil)
    /// A recording made before subagent calls were told apart decodes with
    /// no parent, which is what every call in it was drawn as.
    case toolUse(id: String, name: String, input: String, parentToolUseID: String? = nil)
    case toolResult(id: String, output: String, parentToolUseID: String? = nil)
    case image(base64Data: String, mimeType: String)
    case hook(hookType: String, hookName: String, toolName: String, output: String, exitCode: Int)
    case mcpToolCall(requestID: String, toolName: String, input: String)
    case result(ResultData)
    case unknown(String)

    package struct ResultData: Codable {
        package let text: String
        package let costUSD: Double
        package let durationMs: Int
        package let inputTokens: Int
        package let outputTokens: Int
        package let cacheCreationInputTokens: Int
        package let cacheReadInputTokens: Int
        package let sessionID: String
        package let permissionDenials: [DenialData]

        /// The memberwise init, spelled out: a `package` type's synthesised one is
        /// internal to the package, and the app constructs this.
        package init(text: String, costUSD: Double, durationMs: Int, inputTokens: Int, outputTokens: Int, cacheCreationInputTokens: Int, cacheReadInputTokens: Int, sessionID: String, permissionDenials: [DenialData]) {
            self.text = text
            self.costUSD = costUSD
            self.durationMs = durationMs
            self.inputTokens = inputTokens
            self.outputTokens = outputTokens
            self.cacheCreationInputTokens = cacheCreationInputTokens
            self.cacheReadInputTokens = cacheReadInputTokens
            self.sessionID = sessionID
            self.permissionDenials = permissionDenials
        }
    }

    package struct DenialData: Codable {
        package let toolName: String
        package let detail: String

        /// The memberwise init, spelled out: a `package` type's synthesised one is
        /// internal to the package, and the app constructs this.
        package init(toolName: String, detail: String) {
            self.toolName = toolName
            self.detail = detail
        }
    }

    /// Convert from live StreamEvent to Codable representation.
    package static func from(_ event: StreamEvent) -> CodableStreamEvent {
        switch event {
        case .system(let subtype, let payload):
            let json = (try? JSONSerialization.data(withJSONObject: payload.json))
                .flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
            return .system(subtype: subtype, payloadJSON: json)
        case .thinking(let text, let parent):
            return .thinking(text, parentToolUseID: parent)
        case .assistantText(let text, let parent):
            return .assistantText(text, parentToolUseID: parent)
        case .image(let data, let mime):
            return .image(base64Data: data, mimeType: mime)
        case .result(let payload):
            return .result(ResultData(payload))
        case .unknown(let raw):
            return .unknown(raw)
        case .toolUse, .toolResult, .hook, .mcpToolCall:
            return fromToolEvent(event)
        }
    }

    /// The four events a tool raises, recorded. Anything else is recorded as
    /// an event this build could not name, which `from` never sends here.
    private static func fromToolEvent(_ event: StreamEvent) -> CodableStreamEvent {
        switch event {
        case .toolUse(let id, let name, let input, let parent):
            return .toolUse(id: id, name: name, input: input, parentToolUseID: parent)
        case .toolResult(let id, let output, let parent):
            return .toolResult(id: id, output: output, parentToolUseID: parent)
        case .hook(let payload):
            return .hook(
                hookType: payload.hookType, hookName: payload.hookName,
                toolName: payload.toolName, output: payload.output, exitCode: payload.exitCode
            )
        case .mcpToolCall(let payload):
            return .mcpToolCall(requestID: payload.requestID, toolName: payload.toolName, input: payload.input)
        default:
            return .unknown(String(describing: event))
        }
    }

    /// Convert back to live StreamEvent for replay.
    package func toStreamEvent() -> StreamEvent {
        switch self {
        case .system(let subtype, let payloadJSON):
            let payload = (try? JSONSerialization.jsonObject(
                with: Data(payloadJSON.utf8)
            ) as? [String: Any]) ?? ["type": "system", "subtype": subtype]
            return .system(subtype: subtype, payload: SystemPayload(payload))
        case .thinking(let text, let parent):
            return .thinking(text, parentToolUseID: parent)
        case .assistantText(let text, let parent):
            return .assistantText(text, parentToolUseID: parent)
        case .image(let data, let mime):
            return .image(base64Data: data, mimeType: mime)
        case .result(let data):
            return .result(data.payload)
        case .unknown(let raw):
            return .unknown(raw)
        case .toolUse, .toolResult, .hook, .mcpToolCall:
            return toolStreamEvent
        }
    }

    /// The four events a tool raises, replayed.
    private var toolStreamEvent: StreamEvent {
        switch self {
        case let .toolUse(id, name, input, parentToolUseID):
            return .toolUse(id: id, name: name, input: input, parentToolUseID: parentToolUseID)
        case let .toolResult(id, output, parentToolUseID):
            return .toolResult(id: id, output: output, parentToolUseID: parentToolUseID)
        case .hook(let hookType, let hookName, let toolName, let output, let exitCode):
            return .hook(StreamEvent.HookPayload(
                hookType: hookType, hookName: hookName,
                toolName: toolName, output: output, exitCode: exitCode
            ))
        case .mcpToolCall(let requestID, let toolName, let input):
            return .mcpToolCall(StreamEvent.MCPToolCallPayload(
                requestID: requestID, toolName: toolName, input: input
            ))
        default:
            return .unknown(String(describing: self))
        }
    }
}

extension CodableStreamEvent.ResultData {
    /// A turn's result, recorded.
    package init(_ payload: StreamEvent.ResultPayload) {
        self.init(
            text: payload.text, costUSD: payload.costUSD, durationMs: payload.durationMs,
            inputTokens: payload.inputTokens, outputTokens: payload.outputTokens,
            cacheCreationInputTokens: payload.cacheCreationInputTokens,
            cacheReadInputTokens: payload.cacheReadInputTokens,
            sessionID: payload.sessionID,
            permissionDenials: payload.permissionDenials.map {
                CodableStreamEvent.DenialData(toolName: $0.toolName, detail: $0.detail)
            }
        )
    }

    /// The recorded result, as the live event carried it.
    package var payload: StreamEvent.ResultPayload {
        StreamEvent.ResultPayload(
            text: text, costUSD: costUSD, durationMs: durationMs,
            inputTokens: inputTokens, outputTokens: outputTokens,
            cacheCreationInputTokens: cacheCreationInputTokens,
            cacheReadInputTokens: cacheReadInputTokens,
            sessionID: sessionID,
            permissionDenials: permissionDenials.map {
                StreamEvent.PermissionDenial(toolName: $0.toolName, detail: $0.detail)
            }
        )
    }
}
