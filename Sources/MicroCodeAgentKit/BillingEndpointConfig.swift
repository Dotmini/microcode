import Foundation

/// Canonical live Dotmini Cloud billing & subscription endpoints.
/// Replaces the un-deployed legacy `/v1/billing/*` routes.
public enum BillingEndpointConfig {
    public static let subscriptionStatusURL = URL(string: "https://microcode.dotmini.net/api/subscription/status")!
    public static let beamCheckoutURL = URL(string: "https://microcode.dotmini.net/api/payment/beam-checkout")!
    public static let paymentVerifyURL = URL(string: "https://microcode.dotmini.net/api/payment/verify")!

    /// Builds the live `/api/subscription/status` URL including `uid` and `email` query parameters when available
    /// (matching `SupabaseAuthService`'s canonical contract).
    public static func subscriptionStatusURL(uid: String?, email: String?) -> URL {
        var components = URLComponents(url: subscriptionStatusURL, resolvingAgainstBaseURL: false)
        var items: [URLQueryItem] = []
        if let uid = uid?.trimmingCharacters(in: .whitespacesAndNewlines), !uid.isEmpty {
            items.append(URLQueryItem(name: "uid", value: uid))
        }
        if let email = email?.trimmingCharacters(in: .whitespacesAndNewlines), !email.isEmpty {
            items.append(URLQueryItem(name: "email", value: email))
        }
        if !items.isEmpty {
            components?.queryItems = items
        }
        return components?.url ?? subscriptionStatusURL
    }

    public enum ParsedTier: String, Equatable, Sendable {
        case free
        case pro
        case enterprise
    }

    /// Maps legacy package identifiers (e.g. `sub_pro_monthly`) or direct Beam plan keys onto live Beam Checkout plan IDs.
    public static func mapPackageIdToBeamPlan(_ packageId: String) -> (plan: String, billingInterval: String) {
        let lower = packageId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch lower {
        case "sub_pro_monthly", "pro", "pro_monthly", "microai_pro":
            return ("pro", "monthly")
        case "sub_pro_yearly", "pro_yearly", "pro_annual":
            return ("pro", "yearly")
        case "sub_lite_monthly", "lite", "microai_lite":
            return ("lite", "monthly")
        case "sub_advanced_monthly", "advanced", "microai_advanced":
            return ("advanced", "monthly")
        case "sub_business_monthly", "business", "microai_business":
            return ("business", "monthly")
        case "bundle_pro", "microcode_ai_bundle":
            return ("bundle_pro", "monthly")
        case "sub_enterprise_monthly", "enterprise":
            return ("enterprise", "monthly")
        default:
            return (lower.isEmpty ? "pro" : lower, "monthly")
        }
    }

    /// Parses live `/api/subscription/status` JSON into remaining token quota and tier.
    /// When `tokensRemaining` is omitted and `ai_quota` + `ai_used` are returned, computes `max(0, ai_quota - ai_used)`.
    public static func parseSubscriptionStatus(json: [String: Any]) -> (tokensRemaining: Int, tier: ParsedTier) {
        let explicitRemaining = (json["tokensRemaining"] as? Int)
            ?? (json["tokensRemaining"] as? NSNumber)?.intValue
        let remaining: Int
        if let explicitRemaining {
            remaining = explicitRemaining
        } else {
            let quota = (json["ai_quota"] as? Int)
                ?? (json["ai_quota"] as? NSNumber)?.intValue
                ?? 0
            let used = (json["ai_used"] as? Int)
                ?? (json["ai_used"] as? NSNumber)?.intValue
                ?? 0
            remaining = quota - max(0, used)
        }
        let plan = ((json["plan"] as? String) ?? "free").lowercased()
        let tier: ParsedTier
        if plan.contains("enterprise") || plan.contains("admin") || plan.contains("bundle") || plan.contains("advanced") || plan.contains("business") {
            tier = .enterprise
        } else if plan.contains("pro") || plan.contains("lite") {
            tier = .pro
        } else {
            tier = .free
        }
        return (max(0, remaining), tier)
    }
}
