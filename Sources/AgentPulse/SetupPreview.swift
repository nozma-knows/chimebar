import SwiftUI
import PulseCore

/// No live titles, network requests or navigation in the interactive example.
struct SetupPreview: View {
    @State private var expanded = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let sample: Snapshot = {
        var snapshot = Snapshot.examples()
        snapshot.rows.removeAll { $0.source == .codex }
        return snapshot
    }()

    var body: some View {
        Button {
            withAnimation(reduceMotion ? nil : .smooth(duration: 0.32)) { expanded.toggle() }
        } label: {
            ZStack {
                BrandBackdrop()
                VStack(spacing: 11) {
                    HStack(spacing: 8) {
                        PulseMark(onDarkSurface: true)
                        if expanded {
                            Text("AgentPulse").font(.headline)
                            Spacer()
                            Text("EXAMPLE").font(.system(size: 9, weight: .bold)).tracking(0.5)
                                .foregroundStyle(Color.mintPulse)
                        } else {
                            Text("\(sample.running)")
                            Image(systemName: "hand.raised.fill").foregroundStyle(Color.amberPulse)
                            Text("\(sample.input)")
                            Image(systemName: "checkmark").foregroundStyle(Color.mintPulse)
                            Text("\(sample.completed)")
                        }
                        Image(systemName: expanded ? "chevron.up" : "chevron.down").foregroundStyle(Color.soft)
                    }
                    if expanded {
                        Divider()
                        ForEach(sample.rows) { row in
                            HStack(spacing: 8) {
                                Badge(source: row.source).scaleEffect(0.82).frame(width: 28, height: 28)
                                Text(row.name).font(.system(size: 12, weight: .medium)).lineLimit(1)
                                Spacer()
                                Text(row.label).font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(row.phase == .input ? Color.amberPulse :
                                                        row.phase == .working ? .mintPulse : .soft)
                            }
                        }
                    }
                }
                .padding(.horizontal, 16).padding(.vertical, expanded ? 14 : 9)
                .frame(width: expanded ? 344 : 180)
                .background(Color.pulseInk.opacity(0.96), in: RoundedRectangle(cornerRadius: 19))
                .overlay(RoundedRectangle(cornerRadius: 19).strokeBorder(.white.opacity(0.19)))
                .shadow(color: .black.opacity(0.38), radius: 12, y: 7)
                .foregroundStyle(.white)
            }
            .frame(height: 216)
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressFeedback()).clickable()
        .help(expanded ? "Collapse the example" : "Expand the example")
        .accessibilityLabel(expanded ? "Collapse example dashboard" : "Expand example dashboard")
    }
}

struct DisplayChoice: View {
    @ObservedObject var controller: Controller

    private func option(_ menu: Bool) -> some View {
        let selected = controller.menuOnly == menu
        return Button {
            if !selected { controller.toggleOverlay() }
        } label: {
            VStack(spacing: 8) {
                ZStack(alignment: .top) {
                    BrandBackdrop()
                    HStack(spacing: 6) {
                        Spacer()
                        AgentMark().frame(width: 11, height: 10)
                        Text("2")
                        Image(systemName: "hand.raised.fill")
                        Text("1")
                        Image(systemName: "checkmark")
                        Text("1")
                        Image(systemName: "wifi")
                        Image(systemName: "battery.75percent")
                    }
                    .font(.system(size: 9, weight: .medium)).padding(.horizontal, 8)
                    .frame(height: 16).background(Color.pulseInk.opacity(0.74))
                    if !menu {
                        HStack(spacing: 6) {
                            PulseMark(onDarkSurface: true).scaleEffect(0.65).frame(width: 14)
                            Text("2")
                            Image(systemName: "hand.raised.fill").foregroundStyle(Color.amberPulse)
                            Text("1")
                            Image(systemName: "checkmark").foregroundStyle(Color.mintPulse)
                            Text("1")
                        }.font(.system(size: 10, weight: .semibold)).padding(.horizontal, 11)
                            .frame(height: 22).background(.black.opacity(0.86), in: Capsule()).padding(.top, 20)
                    }
                }.foregroundStyle(.white).clipShape(RoundedRectangle(cornerRadius: 7)).frame(height: 60)
                    .accessibilityHidden(true)
                HStack {
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(selected ? Color.pulseAccent : .secondary)
                    Text(menu ? "Menu bar only" : "Floating pill").fontWeight(.semibold)
                }
            }
            .padding(7).padding(.bottom, 2)
            .background(selected ? Color.pulseAccent.opacity(0.06) : .clear, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(selected ? Color.pulseAccent : .secondary.opacity(0.2),
                                                                     lineWidth: selected ? 1.5 : 1))
            .contentShape(Rectangle())
        }.buttonStyle(PressFeedback()).clickable().accessibilityAddTraits(selected ? .isSelected : [])
    }

    var body: some View {
        HStack(spacing: 12) { option(false); option(true) }
    }
}

/// Changing the example never requests permission or changes the user's banner preference.
struct BannerPreview: View {
    let mode: CompletionBanners
    @State private var example = CompletionBanners.discreet

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Banner preview").font(.headline)
                Spacer()
                Picker("Preview content", selection: $example) {
                    Text("Private").tag(CompletionBanners.discreet)
                    Text("Detailed").tag(CompletionBanners.detailed)
                }.labelsHidden().pickerStyle(.segmented).frame(width: 172)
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
                        if example == .detailed {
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
            .frame(height: 118).clipShape(RoundedRectangle(cornerRadius: 14))
            Text("Only detailed banners include session titles, projects and machine names.")
                .foregroundStyle(.secondary).font(.callout)
        }
        .onChange(of: mode, initial: true) { _, next in
            example = next == .detailed ? .detailed : .discreet
        }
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
