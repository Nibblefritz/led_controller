import PanelKit
import Security
import SwiftUI

/// Stores the Gemini API key in this device's Keychain.
enum KeyStore {
    static let service = "LEDPanel.gemini"

    static func load() -> String {
        let q: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne]
        var item: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess, let d = item as? Data else { return "" }
        return String(data: d, encoding: .utf8) ?? ""
    }

    static func save(_ key: String) {
        let q: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service]
        SecItemDelete(q as CFDictionary)
        guard !key.isEmpty else { return }
        var add = q
        add[kSecValueData] = Data(key.utf8)
        SecItemAdd(add as CFDictionary, nil)
    }
}

/// Describe an animation, let Gemini draw it, then pick pixel art or
/// shrink-to-fit exactly like an imported GIF.
struct GIFMakerView<Actions: View>: View {
    @ViewBuilder var actions: (ConversionModel) -> Actions

    @AppStorage("gifMaker.model") private var model: GeminiGIFMaker.Model = .flash
    @AppStorage("gifMaker.layout") private var layout: GeminiGIFMaker.Layout = .nine
    @AppStorage("gifMaker.delay") private var delay: Double = 150
    @State private var apiKey = KeyStore.load()
    @State private var editingKey = false
    @State private var description = ""
    @State private var working = false
    @State private var error: String?
    @State private var result: ConversionModel?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if apiKey.isEmpty || editingKey {
                keyEntry
            }
            TextField("Describe it, e.g. \"a campfire crackling\" or \"a mammoth stomping\"", text: $description, axis: .vertical)
                .lineLimit(2...4)
                .textFieldStyle(.roundedBorder)
            Picker("Frames", selection: $layout) {
                ForEach(GeminiGIFMaker.Layout.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            if layout != .still {
                HStack {
                    Text("Speed").font(.caption).foregroundStyle(.secondary)
                    Slider(value: $delay, in: 60...500)
                    Text("\(Int(delay)) ms/frame").font(.caption).monospacedDigit().foregroundStyle(.secondary)
                }
            }
            Picker("Model", selection: $model) {
                ForEach(GeminiGIFMaker.Model.allCases) { Text($0.title).tag($0) }
            }
            HStack {
                Button {
                    Task { await make() }
                } label: {
                    Label(result == nil ? "Make it" : "Make another", systemImage: "sparkles")
                }
                .buttonStyle(.borderedProminent)
                .disabled(working || description.trimmingCharacters(in: .whitespaces).isEmpty || apiKey.isEmpty)
                if working {
                    ProgressView().controlSize(.small)
                    Text("Gemini is drawing… (up to a minute)").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if !apiKey.isEmpty && !editingKey {
                    Button("Change key") { editingKey = true }.font(.caption)
                }
            }
            if let error { Text(error).font(.callout).foregroundStyle(.orange) }
            if let result {
                Divider()
                ConvertEditor(model: result)
                actions(result)
            }
        }
    }

    private var keyEntry: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Gemini API key").font(.headline)
            SecureField("Paste your key", text: $apiKey)
                .textFieldStyle(.roundedBorder)
                .onSubmit { saveKey() }
            HStack {
                Button("Save key") { saveKey() }.disabled(apiKey.isEmpty)
                Link("Get a key from Google AI Studio", destination: URL(string: "https://aistudio.google.com/apikey")!).font(.caption)
            }
            Text("Kept in this device's Keychain and sent only to Google. Each GIF is one paid image request.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func saveKey() {
        apiKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        KeyStore.save(apiKey)
        editingKey = false
    }

    private func make() async {
        working = true
        error = nil
        defer { working = false }
        let maker = GeminiGIFMaker(apiKey: apiKey, model: model)
        do {
            let media = try await maker.make(description, layout: layout, frameDelay: Int(delay))
            let name = String(description.prefix(40))
            result = ConversionModel(source: media, name: name.isEmpty ? "AI GIF" : name)
        } catch {
            self.error = error.localizedDescription
        }
    }
}
