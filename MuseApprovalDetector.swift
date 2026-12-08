import AppKit
import ApplicationServices

private let detectorName = "Muse Approval Detector"
private let museBundleID = "com.meta.endo"

private struct Node {
    let role: String
    let labels: [String]
    let children: [Node]

    var expanded: Bool? = nil
    var element: AXUIElement? = nil
    var hasLossyLabel = false

    var text: [String] {
        labels + children.flatMap(\.text)
    }
}

private struct Report {
    var summary: String
    var rows: [String] = []
    var guidance: String = ""
    var exitCode: Int32 = 0
}

private func read(_ element: AXUIElement, _ attribute: String) -> (AXError, CFTypeRef?) {
    var value: CFTypeRef?
    let result = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
    return (result, value)
}

private func parent(of element: AXUIElement) -> AXUIElement? {
    guard let value = read(element, "AXParent").1, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
    return (value as! AXUIElement)
}

private func approvalSectionContains(_ card: AXUIElement) -> Bool {
    guard let section = parent(of: card), read(section, "AXRole").1 as? String == "AXGroup" else { return false }
    let labels = ["AXTitle", "AXDescription"].compactMap { read(section, $0).1 as? String }
    guard labels.contains("Needs review"), let children = read(section, "AXChildren").1 as? [AXUIElement] else { return false }
    return children.contains { CFEqual($0, card) }
}

private func clean(_ value: String) -> String {
    let scalars = value.unicodeScalars.filter { scalar in
        switch scalar.value {
        case 0x061C, 0x200E...0x200F, 0x202A...0x202E, 0x2066...0x2069:
            return false
        default:
            return true
        }
    }
    return String(scalars).trimmingCharacters(in: .whitespacesAndNewlines)
}

private func snapshot(_ element: AXUIElement, depth: Int, budget: inout Int, incomplete: inout Bool) -> Node? {
    guard depth <= 60, budget > 0 else {
        incomplete = true
        return nil
    }
    budget -= 1

    let role = read(element, "AXRole").1 as? String ?? ""
    let attributes = ["AXStaticText", "AXHeading", "AXTerm", "AXDefinition"].contains(role)
        ? ["AXTitle", "AXDescription", "AXValue"] : ["AXTitle", "AXDescription"]
    var labels: [String] = []
    var hasLossyLabel = false
    for attribute in attributes {
        guard let value = read(element, attribute).1 as? String, !value.isEmpty else { continue }
        let label = clean(String(value.prefix(2_048)))
        if label != value { hasLossyLabel = true }
        if !label.isEmpty, !labels.contains(label) {
            labels.append(label)
        }
    }
    if role == "AXGroup", labels.contains("Chat messages") || labels.contains("Approvals history") {
        return Node(role: role, labels: labels, children: [])
    }

    let (status, children) = read(element, "AXChildren")
    if status != .success && status != .noValue && status != .attributeUnsupported {
        incomplete = true
    }
    let descendants = (children as? [AXUIElement] ?? []).compactMap {
        snapshot($0, depth: depth + 1, budget: &budget, incomplete: &incomplete)
    }
    let expanded = role == "AXButton" ? (read(element, "AXExpanded").1 as? NSNumber)?.boolValue : nil
    return Node(role: role, labels: labels, children: descendants, expanded: expanded, element: element, hasLossyLabel: hasLossyLabel)
}

private func pendingSections(in node: Node) -> [Node] {
    let titledGroup = node.role == "AXGroup" && node.labels.contains("Needs review")
    let hasReviewHeading = node.children.contains { child in
        child.role == "AXHeading" && child.text.contains("Needs review")
    }
    if titledGroup || hasReviewHeading {
        return [node]
    }
    return node.children.flatMap { pendingSections(in: $0) }
}


private struct Approval {
    let title: String
    let summary: String
    var filenames: [String]
    var details: [String]
    let collapsed: Bool
    let disclosure: Node?
    var card: Node? = nil
    var note = ""
}

private let decisionLabels: Set<String> = [
    "allow", "allow once", "always allow", "allow for this task", "more allow options",
    "deny", "deny once", "always deny", "approve", "reject", "confirm", "submit", "cancel",
    "show more", "load more", "see details", "hide details", "review"
]

