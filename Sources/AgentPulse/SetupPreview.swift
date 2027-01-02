import SwiftUI
import PulseCore

/// Example activity never enters the monitor, relay or alert pipeline.
enum GuideExample: CaseIterable {
    case running, input, completed, cleared

    var action: String {
        switch self {
        case .running: "Simulate an input request"
        case .input: "Finish the example task"
        case .completed: "Mark the example as seen"
        case .cleared: "Run the example again"
        }
    }

    var next: Self {
        switch self {
        case .running: .input
        case .input: .completed
        case .completed: .cleared
        case .cleared: .running
        }
    }

    var snapshot: Snapshot {
        var result = Snapshot.examples()
        result.rows.removeAll { $0.source == .codex || $0.phase == .completed }
        result.rows[0].phase = self == .running ? .working : self == .input ? .input : .completed
        if self == .cleared { result.rows.removeFirst() }
        return result
    }
}

struct SetupPreview: View {
    let snapshot: Snapshot
    let loading: Bool
    @State private var example = GuideExample.running
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var live: Bool { !snapshot.rows.isEmpty }
    private var activity: Snapshot { live ? snapshot : example.snapshot }

    private func counter(_ symbol: String?, _ value: Int, _ title: String, _ color: Color) -> some View {
        VStack(spacing: 5) {
            HStack(spacing: 7) {
                if let symbol { Image(systemName: symbol).foregroundStyle(color) }
                else { AgentMark().frame(width: 18, height: 16).foregroundStyle(color) }
                Text(String(value)).monospacedDigit().contentTransition(.numericText())
            }.font(.system(size: 17, weight: .semibold))
            Text(title).font(.callout).foregroundStyle(Color.soft)
        }.frame(maxWidth: .infinity).accessibilityElement(children: .combine)
    }

    var body: some View {
        let sample = activity
        VStack(spacing: 16) {
            ZStack {
                BrandBackdrop()
                VStack(spacing: 12) {
                    HStack(spacing: 7) {
                        PulseMark(onDarkSurface: true)
                        Text("Chimebar").font(.headline)
                        Spacer()
                        Text(live ? "LIVE" : "EXAMPLE")
                            .font(.system(size: 10, weight: .bold)).tracking(0.7)
                            .foregroundStyle(Color.mintPulse)
                    }
                    HStack(spacing: 0) {
                        counter(nil, sample.running, "Running", .mintPulse)
                        counter("hand.raised.fill", sample.input, "Needs input", .amberPulse)
                        counter("checkmark", sample.completed, "Completed", .mintPulse)
                    }.padding(.vertical, 4)
                    Divider().overlay(.white.opacity(0.15))
                    ForEach(sample.rows.prefix(3)) { row in
                        HStack(spacing: 8) {
                            Badge(source: row.source).scaleEffect(0.8).frame(width: 25, height: 24)
                            Text(row.name).font(.system(size: 12, weight: .medium)).lineLimit(1)
                            Spacer(minLength: 4)
                            Text(row.label).font(.system(size: 11, weight: .semibold)).fixedSize()
                                .foregroundStyle(row.phase.group == .attention ? Color.amberPulse :
                                                    row.phase == .working ? .mintPulse : .soft)
                        }
                    }
                }
                .padding(17).frame(width: 372)
                .background(Color.pulseInk.opacity(0.96), in: RoundedRectangle(cornerRadius: 19))
                .overlay(RoundedRectangle(cornerRadius: 19).strokeBorder(.white.opacity(0.19)))
                .shadow(color: .black.opacity(0.38), radius: 12, y: 7)
                .foregroundStyle(.white)
            }
            .frame(height: 266)
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            if live {
                Text(snapshot.rows.count > 3 ? "Showing 3 of \(snapshot.rows.count) sessions. Open the dashboard to see them all." :
                        "Your sessions are ready. Open the dashboard to jump back in.")
                    .foregroundStyle(Color.pulseAccent).frame(height: 29)
            } else if loading {
                Text("Checking this Mac…").foregroundStyle(.secondary).frame(height: 29)
            } else {
                Button {
                    withAnimation(reduceMotion ? nil : .smooth(duration: 0.24)) { example = example.next }
                } label: {
                    Label(example.action, systemImage: example == .cleared ? "arrow.clockwise" : "play.fill")
                }.buttonStyle(PulseAction())
            }
        }
    }
}

struct DisplayChoice: View {
    @ObservedObject var controller: Controller

