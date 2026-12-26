import Foundation
import KiteloopSettings

package struct AgentPackage: Codable, Sendable {
    package let handle: String
    package let version: String
    package let repos: [String]?
    package let template: PackageTemplate
    package let knowledge: KnowledgeConfig

    package var handleNormalized: String {
        handle.hasPrefix("@") ? String(handle.dropFirst()) : handle
    }

    /// The memberwise init, spelled out: a `package` type's synthesised one is
    /// internal to the package, and the app constructs this.
    package init(handle: String, version: String, repos: [String]?, template: PackageTemplate, knowledge: KnowledgeConfig) {
        self.handle = handle
        self.version = version
        self.repos = repos
        self.template = template
        self.knowledge = knowledge
    }
}

package struct PackageTemplate: Codable, Sendable {
    package let name: String
    package let model: String
    package let systemPrompt: String
    package let avatar: String?
    package let group: String?
    package let description: String?
    package let tools: [String]?
    package let mcpServers: [String]?
    package let skills: [String]?
    package let denied: [String]?
    package let permissionMode: String?
    package let effort: String?
    package let thinkingEnabled: Bool?
    package let runtimeKind: String?
    /// The "Operator tools" grant — control API credentials in the agent's
    /// environment. Optional so a package written before the key still decodes;
    /// absent means off.
    package let operatorToolsEnabled: Bool?
    /// Which credential that grant is — `"operator"` or `"read"`
    /// (`AgentControlAccess`). Absent means the operator token, as before the
    /// key existed.
    package var controlAccess: AgentControlAccess? = nil

    /// The memberwise init, spelled out: a `package` type's synthesised one is
    /// internal to the package, and the app constructs this.
    package init(name: String, model: String, systemPrompt: String, avatar: String?, group: String?, description: String?, tools: [String]?, mcpServers: [String]?, skills: [String]?, denied: [String]?, permissionMode: String?, effort: String?, thinkingEnabled: Bool?, runtimeKind: String?, operatorToolsEnabled: Bool?, controlAccess: AgentControlAccess? = nil) {
        self.name = name
        self.model = model
        self.systemPrompt = systemPrompt
        self.avatar = avatar
        self.group = group
        self.description = description
        self.tools = tools
        self.mcpServers = mcpServers
        self.skills = skills
        self.denied = denied
        self.permissionMode = permissionMode
        self.effort = effort
        self.thinkingEnabled = thinkingEnabled
        self.runtimeKind = runtimeKind
        self.operatorToolsEnabled = operatorToolsEnabled
        self.controlAccess = controlAccess
    }
}

package struct KnowledgeConfig: Codable, Sendable {
    package let critical: [String]
    package let files: [String]
    package let imports: [String]

    package init(critical: [String] = [], files: [String] = [], imports: [String] = []) {
        self.critical = critical
        self.files = files
        self.imports = imports
    }
}

extension AgentPackage {
    package func toAgentTemplate(id: String? = nil) -> AgentTemplate {
        var stamped = baseTemplate(id: id)
        stamped.controlAccess = template.controlAccess ?? .whenUnstated
        return stamped
    }

    private func baseTemplate(id: String?) -> AgentTemplate {
        AgentTemplate(
            id: id ?? handleNormalized,
            name: template.name,
            model: template.model,
            systemPrompt: "",
            tools: template.tools ?? ["Read", "Edit", "Write", "Bash", "Glob", "Grep", "message_agent", "broadcast_agents", "publish_event", "propose_memory", "ask_human", "recall_knowledge", "save_knowledge"],
            denied: template.denied ?? [],
            permissionMode: template.permissionMode ?? Agent.defaultPermissionMode,
            subscriptions: [],
            mcpServers: template.mcpServers ?? [],
            skills: template.skills ?? [],
            description: template.description ?? "",
            avatar: template.avatar,
            group: template.group,
            runtimeKind: template.runtimeKind,
            operatorToolsEnabled: template.operatorToolsEnabled ?? AgentControlAccess.enabledWhenUnstated
        )
    }
}
