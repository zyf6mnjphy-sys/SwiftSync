import SwiftUI
import AppKit
import SwiftSyncCore

struct RuleEditor: View {
    @State var rule: SyncRule
    @ObservedObject var engine: SyncCoordinator
    @Environment(\.dismiss) private var dismiss
    @State private var error: String?
    @State private var confirmRemove = false
    private var exists: Bool { engine.config.rules.contains { $0.id == rule.id } }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(exists ? "编辑同步规则" : "新建同步规则").font(.title2).fontWeight(.semibold)
            Text("单向镜像：目标中的文件将以源为准。先选择 Google Drive 的 My Drive 文件夹。").font(.caption).foregroundStyle(.secondary)
            Form {
                TextField("名称", text: $rule.name)
                folder("源文件夹", path: $rule.sourcePath)
                folder("目标文件夹", path: $rule.destinationPath)
                Picker("删除策略", selection: $rule.deletePolicy) { ForEach(DeletePolicy.allCases, id: \.self) { Text($0.title).tag($0) } }
                LabeledContent("忽略模式（每行一个）") {
                    TextEditor(text: Binding(get: { rule.excludePatterns.joined(separator: "\n") }, set: {
                        rule.excludePatterns = $0.components(separatedBy: .newlines).filter { !$0.isEmpty }
                    })).font(.system(.caption, design: .monospaced)).frame(height: 65).border(.quaternary)
                }
                Text(verbatim: "支持 *、?、**，例如 *.dmg、node_modules、音乐/**/*.part").font(.caption2).foregroundStyle(.secondary)
                Toggle("实时监控文件变化（3 秒防抖）", isOn: $rule.watchFSEvents)
                Picker("定时校准", selection: $rule.reconcileIntervalMinutes) {
                    Text("手动（0）").tag(0); Text("15 分钟").tag(15); Text("30 分钟").tag(30); Text("60 分钟").tag(60)
                }
                HStack {
                    Stepper("批量删除比例：\(rule.massDeleteThresholdPercent)%", value: $rule.massDeleteThresholdPercent, in: 1...100)
                    Stepper("至少 \(rule.massDeleteMinFiles) 个文件", value: $rule.massDeleteMinFiles, in: 1...100_000)
                }
                Text("即使未达阈值，源目录突然变空也会暂停全部删除。").font(.caption2).foregroundStyle(.secondary)
                Toggle("同大小但修改时间不同，使用 SHA-256 核对内容", isOn: $rule.verifyHashOnSameSizeDiffMtime)
                HStack {
                    Text("文件稳定等待")
                    TextField("秒", value: $rule.stabilityDelaySeconds, format: .number).labelsHidden().frame(width: 70)
                    Text("秒").foregroundStyle(.secondary)
                    Spacer(); Toggle("启用规则", isOn: $rule.enabled)
                }
            }.formStyle(.grouped)
            if let error { Text(error).font(.caption).foregroundStyle(.red).textSelection(.enabled) }
            HStack {
                if exists { Button("删除规则", role: .destructive) { confirmRemove = true } }
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存规则") { save() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
        }.padding(20).frame(width: 640, height: 650)
            .confirmationDialog("删除此同步规则？已有文件会保留。", isPresented: $confirmRemove) {
                Button("删除规则", role: .destructive) {
                    do { try engine.removeRule(rule.id); dismiss() } catch { self.error = error.localizedDescription }
                }
            }
    }
    private func folder(_ label: String, path: Binding<String>) -> some View {
        HStack {
            TextField(label, text: path)
            Button("选择…") {
                let panel = NSOpenPanel(); panel.title = label; panel.canChooseFiles = false; panel.canChooseDirectories = true
                panel.canCreateDirectories = true; panel.allowsMultipleSelection = false
                if !path.wrappedValue.isEmpty { panel.directoryURL = RuleValidator.canonicalURL(path.wrappedValue) }
                if panel.runModal() == .OK, let url = panel.url { path.wrappedValue = url.path }
            }
        }
    }
    private func save() {
        do {
            guard !rule.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw SyncError("请输入规则名称。") }
            try RuleValidator.validate(rule, among: engine.config.rules)
            rule.sourcePath = RuleValidator.canonicalURL(rule.sourcePath).path
            rule.destinationPath = RuleValidator.canonicalURL(rule.destinationPath).path
            try engine.saveRule(rule); dismiss()
        } catch { self.error = error.localizedDescription }
    }
}
