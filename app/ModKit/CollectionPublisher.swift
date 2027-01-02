// Creates a Vortex-compatible collection archive from one SkyrimMT profile and submits it as a Nexus draft.
import Foundation
import CryptoKit

public struct CollectionPublicationMetadata {
    public var name: String
    public var author: String
    public var summary: String
    public var description: String
    public var installInstructions: String
    public var adultContent: Bool
    public var excludeLocalOverwrite: Bool

    public init(name: String, author: String, summary: String = "", description: String = "",
                installInstructions: String = "", adultContent: Bool = false, excludeLocalOverwrite: Bool = false) {
        self.name = name; self.author = author; self.summary = summary; self.description = description
        self.installInstructions = installInstructions; self.adultContent = adultContent
        self.excludeLocalOverwrite = excludeLocalOverwrite
    }
}

public struct CollectionPublicationResult {
    public let id: String
    public let slug: String
    public let revision: Int
    public let status: String
    public let url: URL
    public let notes: [String]
}

public enum CollectionPublicationError: Error, CustomStringConvertible {
    case invalid(String)
    case unsupportedMods([String])
    case localOutputMods([String])
    case adultMods([String])
    case uploadTooLarge
    case uploadFailed(String)

    public var description: String {
        switch self {
        case .invalid(let message): return message
        case .unsupportedMods(let names):
            let shown = names.prefix(12).joined(separator: ", ")
            let more = names.count > 12 ? " and \(names.count - 12) more" : ""
            return "These enabled mods do not have an available Nexus file: \(shown)\(more). Replace them with an available Nexus source or disable them in this profile before publishing."
        case .localOutputMods(let names):
            return "The selected profile has local output in \(names.joined(separator: ", ")). These files are not uploaded to Nexus. Move them into a shareable Nexus mod or disable the output mod before publishing."
        case .adultMods(let names):
            let shown = names.prefix(12).joined(separator: ", ")
            let more = names.count > 12 ? " and \(names.count - 12) more" : ""
            return "The selected profile includes Nexus mods marked as adult: \(shown)\(more). Disable them for an SFW collection, or mark the collection as adult."
        case .uploadTooLarge: return "The collection archive is over Nexus's 100 MiB single-upload limit."
        case .uploadFailed(let reason): return "Nexus collection upload failed: \(reason)"
        }
    }
}

public enum CollectionPublisher {
    private struct ResolvedMod {
        var record: ModRecord
        var modID: Int
        var fileID: Int
        var md5: String?
        var adultContent: Bool?
    }

