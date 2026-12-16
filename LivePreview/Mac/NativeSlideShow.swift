import AppKit
import Carbon

/// Only the help text on this Mac includes the stage or numeric system error.
/// The iPad receives the fixed status, never a window title or automation reply.
struct SlideApprovalFailure: Error {
    let status: SlideAccess
    let stage: String
    init(_ status: SlideAccess, _ stage: String) { self.status = status; self.stage = stage }
}

/// macOS grants Automation per presentation app. Retries can see changes in Settings
/// immediately, including when a previous request from the iPad was cancelled mid-prompt.
@MainActor
final class SlideAutomationConsent {
    private var prompted = Set<String>()
    private var pending = [String: Task<OSStatus, Never>]()

    func authorize(_ bundle: String, determine: @escaping @MainActor (Bool) async -> OSStatus) async throws {
        let first = await determine(false)
        try Task.checkCancellation()
        if first == noErr { return }
        guard first == errAEEventWouldRequireUserConsent else { throw failure(first) }

        let result: OSStatus
        if let prompt = pending[bundle] {
            result = await prompt.value
        } else {
            guard prompted.insert(bundle).inserted else { throw NativeSlideShow.Failure.authorization }
            let prompt = Task { await determine(true) }
            pending[bundle] = prompt
            result = await prompt.value
            pending[bundle] = nil
        }
        try Task.checkCancellation()
        guard result == noErr else { throw failure(result) }
        // A running app may have relaunched while another attempt awaited the dialog.
        let current = await determine(false)
        guard current == noErr else { throw failure(current) }
    }

    private func failure(_ status: OSStatus) -> NativeSlideShow.Failure {
        switch status {
        case OSStatus(errAEEventNotPermitted), OSStatus(errAEEventWouldRequireUserConsent): .authorization
        case OSStatus(procNotFound): .unavailable
        default: .system(Int(status))
        }
    }
}

/// Local Apple event commands from the Keynote and PowerPoint scripting dictionaries.
/// Both the native destination and the document reference are fixed before the iPad receives its grant.
@MainActor
final class NativeSlideShow {
    enum Failure: Error, Equatable { case authorization, unavailable, uncertain, system(Int) }
    enum Player: String { case keynote, powerPoint }
    private let player: Player
    private let pid: pid_t
    private let document: NSAppleEventDescriptor
    private let identity: String
    let name: String
    private static let consent = SlideAutomationConsent()

    private init(_ player: Player, pid: pid_t, document: NSAppleEventDescriptor, identity: String, name: String) {
        self.player = player
        self.pid = pid
        self.document = document
        self.identity = identity
        self.name = name
    }

    static func authorize(pid: pid_t, bundle: String) async throws {
        try await consent.authorize(bundle) { ask in
            await Task.detached {
                let address = NSAppleEventDescriptor(processIdentifier: pid)
                guard let descriptor = address.aeDesc else { return OSStatus(procNotFound) }
                return AEDeterminePermissionToAutomateTarget(descriptor, typeWildCard, typeWildCard, ask)
            }.value
        }
    }

    static func capture(pid: pid_t, bundle: String, windowTitle: String, frame: CGRect, hostHandoff: Bool = false) throws -> NativeSlideShow {
        let run = Sender(pid: pid)
        if bundle == "com.microsoft.Powerpoint" {
            let showing = object("pSSw", form: formAbsolutePosition, key: NSAppleEventDescriptor(int32: 1))
            try Self.verifyPowerPointPlayback(showing, namedHandoff: hostHandoff && Self.powerPointDeck(in: windowTitle) != nil, get: run.get)
            let deck = property("pptP", of: showing)
            let name = try run.string("pnam", of: deck)
            let path = try run.string("fNam", of: deck)
            if let visibleDeck = Self.powerPointDeck(in: windowTitle) {
                guard Self.sameName(visibleDeck, name) else {
                    throw SlideApprovalFailure(.nativeIdentity, "PowerPoint’s playback document and its audience window differ.")
                }
            } else {
                let actual = try CGRect(x: run.get("plft", of: showing).doubleValue, y: run.get("ptop", of: showing).doubleValue,
                    width: run.get("pwid", of: showing).doubleValue, height: run.get("hght", of: showing).doubleValue)
                guard abs(frame.minX - actual.minX) <= 3, abs(frame.minY - actual.minY) <= 3,
                      abs(frame.width - actual.width) <= 3, abs(frame.height - actual.height) <= 3 else {
                    throw SlideApprovalFailure(.nativeIdentity, "PowerPoint’s playback window and the selected display geometry differ.")
                }
            }
            let byName = object("pptP", form: formName, key: NSAppleEventDescriptor(string: name))
            return NativeSlideShow(.powerPoint, pid: pid, document: byName, identity: path, name: name)
        }
        guard bundle == "com.apple.Keynote" || bundle == "com.apple.iWork.Keynote",
              try run.get("Plng").booleanValue else { throw SlideApprovalFailure(.nativeInactive, "Keynote reports no active playback.") }
        let front = object("docu", form: formAbsolutePosition, key: NSAppleEventDescriptor(int32: 1))
        let id = try run.string("ID  ", of: front)
        let name = try run.string("pnam", of: front)
        guard !hostHandoff || Self.sameName(windowTitle, name) else {
            throw SlideApprovalFailure(.nativeIdentity, "The chosen Keynote window does not identify the playing document.")
        }
        return NativeSlideShow(.keynote, pid: pid, document: object("docu", form: formUniqueID,
            key: NSAppleEventDescriptor(string: id)), identity: id, name: name)
    }

