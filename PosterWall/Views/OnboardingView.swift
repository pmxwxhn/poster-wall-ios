import SwiftUI
import UIKit

enum SetupPhase: Equatable {
    case probing
    case login
    case failed
    case ready
}

struct ProbeCandidate: Identifiable, Equatable {
    enum State: Equatable {
        case waiting
        case checking
        case ok
        case fail
    }
    let id: String
    let label: String
    let address: String
    var state: State = .waiting
}

struct OnboardingView: View {
    let phase: SetupPhase
    let candidates: [ProbeCandidate]
    let connectedAddress: String
    let loginError: String
    let onRetry: () -> Void
    let onLogin: (String, String) -> Void
    let onOpenSettings: () -> Void

    @State private var username = APIClient.shared.savedUsername
    @State private var password = APIClient.shared.savedPassword
    @State private var busy = false

    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                brand
                content
            }
            .padding(.horizontal, 24)
            .padding(.top, 56)
            .padding(.bottom, 32)
        }
        .background(Color(.systemBackground).ignoresSafeArea())
        .onChange(of: loginError) { _, _ in busy = false }
    }

    private var brand: some View {
        VStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 24)
                    .fill(LinearGradient(colors: [Color(red: 0.95, green: 0.28, blue: 0.58),
                                                  Color(red: 0.82, green: 0.22, blue: 0.48)],
                                         startPoint: .top, endPoint: .bottom))
                    .frame(width: 92, height: 120)
                    .shadow(color: .pink.opacity(0.35), radius: 22, y: 10)
                Image(systemName: "play.fill")
                    .font(.system(size: 34))
                    .foregroundStyle(.white)
                    .offset(x: 4)
            }
            Text("影视中心")
                .font(.title2.weight(.bold))
            Text("个人媒体海报墙")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var content: some View {
        switch phase {
        case .probing:
            probingView
        case .login:
            loginView
        case .failed:
            failedView
        case .ready:
            EmptyView()
        }
    }

    private var probingView: some View {
        VStack(spacing: 16) {
            HStack(spacing: 10) {
                ProgressView()
                Text("正在自动检测当前网络…")
                    .font(.subheadline.weight(.medium))
            }
            Text("会依次探测局域网与公网站点，连通后再提示登录")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            VStack(spacing: 10) {
                ForEach(candidates) { c in
                    probeRow(c)
                }
            }
            .padding(.top, 8)
        }
        .frame(maxWidth: .infinity)
    }

    private func probeRow(_ c: ProbeCandidate) -> some View {
        HStack(spacing: 12) {
            statusIcon(c.state)
            VStack(alignment: .leading, spacing: 2) {
                Text(c.label).font(.subheadline.weight(.medium))
                Text(c.address).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            statusText(c.state)
        }
        .padding(12)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
    }

    @ViewBuilder
    private func statusIcon(_ s: ProbeCandidate.State) -> some View {
        switch s {
        case .waiting:
            Image(systemName: "circle").foregroundStyle(.secondary)
        case .checking:
            ProgressView().scaleEffect(0.75)
        case .ok:
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .fail:
            Image(systemName: "xmark.circle.fill").foregroundStyle(.orange)
        }
    }

    @ViewBuilder
    private func statusText(_ s: ProbeCandidate.State) -> some View {
        switch s {
        case .waiting: Text("待检测").font(.caption2).foregroundStyle(.secondary)
        case .checking: Text("检测中").font(.caption2).foregroundStyle(.secondary)
        case .ok: Text("已连通").font(.caption2).foregroundStyle(.green)
        case .fail: Text("不可达").font(.caption2).foregroundStyle(.orange)
        }
    }

    private var loginView: some View {
        VStack(spacing: 18) {
            HStack(spacing: 8) {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                Text("站点已连接").font(.subheadline.weight(.semibold))
            }
            Text(connectedAddress)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)

            VStack(spacing: 12) {
                TextField("账号（如 115LTX1）", text: $username)
                    .textContentType(.username)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .padding(12)
                    .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 10))

                SecureField("访问口令", text: $password)
                    .textContentType(.password)
                    .padding(12)
                    .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 10))

                if !loginError.isEmpty {
                    Text(loginError)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .multilineTextAlignment(.center)
                }

                Button {
                    busy = true
                    onLogin(username, password)
                } label: {
                    HStack {
                        if busy { ProgressView().tint(.white) }
                        Text("登录并进入")
                            .fontWeight(.semibold)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                }
                .buttonStyle(.borderedProminent)
                .tint(.pink)
                .disabled(busy || username.isEmpty || password.isEmpty)
            }

            Button("更换站点地址") { onOpenSettings() }
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var failedView: some View {
        VStack(spacing: 16) {
            Image(systemName: "wifi.exclamationmark")
                .font(.system(size: 42))
                .foregroundStyle(.orange)
            Text("未找到可用的站点")
                .font(.headline)
            Text("请确认已连接家庭 WiFi，或检查公网地址与网络代理后重试")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            VStack(spacing: 8) {
                ForEach(candidates) { c in
                    probeRow(c)
                }
            }

            HStack(spacing: 10) {
                Button("重新检测") { onRetry() }
                    .buttonStyle(.borderedProminent)
                    .tint(.pink)
                Button("手动设置") { onOpenSettings() }
                    .buttonStyle(.bordered)
            }
        }
    }
}
