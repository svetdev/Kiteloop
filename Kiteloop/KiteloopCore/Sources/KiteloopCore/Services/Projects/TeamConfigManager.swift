import Foundation
import KiteloopAgents
import KiteloopFoundation
import KiteloopSettings

package struct TeamConfigManager {
    package let project: KiteloopProject

    package func saveTeam(_ templates: [AgentTemplate]) throws {
        try project.ensureKiteloopDirectory()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(templates)
        try AtomicFileWriter.write(data, to: project.teamConfigURL)
    }

    package func hasCustomConfig() -> Bool {
        FileManager.default.fileExists(atPath: project.teamConfigURL.path(percentEncoded: false))
    }

    /// The memberwise init, spelled out: a `package` type's synthesised one is
    /// internal to the package, and the app constructs this.
    package init(project: KiteloopProject) {
        self.project = project
    }
}
