import CoreGraphics
import Foundation
let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
for w in list {
    let owner = w[kCGWindowOwnerName as String] as? String ?? ""
    let layer = w[kCGWindowLayer as String] as? Int ?? 0
    if owner.contains("SxzSolver") && layer == 0 {
        let b = w[kCGWindowBounds as String] as? [String: Any] ?? [:]
        let x = b["X"] as? Double ?? 0, y = b["Y"] as? Double ?? 0
        let wd = b["Width"] as? Double ?? 0, ht = b["Height"] as? Double ?? 0
        print("\(Int(x)) \(Int(y)) \(Int(wd)) \(Int(ht))")
    }
}
