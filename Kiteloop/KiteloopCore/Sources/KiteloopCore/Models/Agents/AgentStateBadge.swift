import Foundation

/// What the sidebar avatar shows for an agent whose `ask_human` question is
/// still unanswered (`.waitingForHuman`). `nil` from `waiting(agentName:
/// isUnattended:state:)` means no badge: any other state has nothing to show
/// here, and an unattended agent already wears the unattended indicator in the
/// same corner — its question still reaches you through the notice and the
/// menu bar's waiting-on-you list. The view that draws it is `AgentAvatarView`;
/// the decision is here so it can be tested without a view.
package struct AgentStateBadge: Equatable {
    package let symbol: String
    package let help: String

    /// Derives the waiting badge for an agent, or `nil` when it doesn't apply.
    package nonisolated static func waiting(agentName: String, isUnattended: Bool, state: Agent.AgentState) -> AgentStateBadge? {
        guard !isUnattended, state == .waitingForHuman else { return nil }
        return AgentStateBadge(
            symbol: "hand.raised.fill",
            help: "\(agentName) is waiting on you — answer its question in the chat to continue."
        )
    }

    /// The memberwise init, spelled out: a `package` type's synthesised one is
    /// internal to the package, and the app constructs this.
    package init(symbol: String, help: String) {
        self.symbol = symbol
        self.help = help
    }
}
