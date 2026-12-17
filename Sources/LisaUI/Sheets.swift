import SwiftUI

/// The sheets share one frame: title, Done, content.
struct PanelView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss
    let panel: AppStore.Panel
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(title).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
                Spacer()
                if panel == .activity { CopyButton(text: log, help: "Copy activity") }
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 20).padding(.vertical, 14)
            Divider()
            switch panel {
#if os(macOS)
            case .models: ModelsView()
            case .settings: SettingsView()
#else
            case .models: ScrollView { ModelsView() }
            case .settings: ScrollView { SettingsView() }
#endif
            case .activity: activity
            }
        }
#if os(macOS)
        .frame(width: panel == .settings ? 520 : 760).frame(minHeight: 420, maxHeight: panel == .activity ? 420 : nil, alignment: .top)
#else
        // A sheet on iOS fills the screen's width: the content scrolls in it instead.
        .frame(maxHeight: .infinity, alignment: .top)
#endif
    }
    private var title: String { switch panel { case .models: "Models"; case .settings: "Settings"; case .activity: "Activity" } }
    private var log: String { store.logs.joined(separator: "\n") }
    private var activity: some View {
        ScrollView {
            Text(log).font(.system(size: 12, design: .monospaced)).lineSpacing(5)
                .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(20)
        }
        .defaultScrollAnchor(.bottom).defaultScrollAnchor(.top, for: .alignment)
    }
}

private struct ModelsView: View {
    @EnvironmentObject private var store: AppStore
    var body: some View {
        VStack(spacing: 6) {
            columns(Text("Model"), Text("Engine"), Text("Size"), Text(""))
                .font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
            VStack(spacing: 0) {
                ForEach(store.models) { model in
                    if model.id != store.models.first?.id { Divider().padding(.leading, 56) }
                    columns(name(model), engine(model), Text(model.size.formatted(.byteCount(style: .file))).monospacedDigit().foregroundStyle(.secondary), action(model))
                        .font(.callout).padding(.vertical, 12)
                }
            }
            .panel()
        }
        .padding(20)
        .onAppear(perform: store.refreshModels)
        .task { await store.checkEngines() }
    }
    /// The Mac's sheet has a column for the engine and one for the size. The iOS app has its engine in it, and a phone's
    /// sheet is narrow: the size goes below the name there.
#if os(macOS)
    private static let wide = true
#else
    private static let wide = false
#endif
    private func lacksVision(_ model: ModelChoice) -> Bool { model.vision != nil && store.local.contains(model.id) && !store.seeing.contains(model.id) }
    private func columns(_ name: some View, _ engine: some View, _ size: some View, _ action: some View) -> some View {
        HStack(spacing: 12) {
            name.frame(maxWidth: .infinity, alignment: .leading)
            if Self.wide {
                engine.frame(width: 136, alignment: .leading)
                size.frame(width: 72, alignment: .trailing)
            }
            // Gone when no model has anything to do.
            if store.models.contains(where: { !store.isUsed($0) || lacksVision($0) }) {
                // Keeps its width in a row with nothing to do.
                Color.clear.frame(width: 92, height: 1).overlay(alignment: .trailing) { action.fixedSize() }
            }
        }
        .lineLimit(1).padding(.horizontal, 14)
    }
    private func name(_ model: ModelChoice) -> some View {
        let used = store.isUsed(model)
        return HStack(spacing: 12) {
            Image(systemName: model.draws ? "paintbrush" : "text.bubble").font(.system(size: 13, weight: .medium))
                .foregroundStyle(used ? Color.accentColor : .secondary).frame(width: 30, height: 30)
                .background(used ? Color.accentColor.opacity(0.18) : .primary.opacity(0.08), in: .rounded(7))
                .accessibilityLabel("In use").accessibilityHidden(!used).help(used ? "In use" : "")
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(model.name).font(.body.weight(.semibold)).padding(.trailing, 2)
                    ModelTag(text: model.quantization)
                    ForEach(model.features, id: \.self) { ModelTag(text: $0, outlined: true) }
                }
                if store.downloading == model.id { ProgressView(value: store.downloadProgress) }
                else {
                    Text(model.fits ? model.detail : "Needs \(Self.device) with at least \(model.memory) GB of memory.").foregroundStyle(.secondary)
                        .lineLimit(Self.wide ? 1 : 2)
                    if !Self.wide { Text(model.size.formatted(.byteCount(style: .file))).monospacedDigit().foregroundStyle(.secondary) }
                }
            }
        }
    }
