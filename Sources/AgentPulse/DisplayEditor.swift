import SwiftUI
import PulseCore

extension GroupField {
    var symbol: String {
        switch self {
        case .machine: return "desktopcomputer"
        case .project: return "folder"
        case .source: return "square.stack"
        case .status: return "circle.dotted"
        }
    }
}

struct DisplayEditor: View {
    @ObservedObject var model: Controller
    @GestureState private var moving: Move?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var levels: [GroupField] { model.grouping.levels }
    private let pitch: CGFloat = 30

    private struct Move {
        let index: Int
        let destination: Int
        let offset: CGFloat
    }

    private func move(_ index: Int, by translation: CGFloat) -> Move {
        let offset = min(CGFloat(levels.count - 1 - index) * pitch, max(-CGFloat(index) * pitch, translation))
        return Move(index: index, destination: index + Int((offset / pitch).rounded()), offset: offset)
    }

    private func offset(for index: Int) -> CGFloat {
        guard let moving else { return 0 }
        if index == moving.index { return moving.offset }
        if index > moving.index && index <= moving.destination { return -pitch }
        if index < moving.index && index >= moving.destination { return pitch }
        return 0
    }

    private func level(_ field: GroupField, index: Int) -> some View {
        let dragged = moving?.index == index
        return HStack(spacing: 6) {
            Image(systemName: "line.3.horizontal").font(.system(size: 11, weight: .semibold))
                .foregroundStyle(dragged ? Color.mintPulse : Color.dim)
                .frame(width: 26, height: 28).contentShape(Rectangle()).clickable()
                .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .named("levelStack"))
                    .updating($moving) { value, state, _ in
                        state = move(index, by: value.translation.height)
                    }
                    .onEnded { value in
                        let target = move(index, by: value.translation.height).destination
                        model.editView { $0.move(field, to: target) }
                    })
                .help("Drag to reorder")
                .accessibilityLabel("Move " + field.rawValue)
                .accessibilityAdjustableAction { direction in
                    model.editView { $0.move(field, to: index + (direction == .increment ? 1 : -1)) }
                }
            Button { model.groupingChoices(for: field) } label: {
                HStack(spacing: 8) {
                    Image(systemName: field.symbol).frame(width: 14).foregroundStyle(Color.mintPulse)
                    Text(field.rawValue).fontWeight(.medium)
                    Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)).foregroundStyle(Color.dim)
                    Spacer()
                }.frame(height: 28).contentShape(Rectangle())
            }.clickable().help("Change or move " + field.rawValue)
            Button { model.editView { $0.remove(field) } } label: {
                Image(systemName: "xmark").font(.system(size: 10, weight: .semibold)).foregroundStyle(Color.soft)
                    .frame(width: 28, height: 28).contentShape(Rectangle())
            }.clickable().help("Remove " + field.rawValue).accessibilityLabel("Remove " + field.rawValue)
        }
        .frame(height: 28)
        .background(dragged ? Color(white: 0.24) : .white.opacity(0.055), in: RoundedRectangle(cornerRadius: 7))
        .shadow(color: .black.opacity(dragged ? 0.4 : 0), radius: 5, y: 2)
        .offset(y: offset(for: index))
        .zIndex(dragged ? 1 : 0)
        .animation(reduceMotion || dragged ? nil : .easeOut(duration: 0.14), value: moving?.destination)
    }

    private func check(_ label: String, _ key: WritableKeyPath<SessionGrouping, Bool>) -> some View {
        let on = model.grouping[keyPath: key]
        return Button { model.editView { $0[keyPath: key].toggle() } } label: {
            HStack(spacing: 5) {
                Image(systemName: on ? "checkmark.square.fill" : "square")
                    .font(.system(size: 13)).foregroundStyle(on ? Color.mintPulse : Color.dim)
                Text(label)
            }.frame(height: 24).contentShape(Rectangle())
        }.clickable().accessibilityValue(on ? "On" : "Off")
    }

    var body: some View {
        VStack(spacing: 7) {
            HStack {
                Text("Grouping").fontWeight(.semibold)
                Spacer()
                if !model.grouping.available.isEmpty {
                    Button { model.groupingChoices() } label: {
                        Label("Add grouping", systemImage: "plus").foregroundStyle(Color.mintPulse)
                            .frame(height: 22).contentShape(Rectangle())
                    }.clickable()
                } else {
                    Text("Drag to reorder").foregroundStyle(Color.dim)
                }
            }.frame(height: 22)
            if !levels.isEmpty {
                VStack(spacing: 2) {
                    ForEach(levels, id: \.self) { field in
                        level(field, index: levels.firstIndex(of: field) ?? 0)
                    }
                }.coordinateSpace(name: "levelStack")
            }
            HStack(spacing: 3) {
                Text("Order by").foregroundStyle(Color.soft)
                Spacer()
                ForEach(SessionOrder.allCases, id: \.self) { order in
                    let selected = model.grouping.order == order
                    Button { model.editView { $0.order = order } } label: {
                        Text(order.rawValue).fontWeight(.medium)
                            .foregroundStyle(selected ? Color.mintPulse : Color.soft)
                            .padding(.horizontal, 10).frame(height: 23)
                            .background(Color.mintPulse.opacity(selected ? 0.12 : 0), in: Capsule())
                            .contentShape(Rectangle())
                    }.clickable().accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            Divider()
            HStack(spacing: 14) {
                check("Compact", \.compact)
                check("Show finished", \.showFinished)
                Spacer()
                if !levels.isEmpty && !model.sections.isEmpty {
                    Button(model.collapsed.isEmpty ? "Collapse all" : "Expand all") {
                        model.foldAll(model.collapsed.isEmpty)
                    }.foregroundStyle(Color.soft).clickable()
                }
            }
        }
        .font(.system(size: 12)).buttonStyle(PressFeedback())
        .padding(.horizontal, 11).padding(.vertical, 9)
        .background(.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.white.opacity(0.09), lineWidth: 0.7))
        .padding(.bottom, 6)
    }
}
