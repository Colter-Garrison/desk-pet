import AppKit
import ApplicationServices

/// Claude Duet's voice chat, as Desk Pet last read it from Duet's menus.
struct DuetVoiceState: Equatable, Sendable {
    var isInstalled = false
    var isRunning = false
    /// Whether Desk Pet has Accessibility access, which it needs to reach Duet's menus.
    var isTrusted = false
    var isLive = false
    /// Read from Duet's call controls; nil when Desk Pet can't tell.
    var isMuted: Bool?
}

enum DuetVoiceError: Error, Sendable {
    case notInstalled
    case notReady
    case missingItem(String)

    var message: String {
        switch self {
        case .notInstalled: "Claude Duet isn't installed."
        case .notReady: "Claude Duet didn't open in time. Try again in a moment."
        case .missingItem(let name): "Couldn't find \(name) in Claude Duet's menus."
        }
    }
}

/// Starts, ends and mutes Claude Duet's voice chat by pressing Duet's own menu items
/// through macOS Accessibility. Duet has no other way in: its Shortcuts actions can
/// start a conversation but can't end or mute one, and it has no AppleScript support.
///
/// Menu items are found by their titles in Duet's own strings, in your language, and
/// by their shortcuts (Control-Command-T to talk or end, Control-Command-M to mute)
/// in case a title changes.
actor DuetBridge {
    static let bundleID = "com.anthropic.aibo.macOS"

    private struct Item {
        let element: AXUIElement
        let title: String
        let key: String
        let modifiers: Int
        let isEnabled: Bool
        let mark: String
    }

    private struct Titles {
        var talk: Set<String> = []
        var end: Set<String> = []
        var mute: Set<String> = []
        /// Labels Duet's call controls show while the mic is muted, and while it isn't.
        var showsMuted: Set<String> = []
        var showsUnmuted: Set<String> = []
    }

    private var titles: Titles?
    private var titlesFrom: URL?

    // MARK: Reading

    func refresh(readMute: Bool) -> DuetVoiceState {
        var state = DuetVoiceState()
        guard let appURL = Self.appURL else { return state }
        state.isInstalled = true
        state.isTrusted = AXIsProcessTrusted()
        guard let app = Self.running else { return state }
        state.isRunning = true
        guard state.isTrusted else { return state }

        let titles = titles(for: appURL)
        let ax = Self.element(for: app)
        let items = menuItems(ax)
        state.isLive = isLive(items, titles)
        if state.isLive && readMute {
            state.isMuted = muteMark(items, titles) ?? muteFromWindows(ax, titles)
        }
        return state
    }

    // MARK: Acting

    /// Starts a voice chat, opening Duet first if it isn't running, or ends the one that's on.
    func toggleCall() async throws {
        guard let appURL = Self.appURL else { throw DuetVoiceError.notInstalled }
        let titles = titles(for: appURL)
        let app = try await launchIfNeeded(appURL)
        let ax = Self.element(for: app)

        // Duet fills its menus once it has finished launching; give it a few seconds.
        for _ in 0..<20 {
            let items = menuItems(ax)
            if let item = callItem(items, titles, live: isLive(items, titles)) {
                AXUIElementPerformAction(item.element, "AXPress" as CFString)
                return
            }
            try await Task.sleep(for: .milliseconds(400))
        }
        throw DuetVoiceError.missingItem("Talk with Claude")
    }

    func toggleMute() throws {
        guard let appURL = Self.appURL else { throw DuetVoiceError.notInstalled }
        guard let app = Self.running else { throw DuetVoiceError.notReady }
        let titles = titles(for: appURL)
        let items = menuItems(Self.element(for: app))
        guard let item = muteItem(items, titles), item.isEnabled else {
            throw DuetVoiceError.missingItem("Mute or Unmute Microphone")
        }
        AXUIElementPerformAction(item.element, "AXPress" as CFString)
    }

    private func launchIfNeeded(_ appURL: URL) async throws -> NSRunningApplication {
        if let app = Self.running { return app }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        _ = try? await NSWorkspace.shared.openApplication(at: appURL, configuration: config)
        for _ in 0..<20 {
            if let app = Self.running, app.isFinishedLaunching { return app }
            try await Task.sleep(for: .milliseconds(250))
        }
        throw DuetVoiceError.notReady
    }

    // MARK: Matching menu items

    // Control-Command, as Accessibility reports a menu item's shortcut modifiers.
    private static let controlCommand = 4

    private func isLive(_ items: [Item], _ titles: Titles) -> Bool {
        if items.contains(where: { $0.isEnabled && titles.end.contains($0.title) }) { return true }
        if items.contains(where: { $0.isEnabled && titles.talk.contains($0.title) }) { return false }
        // Neither title matched (Duet renamed them): mute only works during a call.
        return muteItem(items, titles)?.isEnabled ?? false
    }

    private func callItem(_ items: [Item], _ titles: Titles, live: Bool) -> Item? {
        let named = items.first { $0.isEnabled && (live ? titles.end : titles.talk).contains($0.title) }
        return named ?? items.first {
            $0.isEnabled && $0.key.uppercased() == "T" && $0.modifiers == Self.controlCommand
        }
    }

    private func muteItem(_ items: [Item], _ titles: Titles) -> Item? {
        items.first { titles.mute.contains($0.title) }
            ?? items.first { $0.key.uppercased() == "M" && $0.modifiers == Self.controlCommand }
    }

    /// A check mark on the mute item, if Duet puts one there while muted.
    private func muteMark(_ items: [Item], _ titles: Titles) -> Bool? {
        guard let item = muteItem(items, titles), !item.mark.isEmpty else { return nil }
        return true
    }

    /// Looks through Duet's windows for its call controls, whose mute button reads
    /// "Unmute microphone" while muted and "Mute microphone" while not.
    private func muteFromWindows(_ app: AXUIElement, _ titles: Titles) -> Bool? {
        var queue = (Self.value(app, "AXWindows") as? [AXUIElement]) ?? []
        var visited = 0
        while !queue.isEmpty, visited < 2500 {
            let element = queue.removeFirst()
            visited += 1
            for attribute in ["AXHelp", "AXDescription", "AXTitle", "AXValue"] {
                guard let text = Self.value(element, attribute) as? String, !text.isEmpty else { continue }
                if titles.showsMuted.contains(text) { return true }
                if titles.showsUnmuted.contains(text) { return false }
            }
            queue += (Self.value(element, "AXChildren") as? [AXUIElement]) ?? []
        }
        return nil
    }

    /// Every item in Duet's menu bar, and in submenus one level down.
    private func menuItems(_ app: AXUIElement) -> [Item] {
        guard let bar = Self.value(app, "AXMenuBar"), CFGetTypeID(bar) == AXUIElementGetTypeID() else { return [] }
        var items: [Item] = []
        func collect(_ menuOwner: AXUIElement, depth: Int) {
            for menu in (Self.value(menuOwner, "AXChildren") as? [AXUIElement]) ?? [] {
                for element in (Self.value(menu, "AXChildren") as? [AXUIElement]) ?? [] {
                    let title = Self.value(element, "AXTitle") as? String ?? ""
                    if title.isEmpty { continue }
                    items.append(Item(
                        element: element,
                        title: title,
                        key: Self.value(element, "AXMenuItemCmdChar") as? String ?? "",
                        modifiers: (Self.value(element, "AXMenuItemCmdModifiers") as? NSNumber)?.intValue ?? 0,
                        isEnabled: (Self.value(element, "AXEnabled") as? Bool) ?? false,
                        mark: Self.value(element, "AXMenuItemMarkChar") as? String ?? ""))
                    if depth < 1 { collect(element, depth: depth + 1) }
                }
            }
        }
        // The first menu is the app menu: skip it.
        for top in ((Self.value(bar as! AXUIElement, "AXChildren") as? [AXUIElement]) ?? []).dropFirst() {
            collect(top, depth: 0)
        }
        return items
    }

    // MARK: Duet's own strings

    private func titles(for appURL: URL) -> Titles {
        if let titles, titlesFrom == appURL { return titles }
        var t = Titles()
        t.talk = ["Talk with Claude"]
        t.end = ["End Conversation", "End Conversation (Claude Is Using Your Mac)"]
        t.mute = ["Mute or Unmute Microphone"]
        t.showsMuted = ["Unmute microphone", "Unmute microphone (⌃⌘M)", "Unmute", "Muted"]
        t.showsUnmuted = ["Mute microphone", "Mute microphone (⌃⌘M)"]

        let wanted: [String: WritableKeyPath<Titles, Set<String>>] = [
            "aibo_menu_talk": \.talk,
            "aibo_voice_conversation_start": \.talk,
            "aibo_menu_end_conversation": \.end,
            "aibo_menu_end_conversation_claude_uses_the_mac": \.end,
            "aibo_call_menu_end": \.end,
            "aibo_call_menu_mute": \.mute,
            "aibo_voice_conversation_unmute_help_without_key": \.showsMuted,
            "aibo_voice_conversation_unmute_menu_help": \.showsMuted,
            "aibo_voice_small_call_unmute": \.showsMuted,
            "aibo_voice_call_status_muted_desktop": \.showsMuted,
            "aibo_voice_conversation_mute": \.showsUnmuted,
            "aibo_voice_conversation_mute_menu_help": \.showsUnmuted,
        ]
        let resources = appURL.appending(path: "Contents/Resources")
        let bundles = (try? FileManager.default.contentsOfDirectory(at: resources, includingPropertiesForKeys: nil)) ?? []
        for bundle in bundles where bundle.pathExtension == "bundle" {
            let table = bundle.appending(path: "Contents/Resources/Localizable.loctable")
            guard let data = try? Data(contentsOf: table),
                  let byLanguage = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: [String: String]],
                  let language = Bundle.preferredLocalizations(from: Array(byLanguage.keys)).first,
                  let strings = byLanguage[language]
            else { continue }
            for (key, path) in wanted {
                if let text = strings[key] { t[keyPath: path].insert(text) }
            }
        }
        titles = t
        titlesFrom = appURL
        return t
    }

    // MARK: Helpers

    private static var appURL: URL? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
    }

    private static var running: NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first
    }

    private static func element(for app: NSRunningApplication) -> AXUIElement {
        let ax = AXUIElementCreateApplication(app.processIdentifier)
        // Don't let a busy Duet stall the pet.
        AXUIElementSetMessagingTimeout(ax, 1.0)
        return ax
    }

    private static func value(_ element: AXUIElement, _ attribute: String) -> AnyObject? {
        var value: AnyObject?
        return AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success ? value : nil
    }

    /// Shows macOS's own prompt to give Desk Pet Accessibility access.
    nonisolated static func askForAccess() {
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }

    nonisolated static func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }
}