private func textFields(_ node: Node) -> [(String, String)] {
    // Use only named, non-secret metadata. Text inputs and credential values are never reported.
    let wanted: Set<String> = ["File name", "Filename", "File names", "Destination", "Website", "Number of files",
                               "App", "Action", "Recipient", "To", "Subject", "Domain", "Service"]
    if node.role == "AXDescriptionList" || node.role == "AXList" {
        let labels = node.text
        let terms = node.children.filter { $0.role == "AXTerm" }
        if !terms.isEmpty {
            var pairs: [(String, String)] = []
            var field: String?
            for child in node.children {
                if child.role == "AXTerm" { field = child.text.first(where: wanted.contains) }
                if child.role == "AXDefinition", let field {
                    for value in child.text where !value.isEmpty { pairs.append((field, value)) }
                }
            }
            if !pairs.isEmpty { return pairs }
        }
        return zip(labels, labels.dropFirst()).compactMap { name, value in
            guard wanted.contains(name), !wanted.contains(value), !value.isEmpty else { return nil }
            return (name, value)
        }
    }
    return node.children.flatMap(textFields)
}

private func isDetailsLabel(_ label: String) -> Bool {
    let lower = label.lowercased()
    return ["see details", "hide details", "show details", "view details"].contains { lower.hasSuffix($0) }
}

private func contentLabel(_ text: String) -> String {
    var label = clean(text)
    if isDetailsLabel(label), let details = label.range(of: #"(?:see|hide|show|view) details$"#,
                                                        options: [.regularExpression, .caseInsensitive]) {
        label = clean(String(label[..<details.lowerBound]))
    }
    return label
}

private func makeApproval(title rawTitle: String, summary rawSummary: String, node: Node,
                          collapsed: Bool, disclosure: Node?) -> Approval {
    var title = contentLabel(rawTitle)
    var summary = contentLabel(rawSummary)
    if let question = title.firstIndex(of: "?") {
        let rest = clean(String(title[title.index(after: question)...]))
        title = String(title[...question])
        if !rest.isEmpty, summary.isEmpty || rest.contains(summary) { summary = rest }
    }
    if summary.hasPrefix(title), !title.isEmpty { summary = clean(String(summary.dropFirst(title.count))) }
    let fields = textFields(node)
    var names: [String] = []
    var details: [String] = []
    for (name, value) in fields {
        if ["File name", "File names", "Filename"].contains(name), !names.contains(value) { names.append(value) }
        let pair = "\(name): \(value)"
        if !details.contains(pair) { details.append(pair) }
    }
    return Approval(title: title.isEmpty ? "Pending request" : title, summary: summary,
                    filenames: names, details: details, collapsed: collapsed, disclosure: disclosure, card: node)
}

private func detailToggle(in node: Node) -> Node? {
    if node.role == "AXButton", node.expanded != nil, node.labels.contains(where: isDetailsLabel) { return node }
    for child in node.children {
        if let button = detailToggle(in: child) { return button }
    }
    return nil
}

private func heading(in node: Node) -> String? {
    if node.role == "AXStaticText" || node.role == "AXHeading" {
        return node.labels.first ?? node.children.compactMap { heading(in: $0) }.first
    }
    guard node.role == "AXGroup" else { return nil }
    return node.children.lazy.compactMap { heading(in: $0) }.first
}

private func approvals(in node: Node) -> [Approval] {
    if node.role == "AXHeading" || node.labels.contains("Approvals history") || node.labels.contains("Chat messages") {
        return []
    }
    if node.role == "AXGroup", let group = node.labels.first(where: {
        $0.lowercased() == "approval request" || $0.lowercased().hasPrefix("approval request for ")
    }) {
        let toggle = detailToggle(in: node)
        let title = heading(in: node) ?? group
        let summary = toggle?.labels.map(contentLabel).max(by: { $0.count < $1.count }) ?? ""
        return [makeApproval(title: title, summary: summary, node: node, collapsed: false, disclosure: toggle)]
    }
    if node.role == "AXButton" {
        let labels = node.labels.filter { !decisionLabels.contains($0.lowercased()) }
        let label = labels.max(by: { $0.count < $1.count }) ?? ""
        guard !label.isEmpty || node.expanded != nil && node.labels.isEmpty else { return [] }
        let second = labels.first { $0 != label && !label.contains($0) } ?? ""
        return [makeApproval(title: label, summary: second, node: node, collapsed: true, disclosure: node)]
    }
    return node.children.flatMap { approvals(in: $0) }
}

