import AppKit
import SwiftUI

/// Scribe's visual language: layered "ink" surfaces with a soft violet glow,
/// one accent taken from the app icon, serif display headings over SF text.
/// Every colour adapts to light and dark mode.
enum Theme {
    static let accent = Color(red: 0.49, green: 0.42, blue: 0.99)
    static let accentDeep = Color(red: 0.24, green: 0.18, blue: 0.60)
    static let success = Color(red: 0.24, green: 0.74, blue: 0.50)
    static let warning = Color(red: 0.96, green: 0.62, blue: 0.20)
    static let danger = Color(red: 0.93, green: 0.36, blue: 0.34)

    static let canvas = dynamic(light: NSColor(red: 0.965, green: 0.961, blue: 0.950, alpha: 1),
                                dark: NSColor(red: 0.078, green: 0.078, blue: 0.094, alpha: 1))
    static let card = dynamic(light: .white, dark: NSColor(red: 0.118, green: 0.118, blue: 0.137, alpha: 1))
    static let raised = dynamic(light: NSColor(red: 0.975, green: 0.972, blue: 0.965, alpha: 1),
                                dark: NSColor(red: 0.155, green: 0.155, blue: 0.180, alpha: 1))
    static let hairline = dynamic(light: NSColor(white: 0, alpha: 0.07), dark: NSColor(white: 1, alpha: 0.07))
    static let fill = dynamic(light: NSColor(white: 0, alpha: 0.045), dark: NSColor(white: 1, alpha: 0.06))
    static let fillStrong = dynamic(light: NSColor(white: 0, alpha: 0.08), dark: NSColor(white: 1, alpha: 0.11))

    static let accentGradient = LinearGradient(
        colors: [Color(red: 0.56, green: 0.48, blue: 1.0), Color(red: 0.27, green: 0.20, blue: 0.66)],
        startPoint: .topLeading, endPoint: .bottomTrailing)

    static func display(_ size: CGFloat) -> Font { .system(size: size, weight: .semibold, design: .serif) }
    static func number(_ size: CGFloat) -> Font { .system(size: size, weight: .semibold, design: .rounded) }

    static let hover = Animation.easeOut(duration: 0.15)
    static let spring = Animation.spring(response: 0.32, dampingFraction: 0.82)

    static func dynamic(light: NSColor, dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        })
    }
}

// MARK: - Backgrounds

/// Canvas with a faint violet glow in the top corner.
struct AmbientBackground: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ZStack {
            Theme.canvas
            RadialGradient(colors: [Theme.accent.opacity(scheme == .dark ? 0.20 : 0.10), .clear],
                           center: .topTrailing, startRadius: 10, endRadius: 520)
            RadialGradient(colors: [Color.blue.opacity(scheme == .dark ? 0.07 : 0.04), .clear],
                           center: .topLeading, startRadius: 10, endRadius: 420)
        }
        .ignoresSafeArea()
    }
}

/// NSVisualEffectView for the translucent sidebar.
struct VisualEffect: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .sidebar

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) { view.material = material }
}

// MARK: - Surfaces

struct Card<Content: View>: View {
    var padding: CGFloat = 18
    var radius: CGFloat = 16
    @ViewBuilder var content: Content
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(Theme.hairline))
            .shadow(color: .black.opacity(scheme == .dark ? 0 : 0.04), radius: 10, y: 3)
    }
}

struct PageHeader<Accessory: View>: View {
    let title: String
    var subtitle: String?
    @ViewBuilder var accessory: Accessory

    var body: some View {
        HStack(alignment: .bottom) {
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(Theme.display(34))
                if let subtitle {
                    Text(subtitle).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 16)
            accessory
        }
        .padding(.bottom, 4)
    }
}

extension PageHeader where Accessory == EmptyView {
    init(title: String, subtitle: String? = nil) {
        self.init(title: title, subtitle: subtitle) { EmptyView() }
    }
}

