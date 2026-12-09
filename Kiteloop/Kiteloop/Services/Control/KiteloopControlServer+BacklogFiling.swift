import Foundation
import KiteloopCore
import os.log

/// Templates and filing in the control API: which handler answers each route.
@MainActor
struct BacklogFilingEndpoints {
    let server: KiteloopControlServer

    func answer(_ route: ControlRoute, _ req: HTTPServer.Request) async -> HTTPServer.Response {
        switch route {
        case .stampTemplate: return await server.stampTemplate(body: req.body)
        case .fileBacklogItem: return server.fileBacklogItem(body: req.body)
        default: return KiteloopControlServer.notThisArea(route)
        }
    }
}

/// Templates, and filing and grooming a new backlog item.
extension KiteloopControlServer {
    // MARK: - Backlog templates

    /// The recurring processes this project has written down, and what each one
    /// has to be told before it can be stamped.
    ///
    /// A template that doesn't parse is listed with its `error` rather than
    /// omitted: a missing name reads as "no such template" and sends whoever
    /// wrote it looking in the wrong directory. `directories` comes with the list
    /// for the same reason an empty one is otherwise unreadable — it says where
    /// the app looked.
    func listTemplates(project: String?) -> HTTPServer.Response {
        guard let project else { return .error("Missing ?project=", status: 400) }
        guard let entry = registry.entry(forProject: project) else {
            return .error("Project not open in Kiteloop: \(project)", status: 409)
        }
        let backlog = entry.session.backlogViewModel
        let root = entry.session.project.rootURL
        let fileBacked = BacklogTemplateStore.list(backlogURL: backlog.backlogURL, projectRoot: root)
        var seen = Set(fileBacked.map(\.name))
        var templates = fileBacked.map(templateJSON)
        templates += groomingKindTemplates(skippingNamesIn: &seen)
        return .json([
            "directories": BacklogTemplateStore.directories(backlogURL: backlog.backlogURL,
                                                            projectRoot: root)
                .map { $0.path(percentEncoded: false) },
            "templates": templates
        ])
    }

    private func templateJSON(_ entry: BacklogTemplateStore.Entry) -> [String: Any] {
        var out: [String: Any] = [
            "name": entry.name,
            "path": entry.url.path(percentEncoded: false)
        ]
        if let error = entry.error { out["error"] = error }
        guard let template = entry.template else { return out }
        out["description"] = template.description as Any
        out["epic"] = template.epic as Any
        out["items"] = template.items.count
        out["variables"] = variablesJSON(template.variables)
        return out
    }

    /// The three grooming-kind skeletons (`BacklogTemplate.ItemKind`) — Swift
    /// constants, not files under `templates/` — surfaced the same way a
    /// file-backed template is, so hand grooming can find them without the repo
    /// carrying a `templates/bug.md` etc. A file-backed template of the same
    /// name shadows its skeleton, the same rule that already lets a
    /// project-local template shadow a repo one. Has no `path`; carries `kind`
    /// instead so a caller can tell the two apart.
    private func groomingKindTemplates(skippingNamesIn seen: inout Set<String>) -> [[String: Any]] {
        BacklogTemplate.ItemKind.allCases.compactMap { kind -> [String: Any]? in
            guard seen.insert(kind.rawValue).inserted else { return nil }
            let skeleton = kind.skeleton
            return [
                "name": kind.rawValue,
                "kind": true,
                "description": skeleton.description as Any,
                "items": skeleton.items.count,
                "variables": variablesJSON(skeleton.variables)
            ]
        }
    }

    private func variablesJSON(_ variables: [BacklogTemplate.Variable]) -> [[String: Any]] {
        variables.map { variable -> [String: Any] in
            [
                "name": variable.name,
                "description": variable.description as Any,
                "required": variable.required,
                "pattern": variable.pattern as Any
            ]
        }
    }

    /// A step in `stampTemplate` that can either continue with `Value` or
    /// refuse with its own response — the same shape as `BoolField`,
    /// generalised since this endpoint gained more than one such step.
    /// `Result` doesn't fit: its `Failure` must conform to `Error`, and
    /// `HTTPServer.Response` is a plain struct, not one.
    enum StampStep<Value> {
        case value(Value)
        case failure(HTTPServer.Response)
    }

