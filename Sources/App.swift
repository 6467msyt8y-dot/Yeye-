import SwiftUI

@main
struct ChatApp: App {
    @State private var model = Model()
    var body: some Scene {
        WindowGroup {
            TabView {
                Tab("Чаты", systemImage: "bubble.left.and.bubble.right.fill") { ChatList(model: model) }
                Tab("Настройки", systemImage: "gearshape.fill") { SettingsView(model: model) }
            }
            .preferredColorScheme(.dark)
            .task { model.connect() }
        }
    }
}

struct Message: Identifiable, Codable {
    var id = UUID()
    var chat: String
    var text: String
    var mine: Bool
    var sent = false
}

struct Packet: Codable {
    var id: UUID
    var chat: String
    var text: String
}

func load<T: Decodable>(_ key: String) -> T? {
    UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
}
func store<T: Encodable>(_ value: T, _ key: String) {
    UserDefaults.standard.set(try? JSONEncoder().encode(value), forKey: key)
}

@MainActor @Observable
final class Model {
    var messages: [Message] = load("messages") ?? [] { didSet { store(messages, "messages") } }
    var chats: [String] = load("chats") ?? ["Общий чат", "Избранное"] { didSet { store(chats, "chats") } }
    var server = UserDefaults.standard.string(forKey: "server") ?? "ws://192.168.1.10:8080"
    var status = "Подключение…"
    var online = false
    @ObservationIgnored private var socket: URLSessionWebSocketTask?
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var flushing = false

    func connect() {
        loop?.cancel()
        socket?.cancel()
        online = false
        UserDefaults.standard.set(server, forKey: "server")
        loop = Task {
            while !Task.isCancelled {
                await session()
                for second in (1...5).reversed() {
                    if Task.isCancelled { return }
                    status = "Нет соединения, повтор через \(second) с"
                    try? await Task.sleep(for: .seconds(1))
                }
            }
        }
    }

    private func session() async {
        status = "Подключение…"
        guard let url = URL(string: server), ["ws", "wss"].contains(url.scheme), url.host() != nil else { return }
        var request = URLRequest(url: url)
        request.timeoutInterval = 8
        let ws = URLSession.shared.webSocketTask(with: request)
        socket = ws
        ws.resume()
        defer { ws.cancel() }
        do {
            try await ws.send(.string(#"{"type":"hello"}"#))
            try Task.checkCancellation()
            online = true
            status = "В сети"
            Task { await flush() }
            while true {
                if case .string(let text) = try await ws.receive() { accept(text) }
            }
        } catch {}
        if !Task.isCancelled { online = false }
    }

    private func accept(_ text: String) {
        guard let p = try? JSONDecoder().decode(Packet.self, from: Data(text.utf8)),
              !messages.contains(where: { $0.id == p.id }) else { return }
        if !chats.contains(p.chat) { chats.append(p.chat) }
        messages.append(Message(id: p.id, chat: p.chat, text: p.text, mine: false, sent: true))
    }

    func send(_ text: String, to chat: String) {
        messages.append(Message(chat: chat, text: text, mine: true))
        Task { await flush() }
    }

    private func flush() async {
        guard online, !flushing, let socket else { return }
        flushing = true
        defer { flushing = false }
        while let m = messages.first(where: { $0.mine && !$0.sent }) {
            guard let data = try? JSONEncoder().encode(Packet(id: m.id, chat: m.chat, text: m.text)),
                  (try? await socket.send(.string(String(decoding: data, as: UTF8.self)))) != nil
            else { return }
            if let i = messages.firstIndex(where: { $0.id == m.id }) { messages[i].sent = true }
        }
    }
}

struct ChatList: View {
    let model: Model
    @State private var adding = false
    @State private var name = ""

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 12) {
                    ForEach(model.chats, id: \.self) { chat in
                        NavigationLink {
                            ChatView(model: model, chat: chat)
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(chat).font(.headline)
                                Text(model.messages.last { $0.chat == chat }?.text ?? "Нет сообщений")
                                    .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(18)
                            .glass(24, touch: true)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding()
            }
            .background { Aurora() }
            .navigationTitle("Чаты")
            .netStatus(model.status)
            .toolbar { Button("Новый чат", systemImage: "square.and.pencil") { adding = true } }
            .alert("Новый чат", isPresented: $adding) {
                TextField("Название", text: $name)
                Button("Создать") {
                    let new = name.trimmingCharacters(in: .whitespaces)
                    if !new.isEmpty && !model.chats.contains(new) { model.chats.append(new) }
                    name = ""
                }
                Button("Отмена", role: .cancel) { name = "" }
            }
        }
    }
}

struct ChatView: View {
    let model: Model
    let chat: String
    @State private var draft = ""

    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                ForEach(model.messages.filter { $0.chat == chat }) { m in
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(m.text)
                        if m.mine {
                            Image(systemName: m.sent ? "checkmark" : "clock").font(.caption2)
                        }
                    }
                    .padding(12)
                    .glass(20, tint: m.mine ? Color.blue.opacity(0.7) : nil)
                    .frame(maxWidth: .infinity, alignment: m.mine ? .trailing : .leading)
                }
            }
            .padding()
        }
        .defaultScrollAnchor(.bottom)
        .background { Aurora() }
        .safeAreaInset(edge: .bottom) {
            HStack {
                TextField("Сообщение", text: $draft, axis: .vertical)
                    .lineLimit(1...4)
                    .padding(14)
                    .glass(24)
                Button("Отправить", systemImage: "arrow.up") {
                    model.send(draft.trimmingCharacters(in: .whitespacesAndNewlines), to: chat)
                    draft = ""
                }
                .labelStyle(.iconOnly)
                .sendStyle()
                .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding()
        }
        .navigationTitle(chat)
        .netStatus(model.status)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarVisibility(.hidden, for: .tabBar)
    }
}