/// Small uppercase label above a group.
struct Eyebrow: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text.uppercased())
            .font(.system(size: 11, weight: .semibold))
            .tracking(0.8)
            .foregroundStyle(.secondary)
    }
}

/// Rounded tile holding an SF Symbol, used for rows and stats.
struct IconTile: View {
    let symbol: String
    var color: Color = Theme.accent
    var size: CGFloat = 28

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.3, style: .continuous)
            .fill(color.opacity(0.16))
            .frame(width: size, height: size)
            .overlay(Image(systemName: symbol).font(.system(size: size * 0.46, weight: .semibold)).foregroundStyle(color))
    }
}

// MARK: - Settings-style groups

/// A titled card of rows separated by hairlines.
struct SettingsGroup<Content: View>: View {
    var title: String?
    var footer: String?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title { Eyebrow(title).padding(.leading, 4) }
            Card(padding: 0) {
                VStack(spacing: 0) {
                    Group(subviews: content) { rows in
                        ForEach(rows) { row in
                            row
                            if row.id != rows.last?.id {
                                Rectangle().fill(Theme.hairline).frame(height: 1).padding(.leading, 56)
                            }
                        }
                    }
                }
            }
            if let footer {
                Text(footer).font(.caption).foregroundStyle(.secondary).padding(.horizontal, 4)
            }
        }
    }
}

struct SettingsRow<Control: View>: View {
    let symbol: String
    var color: Color = Theme.accent
    let title: String
    var subtitle: String?
    @ViewBuilder var control: Control

    var body: some View {
        HStack(spacing: 14) {
            IconTile(symbol: symbol, color: color)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).fontWeight(.medium)
                if let subtitle {
                    Text(subtitle).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            control
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .frame(minHeight: 52)
    }
}

/// A row with free-form content under an optional title (forms, editors).
struct SettingsBlock<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 10) { content }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Tabs

/// Capsule tabs with a sliding selection.
struct PillTabs<Value: Hashable>: View {
    let options: [Value]
    @Binding var selection: Value
    let label: (Value) -> String
    var badge: ((Value) -> Int?)?
    @Namespace private var namespace

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.self) { option in
                let selected = option == selection
                Button {
                    withAnimation(Theme.spring) { selection = option }
                } label: {
                    HStack(spacing: 6) {
                        Text(label(option))
                        if let count = badge?(option), count > 0 {
                            Text("\(count)").font(.caption2.weight(.semibold)).monospacedDigit()
                                .padding(.horizontal, 5).padding(.vertical, 1)
                                .background(selected ? Color.white.opacity(0.22) : Theme.fillStrong, in: Capsule())
                        }
                    }
                    .font(.callout.weight(.medium))
                    .foregroundStyle(selected ? .white : .secondary)
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background {
                        if selected {
                            Capsule().fill(Theme.accent).matchedGeometryEffect(id: "pill", in: namespace)
                        }
                    }
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(Theme.fill, in: Capsule())
    }
}

// MARK: - Small components

/// Renders a shortcut like a physical key.
struct KeyCap: View {
    let label: String
    var large = false

    var body: some View {
        Text(label)
            .font(large ? .system(size: 30, weight: .semibold, design: .rounded) : .system(size: 12, weight: .semibold, design: .rounded))
            .foregroundStyle(Color.primary)
            .padding(.horizontal, large ? 26 : 7)
            .padding(.vertical, large ? 16 : 2)
            .background(
                RoundedRectangle(cornerRadius: large ? 16 : 6, style: .continuous)
                    .fill(Theme.raised)
                    .shadow(color: .black.opacity(0.22), radius: 0, y: large ? 4 : 1.5))
            .overlay(RoundedRectangle(cornerRadius: large ? 16 : 6, style: .continuous).strokeBorder(Theme.fillStrong))
    }
}

struct Badge: View {
    let text: String
    var color: Color = .secondary
    var symbol: String?

    var body: some View {
        HStack(spacing: 4) {
            if let symbol { Image(systemName: symbol) }
            Text(text)
        }
        .font(.caption.weight(.medium))
        .foregroundStyle(color)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(color.opacity(0.13), in: Capsule())
    }
}