#if os(macOS)
    private static let device = "a Mac"
#else
    private static let device = "an A17 Pro, M3 or later chip"
#endif
    private func engine(_ model: ModelChoice) -> some View {
        let engine = store.engine(for: model)
        return VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Image(systemName: "cpu").font(.system(size: 12)).foregroundStyle(.secondary).accessibilityHidden(true)
                Text(engine.name).font(.body.weight(.medium))
                // The versions line up on the column's right edge.
                Spacer(minLength: 0)
                ModelTag(text: engine.version)
            }
            .help(store.engines.has(engine) ? "Installed" : "Downloads with the model (\(engine.size.formatted(.byteCount(style: .file))))")
            if store.updatingEngine { Text("Updating…").foregroundStyle(.secondary) }
            else if let update = store.engineUpdate(for: model) {
                Button("Update to \(update.version)") { Task { await store.updateEngine(of: model) } }
#if os(macOS)
                    .buttonStyle(.link)
#endif
                    .disabled(store.loadingModel != nil)
            } else if let running = store.runningEngines[model.id], running != engine {
                // The engine that runs stays until the app quits.
                Text("Reopen Lisa to use it").foregroundStyle(.secondary)
            }
        }
    }
    @ViewBuilder private func action(_ model: ModelChoice) -> some View {
        if store.downloading == model.id {
            Button("Pause", action: store.pauseDownload).help("The next download continues from here")
        } else if store.loadingModel == model.id {
            ProgressView().controlSize(.small)
        } else if !store.local.contains(model.id) {
            Button("Get") { store.startDownload(model) }.buttonStyle(.borderedProminent)
                .disabled(!store.ready || store.downloading != nil || !model.fits)
        } else if !store.isUsed(model), model.draws || store.loadedModel == model.id {
            // The one that draws loads with its first image.
            Button("Use") { store.use(model) }.disabled(!model.fits)
        } else if !store.isUsed(model) {
            // The engine loads one model per process.
            Button("Load") { store.use(model) }.disabled(store.busy || store.loadedModel != nil || !model.fits)
        } else if lacksVision(model) {
            Button("Add images") { store.startDownload(model) }.disabled(store.downloading != nil)
                .help("Downloads the file the model reads images with (\(model.vision!.size.formatted(.byteCount(style: .file))))")
        }
    }
}

private struct SettingsView: View {
    @EnvironmentObject private var store: AppStore
    var body: some View {
        let started = !store.turns.isEmpty
        Form {
            Section {
                if let standard = store.efforts.first {
                    Picker(selection: $store.effort) {
                        ForEach(efforts, id: \.self) {
                            Text(($0 == "xhigh" ? "Extra high" : $0.capitalized) + ($0 == standard ? " (default)" : "")).tag($0 == standard ? "" : $0)
                        }
                    } label: {
                        Text("Reasoning effort")
                        Text("Higher efforts think longer before the answer.")
                    }
                }
                Toggle("Speak replies", isOn: $store.speakReplies)
            }
            Section {
                TextEditor(text: $store.system).font(.system(size: 13)).scrollContentBackground(.hidden)
                    .frame(height: 96).disabled(started).foregroundStyle(started ? .secondary : .primary)
                    .accessibilityLabel("System instructions")
            } header: {
                HStack {
                    Text("System instructions")
                    Spacer()
                    if !started, store.system != AppStore.defaultSystem {
                        Button("Reset") { store.system = AppStore.defaultSystem }.controlSize(.small)
                    }
                }
            } footer: {
                Text(started ? "This chat has started, so its instructions are fixed. Start a new chat to change them." : "They apply to this chat, from its first message.")
                    .font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .formStyle(.grouped).scrollDisabled(true).fixedSize(horizontal: false, vertical: true)
    }
    /// From the least to the most, whatever the engine's order; ones this app does not know come last.
    private var efforts: [String] {
        let known = ["off", "low", "medium", "high", "xhigh"]
        return known.filter(store.efforts.contains) + store.efforts.filter { !known.contains($0) }
    }
}
