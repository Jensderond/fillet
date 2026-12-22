import FilletAgent
import SwiftUI

/// Over the viewport while an agent designs in this window: "Claude is designing · Fillet · Hat brim".
struct AgentPill: View {
    let agent: String
    let activity: String?

    var body: some View {
        HStack(spacing: Theme.Space.s) {
            Image(systemName: "sparkles")
                .symbolEffect(.pulse, options: .repeating, isActive: activity != nil)
                .foregroundStyle(Theme.fillet)
            Text("\(agent) is designing").font(Theme.body.weight(.semibold)).foregroundStyle(Theme.raised)
            if let activity {
                Text(activity).font(Theme.body).foregroundStyle(Theme.raised.opacity(0.75)).lineLimit(1)
            }
        }
        .padding(.horizontal, Theme.Space.m)
        .padding(.vertical, Theme.Space.s)
        .background(Capsule().fill(Theme.ink.opacity(0.88)))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.updatesFrequently)
    }
}

/// Toolbar button: whether agents may connect, and how to connect one.
struct AgentToolbarButton: View {
    @State private var showing = false
    private var hub: AgentHub { AgentHub.shared }

    var body: some View {
        Button { showing.toggle() } label: {
            Label("Agents", systemImage: hub.isEnabled ? "sparkles" : "sparkle")
        }
        .help(hub.isEnabled ? "Agents can design here — \(hub.statusText)" : "Let AI agents design in Fillet")
        .popover(isPresented: $showing, arrowEdge: .bottom) {
            AgentSettings()
                .frame(width: 380)
                .padding(Theme.Space.l)
        }
    }
}

/// Allow agents, and the details an agent needs to connect.
struct AgentSettings: View {
    @Bindable private var hub = AgentHub.shared
    @State private var copied = false
    @State private var copiedDesktop = false
    #if os(macOS)
    @State private var copiedSetup = false
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            Toggle(isOn: $hub.isEnabled) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Allow agent connections").font(Theme.body.weight(.semibold))
                    Text("AI agents (Claude Code and other MCP clients) can build in the open design while you watch. Every step can be undone.")
                        .font(Theme.caption).foregroundStyle(Theme.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            #if os(macOS)
            // Works with connections off too: agents then build in files, without the window.
            if let setup = hub.setupCommand {
                VStack(alignment: .leading, spacing: Theme.Space.xs) {
                    Text("Set up your agents").font(Theme.caption.weight(.semibold)).foregroundStyle(Theme.inkSecondary)
                    Text("Run this once in Terminal. Claude Code and other agents that use a terminal then know how to design in Fillet, with nothing to add to them.")
                        .font(Theme.caption).foregroundStyle(Theme.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    commandText(setup)
                    Button(copiedSetup ? "Copied" : "Copy setup command") {
                        copy(setup)
                        copiedSetup = true
                    }
                }
            }
            #endif
            if hub.isEnabled {
                Label(hub.statusText, systemImage: hub.isListening ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .font(Theme.caption)
                    .foregroundStyle(hub.isListening ? Theme.ok : Theme.warn)
                VStack(alignment: .leading, spacing: Theme.Space.xs) {
                    Text(claudeCodeTitle).font(Theme.caption.weight(.semibold)).foregroundStyle(Theme.inkSecondary)
                    commandText(hub.claudeCodeCommand)
                    Button(copied ? "Copied" : "Copy command") {
                        copy(hub.claudeCodeCommand)
                        copied = true
                    }
                    #if os(macOS)
                    if let config = hub.claudeDesktopConfig {
                        Text("Connect Claude Desktop").font(Theme.caption.weight(.semibold)).foregroundStyle(Theme.inkSecondary)
                            .padding(.top, Theme.Space.s)
                        Text("Paste it into Claude Desktop's config (Settings ▸ Developer ▸ Edit Config), next to any servers already there, and restart Claude Desktop.")
                            .font(Theme.caption).foregroundStyle(Theme.inkSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Button(copiedDesktop ? "Copied" : "Copy Claude Desktop config") {
                            copy(config)
                            copiedDesktop = true
                        }
                    }
                    #endif
                    #if os(iOS)
                    Text("Run it on a Mac on the same network. Other devices need the token in the command.")
                        .font(Theme.caption).foregroundStyle(Theme.inkSecondary)
                    #endif
                }
            }
        }
    }

    /// Second to the setup command, where there is one.
    private var claudeCodeTitle: String {
        #if os(macOS)
        if hub.setupCommand != nil { return "Or connect Claude Code over MCP" }
        #endif
        return "Connect Claude Code"
    }

    private func commandText(_ command: String) -> some View {
        Text(command)
            .font(Theme.caption.monospaced())
            .textSelection(.enabled)
            .padding(Theme.Space.s)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: Theme.Radius.control).fill(Theme.panel))
    }

    private func copy(_ text: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #else
        UIPasteboard.general.string = text
        #endif
    }
}

extension AgentHub {
    var isListening: Bool { if case .listening = state { true } else { false } }

    var statusText: String {
        switch state {
        case .stopped: "Off"
        case .starting: "Starting…"
        case .listening: clientName != nil ? "\(agentName) connected at \(endpoint)" : "Waiting for agents at \(endpoint)"
        case .failed(let reason): triedSeveralPorts ? "Can't listen: \(reason)" : "Can't listen on port \(port): \(reason)"
        }
    }
}
