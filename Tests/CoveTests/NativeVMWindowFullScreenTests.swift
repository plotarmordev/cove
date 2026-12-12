import AppKit
import Testing
@testable import Cove

@MainActor
@Test func captureSystemKeysDefaultsOffAndPersistsOptIn() throws {
    let suite = "cove.capturekeys.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    let model = CoveModel(defaults: defaults)
    #expect(!model.captureSystemKeys)

    model.captureSystemKeys = true
    #expect(CoveModel(defaults: defaults).captureSystemKeys)

    model.captureSystemKeys = false
    #expect(!CoveModel(defaults: defaults).captureSystemKeys)
}

@MainActor
@Test func viewerDoesNotMutateHostPresentationOptions() {
    _ = NSApplication.shared
    #expect(NSApp.presentationOptions == [])
}
