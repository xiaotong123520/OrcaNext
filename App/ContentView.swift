import SwiftUI
import Security

struct ChatMessage: Codable, Identifiable {
    var id = UUID()
    var role: String
    var content: String
}

struct ChatSession: Codable, Identifiable {
    var id = UUID()
    var title: String = "新会话"
    var messages: [ChatMessage] = []
}

enum Keychain {
    static func save(_ value: String) {
        let data = Data(value.utf8)
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrAccount as String: "orcanext-api-key"]
        SecItemDelete(query as CFDictionary)
        var add = query
        add[kSecValueData as String] = data
        SecItemAdd(add as CFDictionary, nil)
    }
    static func load() -> String {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrAccount as String: "orcanext-api-key",
                                    kSecReturnData as String: true]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }
}

@MainActor
final class Store: ObservableObject {
    @Published var sessions: [ChatSession] = []
    @Published var selectedID: UUID?
    @Published var sending = false
    @AppStorage("baseURL") var baseURL = "https://api.openai.com/v1"
    @AppStorage("model") var model = "gpt-4o-mini"
    @Published var apiKey: String = Keychain.load()

    var currentIndex: Int? { sessions.firstIndex { $0.id == selectedID } }

    init() { load() }

    func load() {
        if let data = UserDefaults.standard.data(forKey: "sessions"),
           let decoded = try? JSONDecoder().decode([ChatSession].self, from: data),
           !decoded.isEmpty {
            sessions = decoded
        } else {
            sessions = [ChatSession()]
        }
        selectedID = sessions.first?.id
    }

    func persist() {
        if let data = try? JSONEncoder().encode(sessions) {
            UserDefaults.standard.set(data, forKey: "sessions")
        }
    }

    func newSession() {
        let s = ChatSession()
        sessions.insert(s, at: 0)
        selectedID = s.id
        persist()
    }

    func saveKey() { Keychain.save(apiKey) }

    func send(_ text: String) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let idx = currentIndex else { return }
        sessions[idx].messages.append(ChatMessage(role: "user", content: trimmed))
        if sessions[idx].title == "新会话" {
            sessions[idx].title = String(trimmed.prefix(18))
        }
        sessions[idx].messages.append(ChatMessage(role: "assistant", content: ""))
        let replyID = sessions[idx].messages.last!.id
        persist()
        sending = true
        defer { sending = false; persist() }

        guard !apiKey.isEmpty else {
            setReply(replyID, "还没填密钥。去设置里填接口地址、模型和密钥，填完就能直接聊，不用配对 Mac。")
            return
        }
        let history = sessions[idx].messages.dropLast().map { ["role": $0.role, "content": $0.content] }
        var request = URLRequest(url: URL(string: baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/chat/completions")!)
        request.httpMethod = "POST"
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: [
            "model": model, "messages": history, "stream": true
        ])
        do {
            let (bytes, response) = try await URLSession.shared.bytes(for: request)
            if let http = response as? HTTPURLResponse, http.statusCode >= 400 {
                setReply(replyID, "接口报错 \(http.statusCode)，检查地址、模型和密钥。")
                return
            }
            var full = ""
            for try await line in bytes.lines {
                guard line.hasPrefix("data:") else { continue }
                let payload = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)
                if payload == "[DONE]" { break }
                if let data = payload.data(using: .utf8),
                   let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let choices = obj["choices"] as? [[String: Any]],
                   let delta = choices.first?["delta"] as? [String: Any],
                   let piece = delta["content"] as? String {
                    full += piece
                    setReply(replyID, full)
                }
            }
            if full.isEmpty { setReply(replyID, "接口没返回内容。") }
        } catch {
            setReply(replyID, "连接失败：\(error.localizedDescription)")
        }
    }

    private func setReply(_ id: UUID, _ text: String) {
        for i in sessions.indices {
            if let j = sessions[i].messages.firstIndex(where: { $0.id == id }) {
                sessions[i].messages[j].content = text
            }
        }
    }
}

struct ContentView: View {
    @StateObject private var store = Store()
    @AppStorage("seenNotice") private var seenNotice = false
    @State private var showNotice = false

    var body: some View {
        TabView {
            ChatView(store: store)
                .tabItem { Label("聊天", systemImage: "bubble.left.and.bubble.right") }
            FilesView()
                .tabItem { Label("文件", systemImage: "folder") }
            TerminalView()
                .tabItem { Label("终端", systemImage: "terminal") }
            SettingsView(store: store, showNotice: $showNotice)
                .tabItem { Label("设置", systemImage: "gearshape") }
        }
        .onAppear { if !seenNotice { showNotice = true } }
        .sheet(isPresented: $showNotice) {
            NoticeView {
                seenNotice = true
                showNotice = false
            }
        }
    }
}

struct NoticeView: View {
    var done: () -> Void
    @State private var seconds = 10
    var body: some View {
        VStack(spacing: 18) {
            Text("使用提示").font(.title2.bold())
            Text("严禁倒卖，谁倒卖死全家").font(.headline)
            Text("作者 Tong · 微信 CintaLt").foregroundStyle(.secondary)
            Button(seconds > 0 ? "确定（\(seconds) 秒）" : "确定") { done() }
                .buttonStyle(.borderedProminent)
                .disabled(seconds > 0)
        }
        .padding()
        .onAppear {
            Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { timer in
                if seconds > 0 { seconds -= 1 } else { timer.invalidate() }
            }
        }
    }
}

struct ChatView: View {
    @ObservedObject var store: Store
    @State private var input = ""

