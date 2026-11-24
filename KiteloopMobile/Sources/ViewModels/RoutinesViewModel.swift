import Foundation
import Observation

/// One project's routines, as the Mac lists them, with the moves a phone
/// makes: arm or disarm one, send its prompt now, rehearse it, choose when
/// its runs are announced, and take back a follow-up its agent set. Writing
/// or rewording a routine stays on the Mac, where its trigger, check and
/// budget are edited.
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
    /// What the last rehearsal found, for the routine whose page is open.
    var rehearsal: RoutineRehearsal?
    /// The replies kept for this project's digest.
    var digest = RoutineDigestPage()

    /// How far back the digest page looks in the ledger.
    static let digestDepth = 200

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

    /// Changes when the routine's runs are announced, sending it back whole
    /// as arming does.
    func setNotify(_ client: ControlClient, _ routine: RoutineInfo, to choice: RoutineNotify) async {
        await act(on: routine) {
            let data = try await client.data(self.listPath(client))
            guard let listed = Self.listedRoutine(routine.id, in: data) else {
                throw ControlClient.ClientError.http(404, #"{"error":"The Mac no longer lists this routine"}"#)
            }
            let body = RoutineInfo.replacement(listed: listed, setting: "notify", to: choice.rawValue)
            _ = try await client.put("/v1/routines/\(routine.id)", body)
            self.confirmation = "\(routine.title): \(choice.label.lowercased())"
        }
    }

    /// Asks the Mac what the routine would do if its trigger fired now.
    /// Nothing is sent to the agent; the routine's check does run.
    func rehearse(_ client: ControlClient, _ routine: RoutineInfo) async {
        rehearsal = nil
        await act(on: routine) {
            let reply = try await client.post("/v1/routines/\(routine.id)/rehearse", [:], timeout: Self.rehearsalTimeout)
            guard let found = RoutineRehearsal.read(reply) else {
                throw ControlClient.ClientError.http(200, #"{"error":"The Mac answered without a rehearsal"}"#)
            }
            self.rehearsal = found
        }
    }

    /// A rehearsal runs the routine's check, which the Mac lets run until the
    /// routine next falls. The phone waits as long as it waits for anything
    /// on the Mac; a check slower than that is reported as not answered.
    static let rehearsalTimeout = ControlClient.approvalTimeout

    /// Takes back a follow-up before it is sent.
    func cancelFollowUp(_ client: ControlClient, _ routine: RoutineInfo, _ followUp: RoutineFollowUp) async {
        await act(on: routine) {
            _ = try await client.delete("/v1/routines/followups/\(followUp.id)")
            self.confirmation = "Follow-up cancelled"
        }
        await refresh(client)
    }

    /// The replies kept for the digest, out of the ledger's newest lines. A
    /// failure leaves what was shown.
    func loadDigest(_ client: ControlClient) async {
        let path = client.query("/v1/routines/runs", [("limit", String(Self.digestDepth))])
        guard let reply = try? await client.get(path, as: RoutineRunsReply.self) else { return }
        digest = RoutineDigestPage(runs: reply.runs ?? [], routines: routines)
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
