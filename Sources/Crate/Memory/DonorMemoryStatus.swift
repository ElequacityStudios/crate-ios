// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Observation

/// The most recent guest-RAM donor allocation, shared with Settings.
@MainActor @Observable
final class DonorMemoryStatus {
    enum State: Equatable {
        case notTested
        case checking
        case unavailable
        case active(Int)
        case released(Int)
        case failed
    }

    static let shared = DonorMemoryStatus()
    private(set) var state: State = .notTested

    private init() {}

    /// Only a live donation contributes to the combined available-memory figure.
    var donatedBytes: UInt64 {
        if case .active(let bytes) = state { return UInt64(max(bytes, 0)) }
        return 0
    }

    func begin() { state = .checking }
    func unavailable() { state = .unavailable }
    func active(bytes: Int) { state = .active(bytes) }
    func released(bytes: Int) { state = .released(bytes) }
    func failed() { state = .failed }

    var title: String {
        switch state {
        case .notTested: "Not tested this launch"
        case .checking: "Checking…"
        case .unavailable: "Unavailable"
        case .active(let bytes): "Active · \(Format.memory(UInt64(max(bytes, 0))))"
        case .released(let bytes): "Released · \(Format.memory(UInt64(max(bytes, 0))))"
        case .failed: "VM creation failed"
        }
    }

    var detail: String {
        switch state {
        case .notTested:
            "The donor is checked when a VM starts."
        case .checking:
            "Requesting memory from the Memory Host extension…"
        case .unavailable:
            "The donor could not provide RAM. The VM uses the normal in-process memory limit."
        case .active:
            "Donated RAM is mapped and backing the VM's guest memory."
        case .released:
            "The last donated region was released when the VM stopped."
        case .failed:
            "The VM could not be created. Check Export Logs for the failure."
        }
    }
}
