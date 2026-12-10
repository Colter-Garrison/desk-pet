import AppKit
import SwiftUI

enum Paths {
    static let root = FileManager.default.homeDirectoryForCurrentUser
        .appending(path: ".desk-pet", directoryHint: .isDirectory)
    static let sessions = root.appending(path: "sessions", directoryHint: .isDirectory)
    static let inbox = root.appending(path: "inbox", directoryHint: .isDirectory)

    /// Your own sheet at ~/.desk-pet/spritesheet.png (or .webp), if there is one.
    static var ownSprite: URL? {
        ["spritesheet.png", "spritesheet.webp"]
            .map { root.appending(path: $0) }
            .first { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) }
    }

    /// The pets the app ships with, by name.
    static let bundledPets: [String: URL] = {
        let urls = ["png", "webp"].flatMap {
            Bundle.main.urls(forResourcesWithExtension: $0, subdirectory: "pets") ?? []
        }
        return Dictionary(urls.map { ($0.deletingPathExtension().lastPathComponent, $0) }) { a, _ in a }
    }()

    /// The sheet for the chosen pet. With nothing chosen (or a name the app no longer
    /// has), that is your own sheet if there is one, else Bramble.
    static func sprite(for pet: String) -> URL? {
        bundledPets[pet] ?? ownSprite ?? bundledPets["Bramble"]
    }
}

struct PetEvent: Codable, Hashable {
    var at: Double
    var kind: String
    var text: String
}

/// One Claude Code session, as the desk-pet mod writes it.
struct SessionSnapshot: Codable, Identifiable, Equatable {
    var sessionId: String
    var title: String
    var cwd: String
    var status: String
    var waitingFor: String?
    var activity: String?
    var outcome: String?
    var outcomeAt: Double?
    var lastPrompt: String?
    var lastReply: String?
    var events: [PetEvent]
    var updatedAt: Double
    /// A claude:// link that opens this chat in the Claude desktop app, when it hosts it.
    var link: String?

    var id: String { sessionId }
}

/// What the pet shows, ordered by how much it wants your attention.
enum Mood: Int, Comparable {
    case idle, working, done, failed, waiting

    static func < (a: Mood, b: Mood) -> Bool { a.rawValue < b.rawValue }

    var color: Color {
        switch self {
        case .idle: Color(white: 0.62)
        case .working: Color(red: 0.30, green: 0.56, blue: 1.0)
        case .done: Color(red: 0.25, green: 0.78, blue: 0.42)
        case .failed: Color(red: 0.93, green: 0.36, blue: 0.36)
        case .waiting: Color(red: 1.0, green: 0.68, blue: 0.20)
        }
    }

    var needsYou: Bool { self >= .done }

    var anim: Anim {
        switch self {
        case .idle: .idle
        case .working: .working
        case .done: .review
        case .failed: .failed
        case .waiting: .waiting
        }
    }
}

@MainActor
@Observable
final class PetStore {
    private(set) var sessions: [SessionSnapshot] = []
    var focusedId: String?
    private(set) var eventsSeenAt: Double = UserDefaults.standard.double(forKey: "eventsSeenAt")
    private var seenAt: [String: Double] = [:]
    @ObservationIgnored private var lastMood: [String: Mood] = [:]
    @ObservationIgnored var onTransition: ((SessionSnapshot, Mood) -> Void)?
    @ObservationIgnored private let decoder = JSONDecoder()

    /// A session that has not written for this long is treated as gone.
    private let staleAfterMs: Double = 20_000

    func start() {
        Task { @MainActor [weak self] in
            while let self {
                self.reload()
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }

    func mood(_ s: SessionSnapshot) -> Mood {
        if s.status == "waiting" { return .waiting }
        if s.status == "busy" { return .working }
        if let at = s.outcomeAt, at > (seenAt[s.id] ?? 0) {
            switch s.outcome {
            case "answer": return .done
            case "error", "refusal": return .failed
            default: break
            }
        }
        return .idle
    }

    var overallMood: Mood { sessions.map(mood).max() ?? .idle }

    var focused: SessionSnapshot? {
        if let id = focusedId, let s = sessions.first(where: { $0.id == id }) { return s }
        return sessions.max { (mood($0), $0.updatedAt) < (mood($1), $1.updatedAt) }
    }

    var events: [(session: SessionSnapshot, event: PetEvent)] {
        sessions
            .flatMap { s in s.events.map { (session: s, event: $0) } }
            .sorted { $0.event.at > $1.event.at }
            .prefix(40)
            .map { $0 }
    }

    var unseenCount: Int { events.filter { $0.event.at > eventsSeenAt }.count }

    func markSeen(_ s: SessionSnapshot?) {
        guard let s else { return }
        seenAt[s.id] = Date.now.timeIntervalSince1970 * 1000
        lastMood[s.id] = mood(s)
    }

    func markAllSeen() { sessions.forEach(markSeen) }

    func markEventsSeen() {
        eventsSeenAt = Date.now.timeIntervalSince1970 * 1000
        UserDefaults.standard.set(eventsSeenAt, forKey: "eventsSeenAt")
    }

    func cycleFocus(by step: Int) {
        guard sessions.count > 1, let current = focused,
              let i = sessions.firstIndex(where: { $0.id == current.id }) else { return }
        focusedId = sessions[(i + step + sessions.count) % sessions.count].id
    }

    /// Leaves a command in the session's inbox; the mod picks it up within a second.
    func send(_ command: [String: String], to s: SessionSnapshot) {
        let dir = Paths.inbox.appending(path: s.id, directoryHint: .isDirectory)
        let name = "\(Int(Date.now.timeIntervalSince1970 * 1000))-\(UUID().uuidString)"
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let data = try JSONSerialization.data(withJSONObject: command)
            let tmp = dir.appending(path: "\(name).tmp")
            try data.write(to: tmp)
            try FileManager.default.moveItem(at: tmp, to: dir.appending(path: "\(name).json"))
        } catch {
            NSLog("Desk Pet: could not send command: \(error)")
        }
    }

    private func reload() {
        let fm = FileManager.default
        let now = Date.now.timeIntervalSince1970 * 1000
        let files = (try? fm.contentsOfDirectory(at: Paths.sessions, includingPropertiesForKeys: nil)) ?? []
        var loaded: [SessionSnapshot] = []
        for url in files where url.pathExtension == "json" {
            guard let data = try? Data(contentsOf: url),
                  let snap = try? decoder.decode(SessionSnapshot.self, from: data) else { continue }
            if now - snap.updatedAt > staleAfterMs {
                // A session that crashed leaves its file; clear it out after a day.
                if now - snap.updatedAt > 86_400_000 { try? fm.removeItem(at: url) }
                continue
            }
            loaded.append(snap)
        }
        loaded.sort { $0.title.localizedStandardCompare($1.title) == .orderedAscending }

        for s in loaded {
            let m = mood(s)
            if let before = lastMood[s.id], before != m { onTransition?(s, m) }
            lastMood[s.id] = m
        }
        if loaded != sessions { sessions = loaded }
        if let id = focusedId, !loaded.contains(where: { $0.id == id }) { focusedId = nil }
    }
}
