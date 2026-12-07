import SwiftUI
import AppKit
import AuthenticationServices

/// Native macOS split-column Welcome screen for MicroCode CoWork Studio.
/// Local-first by default: users can jump straight into their workspace or optionally sign in.
struct FirstLaunchWelcomeView: View {
    @EnvironmentObject private var appState: AppState

    let onComplete: () -> Void

    @State private var showingDotminiID = false
    @State private var email = ""
    @State private var password = ""
    @State private var statusMessage = ""
    @State private var isWorking = false
    @State private var isLocalHovered = false
    @State private var isGoogleHovered = false

    var body: some View {
        ZStack {
            // Native macOS studio surface (no radial nebula or dot-matrix)
            LinearGradient(
                colors: [
                    Color(red: 0.085, green: 0.090, blue: 0.102),
                    Color(red: 0.062, green: 0.066, blue: 0.076)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()

            // Top-right close affordance
            VStack {
                HStack {
                    Spacer()
                    Button(action: onComplete) {
                        Image(systemName: "xmark")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundColor(.white.opacity(0.48))
                            .frame(width: 28, height: 28)
                            .background(Color.white.opacity(0.06))
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Skip and open MicroCode")
                }
                .padding(.top, 18)
                .padding(.trailing, 20)
                Spacer()
            }

            // Two-column MicroCode Studio Welcome Layout
            HStack(spacing: 44) {
                // Left column: Product identity & CoWork pillars
                VStack(alignment: .leading, spacing: 22) {
                    HStack(spacing: 12) {
                        welcomeEmblem
                        VStack(alignment: .leading, spacing: 3) {
                            Text("MicroCode")
                                .font(.system(size: 20, weight: .bold))
                                .foregroundColor(.white.opacity(0.96))
                            Text("Native macOS CoWork Studio")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundColor(.white.opacity(0.55))
                        }
                    }

                    Text("Think, chat, and build\nin one fast workspace.")
                        .font(.system(size: 30, weight: .semibold))
                        .tracking(-0.6)
                        .lineSpacing(3)
                        .foregroundColor(.white.opacity(0.96))

                    VStack(alignment: .leading, spacing: 14) {
                        pillarRow(
                            icon: "bubble.left.and.text.bubble.right",
                            tint: Color.white.opacity(0.82),
                            title: "Chat & CoWork Together",
                            subtitle: "Review changes, plan features, edit files, and run tools side by side."
                        )
                        pillarRow(
                            icon: "person.2",
                            tint: Color.white.opacity(0.82),
                            title: "Parallel Sub-Agents & ACP",
                            subtitle: "Connect Claude Code, Codex, Gemini CLI, OpenCode, or native sub-agents."
                        )
                        pillarRow(
                            icon: "cpu",
                            tint: Color.white.opacity(0.82),
                            title: "Local-First Native Speed",
                            subtitle: "Pure Swift & Metal with your own subscriptions, API keys, or local models."
                        )
                    }
                    .padding(.top, 4)
                }
                .frame(maxWidth: 380, alignment: .leading)

                // Right column: Local-first entry & optional account sync card
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Start Working")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundColor(.white.opacity(0.95))
                        Text("Jump straight into your projects, or sign in to sync settings.")
                            .font(.system(size: 12))
                            .foregroundColor(.white.opacity(0.58))
                    }
                    .padding(.bottom, 4)

                    // Primary Local-First CTA (Crisp monochrome executive button)
                    Button(action: onComplete) {
                        HStack(spacing: 8) {
                            Image(systemName: "arrow.right")
                                .font(.system(size: 12.5, weight: .semibold))
                            Text("Start Locally")
                                .font(.system(size: 13.5, weight: .semibold))
                        }
                        .foregroundColor(.black)
                        .frame(maxWidth: .infinity)
                        .frame(height: 40)
                        .background(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(Color.white.opacity(isLocalHovered ? 1.0 : 0.92))
                        )
                    }
                    .buttonStyle(.plain)
                    .onHover { isLocalHovered = $0 }

                    HStack(spacing: 10) {
                        Rectangle()
                            .fill(Color.white.opacity(0.10))
                            .frame(height: 1)
                        Text("optional account sync")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundColor(.white.opacity(0.42))
                            .fixedSize()
                        Rectangle()
                            .fill(Color.white.opacity(0.10))
                            .frame(height: 1)
                    }
                    .padding(.vertical, 4)

                    // Optional Google OAuth
                    Button(action: startGoogleSignIn) {
                        HStack(spacing: 8) {
                            Image(systemName: "globe")
                                .font(.system(size: 12.5, weight: .medium))
                            Text(isWorking && !showingDotminiID ? "Opening Google…" : "Continue with Google")
                                .font(.system(size: 12.5, weight: .medium))
                        }
                        .foregroundColor(.white.opacity(0.90))
                        .frame(maxWidth: .infinity)
                        .frame(height: 36)
                        .background(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(Color.white.opacity(isGoogleHovered ? 0.11 : 0.065))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .stroke(Color.white.opacity(0.10), lineWidth: 0.75)
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(isWorking)
                    .onHover { isGoogleHovered = $0 }

                    // Optional Dotmini ID toggle
                    Button {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            showingDotminiID.toggle()
                            statusMessage = ""
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "person.crop.circle")
                                .font(.system(size: 12.5))
                            Text(showingDotminiID ? "Hide Dotmini ID" : "Sign in with Dotmini ID")
                                .font(.system(size: 12.5, weight: .medium))
                        }
                        .foregroundColor(.white.opacity(0.76))
                        .frame(maxWidth: .infinity)
                        .frame(height: 36)
                        .background(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(Color.white.opacity(0.04))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .stroke(Color.white.opacity(0.08), lineWidth: 0.75)
                        )
                    }
                    .buttonStyle(.plain)

                    if showingDotminiID {
                        VStack(spacing: 8) {
                            TextField("Email", text: $email)
                                .textFieldStyle(.plain)
                                .font(.system(size: 12.5))
                                .foregroundColor(.white)
                                .padding(.horizontal, 12)
                                .frame(height: 36)
                                .background(fieldBackground)

                            SecureField("Password", text: $password)
                                .textFieldStyle(.plain)
                                .font(.system(size: 12.5))
                                .foregroundColor(.white)
                                .padding(.horizontal, 12)
                                .frame(height: 36)
                                .background(fieldBackground)

                            Button {
                                Task { await signInWithDotminiID() }
                            } label: {
                                Text(isWorking ? "Signing in…" : "Sign in")
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .foregroundColor(.white)
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 35)
                                    .background(
                                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                                            .fill(Color.accentColor.opacity(email.isEmpty || password.isEmpty || isWorking ? 0.35 : 0.92))
                                    )
                            }
                            .buttonStyle(.plain)
                            .disabled(email.isEmpty || password.isEmpty || isWorking)
                        }
                        .padding(.top, 2)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                    }

                    if !statusMessage.isEmpty {
                        Text(statusMessage)
                            .font(.system(size: 11))
                            .foregroundColor(.white.opacity(0.68))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(22)
                .frame(width: 336)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Color.white.opacity(0.045))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(Color.white.opacity(0.09), lineWidth: 0.8)
                )
            }
            .padding(.horizontal, 44)
        }
        .preferredColorScheme(.dark)
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("MicroCodeAccountLoggedIn"))) { _ in
            onComplete()
        }
    }

    private func pillarRow(icon: String, tint: Color, title: String, subtitle: String) -> some View {
        HStack(alignment: .top, spacing: 11) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(tint)
                .frame(width: 26, height: 26)
                .background(tint.opacity(0.14))
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundColor(.white.opacity(0.92))
                Text(subtitle)
                    .font(.system(size: 11.5))
                    .foregroundColor(.white.opacity(0.56))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private var welcomeEmblem: some View {
        if let appIcon = NSApp.applicationIconImage {
            Image(nsImage: appIcon)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: 44, height: 44)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        } else {
            Image(systemName: "chevron.left.forwardslash.chevron.right")
                .font(.system(size: 24, weight: .semibold))
                .foregroundColor(.accentColor)
                .frame(width: 44, height: 44)
        }
    }

    private var fieldBackground: some View {
        RoundedRectangle(cornerRadius: 9, style: .continuous)
            .fill(Color.white.opacity(0.06))
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .stroke(Color.white.opacity(0.11), lineWidth: 0.8)
            )
    }

    private func startGoogleSignIn() {
        isWorking = true
        statusMessage = "Opening secure Dotmini sign-in…"
        Task { @MainActor in
            do {
                try await SupabaseAuthService.shared.startOAuth(provider: "google")
                isWorking = false
            } catch {
                isWorking = false
                statusMessage = error.localizedDescription
            }
        }
    }

    @MainActor
    private func signInWithDotminiID() async {
        isWorking = true
        statusMessage = ""
        defer { isWorking = false }
        do {
            let session = try await SupabaseAuthService.shared.signIn(email: email, password: password)
            AuthService.shared.syncWithWebSession(
                email: session.email,
                token: session.accessToken,
                displayName: session.email.components(separatedBy: "@").first ?? "User"
            )
            onComplete()
        } catch {
            statusMessage = error.localizedDescription
        }
    }
}
