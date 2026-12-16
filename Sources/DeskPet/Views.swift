import AppKit
import SwiftUI

struct RootView: View {
    static let outerPadding: CGFloat = 8
    static let drawerWidth: CGFloat = 248

    @Bindable var model: AppModel

    var body: some View {
        VStack(spacing: 6) {
            PetSprite(model: model)

            if model.isExpanded {
                GlassEffectContainer(spacing: 8) {
                    VStack(spacing: 6) {
                        ControlBar(model: model)
                        StatusCard(model: model)
                        if let note = model.voiceNote { VoiceNoteCard(model: model, note: note) }
                        if model.showingMessage { MessageField(model: model) }
                        if model.showingNotifications { NotificationList(model: model) }
                    }
                }
                .transition(.opacity.combined(with: .scale(scale: 0.9, anchor: .top)))
            } else {
                StatusPill(model: model)
                    .transition(.opacity)
            }
        }
        .padding(Self.outerPadding)
        .fixedSize()
        .onGeometryChange(for: CGSize.self) { $0.size } action: { model.contentSizeChanged($0) }
    }
}

// MARK: - Pet

struct PetSprite: View {
    @Bindable var model: AppModel
    @State private var isDragging = false

    var body: some View {
        let mood = model.store.overallMood
        sprite
            .frame(width: model.petSize.width, height: model.petSize.height)
            .contentShape(Rectangle())
            .onTapGesture { model.petTapped() }
            .gesture(
                DragGesture(minimumDistance: 3)
                    .onChanged { _ in
                        isDragging = true
                        model.dragMoved(ended: false)
                    }
                    .onEnded { _ in
                        isDragging = false
                        model.dragMoved(ended: true)
                    }
            )
            .contextMenu { PetMenu(model: model) }
            .help(StatusText.headline(model.store.focused, mood: mood))
            .accessibilityElement()
            .accessibilityLabel("Desk Pet")
            .accessibilityValue(StatusText.headline(model.store.focused, mood: mood))
            .accessibilityHint("Click to show or hide the controls.")
            .accessibilityAddTraits(.isButton)
    }

    @ViewBuilder private var sprite: some View {
        if let sheet = model.sheet {
            let look = model.lookIndex.flatMap { model.animator.isPlayingOneShot ? nil : sheet.look($0) }
            if let image = look ?? sheet.frame(row: model.animator.row, col: model.animator.col) {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
            }
        } else {
            // No sheet yet: a plain glass stand-in until ~/.desk-pet/spritesheet.png exists.
            Image(systemName: "pawprint.fill")
                .font(.system(size: model.petSize.width * 0.34, weight: .semibold))
                .foregroundStyle(model.store.overallMood.color)
                .frame(width: model.petSize.width * 0.72, height: model.petSize.width * 0.72)
                .glassEffect(.regular, in: .circle)
        }
    }
}

// MARK: - Minimal state

struct StatusPill: View {
    @Bindable var model: AppModel
    @State private var isPulsing = false

    var body: some View {
        let mood = model.store.overallMood
        Capsule()
            .fill(mood.color)
            .frame(width: 26, height: 4)
            .opacity(mood.needsYou && isPulsing ? 0.45 : 1)
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .glassEffect(.regular, in: .capsule)
            .contentShape(Capsule())
            .onTapGesture { model.petTapped() }
            .help(StatusText.headline(model.store.focused, mood: mood))
            .accessibilityHidden(true)
            .onAppear { startPulse() }
            .animation(.easeInOut(duration: 0.25), value: mood)
    }

    private func startPulse() {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        withAnimation(.easeInOut(duration: 1.1).repeatForever(autoreverses: true)) { isPulsing = true }
    }
}

// MARK: - Expanded state

struct ControlBar: View {
    @Bindable var model: AppModel

