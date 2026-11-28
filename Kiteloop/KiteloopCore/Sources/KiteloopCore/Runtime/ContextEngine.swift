import Foundation

/// Where a composed prompt looks a skill up by name. A protocol of the
/// runtime's own, so composing a prompt does not name the service that
/// keeps the skills.
package protocol SkillLookup: Sendable {
    func skill(named name: String) async -> Skill?
}

package protocol ContextEngine: Sendable {
    func composeSystemPrompt(for agent: Agent, skillRegistry: (any SkillLookup)?) async -> String
    func resumeStrategy(for agent: Agent, currentSessionID: String?) -> ResumeStrategy
}
