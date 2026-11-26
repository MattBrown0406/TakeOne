import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

typealias Fields = [String: Any]
func plist(_ path: String) throws -> Fields {
    let data = try Data(contentsOf: URL(fileURLWithPath: path))
    return try PropertyListSerialization.propertyList(from: data, format: nil) as! Fields
}
let project = try plist("TakeOne.xcodeproj/project.pbxproj")
let objects = project["objects"] as! [String: Fields]
let projectObject = objects[project["rootObject"] as! String]!
let targetID = (projectObject["targets"] as! [String])[0]
let target = objects[targetID]!
precondition(target["productType"] as? String == "com.apple.product-type.application")
func members(_ isa: String, of target: Fields = target) -> [String] {
    let phase = (target["buildPhases"] as! [String]).map { objects[$0]! }.first { $0["isa"] as? String == isa }!
    return (phase["files"] as! [String]).map { objects[objects[$0]!["fileRef"] as! String]!["path"] as! String }
}
let sources = try FileManager.default.contentsOfDirectory(atPath: "TakeOne").filter { $0.hasSuffix(".swift") }
precondition(members("PBXSourcesBuildPhase").sorted() == sources.sorted(), "Swift target membership mismatch")
precondition(members("PBXResourcesBuildPhase").sorted() == ["Assets.xcassets", "PrivacyInfo.xcprivacy"])
let watchID = (projectObject["targets"] as! [String]).first { objects[$0]?["name"] as? String == "TakeOneWatch" }!
let watch = objects[watchID]!
precondition(members("PBXSourcesBuildPhase", of: watch).sorted() == ["TakeOneWatchApp.swift", "WatchRemote.swift"])
precondition(members("PBXResourcesBuildPhase", of: watch) == ["Assets.xcassets"])
precondition(members("PBXCopyFilesBuildPhase") == ["TakeOneWatch.app"])
precondition((target["dependencies"] as! [String]).contains { objects[$0]?["target"] as? String == watchID })
for id in objects[watch["buildConfigurationList"] as! String]!["buildConfigurations"] as! [String] {
    let settings = objects[id]!["buildSettings"] as! Fields
    precondition(settings["SDKROOT"] as? String == "watchos" && settings["INFOPLIST_KEY_WKCompanionAppBundleIdentifier"] as? String == "$(TAKEONE_BUNDLE_ID)")
}
for id in objects.keys {
    for key in ["children", "buildConfigurations", "buildPhases", "targets", "files"] {
        for ref in objects[id]![key] as? [String] ?? [] { precondition(objects[ref] != nil, "Dangling project reference") }
    }
}
let scheme = try Data(contentsOf: URL(fileURLWithPath: "TakeOne.xcodeproj/xcshareddata/xcschemes/TakeOne.xcscheme"))
precondition(XMLParser(data: scheme).parse() && String(decoding: scheme, as: UTF8.self).contains(targetID))
let info = try plist("TakeOne/Info.plist")
precondition(info["TakeOneSupabasePublishableKey"] as? String == "$(SUPABASE_PUBLISHABLE_KEY)", "Missing cloud key substitution")
let configurations = objects[target["buildConfigurationList"] as! String]!["buildConfigurations"] as! [String]
for id in configurations {
    let settings = objects[id]!["buildSettings"] as! Fields
    let key = settings["SUPABASE_PUBLISHABLE_KEY"] as? String ?? ""
    precondition(key.hasPrefix("sb_publishable_") && key.count > 20, "Missing default publishable key")
}
for key in ["NSCameraUsageDescription", "NSMicrophoneUsageDescription", "NSSpeechRecognitionUsageDescription", "NSPhotoLibraryAddUsageDescription"] {
    precondition(!(info[key] as? String ?? "").isEmpty, "Missing usage description")
}
let privacy = try plist("TakeOne/PrivacyInfo.xcprivacy")
precondition(privacy["NSPrivacyTracking"] as? Bool == false)
let types = privacy["NSPrivacyCollectedDataTypes"] as! [Fields]
precondition(types.contains { $0["NSPrivacyCollectedDataType"] as? String == "NSPrivacyCollectedDataTypeOtherUserContent" })
let iconPath = "TakeOne/Assets.xcassets/AppIcon.appiconset/"
let manifest = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: iconPath + "Contents.json"))) as! Fields
for icon in manifest["images"] as! [Fields] {
    let data = try Data(contentsOf: URL(fileURLWithPath: iconPath + (icon["filename"] as! String)))
    precondition(data.prefix(8) == Data([137,80,78,71,13,10,26,10]) && data[16..<24] == Data([0,0,4,0,0,0,4,0]))
}
print("Verified all \(sources.count) app sources, target resources, project references, scheme, permissions, privacy declaration and icon.")