    var body: some View {
        let busy = model.store.focused?.status == "busy"
        let unseen = model.store.unseenCount
        HStack(spacing: 2) {
            BarButton(symbol: "bubble.left.fill", label: "Message Claude", isOn: model.showingMessage) {
                model.toggleMessage()
            }
            .disabled(model.store.focused == nil)
            BarButton(symbol: unseen > 0 ? "bell.badge.fill" : "bell.fill", label: "Notifications", isOn: model.showingNotifications) {
                model.toggleNotifications()
            }
            .overlay(alignment: .topTrailing) {
                if unseen > 0 {
                    Text(unseen > 9 ? "9+" : "\(unseen)")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 3)
                        .frame(minWidth: 13, minHeight: 13)
                        .background(Capsule().fill(Mood.waiting.color))
                        .offset(x: 3, y: -2)
                        .accessibilityHidden(true)
                }
            }
            BarButton(symbol: "stop.fill", label: "Stop what Claude is doing") { model.stop() }
                .disabled(!busy)
            BarButton(symbol: "arrow.up.forward.app.fill", label: "Open Claude") { model.openClaude() }
            if model.voice.isInstalled {
                let live = model.voice.isLive
                BarButton(
                    symbol: live ? "phone.down.fill" : "phone.fill",
                    label: live ? "Hang up" : "Talk to Claude in Claude Duet",
                    tint: live ? Mood.failed.color : nil
                ) { model.toggleCall() }
                if live {
                    let muted = model.isVoiceMuted
                    BarButton(
                        symbol: muted ? "mic.slash.fill" : "mic.fill",
                        label: muted ? "Unmute your mic" : "Mute your mic",
                        isOn: muted
                    ) { model.toggleMute() }
                }
            }
        }
        .padding(.horizontal, 5)
        .padding(.vertical, 3)
        .glassEffect(.regular.interactive(), in: .capsule)
    }
}

struct BarButton: View {
    let symbol: String
    let label: String
    var isOn = false
    var tint: Color?
    let action: () -> Void
    @State private var isHovering = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(isEnabled ? AnyShapeStyle(tint ?? .primary) : AnyShapeStyle(.tertiary))
                .frame(width: 28, height: 24)
                .background(
                    Capsule().fill(.primary.opacity(isOn ? 0.14 : (isHovering && isEnabled ? 0.08 : 0)))
                )
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .help(label)
        .accessibilityLabel(label)
    }
}

struct StatusCard: View {
    @Bindable var model: AppModel
    @State private var isHovering = false

    var body: some View {
        let store = model.store
        let session = store.focused
        let mood = session.map(store.mood) ?? .idle
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Circle().fill(mood.color).frame(width: 7, height: 7)
                Text(session?.title ?? "Desk Pet")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if store.sessions.count > 1 {
                    HStack(spacing: 0) {
                        SessionArrow(symbol: "chevron.left", label: "Previous session") { store.cycleFocus(by: -1) }
                        Text("\((store.sessions.firstIndex { $0.id == session?.id } ?? 0) + 1)/\(store.sessions.count)")
                            .font(.system(size: 9.5).monospacedDigit())
                            .foregroundStyle(.tertiary)
                            .accessibilityHidden(true)
                        SessionArrow(symbol: "chevron.right", label: "Next session") { store.cycleFocus(by: 1) }
                    }
                    .padding(.vertical, -5) // keep the row's height while the targets stay large
                }
            }
            .buttonStyle(.plain)
            .font(.system(size: 9, weight: .bold))

            Text(StatusText.headline(session, mood: mood))
                .font(.system(size: 12, weight: .medium))
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)

            if let detail = StatusText.detail(session, mood: mood, hasSheet: model.sheet != nil) {
                Text(detail)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(width: RootView.drawerWidth - 24, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 16)
                .fill(.primary.opacity(isHovering ? 0.06 : 0))
        )
        .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 16))
        // A click anywhere but the arrows (buttons, which take their own clicks) opens the
        // chat, or starts Claude when no session is open.
        .contentShape(.rect(cornerRadius: 16))
        .onTapGesture { model.openClaude() }
        .onHover { isHovering = $0 }
        .help(session?.link == nil ? "Open Claude" : "Open this chat")
        .accessibilityAction(named: session?.link == nil ? "Open Claude" : "Open this chat") { model.openClaude() }
    }
}

