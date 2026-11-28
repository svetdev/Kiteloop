import XCTest
import KiteloopTestSupport
@testable import KiteloopCore
@testable import KiteloopAgents
@testable import KiteloopProjects
@testable import KiteloopSettings

/// A project's saved team: `.kiteloop/team.json`.
final class TeamConfigManagerTests: XCTestCase {

    func testAProjectHasNoTeamOfItsOwnUntilOneIsSavedAndTheSavedTeamReadsBack() throws {
        let root = try makeTemporaryDirectory()
        let project = KiteloopProject(rootURL: root)
        let manager = TeamConfigManager(project: project)
        XCTAssertFalse(manager.hasCustomConfig())

        try manager.saveTeam([AgentTemplate.claude])

        XCTAssertTrue(manager.hasCustomConfig())
        let saved = try JSONDecoder().decode([AgentTemplate].self, from: Data(contentsOf: project.teamConfigURL))
        XCTAssertEqual(saved.map(\.id), ["template-claude"])
    }
}
