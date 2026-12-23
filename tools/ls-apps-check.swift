import AppKit
import Foundation

// 排查工具：问 LaunchServices"系统认为哪些应用是已安装的"，看 PowerBar 在不在、路径对不对。
// "应用"界面（启动台的替代）就是根据这份列表生成的。用法：swift tools/ls-apps-check.swift
// 列表里出现重复或指向 /Volumes、编译目录的条目时，用 lsregister 清理：
//   lsregister -u <多余的 App 路径> && lsregister -f /Applications/PowerBar.app && killall Dock
typealias ClassMethod = @convention(c) (AnyClass, Selector) -> Unmanaged<AnyObject>
typealias InstanceMethod = @convention(c) (AnyObject, Selector) -> Unmanaged<AnyObject>

func implementation(_ cls: AnyClass, _ name: String, classMethod: Bool) -> (Selector, InstanceMethod)? {
    let selector = sel_registerName(name)
    guard let method = classMethod ? class_getClassMethod(cls, selector) : class_getInstanceMethod(cls, selector) else { return nil }
    let imp = method_getImplementation(method)
    return (selector, unsafeBitCast(imp, to: InstanceMethod.self))
}

guard let cls = NSClassFromString("LSApplicationWorkspace"),
      let (selWorkspace, defaultWorkspace) = implementation(cls, "defaultWorkspace", classMethod: true) else {
    print("找不到 LSApplicationWorkspace.defaultWorkspace")
    exit(1)
}
let workspace = defaultWorkspace(cls, selWorkspace).takeUnretainedValue()

guard let (selAll, allInstalled) = implementation(type(of: workspace), "allInstalledApplications", classMethod: false) else {
    print("找不到 allInstalledApplications")
    exit(1)
}
let proxies = allInstalled(workspace, selAll).takeUnretainedValue() as? [AnyObject] ?? []
print("已安装应用共 \(proxies.count) 个")
for proxy in proxies {
    guard let (selURL, bundleURL) = implementation(type(of: proxy), "bundleURL", classMethod: false) else { continue }
    if let url = bundleURL(proxy, selURL).takeUnretainedValue() as? URL, url.path.lowercased().contains("powerbar") {
        print("  \(url.path)")
    }
}