private func report(for requests: [Approval], incomplete: Bool) -> Report {
    let rows = requests.enumerated().map { index, request in
        (["\(index + 1). \(request.title)", request.summary] + request.details + [request.note])
            .filter { !$0.isEmpty }.joined(separator: "\n")
    }
    return Report(summary: "\(requests.count) pending approval\(requests.count == 1 ? "" : "s")",
                  rows: rows, guidance: incomplete ? "Muse exposed a partial list. Use Check Again to refresh." : "",
                  exitCode: incomplete ? 5 : 0)
}

// Match the expanded Browser card only, using Muse's own labeled transfer fields.
private struct ResumeUploadRule {
    let host: String
    let siteNames: [String]
    let filename: String
    let workspaceFolder: String
    let scheduledTask: String
}

// Add a rule for each specific file, site, and scheduled task you authorize.
private let resumeUploadRules: [ResumeUploadRule] = []

private func hasLossyResumeField(_ node: Node) -> Bool {
    node.hasLossyLabel || node.children.contains(where: hasLossyResumeField)
}

private func resumeFields(_ card: Node) -> [String: String]? {
    let keys: Set<String> = ["Website", "Destination", "Number of files", "File name", "File path"]
    var fields: [String: String] = [:]
    let lists = card.children.filter { ["AXList", "AXDescriptionList"].contains($0.role) }
    for list in lists {
        guard !hasLossyResumeField(list) else { return nil }
        var values: [String] = []
        for entry in list.children {
            let labels = Set(entry.text)
            // A term and its static-text child can expose the same string twice.
            guard labels.count == 1, let value = labels.first else { return nil }
            values.append(value)
        }
        guard values.count.isMultiple(of: 2) else { return nil }
        for index in stride(from: 0, to: values.count, by: 2) {
            let key = values[index]
            guard keys.contains(key), fields[key] == nil else { return nil }
            fields[key] = values[index + 1]
        }
    }
    return Set(fields.keys) == keys ? fields : nil
}

private func resumeDecisionKey(_ card: Node) -> String? {
    guard card.role == "AXGroup", card.labels == ["Approval request for Browser"],
          let fields = resumeFields(card), fields["Number of files"] == "1",
          let host = fields["Website"],
          host.range(of: #"\A(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+myworkdayjobs\.com\z"#,
                     options: .regularExpression) != nil,
          let origin = fields["Destination"], ["https://" + host, "https://" + host + "/"].contains(origin),
          let filename = fields["File name"], filename.lowercased().hasSuffix(".pdf"),
          !filename.contains("/"), !filename.contains("\\"),
          let path = fields["File path"] else { return nil }

    let headings = card.children.filter { $0.role == "AXStaticText" || $0.role == "AXHeading" }
    guard headings.count == 1, let title = headings.first?.labels.first else { return nil }

    let matched = resumeUploadRules.filter { rule in
        let folder = rule.workspaceFolder.split(separator: "/", omittingEmptySubsequences: false)
        guard folder.first == "workspace", folder.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
              !rule.workspaceFolder.contains("\\"), !rule.scheduledTask.isEmpty else { return false }
        return rule.host == host && rule.filename == filename && path == rule.workspaceFolder + "/" + filename
            && title == "Allow Muse to upload this file using Browser for " + rule.scheduledTask + "?"
    }
    guard matched.count == 1, let rule = matched.first else { return nil }

    let opened = card.children.filter { $0.role == "AXButton" && $0.expanded == true }
    guard opened.count == 1, let details = opened.first,
          details.labels.contains(where: { $0.lowercased().hasSuffix("hide details") }) else { return nil }
    let summary = details.labels.max(by: { $0.count < $1.count })?.lowercased() ?? ""
    let quotedSummary = summary.replacingOccurrences(of: "“", with: "\"").replacingOccurrences(of: "”", with: "\"")
    let names = [host] + rule.siteNames.map { $0.lowercased() }.filter { !$0.isEmpty }
    let task = rule.scheduledTask.lowercased()
    guard names.contains(where: {
        quotedSummary.hasPrefix("muse wants to upload a file to " + $0 + " for your scheduled task \"" + task + "\"")
    }) else { return nil }

    return [title, origin, filename, path].joined(separator: "\n")
}

private func identityText(_ text: String) -> String {
    clean(text).split(whereSeparator: \.isWhitespace).joined(separator: " ")
}

