import Foundation
import AVFoundation
import AppKit

func printError(_ message: String) {
    FileHandle.standardError.write(Data((message + "\n").utf8))
}

func extractFrame(videoPath: String, outputPath: String) -> Int32 {
    let url = URL(fileURLWithPath: videoPath)
    let asset = AVURLAsset(url: url)
    let generator = AVAssetImageGenerator(asset: asset)
    generator.appliesPreferredTrackTransform = true
    generator.requestedTimeToleranceBefore = .positiveInfinity
    generator.requestedTimeToleranceAfter = .positiveInfinity

    let candidateTimes = [
        CMTime(seconds: 0.5, preferredTimescale: 600),
        CMTime(seconds: 0.0, preferredTimescale: 600)
    ]

    var cgImage: CGImage?
    for time in candidateTimes {
        if let img = try? generator.copyCGImage(at: time, actualTime: nil) {
            cgImage = img
            break
        }
    }

    guard let finalImage = cgImage else {
        printError("Failed to extract video frame from \(videoPath)")
        return 1
    }

    let bitmap = NSBitmapImageRep(cgImage: finalImage)
    guard let pngData = bitmap.representation(using: .png, properties: [:]) else {
        printError("Failed to encode PNG poster")
        return 1
    }

    let outUrl = URL(fileURLWithPath: outputPath)
    do {
        try FileManager.default.createDirectory(
            at: outUrl.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let tmpUrl = outUrl.appendingPathExtension("tmp.\(ProcessInfo.processInfo.processIdentifier)")
        try pngData.write(to: tmpUrl, options: .atomic)
        if FileManager.default.fileExists(atPath: outUrl.path) {
            try FileManager.default.removeItem(at: outUrl)
        }
        try FileManager.default.moveItem(at: tmpUrl, to: outUrl)
        return 0
    } catch {
        printError("Failed to save PNG poster: \(error.localizedDescription)")
        return 1
    }
}

func encodeBinaryPlist(_ object: Any) throws -> Data {
    return try PropertyListSerialization.data(fromPropertyList: object, format: .binary, options: 0)
}

func makeAerialChoice(assetId: String) throws -> [String: Any] {
    let configDict: [String: Any] = [
        "assetID": assetId
    ]
    let configData = try encodeBinaryPlist(configDict)
    return [
        "Configuration": configData,
        "Files": [] as [Any],
        "Provider": "com.apple.wallpaper.choice.aerials"
    ]
}

func applyLinkedAerial(_ node: inout [String: Any], aerialChoice: [String: Any], now: Date) {
    node["Type"] = "linked"
    node.removeValue(forKey: "Desktop")
    node.removeValue(forKey: "Idle")
    node["Linked"] = [
        "Content": [
            "Choices": [aerialChoice],
            "EncodedOptionValues": "$null",
            "Shuffle": "$null"
        ],
        "LastSet": now,
        "LastUse": now
    ] as [String: Any]
}

func applyIndexPlist(indexPath: String, aerialAssetId: String) -> Int32 {
    let fileUrl = URL(fileURLWithPath: indexPath)
    guard FileManager.default.fileExists(atPath: indexPath) else {
        printError("Index.plist does not exist at \(indexPath)")
        return 1
    }

    do {
        let rawData = try Data(contentsOf: fileUrl)
        var format = PropertyListSerialization.PropertyListFormat.binary
        guard var root = try PropertyListSerialization.propertyList(
            from: rawData,
            options: [.mutableContainersAndLeaves],
            format: &format
        ) as? [String: Any] else {
            printError("Index.plist root is not a dictionary")
            return 1
        }

        let aerialChoice = try makeAerialChoice(assetId: aerialAssetId)
        let now = Date()

        if var sysDefault = root["SystemDefault"] as? [String: Any] {
            applyLinkedAerial(&sysDefault, aerialChoice: aerialChoice, now: now)
            root["SystemDefault"] = sysDefault
        }

        if var allSpaces = root["AllSpacesAndDisplays"] as? [String: Any] {
            applyLinkedAerial(&allSpaces, aerialChoice: aerialChoice, now: now)
            root["AllSpacesAndDisplays"] = allSpaces
        }

        if var displays = root["Displays"] as? [String: Any] {
            for (key, value) in displays {
                if var displayNode = value as? [String: Any] {
                    applyLinkedAerial(&displayNode, aerialChoice: aerialChoice, now: now)
                    displays[key] = displayNode
                }
            }
            root["Displays"] = displays
        }

        if var spaces = root["Spaces"] as? [String: Any] {
            for (spaceKey, spaceVal) in spaces {
                if var spaceNode = spaceVal as? [String: Any] {
                    if var defNode = spaceNode["Default"] as? [String: Any] {
                        applyLinkedAerial(&defNode, aerialChoice: aerialChoice, now: now)
                        spaceNode["Default"] = defNode
                    }
                    if var spaceDisplays = spaceNode["Displays"] as? [String: Any] {
                        for (dispKey, dispVal) in spaceDisplays {
                            if var dispNode = dispVal as? [String: Any] {
                                applyLinkedAerial(&dispNode, aerialChoice: aerialChoice, now: now)
                                spaceDisplays[dispKey] = dispNode
                            }
                        }
                        spaceNode["Displays"] = spaceDisplays
                    }
                    spaces[spaceKey] = spaceNode
                }
            }
            root["Spaces"] = spaces
        }

        let outData = try encodeBinaryPlist(root)
        let tmpUrl = fileUrl.appendingPathExtension("tmp.\(ProcessInfo.processInfo.processIdentifier)")
        try outData.write(to: tmpUrl, options: .atomic)
        _ = try FileManager.default.replaceItemAt(fileUrl, withItemAt: tmpUrl)
        return 0
    } catch {
        printError("Failed to update Index.plist: \(error.localizedDescription)")
        return 1
    }
}

func parseFlag(_ args: [String], name: String) -> String? {
    guard let idx = args.firstIndex(of: name), idx + 1 < args.count else { return nil }
    return args[idx + 1]
}

let args = Array(CommandLine.arguments.dropFirst())
guard let cmd = args.first else {
    printError("Usage: lockscreen-helper <extract-frame|apply-plist> [options]")
    exit(2)
}

switch cmd {
case "extract-frame":
    guard args.count >= 3 else {
        printError("Usage: lockscreen-helper extract-frame <videoPath> <outputPngPath>")
        exit(2)
    }
    exit(extractFrame(videoPath: args[1], outputPath: args[2]))

case "apply-plist":
    guard let indexPath = parseFlag(args, name: "--index"),
          let aerialAssetId = parseFlag(args, name: "--aerial-id") else {
        printError("Usage: lockscreen-helper apply-plist --index <path> --aerial-id <uuid>")
        exit(2)
    }
    exit(applyIndexPlist(indexPath: indexPath, aerialAssetId: aerialAssetId))

default:
    printError("Unknown command: \(cmd)")
    exit(2)
}