    /// Upload only the manifest and create an unpublished Nexus draft. Mod archives and local paths are never included.
    public static func publish(profileName: String, kit: ModKit, client: NexusClient,
                               metadata: CollectionPublicationMetadata, gameVersion: String,
                               progress: (String) -> Void = { _ in }) async throws -> CollectionPublicationResult {
        let name = metadata.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let author = metadata.author.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (3...36).contains(name.count) else { throw CollectionPublicationError.invalid("Collection name must be 3 to 36 characters.") }
        guard !author.isEmpty else { throw CollectionPublicationError.invalid("Enter the Nexus author name.") }
        guard let profile = kit.profile(profileName) else { throw ModKitError.noSuchProfile(profileName) }
        guard client.apiKey?.isEmpty == false else { throw NexusError.noKey }

        let enabledRecords = profile.mods.filter(\.enabled).compactMap { kit.mod($0.id) }
        let localOutputNames = localOverwriteOutputNames(profile: profile, kit: kit)
        guard localOutputNames.isEmpty || metadata.excludeLocalOverwrite else {
            throw CollectionPublicationError.localOutputMods(localOutputNames)
        }
        let selected = profile.mods.filter(\.enabled).compactMap { pm -> ModRecord? in
            guard let record = kit.mod(pm.id), !record.isSeparator,
                  !ModKit.isOverwrite(record.id), !ModKit.isPandoraOutput(record.id), !ModKit.isBodySlideOutput(record.id) else { return nil }
            return record
        }
        guard !selected.isEmpty else { throw CollectionPublicationError.invalid("The selected profile has no enabled shareable mods.") }

        progress("Checking Nexus adult-content labels…")
        var nexusDetails = await kit.refreshNexusDetails { ids in try await client.modDetails(modIDs: ids) }
        let adultMods = selected.filter { record in
            guard let modID = record.nexus?.modID else { return false }
            return nexusDetails[modID]?.adult == true
        }
        guard metadata.adultContent || adultMods.isEmpty else {
            throw CollectionPublicationError.adultMods(adultMods.map(\.name))
        }

        var resolved: [ResolvedMod] = []
        var unresolved: [String] = []
        let generatedNames = enabledRecords.filter { ModKit.isPandoraOutput($0.id) || ModKit.isBodySlideOutput($0.id) }
            .filter { hasFiles(in: kit.stagingFolder($0)) }.map(\.name)
        progress("Checking Nexus file IDs…")
        for record in selected {
            if let nexus = record.nexus, let fileID = nexus.fileID {
                resolved.append(ResolvedMod(record: record, modID: nexus.modID, fileID: fileID,
                                            md5: record.source?.md5?.lowercased(), adultContent: nexusDetails[nexus.modID]?.adult))
                continue
            }
            var digest = record.source?.md5?.lowercased()
            if digest == nil, let path = record.source?.path, FileManager.default.fileExists(atPath: path) {
                do { digest = try md5Hex(of: URL(fileURLWithPath: path)) }
                catch { unresolved.append(record.name); continue }
            }
            guard let digest, digest.count == 32 else { unresolved.append(record.name); continue }
            var matches = try await client.identify(md5: digest)
            if let wantedID = record.nexus?.modID { matches = matches.filter { $0.0.modID == wantedID } }
            let unique = Dictionary(matches.map { ("\($0.0.modID):\($0.1.fileID)", $0) }, uniquingKeysWith: { first, _ in first })
            guard unique.count == 1, let match = unique.values.first else { unresolved.append(record.name); continue }
            // MD5 search can still return a file from a deleted Nexus mod. Verify that manually installed archives
            // resolve to a file which is still available for collection recipients before uploading anything.
            let currentFiles: [NexusFileInfo]
            do { currentFiles = try await client.files(match.0.modID) }
            catch NexusError.http(404, _) { unresolved.append(record.name); continue }
            guard currentFiles.contains(where: { $0.fileID == match.1.fileID && $0.category.uppercased() != "REMOVED" }) else {
                unresolved.append(record.name); continue
            }
            resolved.append(ResolvedMod(record: record, modID: match.0.modID, fileID: match.1.fileID,
                                        md5: match.1.md5?.lowercased() ?? digest,
                                        adultContent: nexusDetails[match.0.modID]?.adult))
        }
        guard unresolved.isEmpty else { throw CollectionPublicationError.unsupportedMods(unresolved) }

        let missingDetailIDs = Set(resolved.map(\.modID)).subtracting(nexusDetails.keys)
        if !missingDetailIDs.isEmpty, let fresh = try? await client.modDetails(modIDs: missingDetailIDs.sorted()) {
            nexusDetails.merge(fresh, uniquingKeysWith: { _, fresh in fresh })
        }
        for index in resolved.indices { resolved[index].adultContent = nexusDetails[resolved[index].modID]?.adult }
        let resolvedAdultMods = resolved.filter { $0.adultContent == true }
        guard metadata.adultContent || resolvedAdultMods.isEmpty else {
            throw CollectionPublicationError.adultMods(resolvedAdultMods.map { $0.record.name })
        }

        let manifest = makeVortexManifest(profile: profile, mods: resolved, metadata: metadata, gameVersion: gameVersion,
                                          generatedOutputs: generatedNames, excludedOverwrite: localOutputNames)
        let apiManifest = makeAPImanifest(mods: resolved, metadata: metadata, gameVersion: gameVersion)
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("SkyrimMT-Collection-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }
        let root = work.appendingPathComponent("collection", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let manifestData = try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys])
        try manifestData.write(to: root.appendingPathComponent("collection.json"), options: .atomic)
        let archive = work.appendingPathComponent("skyrimmt-collection.zip")
        let zip = Process(); zip.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        zip.arguments = ["-c", "-k", root.path, archive.path]
        try zip.run(); zip.waitUntilExit()
        guard zip.terminationStatus == 0 else { throw CollectionPublicationError.uploadFailed("could not package collection.json") }
        let bytes = try Data(contentsOf: archive)
        guard bytes.count <= 100 * 1024 * 1024 else { throw CollectionPublicationError.uploadTooLarge }
        let md5Data = Data(Insecure.MD5.hash(data: bytes))
        let md5 = md5Data.map { String(format: "%02x", $0) }.joined()
        let md5Base64 = md5Data.base64EncodedString()

        progress("Starting Nexus upload…")
        let created = try await client.collectionV3Request("uploads", method: "POST", body: [
            "size_bytes": bytes.count, "filename": archive.lastPathComponent, "md5": md5
        ])
        guard let upload = created["data"] as? [String: Any], let uploadID = upload["id"] as? String,
              let presignedText = upload["presigned_url"] as? String, let presignedURL = URL(string: presignedText),
              presignedURL.scheme?.lowercased() == "https" else {
            throw NexusError.badResponse("create collection upload")
        }
        var put = URLRequest(url: presignedURL, timeoutInterval: 180)
        put.httpMethod = "PUT"; put.httpBody = bytes
        put.setValue("attachment; filename=\"\(archive.lastPathComponent)\"", forHTTPHeaderField: "Content-Disposition")
        put.setValue(md5Base64, forHTTPHeaderField: "Content-MD5")
        let signedHeaders = Set((URLComponents(url: presignedURL, resolvingAgainstBaseURL: false)?.queryItems ?? [])
            .first(where: { $0.name.lowercased() == "x-amz-signedheaders" })?.value?.split(separator: ";")
            .map { $0.lowercased() } ?? [])
        if signedHeaders.contains("content-type") {
            put.setValue(upload["content_type"] as? String ?? "application/octet-stream", forHTTPHeaderField: "Content-Type")
        }
        let (putData, putResponse) = try await client.session.data(for: put)
        guard let putHTTP = putResponse as? HTTPURLResponse else {
            throw CollectionPublicationError.uploadFailed("storage returned no HTTP response")
        }
        guard (200...299).contains(putHTTP.statusCode) else {
            throw CollectionPublicationError.uploadFailed(storageFailure(status: putHTTP.statusCode, data: putData))
        }
        _ = try await client.collectionV3Request("uploads/\(uploadID)/finalise", method: "POST")

        progress("Waiting for Nexus to process the archive…")
        var available = false
        for _ in 0..<90 {
            let stateResponse = try await client.collectionV3Request("uploads/\(uploadID)")
            let state = ((stateResponse["data"] as? [String: Any])?["state"] as? String)?.lowercased()
            if state == "available" { available = true; break }
            if state != "created" { throw CollectionPublicationError.uploadFailed("unexpected upload state \(state ?? "missing")") }
            try await Task.sleep(nanoseconds: 1_000_000_000)
        }
        guard available else { throw CollectionPublicationError.uploadFailed("Nexus did not finish processing within 90 seconds") }

        progress("Creating Nexus draft…")
        let response = try await client.collectionV3Request("collections", method: "POST", body: [
            "upload_id": uploadID,
            "collection_data": [
                "adult_content": metadata.adultContent,
                "collection_schema_id": 1,
                "collection_manifest": apiManifest
            ]
        ])
        guard let data = response["data"] as? [String: Any], let id = data["id"] as? String,
              let slug = data["slug"] as? String, let revision = data["revision_number"] as? Int else {
            throw NexusError.badResponse("create collection")
        }
        let status = data["revision_status"] as? String ?? "draft"
        let url = URL(string: "https://www.nexusmods.com/games/\(nexusGame)/collections/\(slug)/revisions/\(revision)")!
        var notes: [String] = []
        if !generatedNames.isEmpty { notes.append("Generated outputs were left out: \(generatedNames.joined(separator: ", ")). Run the matching tool after installing the collection.") }
        if !localOutputNames.isEmpty { notes.append("Local Overwrite files were left out: \(localOutputNames.joined(separator: ", ")). Recreate or separately install these files on the destination.") }
        return CollectionPublicationResult(id: id, slug: slug, revision: revision, status: status, url: url, notes: notes)
    }

