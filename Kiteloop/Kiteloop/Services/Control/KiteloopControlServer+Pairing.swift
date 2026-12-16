import Foundation
import KiteloopCore
import os.log

/// Pairing and scoped tokens in the control API: which handler answers each route.
@MainActor
struct PairingEndpoints {
    let server: KiteloopControlServer

    func answer(_ route: ControlRoute, _ req: HTTPServer.Request) async -> HTTPServer.Response {
        switch route {
        case .claimPairingCode: return await server.claimPairingCode(req)
        default: return tokens(route, req)
        }
    }

    /// `/v1/tokens…`: list, mint and revoke scoped tokens. Reached only with
    /// the control token — `ControlAccess.refusal` has turned every other away.
    private func tokens(_ route: ControlRoute, _ req: HTTPServer.Request) -> HTTPServer.Response {
        guard let scopedTokens = server.scopedTokens else {
            return .error("This Kiteloop keeps no scoped tokens", status: 503)
        }
        switch route {
        case .listTokens:
            return .json(["tokens": scopedTokens.tokens.map(KiteloopControlServer.scopedTokenJSON)])
        case .mintToken:
            return server.mintToken(body: req.body, in: scopedTokens)
        case .revokeToken(let id):
            guard let uuid = UUID(uuidString: id), scopedTokens.revoke(uuid) else {
                return .error("No scoped token has the id \(id)", status: 404)
            }
            return .json(["revoked": true])
        default:
            return KiteloopControlServer.notThisArea(route)
        }
    }
}

/// Pairing a phone, and the scoped tokens a caller is known by.
extension KiteloopControlServer {
    /// A one-time code for the pairing QR; nil when this server keeps no
    /// device tokens. Nothing is paired until a phone claims it.
    func offerPairingCode() -> String? {
        deviceTokens?.offer()
    }

    /// Takes a code off offer — the pairing sheet closing.
    func withdrawPairingCode(_ code: String) {
        deviceTokens?.withdraw(code: code)
        pairingRequests.withdraw(code: code)
        pairingClaims[code] = nil
    }

    /// The person's answer, on the pairing sheet, to the device waiting on `code`.
    func answerPairingRequest(code: String, allow: Bool) {
        pairingRequests.answer(code: code, allow: allow)
    }