    nonisolated static func powerPointDeck(in title: String, player: String = "powerpoint slide show") -> String? {
        guard title.last == "]", let bracket = title.firstIndex(of: "[") else { return nil }
        let prefix = title[..<bracket].trimmingCharacters(in: .whitespaces).lowercased()
        guard let dash = prefix.last, ["-", "–", "—"].contains(dash),
              prefix.dropLast().trimmingCharacters(in: .whitespaces) == player else { return nil }
        let name = title[title.index(after: bracket)..<title.index(before: title.endIndex)]
        return name.isEmpty ? nil : String(name)
    }

    nonisolated static func sameName(_ lhs: String, _ rhs: String) -> Bool {
        guard !lhs.isEmpty, !rhs.isEmpty else { return false }
        let name: (String) -> String = { value in
            let suffix = (value as NSString).pathExtension.lowercased()
            return ["key", "pptx", "pptm", "ppt", "ppsx"].contains(suffix) ? (value as NSString).deletingPathExtension : value
        }
        return name(lhs) == name(rhs)
    }

    func verifyDocument(hostHandoff: Bool) throws {
        let run = Sender(pid: pid)
        switch player {
        case .keynote:
            let front = Self.object("docu", form: formAbsolutePosition, key: NSAppleEventDescriptor(int32: 1))
            guard try run.get("Plng").booleanValue else { throw SlideApprovalFailure(.nativeInactive, "Keynote ended playback.") }
            guard try run.string("ID  ", of: front) == identity else {
                throw SlideApprovalFailure(.nativeIdentity, "Keynote’s playing document changed.")
            }
        case .powerPoint:
            let show = Self.property("pSSw", of: document)
            guard try run.string("fNam", of: document) == identity else {
                throw SlideApprovalFailure(.nativeIdentity, "PowerPoint’s playing document changed.")
            }
            try Self.verifyPowerPointPlayback(show, namedHandoff: hostHandoff, get: run.get)
        }
    }

    func step(_ direction: SlideDirection, hostHandoff: Bool, stillFocused: () -> Bool) throws -> Bool {
        try verifyDocument(hostHandoff: hostHandoff)
        // A Space or window may change while the player answers the document queries.
        guard stillFocused() else { return false }
        _ = try Sender(pid: pid).send(Self.navigation(player, direction, pid: pid, document: document))
        return true
    }

    static func navigation(_ player: Player, _ direction: SlideDirection, pid: pid_t,
                           document: NSAppleEventDescriptor) -> NSAppleEventDescriptor {
        let next = direction == .next
        switch player {
        case .keynote:
            // Keynote's document class implements show next / show previous with the document as the tell subject.
            let command = event("Kntc", next ? "steF" : "steB", pid: pid)
            command.setAttribute(document, forKeyword: AEKeyword(keySubjectAttr))
            return command
        case .powerPoint:
            // Both commands require an actual slide show view. A document editor cannot receive them.
            let command = event("sPPT", next ? "SnxS" : "SpvS", pid: pid)
            let show = property("pSSw", of: document)
            command.setParam(property("PSSv", of: show), forKeyword: AEKeyword(keyDirectObject))
            return command
        }
    }

