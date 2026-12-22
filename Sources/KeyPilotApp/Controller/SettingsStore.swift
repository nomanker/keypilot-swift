import Combine
import Foundation
import KeyPilotCore

/// Persistent observable store for `KeyPilotSettings`.
@MainActor
final class SettingsStore: ObservableObject {
    @Published var settings: KeyPilotSettings {
        didSet {
            save()
            onChange?(settings)
        }
    }

    var onChange: ((KeyPilotSettings) -> Void)?
    private let storageURL: URL

    nonisolated static var defaultStorageURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config")
        return base.appendingPathComponent("KeyPilot", isDirectory: true)
            .appendingPathComponent("settings.json")
    }

    init(storageURL: URL = SettingsStore.defaultStorageURL) {
        self.storageURL = storageURL
        if FileManager.default.fileExists(atPath: storageURL.path),
           let data = try? Data(contentsOf: storageURL),
           let decoded = try? JSONDecoder().decode(KeyPilotSettings.self, from: data) {
            self.settings = decoded
        } else {
            self.settings = .default
        }
    }

    private func save() {
        do {
            try FileManager.default.createDirectory(
                at: storageURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(settings)
            try data.write(to: storageURL, options: .atomic)
        } catch {
            // Non-fatal
        }
    }
}
