import FilletCore
import SwiftUI

/// The What's New notice: what's new with a picture, a way to try it and the page of the guide, and
/// under it, always in view, the choice never to show it again. A sheet on the iPad's launch screen,
/// a window on the Mac.
struct WhatsNewView: View {
    let items: [WhatsNewItem]
    @Binding var neverShows: Bool
    /// The command that sets `fillet` up, where this copy has it (Mac).
    var setupCommand: String?
    /// Opens a copy of an example (its file's name) as a new design.
    let openExample: (String) -> Void
    let close: () -> Void

    var body: some View {
        #if os(iOS)
        NavigationStack {
            ScrollView { list }
                .scrollBounceBehavior(.basedOnSize)
                .background(Theme.panel)
                .safeAreaInset(edge: .bottom, spacing: 0) { footer }
                .navigationTitle("What’s New")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        // Not over the document browser: it runs in another process, which gets the
                        // keys (iPadOS 27).
                        Button("Close", action: close).keyboardShortcut(.cancelAction)
                    }
                }
        }
        .presentationSizing(.form)
        #else
        VStack(spacing: 0) {
            ScrollView {
                list.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { listHeight = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: min(listHeight, 560))
            footer
        }
        .frame(width: 640)
        .background(Theme.panel)
        .background { returnKey }
        #endif
    }

    #if os(iOS)
    @Environment(\.dynamicTypeSize) private var typeSize
    /// Where it can still be found.
    fileprivate static let stays = "You’ll still find What’s New under More on the launch screen."
    #else
    @State private var listHeight: CGFloat = 400
    #endif

    private var list: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xl) {
            ForEach(items) { item in
                if item.id != items.first?.id { Rectangle().fill(Theme.hairline).frame(height: 1) }
                WhatsNewEntry(item: item, setupCommand: setupCommand, openExample: openExample, close: close)
            }
            #if os(iOS)
            // At the large sizes it would push the items out of the sheet from under the switch.
            if typeSize.isAccessibilitySize {
                Text(Self.stays).font(Theme.caption).foregroundStyle(Theme.inkSecondary).accessibilityHidden(true)
            }
            #endif
        }
        .padding(Theme.Space.xl)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var footer: some View {
        VStack(spacing: 0) {
            Rectangle().fill(Theme.hairline).frame(height: 1)
            #if os(iOS)
            NeverShowAgainSwitch(isOn: $neverShows)
                .padding(.horizontal, Theme.Space.xl)
                .padding(.vertical, Theme.Space.s)
            #else
            HStack(alignment: .center, spacing: Theme.Space.m) {
                Toggle("Never show again", isOn: $neverShows)
                    .toggleStyle(.checkbox)
                    .font(Theme.body).foregroundStyle(Theme.ink)
                    .help("Later versions won’t show what’s new by themselves")
                Text("What’s New stays in the Help menu.").font(Theme.caption).foregroundStyle(Theme.inkSecondary)
                Spacer(minLength: 0)
                Button("Close", action: close)
                    .buttonStyle(PrimaryButtonStyle())
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, Theme.Space.xl)
            .padding(.vertical, Theme.Space.l)
            #endif
        }
        .background(Theme.panel)
    }

    #if os(macOS)
    /// Return closes it as well: a button has one shortcut, and Close has Escape.
    private var returnKey: some View {
        Button("Close", action: close)
            .keyboardShortcut(.defaultAction)
            .opacity(0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
    #endif
}

/// One new thing. The picture sits above the text on the iPad and beside it on the Mac.
private struct WhatsNewEntry: View {
    let item: WhatsNewItem
    let setupCommand: String?
    let openExample: (String) -> Void
    let close: () -> Void

    var body: some View {
        #if os(iOS)
        VStack(alignment: .leading, spacing: Theme.Space.l) {
            WhatsNewPicture(item: item)
            text
        }
        #else
        HStack(alignment: .top, spacing: Theme.Space.l) {
            WhatsNewPicture(item: item).frame(width: 286)
            text
        }
        #endif
    }

    private var text: some View {
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                Text("New in \(item.version.description)".uppercased())
                    .font(Theme.micro).tracking(0.6).foregroundStyle(Theme.inkSecondary)
                    .accessibilityLabel("New in \(item.version.description)")
                Text(item.title).font(Theme.title).foregroundStyle(Theme.ink)
                    .accessibilityAddTraits(.isHeader)
                Text(item.text).font(Theme.body).foregroundStyle(Theme.ink)
                    .fixedSize(horizontal: false, vertical: true)
            }
            // Under each other when the text is too large for one line.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Theme.Space.l) { actions }
                VStack(alignment: .leading, spacing: Theme.Space.s) { actions }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var actions: some View {
        switch item.action {
        case .openExample(let name):
            Button {
                openExample(name)
                close()
            } label: {
                Text("Open an example").padding(.vertical, Theme.Space.xs)
            }
            .buttonStyle(SecondaryButtonStyle())
        case .copySetupCommand:
            #if os(macOS)
            if let setupCommand { CopyCommandButton(command: setupCommand) }
            #endif
        }
        Link(destination: Self.guide.appending(path: "guides/\(item.guide)/")) {
            Text("Read the guide").frame(minHeight: Theme.Metrics.button(touch: Theme.Metrics.prefersTouch))
        }
        .buttonStyle(InlineButtonStyle(tint: Theme.filletInk))
        .accessibilityLabel("Read the guide to \(item.title)")
    }

    /// The user guide (`site/`).
    private static let guide = URL(string: "https://fillet.jsdr.dev")!
}

/// A picture on the icon's engineering paper, ruled like the splash.
private struct WhatsNewPicture: View {
    let item: WhatsNewItem
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Image("WhatsNew/\(item.picture)")
            .resizable()
            .aspectRatio(contentMode: .fit)
            .background {
                Canvas { context, size in
                    let layout = SplashLayout(size: size, drawingWidth: 250, drawingCenter: CGPoint(x: size.width / 2, y: size.height / 2))
                    SplashRenderer(time: SplashTimeline.duration, layout: layout, isDark: colorScheme == .dark).drawGrid(in: context)
                }
                .background(Theme.paper)
            }
            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).strokeBorder(Theme.hairline))
            .accessibilityLabel(item.pictureDescription)
    }
}