    var body: some View {
        NavigationStack {
            VStack {
                if let idx = store.currentIndex {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 12) {
                                ForEach(store.sessions[idx].messages) { msg in
                                    HStack {
                                        if msg.role == "user" { Spacer() }
                                        Text(msg.content.isEmpty ? "…" : msg.content)
                                            .padding(10)
                                            .background(msg.role == "user" ? Color.blue : Color.gray.opacity(0.18))
                                            .foregroundStyle(msg.role == "user" ? .white : .primary)
                                            .clipShape(RoundedRectangle(cornerRadius: 14))
                                            .textSelection(.enabled)
                                        if msg.role != "user" { Spacer() }
                                    }
                                    .id(msg.id)
                                }
                            }
                            .padding()
                        }
                        .onChange(of: store.sessions[idx].messages.count) { _ in
                            if let last = store.sessions[idx].messages.last {
                                proxy.scrollTo(last.id, anchor: .bottom)
                            }
                        }
                    }
                }
                HStack {
                    TextField("发消息，不用配对", text: $input, axis: .vertical)
                        .textFieldStyle(.roundedBorder)
                    Button("发送") {
                        let text = input
                        input = ""
                        Task { await store.send(text) }
                    }
                    .disabled(store.sending || input.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                .padding()
            }
            .navigationTitle("OrcaNext")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Menu {
                        ForEach(store.sessions) { s in
                            Button(s.title) { store.selectedID = s.id }
                        }
                    } label: { Image(systemName: "list.bullet") }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { store.newSession() } label: { Image(systemName: "square.and.pencil") }
                }
            }
        }
    }
}

enum Workspace {
    static var dir: URL {
        let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Workspace", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }
    static func files() -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil))?
            .sorted { $0.lastPathComponent < $1.lastPathComponent } ?? []
    }
}

struct FilesView: View {
    @State private var files: [URL] = Workspace.files()
    @State private var editing: URL?
    @State private var text = ""

    var body: some View {
        NavigationStack {
            List {
                ForEach(files, id: \.self) { url in
                    Button(url.lastPathComponent) {
                        editing = url
                        text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
                    }
                }
                .onDelete { offsets in
                    offsets.forEach { try? FileManager.default.removeItem(at: files[$0]) }
                    files = Workspace.files()
                }
            }
            .navigationTitle("本机文件")
            .toolbar {
                Button {
                    let url = Workspace.dir.appendingPathComponent("note-\(Int(Date().timeIntervalSince1970)).md")
                    try? "# 新文件\n".write(to: url, atomically: true, encoding: .utf8)
                    files = Workspace.files()
                } label: { Image(systemName: "plus") }
            }
            .sheet(isPresented: Binding(get: { editing != nil }, set: { if !$0 { editing = nil } })) {
                if let url = editing {
                    NavigationStack {
                        TextEditor(text: $text).padding()
                            .navigationTitle(url.lastPathComponent)
                            .toolbar {
                                Button("保存") {
                                    try? text.write(to: url, atomically: true, encoding: .utf8)
                                    editing = nil
                                }
                            }
                    }
                }
            }
        }
    }
}

struct TerminalView: View {
    @State private var lines: [String] = ["OrcaNext 本机终端，输入 help"]
    @State private var input = ""

    var body: some View {
        NavigationStack {
            VStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                            Text(line).font(.system(.footnote, design: .monospaced))
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding()
                }
                HStack {
                    Text("$").font(.system(.body, design: .monospaced))
                    TextField("help", text: $input)
                        .font(.system(.body, design: .monospaced))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .onSubmit(run)
                    Button("运行", action: run)
                }
                .padding()
            }
            .navigationTitle("终端")
        }
    }

    func run() {
        let cmd = input.trimmingCharacters(in: .whitespaces)
        input = ""
        guard !cmd.isEmpty else { return }
        lines.append("$ \(cmd)")
        let parts = cmd.split(separator: " ", maxSplits: 1).map(String.init)
        switch parts.first ?? "" {
        case "help":
            lines.append("help / ls / pwd / cat <文件> / echo <文字> / date / whoami / clear")
        case "ls":
            let names = Workspace.files().map(\.lastPathComponent)
            lines.append(names.isEmpty ? "(空)" : names.joined(separator: "\n"))
        case "pwd":
            lines.append(Workspace.dir.path)
        case "cat":
            if parts.count > 1,
               let content = try? String(contentsOf: Workspace.dir.appendingPathComponent(parts[1]), encoding: .utf8) {
                lines.append(content)
            } else { lines.append("cat: 文件不存在") }
        case "echo":
            lines.append(parts.count > 1 ? parts[1] : "")
        case "date":
            lines.append(Date().formatted())
        case "whoami":
            lines.append("Tong")
        case "clear":
            lines = []
        default:
            lines.append("本机终端只支持 help 里列的命令，没有 Mac 配对就跑不了 Mac 命令。")
        }
    }
}

struct SettingsView: View {
    @ObservedObject var store: Store
    @Binding var showNotice: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section("接口（直连，不配对）") {
                    TextField("接口地址", text: $store.baseURL)
                        .autocorrectionDisabled().textInputAutocapitalization(.never)
                    TextField("模型", text: $store.model)
                        .autocorrectionDisabled().textInputAutocapitalization(.never)
                    SecureField("密钥（只存本机）", text: $store.apiKey)
                    Button("保存密钥") { store.saveKey() }
                }
                Section("关于") {
                    Text("作者 Tong · 微信 CintaLt")
                    Text("版本 1.0.0 build1")
                    Button("重看须知") { showNotice = true }
                }
            }
            .navigationTitle("设置")
        }
    }
}
