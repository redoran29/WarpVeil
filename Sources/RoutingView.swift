import SwiftUI
import UniformTypeIdentifiers

struct RoutingView: View {
    var app: AppState

    // Must stay here: AppState reads the keys straight from UserDefaults, which @Observable
    // does not track, so the editing view is what triggers the re-render.
    @AppStorage("bypassDomains") private var bypassDomainsRaw = ""
    @AppStorage("bypassApps") private var bypassAppsRaw = ""
    @AppStorage("bypassEnabled") private var bypassEnabled = true

    @State private var newDomain = ""
    @State private var isPickingApp = false
    @State private var reconnectTask: Task<Void, Never>?

    var body: some View {
        Form {
            Section {
                Toggle(isOn: $bypassEnabled) {
                    Text("Bypass")
                    Text("Route the domains and apps below outside the tunnel")
                }
            }

            if bypassEnabled {
                Section {
                    ForEach(app.bypassDomains, id: \.self) { domain in
                        LabeledContent {
                            removeButton { removeDomain(domain) }
                        } label: {
                            Text(verbatim: domain)
                            // Only a row an older build stored as typed can fail here.
                            if BypassService.normalizeDomain(domain) == nil {
                                Text(verbatim: "Not a domain — not routed")
                            }
                        }
                    }

                    // A TextField's title is a row label in a grouped Form, so the example
                    // goes in the prompt and the label is hidden.
                    HStack {
                        TextField("Domain", text: $newDomain, prompt: Text(verbatim: "example.com"))
                            .labelsHidden()
                            .onSubmit(addDomains)
                        Button("Add", action: addDomains)
                            .disabled(!canAdd)
                    }
                } header: {
                    Text("Domains")
                } footer: {
                    Text(verbatim: "Subdomains are included: example.com also covers www.example.com, and .ru covers every .ru site. A URL or several domains at once are accepted.")
                }

                Section {
                    ForEach(app.bypassApps, id: \.self) { path in
                        LabeledContent {
                            removeButton { removeApp(path) }
                        } label: {
                            Text(verbatim: URL(filePath: path).deletingPathExtension().lastPathComponent)
                            if !FileManager.default.fileExists(atPath: path) {
                                Text(verbatim: "Not found at \(path)")
                            }
                        }
                    }
                    Button("Add App…") { isPickingApp = true }
                } header: {
                    Text("Apps")
                } footer: {
                    Text(verbatim: "Everything these apps open themselves goes direct. What macOS does for an app stays in the tunnel: Safari's pages, background downloads.")
                }
            }
        }
        .formStyle(.grouped)
        .fileImporter(isPresented: $isPickingApp, allowedContentTypes: [.application],
                      allowsMultipleSelection: true, onCompletion: addApps)
        .fileDialogDefaultDirectory(URL(filePath: "/Applications"))
        .onChange(of: bypassAppsRaw) { scheduleReconnect() }
        .onChange(of: bypassDomainsRaw) { scheduleReconnect() }
        .onChange(of: bypassEnabled) { scheduleReconnect() }
    }

    private func removeButton(_ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 10, weight: .medium))
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
    }

    // Every routing change tears the tunnel down and back up. Adding three domains should cost one
    // reconnect, not three.
    private func scheduleReconnect() {
        reconnectTask?.cancel()
        reconnectTask = Task {
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            app.routingChanged()
        }
    }

    private var canAdd: Bool {
        !BypassService.parseDomains(newDomain).domains.isEmpty
    }

    // Enter reaches here without passing the button's disabled state. Tokens that did not
    // normalize stay in the field so the user sees what was not accepted.
    private func addDomains() {
        let parsed = BypassService.parseDomains(newDomain)
        let current = app.bypassDomains
        let routed = Set(current.compactMap(BypassService.normalizeDomain))
        let fresh = parsed.domains.filter { !routed.contains($0) }
        if !fresh.isEmpty {
            bypassDomainsRaw = (current + fresh).joined(separator: "\n")
        }
        newDomain = parsed.rejected.joined(separator: " ")
    }

    private func addApps(_ picked: Result<[URL], Error>) {
        guard case .success(let urls) = picked else { return }
        let current = app.bypassApps
        let fresh = urls.map { $0.path(percentEncoded: false) }
            .map { $0.hasSuffix("/") ? String($0.dropLast()) : $0 }
            .filter { !current.contains($0) }
        guard !fresh.isEmpty else { return }
        bypassAppsRaw = (current + fresh).joined(separator: "\n")
    }

    private func removeApp(_ path: String) {
        bypassAppsRaw = app.bypassApps.filter { $0 != path }.joined(separator: "\n")
    }

    private func removeDomain(_ domain: String) {
        bypassDomainsRaw = app.bypassDomains.filter { $0 != domain }.joined(separator: "\n")
    }
}