    /// `POST /v1/pair`: a code on offer, traded once for the phone's own token
    /// — after the person allows the device on the sheet showing the code.
    /// The route takes no bearer token, so the code is all a caller needs to
    /// ask; it is the person's answer that issues the token.
    func claimPairingCode(_ req: HTTPServer.Request) async -> HTTPServer.Response {
        let json = Self.jsonBody(req.body)
        guard let code = json["code"] as? String, !code.isEmpty else {
            return .error("Body must include the pairing \"code\"", status: 400)
        }
        guard let deviceTokens else { return .error("This Mac keeps no paired phones", status: 404) }
        guard deviceTokens.isOnOffer(code: code) else { return Self.pairingCodeNotOnOffer }
        let sent = (json["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let name = sent.isEmpty ? "Paired \(Date.now.formatted(date: .abbreviated, time: .shortened))" : sent
        let request = PairingRequest(code: code, name: name)
        let requests = pairingRequests
        req.whenClientGone? { Task { @MainActor in requests.callerLeft(request) } }
        return pairingAnswer(to: request, await requests.outcome(of: request), deviceTokens)
    }

    private static let pairingCodeNotOnOffer = HTTPServer.Response.error(
        "That pairing code is not on offer — show a new one on the Mac", status: 403)

    /// What the device is told once its request is over. Only `.allowed`
    /// uses the code up and issues a token.
    private func pairingAnswer(to request: PairingRequest, _ outcome: PairingRequests.Outcome,
                               _ deviceTokens: ControlDeviceTokens) -> HTTPServer.Response {
        switch outcome {
        case .allowed:
            guard let (token, device) = deviceTokens.claim(code: request.code, name: request.name) else {
                return Self.pairingCodeNotOnOffer
            }
            pairingClaims[request.code] = device.name
            return .json(["token": token, "device": device.id.uuidString])
        case .declined:
            return .error("Pairing was declined on the Mac", status: 403)
        case .withdrawn:
            return .error("The pairing sheet on the Mac was closed — show a new code and scan it", status: 403)
        case .callerGone:
            return .error("the caller hung up before the person answered; nothing was paired", status: 500)
        case .contested:
            // The code answers to one device; it is spent without pairing either.
            deviceTokens.withdraw(code: request.code)
            return .error("More than one device sent this pairing code, so it was withdrawn — "
                          + "show a new one on the Mac", status: 409)
        }
    }

    func revokePhone(_ id: UUID) {
        deviceTokens?.revoke(id)
    }

    /// The paired phone a request's bearer token belongs to, if it is one.
    func pairedDevice(_ req: HTTPServer.Request) -> ControlDevice? {
        guard let header = req.header("Authorization"), header.hasPrefix("Bearer ") else { return nil }
        return deviceTokens?.device(for: String(header.dropFirst("Bearer ".count)))
    }

    /// The scoped token a request's bearer token is, if it is one.
    func scopedToken(_ req: HTTPServer.Request) -> ControlScopedToken? {
        guard let header = req.header("Authorization"), header.hasPrefix("Bearer ") else { return nil }
        return scopedTokens?.token(for: String(header.dropFirst("Bearer ".count)))
    }

    /// `POST /v1/tokens`: `{name, scope}`, answered with the token this once.
    func mintToken(body: Data, in store: ControlScopedTokens) -> HTTPServer.Response {
        let json = Self.jsonBody(body)
        let name = (json["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !name.isEmpty else { return .error("Body must include the token's \"name\"", status: 400) }
        guard let scope = (json["scope"] as? String).flatMap(ControlScope.init(rawValue:)) else {
            return .error("\"scope\" must be read, operate or configure", status: 400)
        }
        let (token, entry) = store.mint(name: name, scope: scope)
        var answer = Self.scopedTokenJSON(entry)
        answer["token"] = token
        return .json(answer)
    }

    /// A scoped token as the API shows it — never the token or its hash.
    static func scopedTokenJSON(_ entry: ControlScopedToken) -> [String: Any] {
        ["id": entry.id.uuidString, "name": entry.name, "scope": entry.scope.rawValue,
         "createdAt": iso.string(from: entry.createdAt)]
    }

    /// Which of the API's credentials, if any, this request carries.
    enum AuthScope: Equatable {
        /// The full control token — every endpoint.
        case full
        /// A paired phone's own token — every endpoint, as the full token.
        case paired
        /// The operator-scoped token — every endpoint except a human gate.
        case operatorScoped
        /// A token minted over `/v1/tokens` — the routes its scope includes,
        /// never a human gate or `/v1/tokens` itself.
        case scoped(ControlScope)
        /// No valid credential.
        case none

        /// The credential as `ControlAccess` judges it, or nil for none.
        var credential: ControlCredential? {
            switch self {
            case .full: return .full
            case .paired: return .paired
            case .operatorScoped: return .operatorToken
            case .scoped(let held): return .scoped(held)
            case .none: return nil
            }
        }
    }

    func authScope(_ req: HTTPServer.Request) -> AuthScope {
        // No token yet means no request is accepted, a paired phone's included.
        guard let token, let header = req.header("Authorization") else { return .none }
        // Exact, full-string comparison against both credentials; localhost-scoped
        // so timing isn't a real threat.
        if header == "Bearer \(token)" { return .full }
        if let operatorToken, header == "Bearer \(operatorToken)" { return .operatorScoped }
        if pairedDevice(req) != nil { return .paired }
        if let scoped = scopedToken(req) { return .scoped(scoped.scope) }
        return .none
    }
}
