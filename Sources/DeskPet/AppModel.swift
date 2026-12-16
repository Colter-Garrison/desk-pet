import AppKit
import ApplicationServices
import Carbon.HIToolbox
import SwiftUI

enum PetSize: Double, CaseIterable, Identifiable {
    case small = 0.38, medium = 0.5, large = 0.65
    var id: Double { rawValue }
    var label: String {
        switch self {
        case .small: "Small"
        case .medium: "Medium"
        case .large: "Large"
        }
    }
}

@MainActor
@Observable
final class AppModel {
    static let shared = AppModel()

    let store = PetStore()
    let animator = Animator()
    private(set) var sheet: SpriteSheet?
    private(set) var lookIndex: Int?
    private(set) var isVisible = true

    var isExpanded = UserDefaults.standard.bool(forKey: "expanded") {
        didSet {
            UserDefaults.standard.set(isExpanded, forKey: "expanded")
            if !isExpanded { closeDrawers() }
        }
    }
    var size = PetSize(rawValue: UserDefaults.standard.double(forKey: "size")) ?? .medium {
        didSet { UserDefaults.standard.set(size.rawValue, forKey: "size") }
    }
    /// The name of the bundled pet you picked, or empty for your own sheet.
    var pet = UserDefaults.standard.string(forKey: "pet") ?? "" {
        didSet {
            UserDefaults.standard.set(pet, forKey: "pet")
            reloadSheetIfChanged()
        }
    }
    var chime = UserDefaults.standard.object(forKey: "chime") as? Bool ?? true {
        didSet { UserDefaults.standard.set(chime, forKey: "chime") }
    }
    var showingMessage = false
    var showingNotifications = false
    /// Claude Duet's voice chat, read about once a second.
    private(set) var voice = DuetVoiceState()
    /// A short note under the controls when the voice button can't do what you asked.
    var voiceNote: VoiceNote?

    @ObservationIgnored private var panel: PanelController?
    @ObservationIgnored private var sheetURL: URL?
    @ObservationIgnored private var sheetDate: Date?
    @ObservationIgnored private var dragX: CGFloat?
    @ObservationIgnored private var lastMouse = NSPoint.zero
    @ObservationIgnored private var lastMouseMove = Date.distantPast
    @ObservationIgnored private let duet = DuetBridge()
    @ObservationIgnored private var isReadingVoice = false
    /// What the mic button last asked for, for when Duet's call controls can't be read.
    @ObservationIgnored private var mutedByPet = false

    var petSize: CGSize {
        CGSize(width: (192 * size.rawValue).rounded(), height: (208 * size.rawValue).rounded())
    }