/// Why the voice button couldn't do what you asked, with a way to fix it when there is one.
struct VoiceNoteCard: View {
    @Bindable var model: AppModel
    let note: VoiceNote

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "phone.badge.waveform.fill")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Mood.waiting.color)
                .frame(width: 14)
            VStack(alignment: .leading, spacing: 6) {
                Text(note.text)
                    .font(.system(size: 10.5))
                    .fixedSize(horizontal: false, vertical: true)
                if note.offersSettings {
                    Button("Open Accessibility Settings") { model.openAccessibilitySettings() }
                        .font(.system(size: 10.5, weight: .semibold))
                        .buttonStyle(.plain)
                        .foregroundStyle(Mood.working.color)
                }
            }
            Spacer(minLength: 0)
            Button {
                model.voiceNote = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 18, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Dismiss")
            .accessibilityLabel("Dismiss")
        }
        .frame(width: RootView.drawerWidth - 24, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .glassEffect(.regular, in: .rect(cornerRadius: 16))
    }
}

/// A session switcher arrow with a click target far larger than its small glyph.
struct SessionArrow: View {
    let symbol: String
    let label: String
    let action: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(isHovering ? .primary : .secondary)
                .frame(width: 26, height: 24)
                .background(Capsule().fill(.primary.opacity(isHovering ? 0.1 : 0)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .help(label)
        .accessibilityLabel(label)
    }
}

struct MessageField: View {
    @Bindable var model: AppModel
    @State private var text = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 6) {
            TextField("Message \(model.store.focused?.title ?? "Claude")", text: $text, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .lineLimit(1...4)
                .focused($isFocused)
                .onSubmit(send)
                .onKeyPress(.escape) {
                    model.toggleMessage()
                    return .handled
                }
            Button(action: send) {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.system(size: 17))
                    .foregroundStyle(text.isEmpty ? Color.secondary : Mood.working.color)
            }
            .buttonStyle(.plain)
            .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .accessibilityLabel("Send")
        }
        .frame(width: RootView.drawerWidth - 24)
        .padding(.leading, 12)
        .padding(.trailing, 8)
        .padding(.vertical, 7)
        .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 16))
        .onAppear {
            // The panel has to be the key window before the field can take the cursor,
            // and SwiftUI only applies focus once the field is in that window.
            model.focusForTyping()
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(60))
                isFocused = true
            }
        }
    }

    private func send() {
        model.send(text)
        text = ""
    }
}

struct NotificationList: View {
    @Bindable var model: AppModel

    var body: some View {
        let events = model.store.events
        VStack(alignment: .leading, spacing: 0) {
            if events.isEmpty {
                Text("Nothing yet")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .padding(12)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(events.enumerated()), id: \.offset) { _, item in
                            Button {
                                model.store.focusedId = item.session.id
                                model.open(item.session)
                                model.closeDrawers()
                            } label: {
                                EventRow(session: item.session, event: item.event, showsSession: model.store.sessions.count > 1)
                            }
                            .buttonStyle(EventButtonStyle())
                            .help(item.session.link == nil ? "Open Claude" : "Open this chat")
                        }
                    }
                    .padding(6)
                }
                .frame(maxHeight: 200)
            }
        }
        .frame(width: RootView.drawerWidth, alignment: .leading)
        .glassEffect(.regular, in: .rect(cornerRadius: 16))
    }
}

/// A notification row you can click: a soft highlight on hover and while pressed.
struct EventButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        EventButtonBody(label: configuration.label, isPressed: configuration.isPressed)
    }
}