private func destinationHint(_ text: String) -> String? {
    let pattern = #"(?:https?://|\b(?:to|on|at)\s+)((?:[a-z0-9-]+\.)+[a-z]{2,})(?=[:/\s.,?!]|$)"#
    guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return nil }
    let range = NSRange(text.startIndex..<text.endIndex, in: text)
    let hosts = regex.matches(in: text, range: range).compactMap { match -> String? in
        guard let host = Range(match.range(at: 1), in: text) else { return nil }
        return text[host].lowercased()
    }
    return Set(hosts).count == 1 ? hosts.first : nil
}

private func sameRequest(_ original: Approval, in cards: [Approval], allowSiteFallback: Bool) -> Approval? {
    let titled = cards.filter { identityText($0.title) == identityText(original.title) }
    let exact = titled.filter { identityText($0.summary) == identityText(original.summary) }
    if !exact.isEmpty { return exact.count == 1 ? exact.first : nil }
    guard allowSiteFallback, let host = destinationHint(original.summary) else { return nil }
    let sameSite = titled.filter { destinationHint($0.summary) == host }
    return sameSite.count == 1 ? sameSite.first : nil
}

private func closedDisclosure(for card: Approval) -> AXUIElement? {
    guard let node = card.disclosure, node.role == "AXButton", node.expanded == false,
          let button = node.element else { return nil }
    var pid: pid_t = 0
    guard AXUIElementGetPid(button, &pid) == .success,
          NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == museBundleID,
          read(button, "AXRole").1 as? String == "AXButton",
          (read(button, "AXExpanded").1 as? NSNumber)?.boolValue == false,
          read(button, "AXEnabled").1 as? Bool == true,
          let cardElement = card.card?.element, approvalSectionContains(cardElement) else { return nil }
    let labels = ["AXTitle", "AXDescription"].compactMap { key -> String? in
        guard let value = read(button, key).1 as? String else { return nil }
        let label = clean(value)
        return label.isEmpty ? nil : label
    }
    guard !labels.isEmpty, Set(labels) == Set(node.labels) else { return nil }
    let lower = labels.map { identityText($0).lowercased() }
    let commands = ["allow", "deny", "approve", "accept", "confirm", "reject", "review",
                    "submit", "send", "sign in", "more allow options", "always allow",
                    "don't allow", "cancel", "continue"]
    for label in lower {
        if label.hasPrefix("allow muse to ") { continue }
        if commands.contains(where: { label == $0 || label.hasPrefix($0 + " ") }) {
            return nil
        }
    }
    if card.collapsed {
        let title = identityText(card.title).lowercased()
        guard CFEqual(button, cardElement), title.hasPrefix("allow muse to "), title.hasSuffix("?"),
              lower.contains(where: { $0.hasPrefix(title) }) else { return nil }
    } else {
        guard let container = parent(of: button), CFEqual(container, cardElement),
              lower.contains(where: { label in ["see details", "show details", "view details"].contains { label == $0 || label.hasSuffix(" " + $0) } }) else { return nil }
    }
    return button
}

private func expandDisclosure(_ card: Approval, press: Bool) -> Bool {
    guard let button = closedDisclosure(for: card) else { return false }
    if press {
        // Only the freshly verified closed disclosure can reach this action.
        return AXUIElementPerformAction(button, kAXPressAction as CFString) == .success
    }
    var settable: DarwinBoolean = false
    if AXUIElementIsAttributeSettable(button, "AXExpanded" as CFString, &settable) == .success,
       settable.boolValue,
       AXUIElementSetAttributeValue(button, "AXExpanded" as CFString, kCFBooleanTrue) == .success {
        return true
    }
    return AXUIElementPerformAction(button, "AXExpand" as CFString) == .success
}

private func disclosureChanged(_ old: Approval, _ new: Approval) -> Bool {
    old.collapsed != new.collapsed || old.disclosure?.expanded != new.disclosure?.expanded
        || old.filenames != new.filenames || old.details != new.details
}

