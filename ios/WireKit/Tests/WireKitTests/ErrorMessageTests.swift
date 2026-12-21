import Foundation
import Testing
@testable import WireKit

/// Install and link failures reach the screen through `localizedDescription`: a sentence, never "The operation
/// couldn't be completed. (WireKit.InstallError error 1.)".
@Test func installAndWireErrorsAreReadable() {
    let errors: [Error] = [
        InstallError.busy, InstallError.notAPackage, InstallError.noFreeSlot(slots: 24), InstallError.wrongModel,
        WireError.timeout("no 90A0"), WireError.noApp, WireError.closed,
    ] + (0...12).map { InstallError.refused($0) } + (0...12).map { WireError.refused($0) }
    for error in errors {
        let text = error.localizedDescription
        #expect(!text.contains("operation couldn"), "\(error)")
        #expect(!text.contains("WireKit"), "\(error)")
        #expect(text.hasSuffix("."), "\(error)")
    }
    #expect(InstallError.noFreeSlot(slots: 24).localizedDescription.contains("24"))
    #expect(WireError.refused(Status.full.rawValue).localizedDescription.contains("full"))
    // the timeout's detail is for the log only
    #expect(!WireError.timeout("no 90A0").localizedDescription.contains("90A0"))
}
