import SwiftUI
import Virtualization

struct IslandView: View {
    let island: IslandController
    private var model: CoveModel { island.model }

    var body: some View {
        if let layout = island.geometry {
            let expanded = island.expanded
            let size = expanded ? layout.open.size : layout.closed.size
            let shape = islandShape(layout, expanded: expanded)
            let rim = LinearGradient(
                colors: expanded ? [Theme.expandedRimTop, Theme.expandedRimBottom]
                    : [Theme.collapsedRim, Theme.collapsedRim],
                startPoint: .top, endPoint: .bottom
            )
            Color.clear.overlay(alignment: .top) {
                if expanded {
                    IslandDetail(island: island, layout: layout, onStatusTap: island.tap)
                        .fixedSize()
                        .transition(.opacity)
                } else {
                    collapsed(layout)
                        .fixedSize()
                        .transition(.opacity)
                }
            }
            .frame(width: size.width, height: size.height)
            .onGeometryChange(for: CGSize.self, of: \.size) { island.setVisibleSize($0) }
            .background(Theme.oled)
            .clipShape(shape)
            .overlay { shape.strokeBorder(rim, lineWidth: layout.hairline).allowsHitTesting(false) }
            .contentShape(shape)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .padding(.top, layout.topInset)
            .ignoresSafeArea()
            .preferredColorScheme(.dark)
            .onChange(of: model.previewVM) { island.refreshPreview() }
        }
    }

    private func collapsed(_ layout: IslandGeometry) -> some View {
        let wing = (layout.closed.width - layout.headerClearance) / 2
        let pinned = layout.style == .oled
        return Button(action: island.tap) {
            HStack(spacing: 0) {
                CoveAlcoveMark().frame(width: 15, height: 15)
                    .padding(.leading, pinned ? Theme.oledEdgeInset : 0)
                    .frame(width: wing, alignment: pinned ? .leading : .center)
                Spacer(minLength: 0)
                StatusDot(status: model.status)
                    .padding(.trailing, pinned ? Theme.oledEdgeInset : 0)
                    .frame(width: wing, alignment: pinned ? .trailing : .center)
            }
            .frame(width: layout.closed.width, height: layout.closed.height)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Cove, \(statusText(for: model))")
        .accessibilityHint("Show and pin virtual machine controls")
    }

}

struct IslandDetail: View {
    let island: IslandController
    let layout: IslandGeometry
    let onStatusTap: @MainActor () -> Void
    @Environment(\.colorSchemeContrast) private var contrast
    private var model: CoveModel { island.model }
    private var vmName: String { model.selected?.id.name ?? "Cove" }

    var body: some View {
        VStack(spacing: 0) {
            header()
            if model.hasNoVMs {
                EmptySandboxCard(onCreate: island.openCreateSandbox)
                    .frame(height: layout.previewHeight)
                    .padding(.horizontal, Theme.textInset)
                    .padding(.top, Theme.previewTopGap)
            } else {
                IslandDesktopPreview(island: island, height: layout.previewHeight, hairline: layout.hairline)
                    .padding(.horizontal, Theme.textInset)
                    .padding(.top, Theme.previewTopGap)
            }
            telemetry
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: Theme.telemetryHeight)
                .padding(.horizontal, Theme.textInset)
                .padding(.top, Theme.telemetryTopGap)
            dock()
                .padding(.horizontal, Theme.dockInset)
                .padding(.top, Theme.dockTopGap)
                .padding(.bottom, Theme.dockInset)
        }
        .frame(width: layout.open.width, height: layout.open.height)
    }