private func inspectedDisclosure(_ original: Approval, allowSiteFallback: Bool, refresh: () -> [Approval]) -> Approval? {
    guard let current = sameRequest(original, in: refresh(), allowSiteFallback: allowSiteFallback) else { return nil }
    if disclosureChanged(original, current) { return current }
    guard closedDisclosure(for: current) != nil else { return current }

    // Some web controls acknowledge AXExpand without opening. Recheck the card before
    // attempting its normal disclosure press. Neither attempt targets a decision button.
    for press in [false, true] {
        guard let fresh = sameRequest(original, in: refresh(), allowSiteFallback: allowSiteFallback) else { return nil }
        if disclosureChanged(current, fresh) { return fresh }
        guard expandDisclosure(fresh, press: press) else { continue }
        for delay in [0.08, 0.16, 0.30] {
            Thread.sleep(forTimeInterval: delay)
            guard let next = sameRequest(original, in: refresh(), allowSiteFallback: allowSiteFallback) else { return nil }
            if disclosureChanged(current, next) { return next }
        }
    }
    return current
}

private func inspectDetails(in initial: [Approval], refresh: () -> [Approval],
                            onCard: (Approval) -> String? = { _ in nil }) -> [Approval] {
    var result = initial
    for index in initial.indices {
        let original = initial[index]
        guard sameRequest(original, in: initial, allowSiteFallback: false) != nil else {
            result[index].note = "Matching requests share this summary. Review their details in Muse."
            continue
        }
        let host = destinationHint(original.summary)
        let allowSiteFallback = host != nil && initial.filter {
            identityText($0.title) == identityText(original.title) && destinationHint($0.summary) == host
        }.count == 1
        guard var current = sameRequest(original, in: refresh(), allowSiteFallback: allowSiteFallback) else {
            result[index].note = "The queue changed during this scan."
            continue
        }
        // Opening one card may collapse another. Keep each card's own verified observations.
        for _ in 0..<2 {
            guard current.disclosure?.expanded == false else { break }
            guard let updated = inspectedDisclosure(current, allowSiteFallback: allowSiteFallback, refresh: refresh) else {
                result[index].note = "The queue changed during this scan."
                break
            }
            guard disclosureChanged(current, updated) else { break }
            current = updated
        }
        if result[index].note.isEmpty {
            result[index] = current
            if let status = onCard(current) { result[index].note = status }
            if current.collapsed || current.disclosure?.expanded == false {
                result[index].note = "Additional details are still collapsed in Muse."
            }
        }
        for filename in original.filenames where !result[index].filenames.contains(filename) {
            result[index].filenames.append(filename)
        }
        for detail in original.details where !result[index].details.contains(detail) {
            result[index].details.append(detail)
        }
    }
    return result
}
private enum Outcome {
    case skipped, sent(String), alreadyHandled, error

    var pressed: Bool {
        if case .sent = self { return true }
        return false
    }

    var message: String? {
        switch self {
        case let .sent(label): return "Selected \(label)."
        case .alreadyHandled: return "Already handled in this session."
        case .error: return "Muse did not confirm the button press. Review this request manually."
        case .skipped: return nil
        }
    }
}

// Only the serialized watch worker uses this set. Do not retry an uncertain press.
private var attemptedKeys: Set<String> = []

private let singleUseDescriptions: Set<String> = [
    "allow once", "allow this request once", "allow this request only", "allow for this request only",
    "allow this time only", "allow only this time"
]

private func singleUseApprovalLabel(_ labels: Set<String>, help: String?) -> String? {
    if labels == ["Allow once"] { return "Allow once" }
    guard labels.contains("Allow") else { return nil }
    let descriptions = labels.subtracting(["Allow"]).map { $0.lowercased() }
    guard descriptions.allSatisfy(singleUseDescriptions.contains) else { return nil }
    let help = help?.lowercased() ?? ""
    if !help.isEmpty, !singleUseDescriptions.contains(help) { return nil }
    return !descriptions.isEmpty || !help.isEmpty ? "Allow" : nil
}

private func approvalButtons(in node: Node) -> [(element: AXUIElement, label: String)] {
    if node.role == "AXButton", !node.hasLossyLabel, let element = node.element,
       node.labels.contains("Allow once") || node.labels.contains("Allow") {
        let help = node.labels.contains("Allow") ? read(element, "AXHelp").1 as? String : nil
        if let label = singleUseApprovalLabel(Set(node.labels), help: help) {
            return [(element, label)]
        }
    }
    return node.children.flatMap { approvalButtons(in: $0) }
}