    /// Local Overwrite content cannot be redistributed through a Nexus collection. The UI uses this to require an
    /// explicit opt-out before it creates a collection that will not contain those files.
    public static func localOverwriteOutputNames(profileName: String, kit: ModKit) -> [String] {
        guard let profile = kit.profile(profileName) else { return [] }
        return localOverwriteOutputNames(profile: profile, kit: kit)
    }

    private static func localOverwriteOutputNames(profile: Profile, kit: ModKit) -> [String] {
        profile.mods.filter(\.enabled).compactMap { kit.mod($0.id) }
            .filter { ModKit.isOverwrite($0.id) && hasFiles(in: kit.stagingFolder($0)) }.map(\.name)
    }

    private static func makeVortexManifest(profile: Profile, mods: [ResolvedMod], metadata: CollectionPublicationMetadata,
                                           gameVersion: String, generatedOutputs: [String], excludedOverwrite: [String]) -> [String: Any] {
        var instructions = metadata.installInstructions.trimmingCharacters(in: .whitespacesAndNewlines)
        var reminders: [String] = []
        if !generatedOutputs.isEmpty {
            reminders.append("Generated output mods were not bundled. Run Pandora or BodySlide after installing if the selected profile used those outputs.")
        }
        if !excludedOverwrite.isEmpty { reminders.append("Local Overwrite files were excluded from this collection. Recreate or separately install them on the destination if they are needed.") }
        instructions = ([instructions] + reminders).filter { !$0.isEmpty }.joined(separator: "\n\n")
        let entries: [[String: Any]] = mods.map { item in
            var source: [String: Any] = ["type": "nexus", "modId": item.modID, "fileId": item.fileID, "updatePolicy": "exact"]
            if let md5 = item.md5, !md5.isEmpty { source["md5"] = md5 }
            if let path = item.record.source?.path, !path.isEmpty { source["logicalFilename"] = URL(fileURLWithPath: path).lastPathComponent }
            var e: [String: Any] = ["name": item.record.name, "phase": 0, "optional": false,
                                    "version": item.record.version, "source": source]
            if let choices = item.record.installChoices, !choices.isEmpty {
                let grouped = Dictionary(grouping: choices.keys.sorted(), by: { key -> String in
                    let parts = key.split(separator: "/", maxSplits: 1).map(String.init); return parts.first ?? ""
                })
                let options = grouped.keys.sorted().map { step in
                    let groups = (grouped[step] ?? []).map { key -> [String: Any] in
                        let parts = key.split(separator: "/", maxSplits: 1).map(String.init)
                        let group = parts.count > 1 ? parts[1] : ""
                        let selected = choices[key] ?? []
                        return ["name": group, "choices": selected.enumerated().map { ["name": $0.element, "idx": $0.offset] as [String: Any] }]
                    }
                    return ["name": step, "groups": groups] as [String: Any]
                }
                e["choices"] = ["type": "fomod", "options": options]
            }
            return e
        }
        var rules: [[String: Any]] = []
        if mods.count > 1 {
            for index in 1..<mods.count {
                let earlier = mods[index - 1], later = mods[index]
                rules.append(["type": "after", "source": ["modId": String(later.modID)], "reference": ["modId": String(earlier.modID)]])
            }
        }
        let loadOrder = profile.loadOrder.map { ["name": $0.name, "enabled": $0.active] as [String: Any] }
        var info: [String: Any] = ["name": metadata.name, "author": metadata.author, "domainName": nexusGame,
                                   "summary": metadata.summary, "description": metadata.description,
                                   "installInstructions": instructions]
        if !gameVersion.isEmpty { info["gameVersions"] = [gameVersion] }
        // The Decky Nexus importer reads the collection's plugin list from `plugins`.
        // SkyrimMT's importer accepts this Vortex key as well as its older `loadOrder` alias.
        return ["info": info, "mods": entries, "modRules": rules, "plugins": loadOrder]
    }

