import Foundation
import Network

/// Tasks from the phone: the Mac relay (calls and texts to the Jarvis line) posts them here so
/// Jarvis does them on this Mac. Listens on 127.0.0.1 only, and task requests require the token
/// in ~/.config/open-jarvis/jarvis.env (JARVIS_APP_TOKEN). No token means no listener.
///
///     POST /task      {"task", "source": "call"|"text", "id"}  -> {"id", "status", "reply"?, "question"?}
///     GET  /task/<id>                                          -> the same
///     GET  /healthz                                            -> {"ok": true}
///
/// A POST waits up to 12 seconds for the answer, then says "working". Answering a "needs_input"
/// is another POST with the same id. A POST gets a 409 while he is using Jarvis himself: the relay
/// then gives the task to the home chat, so it never lands in his call.
@MainActor
final class LocalServer {
    static let port: UInt16 = 8790
    nonisolated static let tokenName = "JARVIS_APP_TOKEN"
    private static let firstWait: TimeInterval = 12
    private static let giveUpAfter: TimeInterval = 600

    struct Job {
        var id: String
        var task: String
        var source: String
        /// Just what this request said, without the question it answers.
        var request: String
        var status = "working"
        var reply: String?
        var question: String?
        var started = Date()

        var json: [String: Any] {
            var out: [String: Any] = ["id": id, "status": status]
            if let reply { out["reply"] = reply }
            if let question { out["question"] = question }
            return out
        }
    }

    private var listener: NWListener?
    private let token: String
    /// Runs one task on the Mac and calls back once with what Jarvis said, or nil if it failed.
    private let run: (_ task: String, _ source: String, _ done: @escaping (String?) -> Void) -> Void
    private let isBusy: () -> Bool
    private let isPaused: () -> Bool
    private(set) var jobs: [String: Job] = [:]
    private var waiting: [String] = []
    private var running: String?
    private var watchers: [String: [(Job) -> Void]] = [:]

    init(token: String, isBusy: @escaping () -> Bool = { false }, isPaused: @escaping () -> Bool = { Pause.isOn }, run: @escaping (_ task: String, _ source: String, _ done: @escaping (String?) -> Void) -> Void) {
        self.token = token
        self.isBusy = isBusy
        self.isPaused = isPaused
        self.run = run
    }

