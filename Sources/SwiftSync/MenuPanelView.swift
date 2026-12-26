import SwiftUI
import AppKit
import SwiftSyncCore

/// All plain controls use a padded rectangular hit target of at least 24 points.
struct ActionButton: View {
    var title: String
    var symbol: String
    var iconOnly = false
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            Group { if iconOnly { Image(systemName: symbol) } else { Label(title, systemImage: symbol) } }
                .padding(.horizontal, 5).padding(.vertical, 4).frame(minWidth: 24, minHeight: 26)
                .contentShape(Rectangle())
        }.buttonStyle(.plain).help(title).accessibilityLabel(title)
    }
}

struct MenuPanelView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var engine: SyncCoordinator
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 7) {
                Circle().fill(engine.summary == "需确认删除" ? .orange : engine.config.globalPaused ? .gray : .green).frame(width: 7, height: 7)
                Text("SwiftSync").font(.headline)
                Text(engine.summary).font(.caption2).foregroundStyle(.secondary).padding(.horizontal, 6).padding(.vertical, 3)
                    .background(.quaternary, in: Capsule())
                Spacer(minLength: 0)
                ActionButton(title: "立即全部同步", symbol: "arrow.clockwise", iconOnly: true) { engine.syncAll() }
                    .disabled(engine.config.globalPaused)
                ActionButton(title: engine.config.globalPaused ? "恢复" : "暂停", symbol: engine.config.globalPaused ? "play" : "pause", iconOnly: true) { engine.togglePause() }
                ActionButton(title: "管理窗口", symbol: "macwindow", iconOnly: true) { model.open() }
            }.padding(14)
            Divider()
            ScrollView {
                VStack(spacing: 10) {
                    if engine.isLoading { ProgressView("正在读取配置与历史…").frame(maxWidth: .infinity).padding() }
                    else if engine.config.rules.isEmpty { OnboardingView(model: model, compact: true) }
                    ForEach(engine.config.rules) { rule in RuleCard(rule: rule, model: model, engine: engine) }
                    if !engine.config.rules.isEmpty {
                        ActionButton(title: "新建同步规则", symbol: "plus") { model.edit(SyncRule()) }.foregroundStyle(.tint)
                    }
                }.padding(12)
            }.frame(height: engine.config.rules.isEmpty ? 200 : min(360, CGFloat(engine.config.rules.count) * 178 + 50))
            Divider()
            VStack(alignment: .leading, spacing: 6) {
                ActionButton(title: "最近活动", symbol: "clock.arrow.circlepath") { model.open(.history) }.font(.caption).foregroundStyle(.secondary)
                if engine.recentEvents.isEmpty { Text("首次同步后，操作记录会显示在这里").font(.caption).foregroundStyle(.tertiary) }
                ForEach(engine.recentEvents) { run in
                    Button { model.open(.history) } label: {
                        HStack {
                            Image(systemName: run.status == .succeeded ? "checkmark.circle" : "exclamationmark.circle").foregroundStyle(run.status == .succeeded ? .green : .orange)
                            Text(run.ruleName).lineLimit(1)
                            Spacer()
                            Text(run.dryRun ? "预览" : run.status.title).foregroundStyle(.secondary)
                        }.font(.caption).padding(.horizontal, 4).frame(minHeight: 24).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12).padding(.vertical, 8)
            if let error = engine.errorMessage {
                Text(error).font(.caption).foregroundStyle(.red).lineLimit(3).padding(.horizontal, 14).padding(.bottom, 8)
            }
            Divider()
            HStack {
                Toggle("开机自启", isOn: model.loginBinding)
                    .toggleStyle(.checkbox).font(.caption).disabled(engine.isLoading)
                Spacer()
                ActionButton(title: "检查更新…", symbol: "arrow.down.circle") { MacUpdater.shared.check() }
                ActionButton(title: "设置", symbol: "gearshape") { model.open(.settings) }
                ActionButton(title: "退出", symbol: "power") { NSApp.terminate(nil) }
            }.font(.caption).padding(12)
        }
    }
}