    private static func makeAPImanifest(mods: [ResolvedMod], metadata: CollectionPublicationMetadata,
                                        gameVersion: String) -> [String: Any] {
        let apiMods: [[String: Any]] = mods.map { item in
            var source: [String: Any] = ["type": "nexus", "mod_id": String(item.modID), "file_id": String(item.fileID), "update_policy": "exact"]
            if let md5 = item.md5, !md5.isEmpty { source["md5"] = md5 }
            if let adultContent = item.adultContent { source["adult_content"] = adultContent }
            if let path = item.record.source?.path, !path.isEmpty { source["logical_filename"] = URL(fileURLWithPath: path).lastPathComponent }
            return ["name": item.record.name, "version": item.record.version, "optional": false,
                    "domain_name": nexusGame, "source": source]
        }
        var info: [String: Any] = ["author": metadata.author, "name": metadata.name, "domain_name": nexusGame,
                                   "summary": metadata.summary, "description": metadata.description]
        if !gameVersion.isEmpty { info["game_versions"] = [gameVersion] }
        return ["info": info, "mods": apiMods]
    }

    private static func hasFiles(in folder: URL) -> Bool {
        guard let enumerator = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey],
                                                               options: [.skipsHiddenFiles]) else { return false }
        for case let file as URL in enumerator {
            if (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true { return true }
        }
        return false
    }

    private static func storageFailure(status: Int, data: Data) -> String {
        guard let body = String(data: data, encoding: .utf8) else { return "HTTP \(status)" }
        func value(_ tag: String) -> String? {
            let pattern = "<\(tag)>(.*?)</\(tag)>"
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]),
                  let match = regex.firstMatch(in: body, range: NSRange(body.startIndex..., in: body)),
                  let range = Range(match.range(at: 1), in: body) else { return nil }
            return String(body[range]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let code = value("Code"), message = value("Message")
        if let code, let message { return "HTTP \(status) (\(code)): \(message)" }
        if let code { return "HTTP \(status) (\(code))" }
        if let message { return "HTTP \(status): \(message)" }
        return "HTTP \(status)"
    }
}

