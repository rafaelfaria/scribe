import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Per-app behaviour: paste or type, AI formatting and its extra
/// instructions, and which engine to use.
struct StyleView: View {
    @EnvironmentObject var store: Store
    @State private var expanded: UUID?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                PageHeader(title: "Style",
                           subtitle: "Make Scribe behave differently in each app — like typing instead of pasting in a terminal, or Slack-style @mentions.") {
                    Menu {
                        ForEach(runningApps, id: \.bundleIdentifier) { app in
                            Button {
                                add(bundleID: app.bundleIdentifier!, name: app.localizedName ?? "App")
                            } label: {
                                Label {
                                    Text(app.localizedName ?? "")
                                } icon: {
                                    Image(nsImage: resized(app.icon))
                                }
                            }
                        }
                        Divider()
                        Button("Choose an App…", action: chooseApp)
                    } label: {
                        Label("Add app", systemImage: "plus")
                            .font(.body.weight(.semibold)).foregroundStyle(.white)
                            .padding(.horizontal, 16).padding(.vertical, 9)
                            .background(Theme.accentGradient, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    }
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .menuIndicator(.hidden)
                    .fixedSize()
                }

                if store.appRules.isEmpty {
                    Card(padding: 40) {
                        VStack(spacing: 12) {
                            IconTile(symbol: "paintbrush.pointed.fill", size: 48)
                            Text("Every app uses your defaults").font(Theme.display(20))
                            Text("Add an app to give it its own rules. Examples: type in Terminal, write “at Rob” as @Rob in Slack, keep emails formal in Mail.")
                                .foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 480)
                        }
                        .frame(maxWidth: .infinity)
                    }
                } else {
                    VStack(spacing: 10) {
                        ForEach($store.appRules) { $rule in
                            RuleCard(rule: $rule, expanded: expanded == rule.id) {
                                withAnimation(.snappy) { expanded = expanded == rule.id ? nil : rule.id }
                            } delete: {
                                store.appRules.removeAll { $0.id == rule.id }
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 32)
            .padding(.top, 40)
            .padding(.bottom, 32)
            .frame(maxWidth: 860)
            .frame(maxWidth: .infinity)
        }
    }

    private var runningApps: [NSRunningApplication] {
        let existing = Set(store.appRules.map(\.bundleID))
        return NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.bundleIdentifier != nil
                && $0.bundleIdentifier != Bundle.main.bundleIdentifier && !existing.contains($0.bundleIdentifier!) }
            .sorted { ($0.localizedName ?? "") < ($1.localizedName ?? "") }
    }

    private func resized(_ image: NSImage?) -> NSImage {
        let image = (image?.copy() as? NSImage) ?? NSImage()
        image.size = NSSize(width: 16, height: 16)
        return image
    }

    private func add(bundleID: String, name: String) {
        guard !store.appRules.contains(where: { $0.bundleID == bundleID }) else { return }
        var rule = AppRule(bundleID: bundleID, appName: name)
        // Terminals often reject or mangle pasted text from dictation.
        if ["com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable", "com.mitchellh.ghostty"]
            .contains(bundleID) { rule.insertMode = .type }
        store.appRules.insert(rule, at: 0)
        expanded = rule.id
    }

    private func chooseApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        guard panel.runModal() == .OK, let url = panel.url, let bundle = Bundle(url: url),
              let id = bundle.bundleIdentifier else { return }
        let name = FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
        add(bundleID: id, name: name)
    }
}

private struct RuleCard: View {
    @Binding var rule: AppRule
    let expanded: Bool
    let toggle: () -> Void
    let delete: () -> Void

    var body: some View {
        Card(padding: 0) {
            VStack(alignment: .leading, spacing: 0) {
                Button(action: toggle) {
                    HStack(spacing: 12) {
                        AppIcon(bundleID: rule.bundleID, size: 36)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(rule.appName).font(.headline)
                            Text(summary).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.down").rotationEffect(.degrees(expanded ? 180 : 0))
                            .foregroundStyle(.secondary)
                    }
                    .padding(16)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if expanded {
                    Divider()
                    Form {
                        Picker("Insert text by", selection: $rule.insertMode) {
                            Text("Pasting (fast)").tag(InsertMode.paste)
                            Text("Typing (for terminals, games)").tag(InsertMode.type)
                        }
                        Picker("AI formatting", selection: $rule.aiFormatting) {
                            Text("Use default").tag(Bool?.none)
                            Text("On").tag(Bool?.some(true))
                            Text("Off").tag(Bool?.some(false))
                        }
                        Picker("Engine", selection: $rule.engine) {
                            Text("Use default").tag(EngineKind?.none)
                            ForEach(EngineKind.allCases) { Text($0.label).tag(EngineKind?.some($0)) }
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Extra AI instructions for \(rule.appName)")
                            TextField("e.g. Write “at Name” as @Name. Keep it casual, no full stop at the end.",
                                      text: $rule.instructions, axis: .vertical)
                                .lineLimit(2...5)
                                .textFieldStyle(.roundedBorder)
                            Text("Used when AI formatting is on.").font(.caption).foregroundStyle(.secondary)
                        }
                        HStack {
                            Spacer()
                            Button("Remove \(rule.appName)", role: .destructive, action: delete)
                        }
                    }
                    .formStyle(.columns)
                    .padding(16)
                }
            }
        }
    }

    private var summary: String {
        var parts = [rule.insertMode == .type ? "Types text" : "Pastes text"]
        if let ai = rule.aiFormatting { parts.append(ai ? "AI on" : "AI off") }
        if let engine = rule.engine { parts.append(engine.label) }
        if !rule.instructions.isEmpty { parts.append("Custom instructions") }
        return parts.joined(separator: " · ")
    }
}