struct SettingsView: View {
    @Bindable var model: Model
    var body: some View {
        NavigationStack {
            Form {
                Section("Сервер") {
                    TextField("ws://адрес:порт", text: $model.server)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button("Подключиться") { model.connect() }
                    Text(model.status).foregroundStyle(model.online ? Color.green : Color.orange)
                }
            }
            .scrollContentBackground(.hidden)
            .background { Aurora() }
            .navigationTitle("Настройки")
        }
    }
}

struct Aurora: View {
    var body: some View {
        ZStack {
            Color(red: 0.04, green: 0.05, blue: 0.14)
            ZStack {
                Circle().fill(.indigo).frame(width: 320).offset(x: -120, y: -260)
                Circle().fill(.teal).frame(width: 280).offset(x: 140, y: 0)
                Circle().fill(.pink).frame(width: 260).offset(x: -90, y: 320)
            }
            .blur(radius: 70)
        }
        .ignoresSafeArea()
    }
}

// Liquid Glass на iOS 26+, матовое стекло на iOS 18
extension View {
    @ViewBuilder
    func glass(_ radius: CGFloat, tint: Color? = nil, touch: Bool = false) -> some View {
        if #available(iOS 26, *) {
            glassEffect(.regular.tint(tint).interactive(touch), in: .rect(cornerRadius: radius))
        } else {
            background(tint ?? Color.clear, in: RoundedRectangle(cornerRadius: radius))
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: radius))
                .overlay(RoundedRectangle(cornerRadius: radius)
                    .stroke(Color.white.opacity(0.18))
                    .allowsHitTesting(false))
        }
    }

    @ViewBuilder
    func sendStyle() -> some View {
        if #available(iOS 26, *) {
            buttonStyle(.glassProminent)
        } else {
            buttonStyle(.borderedProminent).buttonBorderShape(.circle).controlSize(.large)
        }
    }

    @ViewBuilder
    func netStatus(_ text: String) -> some View {
        if #available(iOS 26, *) {
            navigationSubtitle(text)
        } else {
            safeAreaInset(edge: .top) {
                Text(text).font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity).padding(.vertical, 4)
                    .background(.ultraThinMaterial)
            }
        }
    }
}