    private func header() -> some View {
        let flank = max(0, (layout.open.width - layout.headerClearance) / 2 - Theme.textInset)
        return HStack(spacing: 0) {
            HStack(spacing: Theme.headerTitleGap) {
                CoveAlcoveMark()
                    .frame(width: Theme.headerGlyphSize, height: Theme.headerGlyphSize)
                    .offset(y: 0.5)
                vmTitle
            }
            .frame(width: flank, alignment: .leading)
            .clipped()
            Spacer(minLength: 0)
            Button(action: onStatusTap) {
                HStack(spacing: 6) {
                    StatusDot(status: model.status)
                    Text(statusText(for: model))
                        .font(Theme.status).tracking(-0.12)
                        .foregroundStyle(Theme.label).lineLimit(1)
                }
                .padding(.horizontal, 10)
                .frame(height: 24)
                .background(Color.white.opacity(0.06), in: Capsule())
                .overlay { Capsule().strokeBorder(Theme.hairline, lineWidth: layout.hairline) }
                .contentShape(.capsule)
            }
            .buttonStyle(.plain)
            .help("Pin or close Cove")
            .frame(width: flank, alignment: .trailing)
            .clipped()
        }
        .padding(.horizontal, Theme.textInset)
        .frame(height: layout.headerHeight)
    }

    private var title: some View {
        Text(vmName).font(Theme.title).tracking(-0.25).foregroundStyle(.white).lineLimit(1)
    }

    @ViewBuilder private var vmTitle: some View {
        if model.vms.count > 1 {
            Menu {
                ForEach(model.vms) { vm in
                    Button { model.selectedID = vm.id } label: {
                        if vm.id == model.selectedID { Label(vm.id.name, systemImage: "checkmark") } else { Text(vm.id.name) }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    title
                    Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
                        .foregroundStyle(Theme.muted)
                }
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .disabled(model.isBusy)
            .accessibilityLabel("Choose virtual machine, \(vmName)")
        } else {
            title
        }
    }

    private var muted: Color { contrast == .increased ? Theme.highContrastMuted : Theme.muted }
    private var separator: some View { Text("·").foregroundStyle(Theme.separator) }

    @ViewBuilder private var telemetry: some View {
        if let error = model.actionError ?? model.listError {
            Text(error).font(Theme.telemetry).foregroundStyle(Theme.amber).lineLimit(1).help(error)
        } else if model.operation == .snapshot {
            Text("Creating snapshot…").font(Theme.telemetry).foregroundStyle(muted)
        } else if let vm = model.selected {
            HStack(spacing: 7) {
                if let cores = vm.cores {
                    Text("\(cores) CPU").fontWeight(.medium).foregroundStyle(Theme.value)
                    separator
                }
                if let bytes = vm.memoryBytes {
                    let memory = Text(Theme.decimalGB(bytes)).fontWeight(.medium).foregroundStyle(Theme.value)
                    Text("\(memory) RAM")
                    separator
                }
                if model.status == .running, let since = model.runningSince {
                    TimelineView(.periodic(from: since, by: 60)) { context in
                        let minutes = Int(max(0, context.date.timeIntervalSince(since))) / 60
                        Text(minutes >= 60 ? "\(minutes / 60)h \(minutes % 60)m" : "\(minutes)m")
                            .fontWeight(.medium).foregroundStyle(Theme.value)
                    }
                    .accessibilityLabel("Time since Cove first observed the VM running")
                    .help("Time since Cove first observed the VM running")
                    separator
                }
                if model.status == .external { Text("Owned by Lume"); separator }
                Text("Local")
            }
            .font(Theme.telemetry)
            .foregroundStyle(muted)
            .lineLimit(1)
        } else {
            Text(model.isLoading ? "Checking Lume…" : "No local sandboxes · ~/.lume")
                .font(Theme.telemetry).foregroundStyle(muted)
        }
    }

    @ViewBuilder
    private func dock() -> some View {
        if model.hasNoVMs {
            let refreshWidth = max(80, layout.open.width - 2 * Theme.dockInset - Theme.controlGap - Theme.settingsWidth)
            HStack(spacing: Theme.controlGap) {
                Button { Task { await model.refresh() } } label: {
                    controlLabel("Refresh", icon: "arrow.clockwise")
                }
                .buttonStyle(IslandButtonStyle(.secondary, width: refreshWidth, hairline: layout.hairline))
                .help("Re-scan local Lume storage for sandboxes")

                Button(action: island.openSettings) {
                    Image(systemName: "gearshape").font(.system(size: 16, weight: .medium))
                }
                .buttonStyle(IslandButtonStyle(.settings, width: Theme.settingsWidth, hairline: layout.hairline))
                .accessibilityLabel("Settings")
                .help("Cove Settings")
            }
        } else {
            let flexible = (layout.open.width - 2 * Theme.dockInset - 3 * Theme.controlGap - Theme.settingsWidth) / 280
            let stopping = model.status.canOpen || model.status == .stopping
            HStack(spacing: Theme.controlGap) {
                Button { model.openDesktop { island.collapse() } } label: {
                    controlLabel(model.status == .external ? "Attach" : "Open", icon: "arrow.up.right")
                }
                .buttonStyle(IslandButtonStyle(.primary, width: 96 * flexible, hairline: layout.hairline))
                .disabled(!model.status.canOpen || model.isBusy)
                .help(model.status == .external ? "Ask Lume to show its native viewer" : "Open or focus the VM viewer")

                Button { model.act(stopping ? .stop : .start) } label: {
                    controlLabel(stopping ? "Stop" : "Start", icon: stopping ? "stop.fill" : "play.fill")
                }
                .buttonStyle(IslandButtonStyle(stopping ? .stop : .secondary, width: 80 * flexible,
                                               hairline: layout.hairline))
                .disabled(model.isBusy || (stopping ? !model.status.canOpen : !model.status.canStart))

                if model.status == .running {
                    Button {
                        model.typeClipboardIntoSelectedVM { island.collapse() }
                    } label: { controlLabel("Type", icon: "keyboard") }
                    .buttonStyle(IslandButtonStyle(.secondary, width: 104 * flexible, hairline: layout.hairline))
                    .disabled(model.isBusy)
                    .help("Type host clipboard directly into the sandbox (⇧⌘V)")
                } else {
                    Button { model.act(.snapshot) } label: { controlLabel("Snapshot", icon: "square.on.square") }
                    .buttonStyle(IslandButtonStyle(.secondary, width: 104 * flexible, hairline: layout.hairline))
                    .disabled(model.isBusy || model.status != .stopped)
                    .help("Clone a stopped VM on the same volume")
                }

                Button(action: island.openSettings) {
                    Image(systemName: "gearshape").font(.system(size: 16, weight: .medium))
                }
                .buttonStyle(IslandButtonStyle(.settings, width: Theme.settingsWidth, hairline: layout.hairline))
                .accessibilityLabel("Settings")
                .help("Cove Settings")
            }
        }
    }

    private func controlLabel(_ title: String, icon: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon).font(.system(size: 11, weight: .semibold))
            Text(title).tracking(-0.12).lineLimit(1)
        }
    }
}

