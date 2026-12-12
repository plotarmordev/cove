import AppKit
import SwiftUI

/// Ensures the first-run sandbox wizard opens at most once on launch when no VMs exist.
struct InitialBoxPromptGate: Sendable {
    private(set) var hasEvaluatedLaunch = false

    mutating func shouldPresentOnLaunch(isLoading: Bool, hasNoVMs: Bool) -> Bool {
        guard !isLoading, !hasEvaluatedLaunch else { return false }
        hasEvaluatedLaunch = true
        return hasNoVMs
    }
}

/// Manages the dark native macOS window for creating a first or additional Lume sandbox.
@MainActor
final class InitialBoxWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private var model: InitialBoxModel?

    var isVisible: Bool { window?.isVisible == true }
    var isCreating: Bool { model?.isCreating == true }

    /// Convenience entrypoint wired directly to `CoveModel`.
    func show(
        for coveModel: CoveModel,
        onStartAndOpen: (@MainActor (VMID) -> Void)? = nil
    ) {
        show(
            existingNames: { [weak coveModel] in coveModel?.vms.map(\.id.name) ?? [] },
            hasExistingBoxes: !coveModel.vms.isEmpty,
            storageRoot: coveModel.storageRoot,
            canStartCreatedBox: { [weak coveModel] in coveModel?.isBusy == false },
            onBoxCreated: { [weak coveModel] id in
                guard let coveModel else { return }
                Task {
                    await coveModel.refresh()
                    coveModel.selectedID = id
                }
            },
            onStartAndOpen: { [weak coveModel] id in
                if let onStartAndOpen {
                    onStartAndOpen(id)
                    return
                }
                _ = coveModel?.selectAndStart(id)
            }
        )
    }

    func show(
        existingNames: @escaping @MainActor () -> [String],
        hasExistingBoxes: Bool,
        storageRoot: URL = NativeVMStore().root,
        canStartCreatedBox: @escaping @MainActor () -> Bool = { true },
        onBoxCreated: @escaping @MainActor (VMID) -> Void,
        onStartAndOpen: @escaping @MainActor (VMID) -> Void
    ) {
        if let window, window.isVisible, let model, model.isCreating {
            NSApp.activate()
            window.makeKeyAndOrderFront(nil)
            return
        }

        let boxModel = InitialBoxModel(
            existingNames: existingNames,
            storageRoot: storageRoot,
            hasExistingBoxes: hasExistingBoxes,
            canStartCreatedBox: canStartCreatedBox,
            onBoxCreated: onBoxCreated,
            onStartAndOpen: onStartAndOpen
        )
        if hasExistingBoxes {
            boxModel.selectUniqueDefaultName()
        }
        self.model = boxModel

        let rootView = InitialBoxView(model: boxModel) { [weak self] in
            self?.close()
        }
        let hosting = NSHostingController(rootView: rootView)

        let targetWindow: NSWindow
        if let existing = window {
            existing.contentViewController = hosting
            existing.title = boxModel.windowTitle
            targetWindow = existing
        } else {
            let created = NSWindow(contentViewController: hosting)
            created.styleMask = [.titled, .closable]
            created.titleVisibility = .hidden
            created.titlebarAppearsTransparent = true
            created.isMovableByWindowBackground = true
            created.backgroundColor = .black
            created.appearance = NSAppearance(named: .darkAqua)
            created.isReleasedWhenClosed = false
            created.title = boxModel.windowTitle
            created.delegate = self
            created.center()
            window = created
            targetWindow = created
        }

        NSApp.activate()
        targetWindow.makeKeyAndOrderFront(nil)
    }

    func close() {
        window?.close()
    }

    func cancelIfRunning() {
        model?.cancelCreation()
    }

    func windowWillClose(_ notification: Notification) {
        if model?.isCreating == true {
            model?.cancelCreation()
        }
    }
}
