import Foundation

/// Planned action returned by deterministic or optional local LLM intent routing.
public enum IntentPlan: Equatable, Sendable {
    case runMacro(MacroWorkflow)
    case clickHint(AssignedHint)
    case clickMenu(UIElement)
    case multiStepHints([AssignedHint])
}

/// Manages persistent multi-step workflows (Macros), live step recording, and optional local LLM routing.
public final class MacroEngine: @unchecked Sendable {
    private let lock = NSLock()
    private let storageURL: URL?
    private var workflows: [MacroWorkflow] = []
    private var isRecordingActive: Bool = false
    private var recordedSteps: [MacroStep] = []
    private var recordingAppBundleId: String?

    public static var defaultStorageURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config")
        return base.appendingPathComponent("KeyPilot", isDirectory: true)
            .appendingPathComponent("macros.json")
    }

    public init(storageURL: URL? = MacroEngine.defaultStorageURL) {
        self.storageURL = storageURL
        loadFromDisk()
    }

    public static func inMemory() -> MacroEngine {
        MacroEngine(storageURL: nil)
    }

    public var isRecording: Bool {
        lock.lock()
        defer { lock.unlock() }
        return isRecordingActive
    }

    public var recordedStepCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return recordedSteps.count
    }

    public func startRecording(appBundleId: String?) {
        lock.lock()
        isRecordingActive = true
        recordedSteps = []
        recordingAppBundleId = appBundleId
        lock.unlock()
    }

    public func record(step: MacroStep) {
        lock.lock()
        if isRecordingActive {
            recordedSteps.append(step)
        }
        lock.unlock()
    }

    @discardableResult
    public func finishRecording(name: String, triggerPhrase: String) -> MacroWorkflow? {
        lock.lock()
        defer { lock.unlock() }
        guard isRecordingActive else { return nil }
        isRecordingActive = false
        let steps = recordedSteps
        let appId = recordingAppBundleId
        recordedSteps = []
        recordingAppBundleId = nil
        guard !steps.isEmpty else { return nil }

        let wf = MacroWorkflow(
            name: name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "快捷宏 \(workflows.count + 1)" : name,
            triggerPhrase: triggerPhrase.trimmingCharacters(in: .whitespacesAndNewlines),
            appBundleId: appId,
            steps: steps
        )
        workflows.append(wf)
        saveToDiskLocked()
        return wf
    }

    public func cancelRecording() {
        lock.lock()
        isRecordingActive = false
        recordedSteps = []
        recordingAppBundleId = nil
        lock.unlock()
    }

    public func allWorkflows() -> [MacroWorkflow] {
        lock.lock()
        defer { lock.unlock() }
        return workflows.sorted { $0.useCount > $1.useCount }
    }

    public func workflows(forApp bundleId: String) -> [MacroWorkflow] {
        lock.lock()
        defer { lock.unlock() }
        return workflows
            .filter { $0.appBundleId == nil || $0.appBundleId == bundleId }
            .sorted { $0.useCount > $1.useCount }
    }

    public func addWorkflow(_ workflow: MacroWorkflow) {
        lock.lock()
        workflows.append(workflow)
        saveToDiskLocked()
        lock.unlock()
    }

    public func removeWorkflow(id: String) {
        lock.lock()
        workflows.removeAll { $0.id == id }
        saveToDiskLocked()
        lock.unlock()
    }

    public func markExecuted(id: String) {
        lock.lock()
        if let idx = workflows.firstIndex(where: { $0.id == id }) {
            workflows[idx].useCount += 1
            workflows[idx].lastRunAt = Date()
            saveToDiskLocked()
        }
        lock.unlock()
    }

    /// Optional local OpenAI-compatible/Ollama router that maps a natural language phrase
    /// onto either a live menu path or a 1–3 step sequence of visible hint codes.
    public func routeWithLocalLLM(
        instruction: String,
        hints: [AssignedHint],
        menuItems: [UIElement],
        endpoint: String,
        model: String
    ) async -> IntentPlan? {
        guard let url = URL(string: endpoint), !instruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }

        let compactHints = hints.prefix(40).map { "[\($0.code)] \($0.element.displayLabel) (\($0.element.role.rawValue))" }.joined(separator: "\n")
        let compactMenus = menuItems.prefix(30).map { $0.menuPath.joined(separator: " > ") }.joined(separator: "\n")

        let systemPrompt = """
        You are KeyPilot's ultra-fast local UI router. Given a user instruction, visible UI hints, and menu paths, respond ONLY with strict JSON:
        {"type":"hints","codes":["F","D"]} or {"type":"menu","path":["File","Export as PDF..."]} or {"type":"none"}.
        Never invent codes or menu paths not listed.
        """
        let userPrompt = "Instruction: \(instruction)\n\nHints:\n\(compactHints)\n\nMenus:\n\(compactMenus)"

        let payload: [String: Any] = [
            "model": model,
            "temperature": 0.0,
            "max_tokens": 120,
            "messages": [
                ["role": "system", "content": systemPrompt],
                ["role": "user", "content": userPrompt]
            ]
        ]

        guard let body = try? JSONSerialization.data(withJSONObject: payload) else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 3.0
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = body

        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return nil }
            guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let choices = root["choices"] as? [[String: Any]],
                  let message = choices.first?["message"] as? [String: Any],
                  let content = message["content"] as? String else {
                return nil
            }
            return parseLLMDecision(content, hints: hints, menuItems: menuItems)
        } catch {
            return nil
        }
    }

    public func parseLLMDecision(
        _ rawContent: String,
        hints: [AssignedHint],
        menuItems: [UIElement]
    ) -> IntentPlan? {
        guard let start = rawContent.firstIndex(of: "{"),
              let end = rawContent.lastIndex(of: "}") else {
            return nil
        }
        let jsonSlice = String(rawContent[start...end])
        guard let data = jsonSlice.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let kind = obj["type"] as? String else {
            return nil
        }

        if kind == "hints", let codes = obj["codes"] as? [String] {
            let resolved = codes.compactMap { c in
                hints.first(where: { $0.code.caseInsensitiveCompare(c) == .orderedSame })
            }
            guard !resolved.isEmpty else { return nil }
            return resolved.count == 1 ? .clickHint(resolved[0]) : .multiStepHints(resolved)
        }

        if kind == "menu", let path = obj["path"] as? [String], !path.isEmpty {
            if let menu = menuItems.first(where: { $0.menuPath == path }) {
                return .clickMenu(menu)
            }
        }
        return nil
    }

    private func loadFromDisk() {
        guard let url = storageURL, FileManager.default.fileExists(atPath: url.path) else { return }
        do {
            let data = try Data(contentsOf: url)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let decoded = try decoder.decode([MacroWorkflow].self, from: data)
            lock.lock()
            workflows = decoded
            lock.unlock()
        } catch {
            // Non-fatal
        }
    }

    private func saveToDiskLocked() {
        guard let url = storageURL else { return }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(workflows)
            try data.write(to: url, options: .atomic)
        } catch {
            // Non-fatal
        }
    }
}