    /// The `variables` object, read as JSON scalars; a number is what
    /// `{"version": 2}` would send, and reading it as "2" is friendlier than a
    /// 400 for a type the template's own pattern is about to judge anyway.
    private static func stampVariables(from json: [String: Any]) -> StampStep<[String: String]> {
        var values: [String: String] = [:]
        for (key, value) in (json["variables"] as? [String: Any]) ?? [:] {
            switch value {
            case let text as String: values[key] = text
            case let number as NSNumber: values[key] = number.stringValue
            default:
                return .failure(.error("Variable \"\(key)\" must be a string", status: 400))
            }
        }
        return .value(values)
    }

    /// The `kind` field, resolved — `nil` when the request left it out, which
    /// runs today's plain gate unchanged.
    private static func stampKind(from json: [String: Any]) -> StampStep<BacklogTemplate.ItemKind?> {
        guard let kindField = json["kind"] as? String else { return .value(nil) }
        guard let resolved = BacklogTemplate.ItemKind(rawValue: kindField) else {
            let known = BacklogTemplate.ItemKind.allCases.map(\.rawValue).joined(separator: ", ")
            return .failure(.error("kind must be one of: \(known)", status: 400))
        }
        return .value(resolved)
    }

    /// Loads the named template and stamps it — the two steps that can each
    /// refuse with their own status, folded into one so the caller reads past
    /// both in a single switch.
    private static func loadAndStamp(
        named name: String, values: [String: String], existingIDs: Set<String>,
        backlogURL: URL?, projectRoot: URL
    ) -> StampStep<(BacklogTemplate, [BacklogTemplate.Drafted])> {
        guard let found = BacklogTemplateStore.load(named: name, backlogURL: backlogURL,
                                                    projectRoot: projectRoot) else {
            return .failure(.error("No template \"\(name)\" in this project", status: 404))
        }
        guard let template = found.template else {
            return .failure(.error(found.error ?? "template \(name) could not be read", status: 422))
        }
        do {
            return .value((template, try template.stamp(values: values, existingIDs: existingIDs)))
        } catch let error as BacklogTemplateError {
            return .failure(.error(error.message, status: 422))
        } catch {
            return .failure(.error(error.localizedDescription, status: 422))
        }
    }

    private static func gatedItemJSON(_ item: BacklogTemplate.GatedItem) -> [String: Any] {
        [
            "id": item.draft.id,
            "title": item.draft.title,
            "status": item.status.rawValue,
            "size": item.draft.size,
            "verify": item.draft.verify,
            "needs": item.draft.needs,
            "gates": item.notes,
            "detail": item.draft.detailMarkdown(notes: item.notes)
        ]
    }

    /// Stamp a template into real items — previewed by default, filed with
    /// `"apply": true`.
    ///
    /// The refusals are the point. A variable that fails its constraint, or an id
    /// already in the backlog, refuses the **whole** stamp with 422 and writes
    /// nothing: half a release checklist is worse than none, because the missing
    /// half is invisible. The collision refusal is also what stops the same
    /// release being filed twice — a stamp is idempotent by refusing, not by
    /// overwriting.
    func stampTemplate(body: Data) async -> HTTPServer.Response {
        guard let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
              let project = json["project"] as? String,
              let name = (json["template"] as? String), !name.isEmpty else {
            return .error("Body must include \"project\" and \"template\"", status: 400)
        }
        guard let entry = registry.entry(forProject: project) else {
            return .error("Project not open in Kiteloop: \(project)", status: 409)
        }
        let options: StampOptions
        switch Self.stampOptions(from: json) {
        case .value(let read): options = read
        case .failure(let response): return response
        }
        let backlog = entry.session.backlogViewModel
        let root = entry.session.project.rootURL
        let existingIDs = Set((backlog.backlogFile?.sections.flatMap(\.items) ?? []).map(\.id))
        switch Self.loadAndStamp(named: name, values: options.values, existingIDs: existingIDs,
                                 backlogURL: backlog.backlogURL, projectRoot: root) {
        case .value(let (template, stamped)):
            return await file(stamped, of: template, options, in: entry)
        case .failure(let response):
            return response
        }
    }

    /// What a stamp request asks for beside its project and template.
    private struct StampOptions {
        var values: [String: String]
        /// False previews; true files the items.
        var apply: Bool
        /// Absent: today's gate, unchanged. Given: this kind's own clause is
        /// checked too, on top of the same two gates every stamp already faces
        /// — the steering lever `BacklogTemplate.ItemKind` exists for, reached
        /// from a hand-groomed stamp rather than only the coordinator's own
        /// drafting.
        var kind: BacklogTemplate.ItemKind?
    }

