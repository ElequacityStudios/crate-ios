// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Metal

/// What runs the guests' Vulkan (Venus) on the host: KosmicKrisp, Mesa's
/// driver on Metal 4, or MoltenVK. KosmicKrisp gives guests geometry shaders,
/// logic ops and provoking vertex, which Blender needs, and shares their
/// frames with the desktop instead of copying them. ANGLE, the guests'
/// OpenGL, stays on MoltenVK either way. Chosen once per launch, before
/// anything opens virglrenderer.
enum VulkanDriver: String, CaseIterable, Identifiable {
    case kosmicKrisp = "kosmickrisp"
    case moltenVK = "moltenvk"

    var id: String { rawValue }

    var name: String {
        switch self {
        case .kosmicKrisp: "KosmicKrisp"
        case .moltenVK: "MoltenVK"
        }
    }

    /// The one Settings asks for, KosmicKrisp unless turned off.
    static var chosen: VulkanDriver {
        UserDefaults.standard.string(forKey: SettingsKey.vulkanDriver)
            .flatMap(VulkanDriver.init(rawValue:)) ?? .kosmicKrisp
    }

    /// KosmicKrisp in the app, when this build has it.
    static var kosmicKrispPath: String? {
        guard let frameworks = Bundle.main.privateFrameworksPath else { return nil }
        let path = frameworks + "/KosmicKrisp.framework/KosmicKrisp"
        return FileManager.default.fileExists(atPath: path) ? path : nil
    }

    /// Whether this device's GPU can run KosmicKrisp: it needs Metal 4. The
    /// Simulator has none (its SDK doesn't even name the family).
    static var gpuRunsKosmicKrisp: Bool {
        #if targetEnvironment(simulator)
        false
        #else
        guard #available(iOS 26, *) else { return false }
        return MTLCreateSystemDefaultDevice()?.supportsFamily(.metal4) == true
        #endif
    }

    /// Points virglrenderer at the driver for this launch, and says which in
    /// the log. The launch argument `--venus-driver=moltenvk` picks MoltenVK
    /// whatever Settings says; a debug build's env.txt can still say
    /// otherwise (an empty VKR_VULKAN_DRIVER means MoltenVK).
    static func choose() {
        let asked = ProcessInfo.processInfo.arguments.contains("--venus-driver=moltenvk")
            ? .moltenVK : chosen
        guard asked == .kosmicKrisp else {
            AppLog.write("gpu: Venus on MoltenVK, as Settings asks")
            return
        }
        guard let path = kosmicKrispPath else {
            AppLog.write("gpu: Venus on MoltenVK, since this build has no KosmicKrisp")
            return
        }
        guard gpuRunsKosmicKrisp else {
            AppLog.write("gpu: Venus on MoltenVK, since this GPU has no Metal 4")
            return
        }
        setenv("VKR_VULKAN_DRIVER", path, 0)
        AppLog.write("gpu: Venus on KosmicKrisp")
    }
}