private func allowVerifiedResume(card: Node, key: String, permission: WatchPermission) -> Outcome {
    guard !attemptedKeys.contains(key) else { return .alreadyHandled }
    guard let element = card.element else { return .skipped }
    var pid: pid_t = 0
    guard AXUIElementGetPid(element, &pid) == .success,
          NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == museBundleID else { return .skipped }
    var budget = 200
    var incomplete = false
    guard let verified = snapshot(element, depth: 0, budget: &budget, incomplete: &incomplete),
          !incomplete, resumeDecisionKey(verified) == key else { return .skipped }
    let buttons = approvalButtons(in: verified).filter { candidate in
        guard let group = parent(of: candidate.element) else { return false }
        if CFEqual(group, element) { return true }
        guard read(group, "AXRole").1 as? String == "AXGroup", let owner = parent(of: group) else { return false }
        return CFEqual(owner, element)
    }
    let allowOnce = buttons.filter { $0.label == "Allow once" }
    let preferred = allowOnce.isEmpty ? buttons : allowOnce
    guard preferred.count == 1, let (button, chosenLabel) = preferred.first,
          AXUIElementSetMessagingTimeout(button, 1) == .success,
          read(button, "AXEnabled").1 as? Bool == true,
          read(button, "AXRole").1 as? String == "AXButton" else { return .skipped }
    let labels = ["AXTitle", "AXDescription"].compactMap { read(button, $0).1 as? String }.filter { !$0.isEmpty }
    let help = chosenLabel == "Allow" ? read(button, "AXHelp").1 as? String : nil
    guard singleUseApprovalLabel(Set(labels), help: help) == chosenLabel,
          approvalSectionContains(element) else { return .skipped }
    return permission.performIfActive {
        attemptedKeys.insert(key)
        return AXUIElementPerformAction(button, kAXPressAction as CFString) == .success ? .sent(chosenLabel) : .error
    }
}

private func checkMuse(permission: WatchPermission? = nil) -> Report {
    guard AXIsProcessTrusted() else {
        return Report(summary: "Mac access is required.", guidance: "Enable Muse Approval Detector in System Settings → Privacy & Security → Device Control and Data Access. Then click Check Again.", exitCode: 2)
    }
    guard let muse = NSRunningApplication.runningApplications(withBundleIdentifier: museBundleID).first(where: { !$0.isTerminated }) else {
        return Report(summary: "Muse is closed.", guidance: "Open Muse and click Check Again.", exitCode: 3)
    }
    let app = AXUIElementCreateApplication(muse.processIdentifier)
    var incomplete = false
    var sectionsVisible = false
    var hasWindows = false
    func refresh() -> [Approval] {
        let (status, value) = read(app, "AXWindows")
        guard status == .success, let windows = value as? [AXUIElement], !windows.isEmpty else {
            incomplete = true
            return []
        }
        hasWindows = true
        var budget = 4_000
        let sections = windows.compactMap { snapshot($0, depth: 0, budget: &budget, incomplete: &incomplete) }
            .flatMap { pendingSections(in: $0) }
        sectionsVisible = !sections.isEmpty
        return sections.flatMap { approvals(in: $0) }
    }
    let initial = refresh()
    guard hasWindows else {
        return Report(summary: "Muse's window could not be read.", guidance: "Open its window, then click Check Again.", exitCode: 4)
    }
    guard sectionsVisible else {
        return Report(summary: "No Needs review section is visible.", guidance: "Open the Approvals panel in Muse and click Check Again.", exitCode: incomplete ? 5 : 0)
    }
    var allowedCount = 0
    let results = CommandLine.arguments.contains("--list") ? initial : inspectDetails(in: initial, refresh: refresh) { observed in
        guard !incomplete, let key = observed.card.flatMap(resumeDecisionKey) else { return nil }
        guard let permission, permission.isActive() else { return "Matches the Workday resume rule." }
        let latest = refresh()
        guard !incomplete, let fresh = sameRequest(observed, in: latest, allowSiteFallback: false),
              let freshCard = fresh.card, resumeDecisionKey(freshCard) == key else { return nil }
        let status = allowVerifiedResume(card: freshCard, key: key, permission: permission)
        if status.pressed { allowedCount += 1 }
        return status.message
    }
    var result = report(for: results, incomplete: incomplete)
    if allowedCount > 0 { result.summary = "Reviewed \(initial.count) requests. Clicked an approval button for \(allowedCount)." }
    return result
}

private func reportText(_ report: Report) -> String {
    ([report.summary] + report.rows + [report.guidance])
        .filter { !$0.isEmpty }.joined(separator: "\n\n")
}

private final class WatchPermission: @unchecked Sendable {
    private let lock = NSLock()
    private var active = true

