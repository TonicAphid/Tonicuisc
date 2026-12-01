import Foundation

#if os(macOS)
import Foundation
#elseif canImport(UIKit)
import UIKit
#endif

/// 设备名。
///
/// 网页上「批准设备」那一列显示的就是这个字符串，所以尽量用系统真实名称，
/// 别写死「iPhone」——用户同时有好几台设备时会分不清。
public enum DeviceName {
    public static var current: String {
        #if os(macOS)
        if let name = Host.current().localizedName, !name.isEmpty {
            return "\(name)（macOS）"
        }
        return "Mac（macOS）"
        #elseif canImport(UIKit)
        let name = UIDevice.current.name
        let suffix = UIDevice.current.userInterfaceIdiom == .pad ? "iPadOS" : "iOS"
        return name.isEmpty ? "iPhone（\(suffix)）" : "\(name)（\(suffix)）"
        #else
        return "Apple 设备"
        #endif
    }
}
