import Foundation

/// Distinguishes a Codex permission hook from a permission request that is
/// actually routed to the user. Codex emits the hook before choosing between
/// Auto Review and interactive approval, so the hook name alone is not enough.
enum CodexPermissionRequestFilter {
    private static let rolloutTailSize = 256 * 1024
    private static let automaticReviewers = ["auto_review", "guardian_subagent"]

    static func shouldSuppress(payload: Data) -> Bool {
        guard let hook = jsonObject(from: payload) else { return false }

        // Prefer explicit routing fields if a newer Codex includes them in the
        // hook payload. This also makes the filter forward-compatible without
        // depending on a rollout file.
        if let decision = route(in: hook)?.suppressionDecision {
            return decision
        }

        guard let transcriptPath = string(in: hook, keys: ["transcript_path", "transcriptPath"]),
              let turnID = string(in: hook, keys: ["turn_id", "turnId"]),
              !transcriptPath.isEmpty, !turnID.isEmpty,
              let route = routeFromRollout(at: URL(fileURLWithPath: transcriptPath), turnID: turnID)
        else {
            // Unknown or unreadable state must remain visible so a real human
            // approval is never silently missed.
            return false
        }

        return route.suppressionDecision ?? false
    }

    private static func routeFromRollout(at url: URL, turnID: String) -> ApprovalRoute? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }

        guard let fileSize = try? handle.seekToEnd() else { return nil }
        let tailStart = fileSize > UInt64(rolloutTailSize)
            ? fileSize - UInt64(rolloutTailSize)
            : 0

        if let tail = read(handle: handle, from: tailStart),
           let route = route(inRolloutData: tail, turnID: turnID, discardLeadingFragment: tailStart > 0) {
            return route
        }

        // A resumed or very active turn can have its context farther back than
        // the fast tail window. Fall back to the full file only when necessary.
        guard tailStart > 0,
              let full = read(handle: handle, from: 0)
        else { return nil }
        return route(inRolloutData: full, turnID: turnID, discardLeadingFragment: false)
    }

    private static func read(handle: FileHandle, from offset: UInt64) -> Data? {
        do {
            try handle.seek(toOffset: offset)
            return try handle.readToEnd()
        } catch {
            return nil
        }
    }

    private static func route(
        inRolloutData data: Data,
        turnID: String,
        discardLeadingFragment: Bool
    ) -> ApprovalRoute? {
        var lines = data.split(separator: 0x0A, omittingEmptySubsequences: true)
        if discardLeadingFragment, !lines.isEmpty {
            lines.removeFirst()
        }

        for line in lines.reversed() {
            guard let record = jsonObject(from: Data(line)),
                  string(in: record, keys: ["type"]) == "turn_context",
                  let context = record["payload"] as? [String: Any],
                  string(in: context, keys: ["turn_id", "turnId"]) == turnID
            else { continue }
            return route(in: context)
        }
        return nil
    }

    private static func route(in object: [String: Any]) -> ApprovalRoute? {
        let approvalContext = object["approval_context"] as? [String: Any]
            ?? object["approvalContext"] as? [String: Any]
        let reviewer = string(
            in: approvalContext ?? object,
            keys: ["approvals_reviewer", "approvalsReviewer"]
        ) ?? string(in: object, keys: ["approvals_reviewer", "approvalsReviewer"])
        let policy = string(
            in: approvalContext ?? object,
            keys: ["approval_policy", "approvalPolicy"]
        ) ?? string(in: object, keys: ["approval_policy", "approvalPolicy"])

        guard reviewer != nil || policy != nil else { return nil }
        return ApprovalRoute(reviewer: reviewer, policy: policy)
    }

    private static func string(in object: [String: Any], keys: [String]) -> String? {
        for key in keys {
            if let value = object[key] as? String { return value }
        }
        return nil
    }

    private static func jsonObject(from data: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    private struct ApprovalRoute {
        let reviewer: String?
        let policy: String?

        var suppressionDecision: Bool? {
            if policy == "never" { return true }
            guard policy == "on-request", let reviewer else { return nil }
            return Self.isAutomaticReviewer(reviewer)
        }

        private static func isAutomaticReviewer(_ reviewer: String?) -> Bool {
            guard let reviewer else { return false }
            return CodexPermissionRequestFilter.automaticReviewers.contains(reviewer)
        }
    }
}