@MainActor private func statusText(for model: CoveModel) -> String {
    if model.isLoading { return "Checking…" }
    if model.listError != nil { return "Unavailable" }
    if model.selected == nil { return "No VM" }
    return model.status.rawValue
}

private struct IslandDesktopPreview: View {
    let island: IslandController
    let height: CGFloat
    let hairline: CGFloat

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.previewRadius, style: .continuous)
        Button {
            island.model.openDesktop { island.collapse() }
        } label: {
            Color.clear.overlay {
                if let view = island.preview {
                    NativeIslandPreview(view: view)
                        .id(ObjectIdentifier(view))
                        .aspectRatio(16.0 / 10, contentMode: .fit)
                        .allowsHitTesting(false)
                } else if island.model.status == .external {
                    placeholder("Open Lume’s native viewer", icon: "arrow.up.right")
                } else if island.model.status == .running {
                    placeholder("Hover to preview", icon: "display")
                } else {
                    placeholder("Preview available when the VM is running", icon: "display")
                }
            }
            .frame(height: height)
            .background(Theme.control)
            .clipShape(shape)
            .overlay { shape.strokeBorder(Theme.hairline, lineWidth: hairline).allowsHitTesting(false) }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .disabled(!island.model.status.canOpen || island.model.isBusy)
        .accessibilityLabel("Virtual machine desktop preview")
        .accessibilityHint("Open or focus the VM viewer")
        .help("Open or focus the VM viewer")
    }

    private func placeholder(_ text: String, icon: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: icon).font(.system(size: 20, weight: .light))
            Text(text).font(.system(size: 12, weight: .medium))
        }
        .foregroundStyle(Theme.muted)
    }
}