    /// Reads a stamp's variables, then `apply`, then `kind`, refusing on the
    /// first that is wrong.
    private static func stampOptions(from json: [String: Any]) -> StampStep<StampOptions> {
        var options = StampOptions(values: [:], apply: false, kind: nil)
        switch stampVariables(from: json) {
        case .value(let resolved): options.values = resolved
        case .failure(let response): return .failure(response)
        }
        switch boolField(json, "apply") {
        case .absent: break
        case .invalid(let key): return .failure(invalidBool(key))
        case .value(let value): options.apply = value
        }
        switch stampKind(from: json) {
        case .value(let resolved): options.kind = resolved
        case .failure(let response): return .failure(response)
        }
        return .value(options)
    }

    /// Gates the stamped items against the repository and answers with them —
    /// filed into the backlog first when the request said to apply.
    private func file(_ stamped: [BacklogTemplate.Drafted], of template: BacklogTemplate, _ options: StampOptions,
                      in entry: ControlSessionRegistry.Entry) async -> HTTPServer.Response {
        let backlog = entry.session.backlogViewModel
        let root = entry.session.project.rootURL
        // The same index the coordinator's drafts are grounded against, built off
        // the main actor — it walks the repo, and the orchestrator must not block.
        let (vault, base, companions) = (backlog.vaultURL, entry.autopilot.baseBranch, backlog.projectCompanions)
        let sources = await Task.detached {
            GroundingCheck.Sources.repository(root: root, vault: vault, baseBranch: base, companions: companions)
        }.value
        let gated = options.kind?.gate(stamped, sources: sources) ?? BacklogTemplate.gate(stamped, sources: sources)
        let epic = template.section(in: backlog.backlogFile)

        var payload: [String: Any] = [
            "template": template.name,
            "epic": epic,
            "applied": options.apply,
            "items": gated.map(Self.gatedItemJSON)
        ]
        guard options.apply else { return .json(payload) }

        let failures = BacklogAIEditor.apply(BacklogTemplate.ops(for: gated, epic: epic), to: backlog)
        guard failures.isEmpty else {
            return .error("Stamped \(gated.count - failures.count) of \(gated.count) items: "
                          + failures.joined(separator: "; "), status: 500)
        }
        payload["filed"] = gated.map { $0.draft.id }
        return .json(payload, status: 201)
    }

    /// The model call a grooming pass makes — prompt, project root, system
    /// prompt and what it may read. The app points it at the Backlog Groomer's
    /// one-shot at launch; on a server nobody gave one, `POST /v1/backlog/items`
    /// files without grooming and says so.
    typealias GroomOneShot = @MainActor (_ prompt: String, _ cwd: URL, _ systemPrompt: String,
                                         _ grant: RepoRead.Grant) async throws -> String

    /// What `POST /v1/backlog/items` was asked to file.
    struct ItemFiling {
        let project: String
        let title: String
        let note: String?
        let epic: String
        let groom: Bool
        /// What makes a second sighting the same item; nil files a new item
        /// every time.
        let key: String?
        /// A `flow:job` item's command and its options — the `job` object of
        /// the body. Nil files an item for an agent.
        var job: JobSpec? = nil
    }

    /// `POST /v1/backlog/items`: one new item at `draft`, answered at once and
    /// groomed afterwards when asked.
    func fileBacklogItem(body: Data) -> HTTPServer.Response {
        let filing: ItemFiling
        switch Self.itemFiling(Self.jsonBody(body)) {
        case .value(let read): filing = read
        case .failure(let response): return response
        }
        guard let entry = registry.entry(forProject: filing.project) else {
            return .error("Project not open in Kiteloop: \(filing.project)", status: 409)
        }
        let backlog = entry.session.backlogViewModel
        if let already = Self.alreadyFiled(filing, in: backlog) { return already }
        let id = filing.key.map(QueueRefill.Draft.slug) ?? backlog.itemID(forTitle: filing.title)
        let outcome = Self.file(filing, id: id, in: backlog)
        guard outcome.didFile else { return Self.filingRefusal(outcome, id: id) }
        return .json(["item": id, "epic": filing.epic, "status": BacklogItemStatus.draft.rawValue,
                      "flow": (filing.job == nil ? BacklogFlow.standard : .job).rawValue,
                      "grooming": filing.groom ? startGrooming(id, in: entry) : "not asked"], status: 201)
    }

