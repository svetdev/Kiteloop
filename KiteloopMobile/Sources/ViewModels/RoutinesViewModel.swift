import Foundation
import Observation

/// One project's routines, as the Mac lists them, with the two moves a phone
/// makes: arm or disarm one, and send its prompt now. Writing or rewording a
/// routine stays on the Mac, where its trigger, check and budget are edited.
@Observable @MainActor
final class RoutinesViewModel {
    var project = ""
    var routines: [RoutineInfo] = []
    /// The ledger of the routine whose page is open, newest first.
    var runs: [RoutineRun] = []
    var freshness = RefreshState(interval: 15)
    /// A move that did not take, in the Mac's words.
    var error: String?
    var confirmation: String?
    /// The routine a move is in flight for, so its controls wait.
    var acting: String?

    func refresh(_ client: ControlClient) async {
        freshness.begin()
        do {
            routines = try await listed(client)
            freshness.succeed(at: Date())
        } catch { freshness.fail(error, host: ProjectViewModel.host(of: client.baseURL)) }
    }

    private func listPath(_ client: ControlClient) -> String {
        client.query("/v1/routines", [("project", project)])
    }

    func routine(_ id: String) -> RoutineInfo? { routines.first { $0.id == id } }

    /// The last firings of one routine. A failure leaves what was shown.
    func loadRuns(_ client: ControlClient, routine id: String) async {
        let path = client.query("/v1/routines/runs", [("routine", id), ("limit", "20")])
        if let reply = try? await client.get(path, as: RoutineRunsReply.self) { runs = reply.runs ?? [] }
    }

    /// Arms or disarms a routine by sending it back as the Mac lists it right
    /// now with `armed` changed — read fresh, so an edit made on the Mac since
    /// this screen loaded is not undone by the switch.
    func setArmed(_ client: ControlClient, _ routine: RoutineInfo, armed: Bool) async {
        await act(on: routine) {
            let data = try await client.data(self.listPath(client))
            guard let listed = Self.listedRoutine(routine.id, in: data) else {
                throw ControlClient.ClientError.http(404, #"{"error":"The Mac no longer lists this routine"}"#)
            }
            _ = try await client.put("/v1/routines/\(routine.id)", RoutineInfo.armingBody(listed: listed, armed: armed))
            self.confirmation = armed ? "\(routine.title) is armed" : "\(routine.title) is disarmed"
        }
    }

    /// Sends the routine's prompt now. The Mac answers before the turn ends;
    /// the ledger says how it went.
    func runNow(_ client: ControlClient, _ routine: RoutineInfo) async {
        await act(on: routine) {
            _ = try await client.post("/v1/routines/\(routine.id)/run", [:])
            self.confirmation = "Sent to \(routine.agent ?? "its agent")"
        }
        await loadRuns(client, routine: routine.id)
    }

    private func act(on routine: RoutineInfo, _ move: () async throws -> Void) async {
        acting = routine.id
        defer { acting = nil }
        error = nil
        confirmation = nil
        do {
            try await move()
        } catch { self.error = NowViewModel.refusalText(error) }
    }

    /// The routine with this id out of a `GET /v1/routines` answer, every
    /// field as the Mac sent it.
    nonisolated static func listedRoutine(_ id: String, in data: Data) -> [String: Any]? {
        let reply = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let listed = reply?["routines"] as? [[String: Any]] ?? []
        return listed.first { $0["id"] as? String == id }
    }

    /// Last in the type: lizard reads `get(` as a `get` accessor and would
    /// count whatever follows it into the function that calls it.
    private func listed(_ client: ControlClient) async throws -> [RoutineInfo] {
        try await client.get(listPath(client), as: RoutinesReply.self).routines ?? []
    }
}
