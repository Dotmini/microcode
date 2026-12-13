//
//  BillingService.swift
//  MicroCode
//
//  Handles Subscription quota sync and Beam Checkout routing via the live Dotmini Cloud API.
//  Copyright © 2025-2026 Dotmini Software. All rights reserved.
//

import Foundation
import Combine
import MicroCodeAgentKit

enum BillingTier {
    case free
    case pro
    case enterprise

    init(_ parsed: BillingEndpointConfig.ParsedTier) {
        switch parsed {
        case .free: self = .free
        case .pro: self = .pro
        case .enterprise: self = .enterprise
        }
    }
}

final class BillingService: ObservableObject, @unchecked Sendable {
    static let shared = BillingService()

    @Published var tokenBalance: Int = 0
    @Published var currentTier: BillingTier = .free
    @Published var isLoading: Bool = false

    private init() {
        Task {
            try? await fetchBalance()
        }
    }

    // MARK: - Auth Management

    func setAuthToken(_ token: String) {
        // Account credentials are owned by DotminiPlatformKeyService / SupabaseAuthService
        // and refreshed per request.
        _ = token
        Task {
            try? await fetchBalance()
        }
    }

    private func currentToken() async -> String? {
        if let platform = await MainActor.run(body: { DotminiPlatformKeyService.shared.authorizationToken }) {
            return platform
        }
        return await SupabaseAuthService.shared.refreshAccessTokenIfNeeded()
    }

    // MARK: - Compute Pricing Compatibility

    /// Returns the legacy AI-token cost per minute for compute targets.
    /// Cloud GPU billing is metered independently via `CloudGPUService` / `gpu_wallets`.
    func getCostPerMinute(for target: ComputeTarget) -> Int {
        switch target {
        case .localCPU, .localMLX, .localNvidia, .customHPC, .yourCloud, .googleColab, .cloudPremium:
            return 0
        }
    }

    func startComputeSession(for target: ComputeTarget, onInsufficientBalance: @escaping () -> Void) {
        // Cloud GPU usage is metered server-side against `gpu_wallets` in CloudGPUService;
        // do not poll or charge against the un-deployed legacy `/v1/billing/charge` route.
        _ = target
        _ = onInsufficientBalance
    }

    func stopComputeSession() {
        // No local polling timer; kept for ComputeKernel lifecycle compatibility.
    }

    // MARK: - Live Subscription & Beam Checkout API

    /// Fetches the user's live subscription quota and tier from `https://microcode.dotmini.net/api/subscription/status`.
    func fetchBalance() async throws {
        guard let token = await currentToken() else { throw URLError(.userAuthenticationRequired) }

        await MainActor.run { self.isLoading = true }
        defer { Task { @MainActor [weak self] in self?.isLoading = false } }

        let sessionMeta: (uid: String?, email: String?) = await MainActor.run {
            let s = SupabaseAuthService.shared.session
            return (s?.userID, s?.email)
        }
        let statusURL = BillingEndpointConfig.subscriptionStatusURL(
            uid: sessionMeta.uid,
            email: sessionMeta.email
        )
        var request = URLRequest(url: statusURL, timeoutInterval: 8)
        request.httpMethod = "GET"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        var (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode == 401 {
            if let fallbackJWT = await SupabaseAuthService.shared.refreshAccessTokenIfNeeded(force: true),
               !fallbackJWT.isEmpty, fallbackJWT != token {
                request.setValue("Bearer \(fallbackJWT)", forHTTPHeaderField: "Authorization")
                (data, response) = try await URLSession.shared.data(for: request)
            }
        }

        guard let httpResponse = response as? HTTPURLResponse,
              (200...299).contains(httpResponse.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw URLError(.badServerResponse)
        }

        let parsed = BillingEndpointConfig.parseSubscriptionStatus(json: json)
        let tier = BillingTier(parsed.tier)

        await MainActor.run {
            self.tokenBalance = parsed.tokensRemaining
            self.currentTier = tier
        }
    }

    /// Creates a live Beam Checkout session via `https://microcode.dotmini.net/api/payment/beam-checkout`
    /// through `SupabaseAuthService.shared.createSubscriptionCheckout(...)`.
    func buyTokens(packageId: String) async throws -> URL {
        let mapped = BillingEndpointConfig.mapPackageIdToBeamPlan(packageId)
        let session = try await SupabaseAuthService.shared.createSubscriptionCheckout(
            plan: mapped.plan,
            billingInterval: mapped.billingInterval
        )
        return session.checkoutURL
    }

    /// Opens a live Pro subscription checkout session via Beam Checkout.
    func upgradeToPro() async throws -> URL {
        return try await buyTokens(packageId: "pro")
    }
}