    static func code(_ value: String) -> FourCharCode { value.utf8.reduce(0) { ($0 << 8) | UInt32($1) } }

    private static func event(_ suite: String, _ command: String, pid: pid_t) -> NSAppleEventDescriptor {
        NSAppleEventDescriptor(eventClass: code(suite), eventID: code(command),
            targetDescriptor: NSAppleEventDescriptor(processIdentifier: pid), returnID: AEReturnID(kAutoGenerateReturnID),
            transactionID: AETransactionID(kAnyTransactionID))
    }

    static func object(_ type: String, form: Int, key: NSAppleEventDescriptor,
                       of parent: NSAppleEventDescriptor = .null()) -> NSAppleEventDescriptor {
        let record = NSAppleEventDescriptor.record()
        record.setDescriptor(NSAppleEventDescriptor(typeCode: code(type)), forKeyword: AEKeyword(keyAEDesiredClass))
        record.setDescriptor(NSAppleEventDescriptor(enumCode: OSType(form)), forKeyword: AEKeyword(keyAEKeyForm))
        record.setDescriptor(key, forKeyword: AEKeyword(keyAEKeyData))
        record.setDescriptor(parent, forKeyword: AEKeyword(keyAEContainer))
        return record.coerce(toDescriptorType: typeObjectSpecifier)!
    }

    private static func property(_ name: String, of parent: NSAppleEventDescriptor = .null()) -> NSAppleEventDescriptor {
        object("prop", form: formPropertyID, key: NSAppleEventDescriptor(typeCode: code(name)), of: parent)
    }

    static func verifyPowerPointPlayback(_ show: NSAppleEventDescriptor, namedHandoff: Bool,
                                         get: (String, NSAppleEventDescriptor) throws -> NSAppleEventDescriptor) throws {
        if try get("Actv", show).booleanValue { return }
        // A show behind the local approval window can lack keyboard activation. PowerPoint's
        // documented slide show view must still report an actual position in the approved deck.
        if namedHandoff, try get("ScSp", property("PSSv", of: show)).int32Value > 0 { return }
        throw SlideApprovalFailure(.nativeInactive, "PowerPoint reported no active playback in the approved slide show view.")
    }

    @MainActor private struct Sender {
        let pid: pid_t
        func string(_ name: String, of object: NSAppleEventDescriptor) throws -> String {
            guard let value = try get(name, of: object).stringValue, !value.isEmpty else {
                throw SlideApprovalFailure(.nativeQuery, "The player returned an empty value for property \(name).")
            }
            return value
        }

        func get(_ name: String, of object: NSAppleEventDescriptor = .null()) throws -> NSAppleEventDescriptor {
            let request = event("core", "getd", pid: pid)
            request.setParam(property(name, of: object), forKeyword: AEKeyword(keyDirectObject))
            do {
                guard let value = try send(request).paramDescriptor(forKeyword: AEKeyword(keyDirectObject)) else {
                    throw SlideApprovalFailure(.nativeQuery, "The player omitted the reply for property \(name).")
                }
                return value
            } catch Failure.system(let code) {
                throw SlideApprovalFailure(.nativeQuery, "Reading player property \(name) returned OSStatus \(code).")
            } catch Failure.uncertain {
                throw SlideApprovalFailure(.nativeQuery, "Reading player property \(name) timed out.")
            }
        }

        func send(_ command: NSAppleEventDescriptor) throws -> NSAppleEventDescriptor {
            // Never start an app, display a permission dialog or retry a timed-out slide operation.
            let flags = NSAppleEventDescriptor.SendOptions(rawValue: UInt(kAEDoNotPromptForUserConsent))
            do {
                let reply = try command.sendEvent(options: [.waitForReply, .neverInteract, flags], timeout: 0.75)
                let status = reply.paramDescriptor(forKeyword: AEKeyword(keyErrorNumber))?.int32Value ?? 0
                guard status == noErr else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
                return reply
            } catch {
                switch (error as NSError).code {
                case Int(errAEEventNotPermitted), Int(errAEEventWouldRequireUserConsent): throw Failure.authorization
                case Int(errAETimeout): throw Failure.uncertain
                default: throw Failure.system((error as NSError).code)
                }
            }
        }
    }
}