    func start() {
        guard listener == nil else { return }
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: Self.port)!)
        parameters.allowLocalEndpointReuse = true
        guard let listener = try? NWListener(using: parameters) else { return }
        listener.newConnectionHandler = { [weak self] connection in
            MainActor.assumeIsolated { self?.accept(connection) }
        }
        listener.start(queue: .main)
        self.listener = listener
    }

    func stop() {
        listener?.cancel()
        listener = nil
    }

    // MARK: HTTP

    private func accept(_ connection: NWConnection) {
        connection.start(queue: .main)
        read(connection, buffer: Data())
    }

    private func read(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, done, error in
            MainActor.assumeIsolated {
                guard let self else { return connection.cancel() }
                var buffer = buffer
                if let data { buffer.append(data) }
                if let request = HTTPRequest(buffer) {
                    self.handle(request) { status, body in self.respond(connection, status: status, body: body) }
                } else if done || error != nil || buffer.count > 1_000_000 {
                    connection.cancel()
                } else {
                    self.read(connection, buffer: buffer)
                }
            }
        }
    }

    private func respond(_ connection: NWConnection, status: Int, body: [String: Any]) {
        let data = (try? JSONSerialization.data(withJSONObject: body)) ?? Data("{}".utf8)
        let reason = [200: "OK", 400: "Bad Request", 401: "Unauthorized", 404: "Not Found", 409: "Conflict"][status] ?? "Error"
        var head = "HTTP/1.1 \(status) \(reason)\r\ncontent-type: application/json\r\ncontent-length: \(data.count)\r\nconnection: close\r\n\r\n"
        if status == 401 { head = head.replacingOccurrences(of: "connection: close", with: "connection: close\r\nwww-authenticate: Bearer") }
        connection.send(content: Data(head.utf8) + data, completion: .contentProcessed { _ in connection.cancel() })
    }

    func handle(_ request: HTTPRequest, reply: @escaping (Int, [String: Any]) -> Void) {
        if request.method == "GET", request.path == "/healthz" { return reply(200, ["ok": true]) }
        guard Self.authorized(request.headers["authorization"], token: token) else { return reply(401, ["error": "unauthorized"]) }
        if request.method == "GET", request.path.hasPrefix("/task/") {
            let id = String(request.path.dropFirst(6)).removingPercentEncoding ?? ""
            guard let job = jobs[id] else { return reply(404, ["error": "no such task"]) }
            return reply(200, job.json)
        }
        guard request.method == "POST", request.path == "/task" else { return reply(404, ["error": "not found"]) }
        guard let body = (try? JSONSerialization.jsonObject(with: request.body)) as? [String: Any],
              let task = (body["task"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !task.isEmpty else {
            return reply(400, ["error": "task is required"])
        }
        let id = (body["id"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? UUID().uuidString
        let source = (body["source"] as? String) ?? "call"
        if let old = jobs[id], old.status == "working" { return reply(200, old.json) }
        // The same request again, because its answer got lost on the way: doing it twice could send
        // or buy something twice. The same answer to a second question is not a repeat.
        if let old = jobs[id], old.status == "done" ? old.request == task : old.status == "needs_input" && old.task == task {
            return reply(200, old.json)
        }
        guard !isPaused() else { return reply(409, ["error": "paused: they stopped Jarvis on the Mac"]) }
        guard !isBusy() else { return reply(409, ["error": "busy: they are using Jarvis on the Mac"]) }
        // Same id after a question: the answer goes in as a follow-up. The session that asked is
        // closed by now, so the task itself has to come along.
        var text = task
        if let asked = jobs[id], asked.status == "needs_input" {
            text = "\(asked.task)\nYou already started on this and asked them \"\(asked.question ?? "")\". Their answer: \(task)"
        }
        jobs[id] = Job(id: id, task: text, source: source, request: task)
        prune()
        var answered = false
        let answer: (Job) -> Void = { job in
            guard !answered else { return }
            answered = true
            reply(200, job.json)
        }
        watchers[id, default: []].append(answer)
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.firstWait) { [weak self] in
            guard let job = self?.jobs[id] else { return }
            answer(job)
        }
        waiting.append(id)
        next()
    }

    private func next() {
        guard running == nil, !waiting.isEmpty else { return }
        // "Stop everything" covers what was already in line, not just new requests.
        guard !isPaused() else {
            let stopped = waiting
            waiting = []
            for id in stopped {
                guard var job = jobs[id] else { continue }
                (job.status, job.reply) = ("failed", "Not started: Jarvis is stopped on the Mac.")
                jobs[id] = job
                watchers.removeValue(forKey: id)?.forEach { $0(job) }
            }
            return
        }
        let id = waiting.removeFirst()
        guard let job = jobs[id] else { return next() }
        running = id
        var finished = false
        let finish: (String?) -> Void = { [weak self] said in
            guard let self, !finished else { return }
            finished = true
            self.finish(id, said: said)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.giveUpAfter) { finish(nil) }
        run(job.task, job.source, finish)
    }

    private func finish(_ id: String, said: String?) {
        if running == id { running = nil }
        guard var job = jobs[id] else { return next() }
        (job.status, job.reply, job.question) = Self.outcome(said)
        jobs[id] = job
        watchers.removeValue(forKey: id)?.forEach { $0(job) }
        // Later, because this can be called while the agent is still hanging up.
        DispatchQueue.main.async { [weak self] in self?.next() }
    }

    /// What Jarvis said, as a status: a question means it needs him.
    nonisolated static func outcome(_ said: String?) -> (status: String, reply: String?, question: String?) {
        guard let said else { return ("failed", "That didn't work on the Mac.", nil) }
        let text = said.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasSuffix("?") { return ("needs_input", nil, text) }
        return ("done", text.isEmpty ? "Done." : text, nil)
    }

    nonisolated static func authorized(_ header: String?, token: String) -> Bool {
        guard !token.isEmpty, let header, header.lowercased().hasPrefix("bearer ") else { return false }
        let given = Array(header.dropFirst(7).trimmingCharacters(in: .whitespaces).utf8), wanted = Array(token.utf8)
        guard given.count == wanted.count else { return false }
        return zip(given, wanted).reduce(0) { $0 | ($1.0 ^ $1.1) } == 0
    }

    private func prune() {
        let old = Date().addingTimeInterval(-86400)
        jobs = jobs.filter { $0.value.started > old || $0.value.status == "working" }
    }

    // MARK: Token

    /// Launch and self-check must never enable the relay by writing a credential.
    nonisolated static func token(file: URL = Settings.configFolder.appendingPathComponent("jarvis.env")) -> String? {
        guard let token = Settings.config(tokenName, environment: [:], file: file),
              !token.isEmpty, !token.contains(where: \.isWhitespace) else { return nil }
        return token
    }
}

/// Just enough HTTP/1.1 for the relay: a request line, headers and a body of content-length.
struct HTTPRequest {
    let method: String
    let path: String
    let headers: [String: String]
    let body: Data

    /// Nil until the whole request has arrived.
    init?(_ data: Data) {
        guard let end = data.range(of: Data("\r\n\r\n".utf8)), let head = String(data: data[..<end.lowerBound], encoding: .utf8) else { return nil }
        let lines = head.components(separatedBy: "\r\n")
        let parts = lines.first?.split(separator: " ") ?? []
        guard parts.count >= 2 else { return nil }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        let length = max(0, Int(headers["content-length"] ?? "0") ?? 0)
        let body = data[end.upperBound...]
        guard body.count >= length else { return nil }
        method = String(parts[0]).uppercased()
        path = String(parts[1]).components(separatedBy: "?")[0]
        self.headers = headers
        self.body = Data(body.prefix(length))
    }
}