private struct NativeIslandPreview: NSViewRepresentable {
    let view: VZVirtualMachineView

    func makeNSView(context: Context) -> VZVirtualMachineView { view }
    func updateNSView(_ nsView: VZVirtualMachineView, context: Context) {}
}

struct IslandShadow: View {
    let island: IslandController

    var body: some View {
        if let layout = island.geometry {
            let expanded = island.expanded
            let size = expanded ? layout.open.size : layout.closed.size
            islandShape(layout, expanded: expanded).fill(Theme.oled)
                .shadow(color: .black.opacity(expanded ? 0.48 : 0.28),
                        radius: expanded ? 24 : 9, y: expanded ? 18 : 6)
                .shadow(color: .black.opacity(expanded ? 0.28 : 0),
                        radius: expanded ? 6 : 0, y: expanded ? 4 : 0)
                .frame(width: size.width, height: size.height)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .padding(.top, layout.topInset)
                .ignoresSafeArea()
                .accessibilityHidden(true)
        }
    }
}

private func islandShape(_ layout: IslandGeometry, expanded: Bool) -> UnevenRoundedRectangle {
    islandShape(layout, expansion: expanded ? 1 : 0)
}

func islandShape(_ layout: IslandGeometry, expansion: CGFloat) -> UnevenRoundedRectangle {
    let closed = layout.style == .notch ? layout.closed.height / 2 : Theme.collapsedRadius
    let radius = closed + (Theme.expandedRadius - closed) * expansion
    let top = layout.style == .notch ? Theme.classicTopRadius : radius
    return UnevenRoundedRectangle(topLeadingRadius: top, bottomLeadingRadius: radius,
                                  bottomTrailingRadius: radius, topTrailingRadius: top, style: .continuous)
}

private struct StatusDot: View {
    let status: VMStatus
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if status.isBusy && !reduceMotion {
                TimelineView(.animation(minimumInterval: 1.0 / 24)) { context in
                    let phase = context.date.timeIntervalSinceReferenceDate * .pi / 0.8
                    Circle().fill(Theme.amber).opacity(0.7 + 0.3 * cos(phase))
                }
            } else {
                Circle().fill(status.isBusy ? Theme.amber : status.canOpen ? Theme.green : Theme.stopped)
            }
        }
        .frame(width: Theme.dotSize, height: Theme.dotSize)
        .animation(Theme.statusMotion, value: status)
        .accessibilityHidden(true)
    }
}

private struct IslandButtonStyle: ButtonStyle {
    enum Kind { case primary, secondary, stop, settings }
    let kind: Kind
    let width: CGFloat
    let hairline: CGFloat

    init(_ kind: Kind, width: CGFloat, hairline: CGFloat) {
        self.kind = kind
        self.width = width
        self.hairline = hairline
    }

    func makeBody(configuration: Configuration) -> some View {
        Control(configuration: configuration, style: self)
    }

    private struct Control: View {
        let configuration: Configuration
        let style: IslandButtonStyle
        @Environment(\.isEnabled) private var enabled
        @State private var hovered = false

        var body: some View {
            let primary = style.kind == .primary
            let hot = (hovered || configuration.isPressed) && enabled
            let shape = RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous)
            let foreground: Color = switch style.kind {
            case .primary: .black
            case .settings: Theme.settings
            case .stop: hot ? Theme.stopHover : Theme.label
            case .secondary: Theme.label
            }
            configuration.label
                .font(.system(size: 13, weight: primary ? .semibold : .medium))
                .foregroundStyle(foreground)
                .frame(width: style.width, height: Theme.controlHeight)
                .background(primary ? (hot ? Theme.label : .white) : (hot ? Theme.controlHover : Theme.control),
                            in: shape)
                .overlay { if !primary { shape.strokeBorder(Theme.controlBorder, lineWidth: style.hairline) } }
                .contentShape(shape)
                .opacity(enabled ? 1 : 0.55)
                .onHover { hovered = $0 }
        }
    }
}