private struct EventButtonBody: View {
    let label: ButtonStyleConfiguration.Label
    let isPressed: Bool
    @State private var isHovering = false

    var body: some View {
        label
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 6)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 9)
                    .fill(.primary.opacity(isPressed ? 0.14 : isHovering ? 0.08 : 0))
            )
            .contentShape(RoundedRectangle(cornerRadius: 9))
            .onHover { isHovering = $0 }
    }
}

struct EventRow: View {
    let session: SessionSnapshot
    let event: PetEvent
    let showsSession: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon.symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(icon.color)
                .frame(width: 14)
            VStack(alignment: .leading, spacing: 2) {
                Text(event.text)
                    .font(.system(size: 11))
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                Text(caption)
                    .font(.system(size: 9.5))
                    .foregroundStyle(.tertiary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var caption: String {
        let time = RelativeDateTimeFormatter().localizedString(
            for: Date(timeIntervalSince1970: event.at / 1000), relativeTo: .now)
        return showsSession ? "\(session.title), \(time)" : time
    }

    private var icon: (symbol: String, color: Color) {
        switch event.kind {
        case "done": ("checkmark.circle.fill", Mood.done.color)
        case "error": ("exclamationmark.triangle.fill", Mood.failed.color)
        case "permission": ("hand.raised.fill", Mood.waiting.color)
        case "input": ("questionmark.bubble.fill", Mood.waiting.color)
        case "stopped": ("stop.circle.fill", Mood.idle.color)
        default: ("bell.fill", Mood.working.color)
        }
    }
}

// MARK: - Menus and text

/// Switches between the bundled pets, and your own sheet when you have added one.
struct PetPicker: View {
    @Bindable var model: AppModel

    var body: some View {
        // Whatever isn't a bundled name shows what is actually on screen.
        let fallback = Paths.ownSprite == nil ? "Bramble" : ""
        let selection = Binding(
            get: { Paths.bundledPets[model.pet] == nil ? fallback : model.pet },
            set: { model.pet = $0 })
        Picker("Pet", selection: selection) {
            ForEach(Paths.bundledPets.keys.sorted(), id: \.self) { Text($0).tag($0) }
            if Paths.ownSprite != nil { Text("My Own").tag("") }
        }
    }
}

struct PetMenu: View {
    @Bindable var model: AppModel

    var body: some View {
        Button("Hide Pet (Control-Option-P)") { model.hide() }
        Button(model.isExpanded ? "Hide Controls" : "Show Controls") { model.petTapped() }
        PetPicker(model: model)
        Picker("Size", selection: $model.size) {
            ForEach(PetSize.allCases) { Text($0.label).tag($0) }
        }
        Toggle("Chime When It Needs Me", isOn: $model.chime)
        Divider()
        Button("Open Sprite Folder") { model.openSpriteFolder() }
        Button("Quit Desk Pet") { NSApp.terminate(nil) }
    }
}

enum StatusText {
    static func headline(_ s: SessionSnapshot?, mood: Mood) -> String {
        guard let s else { return "No Claude sessions open" }
        switch mood {
        case .waiting:
            switch s.waitingFor {
            case "permission prompt": return "Needs your permission"
            case "input needed": return "Has a question for you"
            default: return "Waiting on you"
            }
        case .working: return s.activity ?? "Working"
        case .done: return "Done, ready for you"
        case .failed: return s.outcome == "refusal" ? "Declined the request" : "Ran into an error"
        case .idle: return "Idle"
        }
    }

    static func detail(_ s: SessionSnapshot?, mood: Mood, hasSheet: Bool) -> String? {
        if !hasSheet { return "Add your sprite sheet at ~/.desk-pet/spritesheet.png" }
        guard let s else { return "Start a Claude Code session and I'll show what it's doing." }
        switch mood {
        case .done, .idle: return s.lastReply
        case .working: return s.lastPrompt.map { "Asked: \($0)" }
        case .waiting, .failed: return nil
        }
    }
}