    func stop() {
        lock.lock()
        active = false
        lock.unlock()
    }

    func isActive() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return active
    }

    func performIfActive(_ action: () -> Outcome) -> Outcome {
        lock.lock()
        defer { lock.unlock() }
        return active ? action() : .skipped
    }
}

private final class DetectorWindow: NSObject, NSWindowDelegate {
    private let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 610, height: 440),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                  backing: .buffered, defer: false)
    private let status = NSTextField(labelWithString: "")
    private let watchButton = NSButton(title: "Start Watching", target: nil, action: nil)
    private let checkButton = NSButton(title: "Check Again", target: nil, action: nil)
    private let scroll = NSTextView.scrollableTextView()
    private let scanQueue = DispatchQueue(label: "local.codex.muse-approval-detector.scan")
    private var permission: WatchPermission?
    private var scanning = false
    private var pendingWatchScan = false
    private var timer: Timer?

    func show() {
        window.title = detectorName
        window.delegate = self
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 440, height: 300)

        let scope = NSTextField(wrappingLabelWithString:
            resumeUploadRules.isEmpty ? "No auto-approval rules configured."
                : "Auto-approval covers one-time uploads that match your Workday rules.")
        scope.font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
        scope.textColor = .secondaryLabelColor
        watchButton.target = self
        watchButton.action = #selector(toggleWatch)
        checkButton.target = self
        checkButton.action = #selector(checkOnce)
        let controls = NSStackView(views: [watchButton, checkButton])
        controls.orientation = .horizontal
        controls.spacing = 8
        if let text = scroll.documentView as? NSTextView {
            text.isEditable = false
            text.isRichText = false
            text.isSelectable = true
            text.font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
            text.textContainerInset = NSSize(width: 8, height: 8)
            text.setAccessibilityLabel("Scan results")
        }
        scroll.borderType = .bezelBorder
        let stack = NSStackView(views: [status, scope, scroll, controls])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        guard let content = window.contentView else { return }
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 16),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16),
            scope.widthAnchor.constraint(equalTo: stack.widthAnchor),
            scroll.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        checkOnce()
    }

    @objc private func toggleWatch() {
        if permission != nil {
            stop()
            // A stopped watcher has no further scans or authority.
            window.close()
            return
        }
        permission = WatchPermission()
        watchButton.title = "Stop Watching"
        timer = Timer.scheduledTimer(timeInterval: 15, target: self,
                                     selector: #selector(watchTick), userInfo: nil, repeats: true)
        watchTick()
    }

    private func stop() {
        permission?.stop()
        permission = nil
        pendingWatchScan = false
        timer?.invalidate()
        timer = nil
    }

    func windowWillClose(_ notification: Notification) {
        stop()
        NSApp.terminate(nil)
    }

    @objc private func checkOnce() {
        scan(using: nil)
    }

    @objc private func watchTick() {
        guard let permission else { return }
        if scanning {
            pendingWatchScan = true
        } else {
            scan(using: permission)
        }
    }

    private func scan(using token: WatchPermission?) {
        guard !scanning else { return }
        scanning = true
        checkButton.isEnabled = false
        status.stringValue = token == nil ? "Checking pending approvals…" : "Watching · Checking pending approvals…"
        scanQueue.async {
            let report = checkMuse(permission: token)
            DispatchQueue.main.async {
                self.scanning = false
                self.checkButton.isEnabled = true
                if let text = self.scroll.documentView as? NSTextView {
                    text.string = reportText(report)
                }
                self.status.stringValue = self.permission == nil ? "Manual check" : "Watching every 15 seconds"
                if self.pendingWatchScan {
                    self.pendingWatchScan = false
                    self.watchTick()
                }
            }
        }
    }
}

private func showDetector() {
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    app.finishLaunching()
    let controller = DetectorWindow()
    controller.show()
    withExtendedLifetime(controller) { app.run() }
}

// Application entry point
if CommandLine.arguments.contains("--request-access") {
    let prompt = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
    let allowed = AXIsProcessTrustedWithOptions([prompt: true] as CFDictionary)
    print(allowed ? "Access granted." : "Enable Muse Approval Detector in System Settings.")
    exit(allowed ? 0 : 2)
}

if CommandLine.arguments.contains("--check") || CommandLine.arguments.contains("--list") {
    let report = checkMuse()
    print(reportText(report))
    exit(report.exitCode)
}

showDetector()