    private func option(_ style: OverlayStyle, _ title: String) -> some View {
        let hasCamera = controller.housing != nil
        let selected = controller.style == style
        return Button {
            if controller.style != style { controller.chooseStyle(style) }
        } label: {
            VStack(spacing: 8) {
                ZStack(alignment: .top) {
                    BrandBackdrop()
                    HStack(spacing: 6) {
                        Spacer()
                        if style == .menu {
                            AgentMark().frame(width: 11, height: 10)
                            Text("2")
                            Image(systemName: "hand.raised.fill")
                            Text("1")
                            Image(systemName: "checkmark")
                            Text("1")
                        }
                        if style != .docked {
                            Image(systemName: "wifi")
                            Image(systemName: "battery.75percent")
                        }
                    }
                    .font(.system(size: 9, weight: .medium)).padding(.horizontal, 8)
                    .frame(height: 16).background(Color.pulseInk.opacity(0.74))
                    if style == .docked && hasCamera {
                        HStack(spacing: 3) {
                            PulseMark(onDarkSurface: true).scaleEffect(0.50).frame(width: 12, height: 12)
                            Text("2")
                            Spacer()
                            Image(systemName: "hand.raised.fill").foregroundStyle(Color.amberPulse)
                            Text("1")
                        }.font(.system(size: 9, weight: .semibold))
                            .padding(.horizontal, 12).frame(width: 100, height: 17)
                            .background(.black, in: NotchOutline(progress: 0, compactWidth: 100, barHeight: 17))
                    } else if style == .pill || style == .docked {
                        let docked = style == .docked
                        HStack(spacing: 4) {
                            PulseMark(onDarkSurface: true).scaleEffect(0.56).frame(width: 12)
                            Text("2")
                            Image(systemName: "hand.raised.fill").foregroundStyle(Color.amberPulse)
                            Text("1")
                            Image(systemName: "checkmark").foregroundStyle(Color.mintPulse)
                            Text("1")
                        }.font(.system(size: 9, weight: .semibold))
                            .frame(width: docked ? 100 : 88, height: 19)
                            .background {
                                if docked { NotchOutline(progress: 0, compactWidth: 100, barHeight: 19).fill(.black) }
                                else { Capsule().fill(.black.opacity(0.86)) }
                            }
                            .padding(.top, docked ? 0 : 22)
                    }
                }.foregroundStyle(.white).clipShape(RoundedRectangle(cornerRadius: 7)).frame(height: 60)
                    .accessibilityHidden(true)
                HStack(spacing: 5) {
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(selected ? Color.pulseAccent : .secondary)
                    Text(title).fontWeight(.semibold).lineLimit(1)
                }
            }
            .padding(7).padding(.bottom, 2)
            .background(selected ? Color.pulseAccent.opacity(0.06) : .clear, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(selected ? Color.pulseAccent : .secondary.opacity(0.2),
                                                                     lineWidth: selected ? 1.5 : 1))
            .contentShape(Rectangle())
        }.buttonStyle(PressFeedback()).clickable().accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityIdentifier("overlay." + style.rawValue)
    }

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Text("Display").fontWeight(.medium)
                Menu {
                    Button("Follow main display") { controller.chooseDisplay(nil) }
                    Divider()
                    ForEach(controller.screens) { display in
                        Button(display.name) { controller.chooseDisplay(display.id) }
                    }
                } label: {
                    Label(controller.overlay.preferred == nil ? "Follow main display" :
                          controller.display?.name ?? "Main display", systemImage: "display")
                        .lineLimit(1)
                }.menuStyle(.borderlessButton).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 10) {
                option(.docked, "Docked")
                option(.pill, "Floating pill")
                option(.menu, "Menu bar only")
            }
            if controller.style == .docked {
                Text(controller.topAnchor == nil
                     ? "Using a floating pill to keep the menu bar clear on this display."
                     : "Hold Option and move over Chimebar to reveal the menu bar for 10 seconds.")
                    .font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

/// This example only uses sample data. Selecting a style never enables alerts.
struct BannerPreview: View {
    @Binding var style: CompletionBanners
    var enabled: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Completion banner").font(.system(size: 14, weight: .semibold))
                Spacer()
                HStack(spacing: 2) {
                    option(.discreet, "Private", "lock")
                    option(.detailed, "Detailed", "text.alignleft")
                }
                .padding(3).background(Color.primary.opacity(0.06), in: Capsule())
            }
            ZStack {
                BrandBackdrop()
                HStack(spacing: 11) {
                    PulseMark(onDarkSurface: true).padding(8)
                        .background(Color.pulseInk, in: RoundedRectangle(cornerRadius: 10))
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text("T3 Code · Completed").fontWeight(.semibold)
                            Spacer()
                            Text("now").foregroundStyle(.secondary)
                        }
                        if style == .detailed {
                            Text("Build the command palette").fontWeight(.medium)
                            Text("Atlas · Mac Studio").foregroundStyle(.secondary)
                        } else {
                            Text("A session finished. Click to continue.")
                        }
                    }.font(.system(size: 12))
                }
                .padding(14).frame(width: 330)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(.white.opacity(0.24)))
                .shadow(color: .black.opacity(0.24), radius: 10, y: 5)
            }
            .frame(height: 106).clipShape(RoundedRectangle(cornerRadius: 14))
            Text(enabled
                 ? (style == .detailed ? "Shows the session name, project and machine." : "Session names, projects and machines stay hidden.")
                 : "Completion alerts are off. This style applies when you turn them on.")
                .foregroundStyle(.secondary).font(.callout)
        }
    }

    private func option(_ mode: CompletionBanners, _ title: String, _ icon: String) -> some View {
        let active = style == mode
        return Button { style = mode } label: {
            HStack(spacing: 5) {
                Image(systemName: icon).font(.system(size: 11))
                Text(title).font(.system(size: 12, weight: .medium))
            }
            .foregroundStyle(active ? Color.pulseAccent : .secondary)
            .frame(width: 88, height: 26)
            .background(active ? Color(nsColor: .controlBackgroundColor) : .clear, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain).clickable()
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

/// Shared by the guide and the matching settings panes.
struct SetupHeading: View {
    let title: String
    let detail: String

    init(_ title: String, _ detail: String) {
        self.title = title
        self.detail = detail
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.system(size: 20, weight: .semibold)).tracking(-0.5)
                .accessibilityAddTraits(.isHeader)
            Text(detail).font(.system(size: 13)).foregroundStyle(.white.opacity(0.82))
                .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(.white)
        .padding(.leading, 20).padding(.trailing, 166)
        .padding(.vertical, 14).frame(maxWidth: .infinity, minHeight: 80, alignment: .leading)
        .background { BrandBackdrop(artWidth: 192) }
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.white.opacity(0.09)))
    }
}
