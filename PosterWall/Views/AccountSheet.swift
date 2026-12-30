import SwiftUI
import UIKit

struct AccountSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject var store: WallStore
    @State private var username = APIClient.shared.savedUsername
    @State private var password = APIClient.shared.savedPassword
    @State private var message = ""
    @State private var busy = false
    @State private var switching = false

    private var showLoginForm: Bool { store.user == nil || switching }

    var body: some View {
        NavigationStack {
            Form {
                if let u = store.user {
                    Section("当前账号") {
                        HStack(spacing: 10) {
                            Image(systemName: "person.crop.circle.fill")
                                .font(.title2)
                                .foregroundStyle(.pink)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(u.name.isEmpty ? (u.username.isEmpty ? u.id : u.username) : u.name)
                                    .font(.subheadline.weight(.medium))
                                Text("已登录").font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                        Button("退出登录", role: .destructive) {
                            Task {
                                await store.signOut()
                                switching = false
                                message = "已退出登录"
                            }
                        }
                        Button("切换账号") { switching = true }
                    }
                }

                if showLoginForm {
                Section(store.user == nil ? "登录账号" : "切换到其他账号") {
                    TextField("账号（如 115LTX1）", text: $username)
                        .textContentType(.username)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    SecureField("访问口令", text: $password)
                        .textContentType(.password)
                    Button {
                        busy = true
                        Task {
                            let err = await store.signIn(username, password)
                            busy = false
                            if let e = err {
                                message = e
                            } else {
                                message = ""
                                switching = false
                                await store.refreshUserState()
                                dismiss()
                            }
                        }
                    } label: {
                        HStack {
                            if busy { ProgressView() }
                            Text("登录")
                        }
                    }
                    .disabled(busy || username.isEmpty || password.isEmpty)
                }
                }

                if !message.isEmpty {
                    Section {
                        Text(message).font(.caption).foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("账号")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}

struct LayoutSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var prefs = WallPrefs.shared

    var body: some View {
        NavigationStack {
            Form {
                Section("封面样式") {
                    Picker("卡片布局", selection: $prefs.coverMode) {
                        ForEach(CoverLayoutMode.allCases) { m in
                            Text(m.label).tag(m)
                        }
                    }
                    .pickerStyle(.segmented)
                    Text(prefs.coverMode == .portrait ? "竖版海报（2:3），信息密度高" : "横版大图（1.484:1），按宽幅封面展示")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                if prefs.coverMode == .portrait {
                    Section("每行卡片数") {
                        Picker("列数", selection: $prefs.columns) {
                            Text("自适应").tag(0)
                            Text("3 列").tag(3)
                            Text("4 列").tag(4)
                            Text("5 列").tag(5)
                        }
                    }
                }

                Section("图片质量") {
                    Toggle("节省流量（低清封面）", isOn: $prefs.imageSaver)
                    Text(prefs.imageSaver ? "卡片使用省流量档（320px），详情使用均衡档" : "卡片使用均衡档（600px），详情使用高清原图")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("显示设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}