    func start() {
        try? FileManager.default.createDirectory(at: Paths.sessions, withIntermediateDirectories: true)
        panel = PanelController(model: self)
        store.onTransition = { [weak self] _, mood in self?.moodChanged(to: mood) }
        store.start()
        reloadSheetIfChanged()
        HotKey.register { [weak self] in self?.toggleVisible() }

        Task { @MainActor [weak self] in
            var ticks = 0
            while let self {
                self.tick()
                ticks += 1
                if ticks % 10 == 0 { self.reloadSheetIfChanged() }
                if ticks % 5 == 0 { self.readVoice() }
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
        panel?.show()
        animator.play(.wave)
    }

    // MARK: Visibility and actions

    func toggleVisible() { isVisible ? hide() : show() }

    func show() {
        isVisible = true
        panel?.show()
        animator.play(.wave)
    }

    func hide() {
        isVisible = false
        closeDrawers()
        panel?.hide()
    }

    func petTapped() {
        store.markSeen(store.focused)
        withAnimation(.spring(duration: 0.32, bounce: 0.18)) { isExpanded.toggle() }
    }

    func toggleMessage() {
        withAnimation(.snappy(duration: 0.22)) {
            showingNotifications = false
            showingMessage.toggle()
        }
    }

    func toggleNotifications() {
        withAnimation(.snappy(duration: 0.22)) {
            showingMessage = false
            showingNotifications.toggle()
        }
        if showingNotifications {
            store.markEventsSeen()
            store.markAllSeen()
        }
    }

    /// Makes the panel take keystrokes without bringing Desk Pet to the front:
    /// the app you were in stays active.
    func focusForTyping() { panel?.makeKey() }

    func closeDrawers() {
        showingMessage = false
        showingNotifications = false
    }

    func send(_ text: String) {
        guard let s = store.focused, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        store.send(["type": "message", "text": text], to: s)
        store.markSeen(s)
        withAnimation(.snappy(duration: 0.22)) { showingMessage = false }
    }

    func stop() {
        guard let s = store.focused else { return }
        store.send(["type": "stop"], to: s)
    }

    /// Opens the focused chat in Claude, or just brings Claude forward when the
    /// session has no link (a terminal session, or an older copy of the mod).
    func openClaude() { open(store.focused) }

    func open(_ session: SessionSnapshot?) {
        store.markSeen(session)
        let ws = NSWorkspace.shared
        if let url = session.flatMap(chatURL) {
            ws.open(url)
        } else if let app = ws.urlForApplication(withBundleIdentifier: "com.anthropic.claudefordesktop") {
            ws.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration())
        }
    }

    /// The Claude desktop app's link to a chat it hosts, built from the `local_` id in the
    /// session's link so only that form of link is ever opened.
    private func chatURL(_ session: SessionSnapshot) -> URL? {
        guard let link = session.link,
              let id = link.range(of: #"local_[A-Za-z0-9-]{1,64}"#, options: .regularExpression)
        else { return nil }
        return URL(string: "claude://claude.ai/epitaxy/\(link[id])")
    }

    // MARK: Claude Duet voice chat

    /// Whether the mic is muted, from Duet when it can be read, else from the last click.
    var isVoiceMuted: Bool { voice.isMuted ?? mutedByPet }

    func toggleCall() {
        guard ensureAccess() else { return }
        voiceNote = nil
        Task { @MainActor in
            do {
                try await duet.toggleCall()
            } catch let error as DuetVoiceError {
                voiceNote = VoiceNote(text: error.message)
            } catch {}
            try? await Task.sleep(for: .milliseconds(400))
            readVoice()
        }
    }

    func toggleMute() {
        guard ensureAccess() else { return }
        voiceNote = nil
        Task { @MainActor in
            do {
                try await duet.toggleMute()
                mutedByPet.toggle()
            } catch let error as DuetVoiceError {
                voiceNote = VoiceNote(text: error.message)
            } catch {}
            try? await Task.sleep(for: .milliseconds(300))
            readVoice()
        }
    }

    func openAccessibilitySettings() {
        DuetBridge.openAccessibilitySettings()
        voiceNote = nil
    }

    /// Asks for Accessibility access the first time, and says why the button can't work without it.
    private func ensureAccess() -> Bool {
        if AXIsProcessTrusted() { return true }
        DuetBridge.askForAccess()
        voiceNote = VoiceNote(
            text: "Desk Pet needs Accessibility access to start, end and mute Claude Duet's voice chat. Turn on Desk Pet in Privacy & Security > Accessibility, then try again.",
            offersSettings: true)
        return false
    }

    private func readVoice() {
        guard !isReadingVoice else { return }
        isReadingVoice = true
        let readMute = isVisible && isExpanded
        Task { @MainActor in
            let state = await duet.refresh(readMute: readMute)
            if state.isLive && !voice.isLive { mutedByPet = false }
            if let muted = state.isMuted { mutedByPet = muted }
            if state.isTrusted, voiceNote?.offersSettings == true { voiceNote = nil }
            if state != voice { voice = state }
            isReadingVoice = false
        }
    }

    func openSpriteFolder() {
        NSWorkspace.shared.open(Paths.root)
    }

    /// Moves the panel with the pointer, walking the pet the way it is being pulled.
    /// Straight up or down keeps the way it was already facing.
    func dragMoved(ended: Bool) {
        panel?.drag(ended: ended)
        let x = NSEvent.mouseLocation.x
        if ended {
            dragX = nil
            animator.walk(nil)
        } else if let last = dragX {
            // A few points of slack so a shaky hand doesn't flip it back and forth.
            guard abs(x - last) >= 3 else { return }
            animator.walk(x > last ? .walkRight : .walkLeft)
            dragX = x
        } else {
            dragX = x
        }
    }

    func contentSizeChanged(_ size: CGSize) {
        panel?.resize(to: size)
    }

    // MARK: Ticks

    private func moodChanged(to mood: Mood) {
        // A hidden pet stays hidden until you show it; the chime and the menu bar paw still tell you.
        switch mood {
        case .done:
            animator.play(.jump)
            if chime { NSSound(named: "Tink")?.play() }
        case .waiting:
            if chime { NSSound(named: "Glass")?.play() }
        case .failed:
            if chime { NSSound(named: "Basso")?.play() }
        case .idle, .working:
            break
        }
    }

    private func tick() {
        let mood = store.overallMood
        animator.setBase(mood.anim)
        lookIndex = mood == .idle ? lookDirection() : nil
    }

    /// Which of the 16 look frames faces the pointer, or nil to play the idle loop.
    private func lookDirection() -> Int? {
        guard isVisible, sheet?.hasLookRows == true, let center = panel?.petCenter else { return nil }
        let mouse = NSEvent.mouseLocation
        if mouse != lastMouse {
            lastMouse = mouse
            lastMouseMove = .now
        }
        // Stop staring a few seconds after the pointer goes still.
        guard Date.now.timeIntervalSince(lastMouseMove) < 4 else { return nil }
        let dx = mouse.x - center.x, dy = mouse.y - center.y
        let distance = hypot(dx, dy)
        guard distance > 70, distance < 900 else { return nil }
        var degrees = atan2(dx, dy) * 180 / .pi
        if degrees < 0 { degrees += 360 }
        return Int((degrees + 11.25) / 22.5) % 16
    }

    private func reloadSheetIfChanged() {
        guard let url = Paths.sprite(for: pet) else {
            sheet = nil
            sheetURL = nil
            sheetDate = nil
            return
        }
        let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        guard sheet == nil || url != sheetURL || date != sheetDate else { return }
        sheetURL = url
        sheetDate = date
        sheet = SpriteSheet(url: url)
    }
}

struct VoiceNote: Equatable {
    var text: String
    var offersSettings = false
}

// MARK: - Panel

/// A borderless panel that floats over every app and Space without taking focus.
final class PetPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class PanelController {
    private let panel: PetPanel
    private let model: AppModel
    /// The top center of the content, in screen points. The pet stays put as the bar opens and closes.
    private var anchor: NSPoint
    private var dragStart: NSPoint?
    private var dragMouseStart = NSPoint.zero
    private var contentSize = CGSize(width: 120, height: 120)

    init(model: AppModel) {
        self.model = model
        let d = UserDefaults.standard
        if d.object(forKey: "anchorX") != nil {
            anchor = NSPoint(x: d.double(forKey: "anchorX"), y: d.double(forKey: "anchorY"))
        } else {
            let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
            anchor = NSPoint(x: screen.maxX - 110, y: screen.minY + 260)
        }

        panel = PetPanel(
            contentRect: NSRect(origin: .zero, size: contentSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.isReleasedWhenClosed = false

        let host = NSHostingView(rootView: RootView(model: model))
        host.sizingOptions = []
        panel.contentView = host
        place()
    }

    var petCenter: NSPoint {
        NSPoint(x: anchor.x, y: anchor.y - RootView.outerPadding - model.petSize.height / 2)
    }

    func show() { panel.orderFrontRegardless() }
    func hide() { panel.orderOut(nil) }
    func makeKey() {
        panel.orderFrontRegardless()
        panel.makeKey()
    }

    func resize(to size: CGSize) {
        guard size.width > 0, size.height > 0, size != contentSize else { return }
        contentSize = size
        place()
    }

    /// Follows the pointer in screen points, which stay steady while the panel moves under it.
    func drag(ended: Bool) {
        let mouse = NSEvent.mouseLocation
        if dragStart == nil {
            dragStart = anchor
            dragMouseStart = mouse
        }
        guard let start = dragStart else { return }
        anchor = NSPoint(x: start.x + mouse.x - dragMouseStart.x, y: start.y + mouse.y - dragMouseStart.y)
        place()
        if ended {
            dragStart = nil
            UserDefaults.standard.set(anchor.x, forKey: "anchorX")
            UserDefaults.standard.set(anchor.y, forKey: "anchorY")
        }
    }

    private func place() {
        var frame = NSRect(
            x: anchor.x - contentSize.width / 2,
            y: anchor.y - contentSize.height,
            width: contentSize.width,
            height: contentSize.height
        )
        let screen = NSScreen.screens.first { $0.frame.contains(anchor) } ?? NSScreen.main
        if let visible = screen?.visibleFrame {
            frame.origin.x = min(max(frame.minX, visible.minX), visible.maxX - frame.width)
            frame.origin.y = min(max(frame.minY, visible.minY), visible.maxY - frame.height)
        }
        panel.setFrame(frame, display: true)
    }
}

// MARK: - Global hotkey (Control-Option-P)

@MainActor
enum HotKey {
    private static var action: (@MainActor () -> Void)?
    private static var ref: EventHotKeyRef?

    static func register(_ handler: @escaping @MainActor () -> Void) {
        action = handler
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
            Task { @MainActor in HotKey.action?() }
            return noErr
        }, 1, &spec, nil, nil)
        let id = EventHotKeyID(signature: OSType(0x4450_4554), id: 1)
        RegisterEventHotKey(UInt32(kVK_ANSI_P), UInt32(controlKey | optionKey), id, GetApplicationEventTarget(), 0, &ref)
    }
}