extension NexusClient {
    /// Nexus API v3 JSON requests used for the user-initiated collection upload.
    func collectionV3Request(_ path: String, method: String = "GET", body: [String: Any]? = nil) async throws -> [String: Any] {
        guard let key = apiKey, !key.isEmpty else { throw NexusError.noKey }
        guard let url = URL(string: "https://api.nexusmods.com/v3/\(path)") else { throw NexusError.badResponse("collection API URL") }
        var request = URLRequest(url: url, timeoutInterval: 45)
        request.httpMethod = method
        request.setValue(key, forHTTPHeaderField: "apikey")
        request.setValue(appName, forHTTPHeaderField: "Application-Name")
        request.setValue(appVersion, forHTTPHeaderField: "Application-Version")
        request.setValue("\(appName)/\(appVersion) (macOS; Apple Silicon)", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw NexusError.badResponse("collection API response") }
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        let message = collectionAPIErrorMessage(json)
        switch http.statusCode {
        case 200...201: return json
        case 401: throw NexusError.invalidKey
        case 429: throw NexusError.rateLimited(retryAfter: http.value(forHTTPHeaderField: "Retry-After").flatMap(Int.init))
        default: throw NexusError.http(http.statusCode, message)
        }
    }

    /// Nexus returns structured JSON pointer errors for invalid collection manifests. Keep those details so a
    /// rejected mod/file reference can be traced to its manifest entry instead of showing only the generic 422.
    private func collectionAPIErrorMessage(_ json: [String: Any]) -> String {
        let summary = json["detail"] as? String ?? json["message"] as? String ?? json["title"] as? String ?? ""
        let errors = (json["errors"] as? [[String: Any]] ?? []).compactMap { error -> String? in
            guard let detail = error["detail"] as? String, !detail.isEmpty else { return nil }
            let pointer = error["pointer"] as? String
            return pointer.map { "\($0): \(detail)" } ?? detail
        }
        guard !errors.isEmpty else { return summary }
        let shown = errors.prefix(8).joined(separator: "\n")
        let more = errors.count > 8 ? "\n…and \(errors.count - 8) more validation errors" : ""
        return ([summary, shown + more].filter { !$0.isEmpty }).joined(separator: "\n")
    }
}