struct StatTile: View {
    let value: String
    let label: String
    let symbol: String
    var color: Color = Theme.accent

    var body: some View {
        Card(padding: 16) {
            VStack(alignment: .leading, spacing: 12) {
                IconTile(symbol: symbol, color: color, size: 26)
                VStack(alignment: .leading, spacing: 2) {
                    Text(value).font(Theme.number(24)).monospacedDigit().contentTransition(.numericText())
                    Text(label).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}

/// Icon button that only shows a background on hover.
struct HoverIconButton: View {
    let symbol: String
    var help: String
    var tint: Color = .secondary
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(hovering && tint == .secondary ? Color.primary : tint)
                .frame(width: 28, height: 28)
                .background(hovering ? Theme.fillStrong : .clear, in: RoundedRectangle(cornerRadius: 8))
                .contentShape(Rectangle())
                .animation(Theme.hover, value: hovering)
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
        .onHover { hovering = $0 }
    }
}

struct PrimaryButtonStyle: ButtonStyle {
    var wide = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
            .frame(maxWidth: wide ? .infinity : nil)
            .background(Theme.accentGradient, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(.white.opacity(0.15)))
            .shadow(color: Theme.accent.opacity(0.35), radius: configuration.isPressed ? 2 : 8, y: 3)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(Theme.hover, value: configuration.isPressed)
            .contentShape(Rectangle())
    }
}

struct SecondaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.medium))
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(configuration.isPressed ? Theme.fillStrong : Theme.fill,
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.hairline))
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(Theme.hover, value: configuration.isPressed)
            .contentShape(Rectangle())
    }
}

/// Search field in a rounded pill.
struct SearchField: View {
    @Binding var text: String
    var prompt = "Search"

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary).font(.callout)
            TextField(prompt, text: $text).textFieldStyle(.plain)
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary) }
                    .buttonStyle(.plain).accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 7)
        .background(Theme.fill, in: Capsule())
        .overlay(Capsule().strokeBorder(Theme.hairline))
    }
}

/// App icon for a bundle identifier, falling back to a generic symbol.
struct AppIcon: View {
    let bundleID: String?
    var size: CGFloat = 28

    var body: some View {
        if let bundleID, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                .resizable().frame(width: size, height: size)
        } else {
            IconTile(symbol: "waveform", size: size)
        }
    }
}

/// Live level bars, used by the bubble and the mic meter.
struct LevelBars: View {
    let levels: [Float]
    var color: Color = .primary
    var maxHeight: CGFloat = 22
    var barWidth: CGFloat = 3

    var body: some View {
        HStack(spacing: barWidth * 0.8) {
            ForEach(Array(levels.enumerated()), id: \.offset) { _, level in
                Capsule()
                    .fill(color)
                    .frame(width: barWidth, height: max(barWidth, CGFloat(level) * maxHeight))
            }
        }
        .frame(height: maxHeight)
        .animation(.easeOut(duration: 0.09), value: levels)
    }
}

/// Slowly drifting bars; decorative backdrop for hero areas.
struct WaveField: View {
    var opacity: Double = 0.22
    var bars = 46

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30)) { context in
            Canvas { ctx, size in
                let t = context.date.timeIntervalSinceReferenceDate
                let width = size.width / CGFloat(bars)
                for i in 0..<bars {
                    let x = CGFloat(i) * width + width / 2
                    let phase = Double(i) * 0.33 + t * 1.2
                    let amplitude = (sin(phase) * 0.5 + 0.5) * (sin(Double(i) * 0.12 + t * 0.4) * 0.35 + 0.65)
                    let h = CGFloat(amplitude) * size.height * 0.6 + 4
                    let rect = CGRect(x: x - 1.5, y: size.height / 2 - h / 2, width: 3, height: h)
                    ctx.fill(Path(roundedRect: rect, cornerRadius: 1.5), with: .color(.white.opacity(opacity)))
                }
            }
        }
    }
}