struct OnboardingView: View {
    @ObservedObject var model: AppModel
    var compact = false
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "arrow.triangle.2.circlepath.icloud").font(.system(size: compact ? 28 : 42)).foregroundStyle(.tint)
            Text("把云盘文件夹汇入同一个 My Drive").font(.headline)
            Text("源文件夹是唯一准则。先预览，再开始同步。").font(.caption).foregroundStyle(.secondary)
            if let suggestion = model.suggestedRule {
                Button { model.edit(suggestion) } label: {
                    Text("一键添加：坚果云 → 谷歌云盘统一目录").font(.caption)
                        .padding(6).frame(minHeight: 28).contentShape(Rectangle())
                }.buttonStyle(.borderedProminent)
            }
            Button { model.edit(SyncRule()) } label: {
                Label("新建同步规则", systemImage: "plus").padding(5).frame(minHeight: 26).contentShape(Rectangle())
            }.buttonStyle(.bordered)
        }.frame(maxWidth: .infinity).padding(compact ? 8 : 30)
    }
}

struct RuleCard: View {
    let rule: SyncRule
    @ObservedObject var model: AppModel
    @ObservedObject var engine: SyncCoordinator
    private var state: RuleRuntime { engine.state(for: rule.id) }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(rule.name).font(.headline).lineLimit(1)
                Spacer()
                Toggle("启用 \(rule.name)", isOn: Binding(get: { rule.enabled }, set: { engine.setEnabled(rule.id, enabled: $0) }))
                    .labelsHidden().toggleStyle(.switch).controlSize(.mini)
            }
            Text("\(rule.sourcePath) → \(rule.destinationPath)").font(.caption2).foregroundStyle(.secondary)
                .lineLimit(1).truncationMode(.middle).help("\(rule.sourcePath)\n→ \(rule.destinationPath)")
            if state.running {
                RuleLiveProgress(state: engine.progressState(for: rule.id)) { engine.cancel(rule.id) }
            } else if state.needsReview {
                HStack {
                    Text(engine.reviews[rule.id].map { "触发批量删除保护：待删 \($0.deletionCount) 个文件" } ?? "批量删除已暂停，请重新预览").font(.caption)
                    Spacer(minLength: 0)
                    ActionButton(title: "审核并处理", symbol: "list.bullet") { model.review(rule.id) }.font(.caption)
                }.foregroundStyle(.orange)
            } else if let message = state.message { Text(message).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
            else if let run = state.lastRun {
                HStack(spacing: 3) {
                    Text("\(run.status.title) · \(state.fileCount) 个文件 ·")
                    Text(run.timestamp, style: .relative)
                }.font(.caption).foregroundStyle(.secondary)
            } else { Text(rule.enabled ? "就绪 · 点击预览或同步" : "规则已停用").font(.caption).foregroundStyle(.secondary) }
            HStack(spacing: 6) {
                ActionButton(title: "预览", symbol: "eye") { model.review(rule.id) }
                ActionButton(title: "同步", symbol: "arrow.clockwise") { engine.sync(rule.id) }.disabled(!rule.enabled || engine.config.globalPaused || state.needsReview)
                ActionButton(title: "编辑", symbol: "pencil") { model.edit(rule) }
                Spacer(minLength: 0)
                ActionButton(title: "打开目标", symbol: "folder") {
                    NSWorkspace.shared.open(RuleValidator.canonicalURL(rule.destinationPath))
                }
            }.font(.caption).disabled(state.running)
        }.padding(12).background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
    }
}

private struct RuleLiveProgress: View {
    @ObservedObject var state: RuleProgressState
    var cancel: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if let progress = state.progress {
                if progress.phase == .syncing && progress.totalItems > 0 {
                    ProgressView(value: Double(progress.completedItems), total: Double(progress.totalItems))
                }
                HStack {
                    if progress.phase == .scanning {
                        Text("已扫描 \(progress.scannedFiles) 个文件…")
                    } else if progress.phase == .saving { Text("正在保存历史与状态…") }
                    else { Text("\(progress.completedItems) / \(progress.totalItems) 项") }
                    Spacer()
                    ActionButton(title: "取消", symbol: "xmark", iconOnly: true, action: cancel)
                }.font(.caption2)
                if progress.phase != .saving && !progress.currentFile.isEmpty {
                    Text(progress.currentFile).font(.caption2).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
            }
        }
    }
}