#if os(iOS)
/// A switch, like the inspector's options, whose whole row switches it.
private struct NeverShowAgainSwitch: View {
    @Binding var isOn: Bool
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Button { isOn.toggle() } label: {
            HStack(spacing: Theme.Space.m) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Never show again").font(Theme.body.weight(.medium)).foregroundStyle(Theme.ink)
                    if !typeSize.isAccessibilitySize {
                        Text(WhatsNewView.stays).font(Theme.caption).foregroundStyle(Theme.inkSecondary)
                    }
                }
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Toggle("Never show again", isOn: $isOn)
                    .labelsHidden()
                    .tint(Theme.switchOn)
                    .allowsHitTesting(false)
            }
            .frame(minHeight: Theme.Metrics.target(touch: true))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation {
            Toggle("Never show again", isOn: $isOn).accessibilityHint(WhatsNewView.stays)
        }
    }
}
#else
private struct CopyCommandButton: View {
    let command: String
    @State private var copied = false

    var body: some View {
        Button(copied ? "Copied" : "Copy setup command") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(command, forType: .string)
            copied = true
        }
        .buttonStyle(SecondaryButtonStyle())
    }
}

/// The Mac's window, from a launch, the toolbar or Help ▸ What's New.
struct WhatsNewWindow: View {
    static let id = "whats-new"

    @Bindable private var center = WhatsNewCenter.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.newDocument) private var newDocument

    var body: some View {
        WhatsNewView(items: center.shown, neverShows: $center.neverShows, setupCommand: AgentHub.shared.setupCommand,
                     openExample: openExample) { dismiss() }
            .windowMinimizeBehavior(.disabled)
            .onAppear { center.saw() }
    }

    private func openExample(_ name: String) {
        guard let file = WhatsNewCenter.example(name), let model = try? Document(data: Data(contentsOf: file)) else { return }
        newDocument(FilletDocument(model: model))
    }
}

/// Help ▸ What's New
struct WhatsNewButton: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("What’s New") {
            WhatsNewCenter.shared.prepareToOpen(WhatsNewCenter.shared.available)
            openWindow(id: WhatsNewWindow.id)
        }
    }
}

/// In the window toolbar while there's news that didn't come up by itself.
struct WhatsNewToolbarButton: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button {
            WhatsNewCenter.shared.prepareToOpen(WhatsNewCenter.shared.offered)
            openWindow(id: WhatsNewWindow.id)
        } label: {
            Label("What’s New", systemImage: "gift").foregroundStyle(Theme.filletInk)
        }
        .help("See what’s new in this version")
    }
}

extension View {
    /// Brings up What's New next to the empty design a launch starts with, when there's news.
    func showsWhatsNewAtLaunch() -> some View { modifier(WhatsNewAtLaunch()) }
}

private struct WhatsNewAtLaunch: ViewModifier {
    @Environment(\.openWindow) private var openWindow

    func body(content: Content) -> some View {
        content.task { if await WhatsNewCenter.shared.opensAtLaunch() { openWindow(id: WhatsNewWindow.id) } }
    }
}
#endif