    private static func itemFiling(_ json: [String: Any]) -> StampStep<ItemFiling> {
        let title = (json["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard let project = json["project"] as? String, !title.isEmpty else {
            return .failure(.error("Body must include \"project\" and a non-empty \"title\"", status: 400))
        }
        guard !title.contains(DefinitionOfReady.fieldSeparator) else {
            return .failure(.error("A title can't contain “\(DefinitionOfReady.fieldSeparator)”, the backlog line's field separator",
                                   status: 400))
        }
        let groom: Bool
        switch boolField(json, "groom") {
        case .absent: groom = false
        case .invalid(let key): return .failure(invalidBool(key))
        case .value(let value): groom = value
        }
        return withJob(json["job"], ItemFiling(project: project, title: title, note: nonEmptyText(json["note"]),
                                               epic: nonEmptyText(json["epic"]) ?? "Inbox", groom: groom,
                                               key: nonEmptyText(json["key"])))
    }

    /// The filing with the body's `job` read into it: `run` required,
    /// `commit` a list of paths, `minFreeGB` a number, `timeout` as a detail
    /// file writes it (`6h`, `90m`). No `job` leaves the filing as it was.
    private static func withJob(_ raw: Any?, _ filing: ItemFiling) -> StampStep<ItemFiling> {
        guard let raw else { return .value(filing) }
        guard let fields = raw as? [String: Any], let run = nonEmptyText(fields["run"]) else {
            return .failure(.error("\"job\" must be an object with a non-empty \"run\"", status: 400))
        }
        let timeout = (fields["timeout"] as? String).flatMap(JobSpec.duration)
        if fields["timeout"] != nil, timeout == nil {
            return .failure(.error("\"job.timeout\" is written like 90m, 6h or 2h30m", status: 400))
        }
        var filed = filing
        filed.job = JobSpec(run: run, commitPaths: (fields["commit"] as? [String]) ?? [],
                            minFreeGB: (fields["minFreeGB"] as? NSNumber)?.doubleValue, timeout: timeout)
        return .value(filed)
    }

    private static func nonEmptyText(_ raw: Any?) -> String? {
        let text = (raw as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return text.isEmpty ? nil : text
    }

    /// Starts the grooming pass behind the answer; says whether it could.
    private func startGrooming(_ id: String, in entry: ControlSessionRegistry.Entry) -> String {
        guard let groomOneShot else { return "unavailable — this Mac has no model runner for grooming" }
        Task { await groomFiledItem(id, in: entry, oneShot: groomOneShot) }
        return "started"
    }

    /// The Mac's Groom pass over a just-filed item, written without its
    /// preview: the item stays at `draft`, so promoting it is still a
    /// person's step. A pass that fails says why in the item's Notes.
    private func groomFiledItem(_ id: String, in entry: ControlSessionRegistry.Entry, oneShot: @escaping GroomOneShot) async {
        let backlog = entry.session.backlogViewModel
        guard let item = backlog.item(withID: id), let file = backlog.backlogFile else { return }
        let root = entry.session.project.rootURL
        let vault = backlog.vaultURL
        let grant = RepoRead.Grant(projectName: root.lastPathComponent, projectPath: root.path(percentEncoded: false))
        let system = BacklogGroomer.personaPrompt + "\n\n" + RepoRead.contract(for: grant)
        let (base, companions) = (entry.autopilot.baseBranch, backlog.projectCompanions)
        let sources = await Task.detached {
            GroundingCheck.Sources.repository(root: root, vault: vault, baseBranch: base, companions: companions)
        }.value
        do {
            let proposal = try await BacklogGroomer.propose(
                item: item, detail: backlog.loadDetail(for: item), backlog: file, sources: sources,
                turns: entry.autopilot.groomingTurnHistory,
                runOneShot: { prompt in try await oneShot(prompt, root, system, grant) })
            if let refusal = backlog.writeGrooming(proposal) {
                Self.noteUnwrittenGrooming(refusal, itemID: id, in: backlog)
            }
        } catch {
            controlLog.error("Grooming \(id, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
            _ = backlog.appendNote(itemID: id, "Grooming filed from the phone failed — \(error.localizedDescription)")
        }
    }
}
