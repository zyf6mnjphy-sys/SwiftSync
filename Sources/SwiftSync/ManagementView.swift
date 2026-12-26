import SwiftUI
import AppKit
import SwiftSyncCore

struct ManagementView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var engine: SyncCoordinator
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "arrow.triangle.2.circlepath.icloud").font(.title2).foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text("SwiftSync").font(.headline)
                    Text("单向镜像 · 源文件夹 → 统一云端目录").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Text(engine.summary).font(.caption).foregroundStyle(.secondary)
                Button(engine.config.globalPaused ? "恢复同步" : "暂停同步") { engine.togglePause() }
                Button("立即全部同步") { engine.syncAll() }.disabled(engine.config.globalPaused)
            }.padding(16)
            Divider()
            TabView(selection: $model.tab) {
                ZStack { if model.tab == .rules { rules } }.tabItem { Label(ManagementTab.rules.rawValue, systemImage: ManagementTab.rules.symbol) }.tag(ManagementTab.rules)
                ZStack { if model.tab == .review { ReviewView(model: model, engine: engine) } }.tabItem { Label(ManagementTab.review.rawValue, systemImage: ManagementTab.review.symbol) }.tag(ManagementTab.review)
                ZStack { if model.tab == .history { HistoryView(engine: engine) } }.tabItem { Label(ManagementTab.history.rawValue, systemImage: ManagementTab.history.symbol) }.tag(ManagementTab.history)
                ZStack { if model.tab == .settings { SettingsView(model: model, engine: engine) } }.tabItem { Label(ManagementTab.settings.rawValue, systemImage: ManagementTab.settings.symbol) }.tag(ManagementTab.settings)
            }.padding(12).disabled(engine.isLoading)
            if let error = engine.errorMessage {
                HStack {
                    Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                    Text(error).font(.caption).textSelection(.enabled)
                    Spacer()
                    ActionButton(title: "关闭提示", symbol: "xmark", iconOnly: true) { engine.errorMessage = nil }
                }.padding(10).background(.quaternary)
            }
        }.frame(minWidth: 780, minHeight: 560)
            .sheet(item: $model.editingRule) { rule in RuleEditor(rule: rule, engine: engine) }
    }
    private var rules: some View {
        VStack {
            if engine.isLoading { Spacer(); ProgressView("正在读取配置与历史…"); Spacer() }
            else if engine.config.rules.isEmpty { Spacer(); OnboardingView(model: model); Spacer() }
            else {
                ScrollView {
                    LazyVStack(spacing: 12) {
                        ForEach(engine.config.rules) { rule in RuleCard(rule: rule, model: model, engine: engine) }
                    }.padding(12)
                }
            }
            HStack {
                Text("删除默认移到 macOS 废纸篓，异常批量删除需手动审核。").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button { model.edit(SyncRule()) } label: { Label("新建同步规则", systemImage: "plus") }
            }.padding(10)
        }
    }
}

struct ReviewView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var engine: SyncCoordinator
    @State private var filter: PreviewFilter = .all
    @State private var page = 0
    @State private var operations: [PlannedOperation] = []
    private var review: PreviewSnapshot? { model.selectedRuleID.flatMap { engine.reviews[$0] } }
    private var plan: SyncPlan? { review?.plan }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Picker("规则", selection: $model.selectedRuleID) {
                    Text("选择同步规则").tag(nil as UUID?)
                    ForEach(engine.config.rules) { Text($0.name).tag(Optional($0.id)) }
                }.frame(maxWidth: 400)
                Button("重新预览 (Dry-Run)") { if let id = model.selectedRuleID { engine.preview(id) } }
                    .disabled(model.selectedRuleID == nil || busy)
                if busy { ProgressView().controlSize(.small) }
            }
            if let plan {
                if let warning = plan.guardExplanation {
                    Label("批量删除已暂停：\(warning)", systemImage: "exclamationmark.shield")
                        .font(.callout).foregroundStyle(.orange).padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading).background(.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                }
                HStack {
                    Picker("操作", selection: $filter) { ForEach(PreviewFilter.allCases, id: \.self) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented)
                    Text("\(review?.count(filter) ?? 0) 项 · \(ByteCountFormatter.string(fromByteCount: review?.transferBytes ?? 0, countStyle: .file))").font(.caption).foregroundStyle(.secondary)
                }
                HStack {
                    Text("第 \(page + 1) / \(review?.pageCount(filter) ?? 1) 页 · 每页最多 \(PreviewSnapshot.pageSize) 项").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    ActionButton(title: "上一页", symbol: "chevron.left") { page -= 1 }.disabled(page == 0)
                    ActionButton(title: "下一页", symbol: "chevron.right") { page += 1 }.disabled(page + 1 >= (review?.pageCount(filter) ?? 1))
                }
                Table(operations) {
                    TableColumn("操作") { Text($0.action.title).foregroundStyle($0.action == .delete ? Color.orange : Color.primary) }.width(75)
                    TableColumn("相对路径") { Text($0.relativePath).lineLimit(1).truncationMode(.middle).help($0.relativePath) }
                    TableColumn("说明") { Text($0.reason).font(.caption).foregroundStyle(.secondary) }
                }
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("执行整个预览：共 \(plan.operations.count) 项，含 \(review?.deletionCount ?? 0) 个文件删除。")
                        Text("预览时间：\(plan.createdAt.formatted(date: .omitted, time: .standard)) · 执行前会重新核对差异")
                    }.font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button(plan.massDeleteGuardTripped ? "确认执行含删除同步" : "执行此预览") {
                        engine.confirmPreview(plan.rule.id)
                    }.buttonStyle(.borderedProminent).tint(plan.massDeleteGuardTripped ? .orange : .accentColor).disabled(busy)
                }
            } else {
                ContentUnavailableView("先查看本次文件差异", systemImage: "list.bullet.rectangle", description: Text("选择规则并点击预览。新增、更新与删除均会在这里列出。"))
            }
        }.padding(12)
            .onChange(of: model.selectedRuleID) { _, id in if let id, engine.previews[id] == nil { engine.preview(id) } }
            .onChange(of: plan?.id, initial: true) { _, _ in page = 0; refreshPage() }
            .onChange(of: filter) { _, _ in page = 0; refreshPage() }
            .onChange(of: page) { _, _ in refreshPage() }
    }
    private func refreshPage() { operations = review?.page(filter, number: page) ?? [] }
    private var busy: Bool { model.selectedRuleID.map { engine.state(for: $0).running } ?? false }
}

struct HistoryView: View {
    @ObservedObject var engine: SyncCoordinator
    @State private var selection: UUID?
    private var selected: SyncRunRecord? { engine.history.first { $0.id == selection } }
    var body: some View {
        HSplitView {
            List(engine.history, selection: $selection) { run in
                VStack(alignment: .leading, spacing: 4) {
                    HStack { Text(run.ruleName).fontWeight(.medium); Spacer(); Text(run.dryRun ? "预览" : run.status.title).font(.caption) }
                    Text(run.timestamp.formatted(date: .abbreviated, time: .standard)).font(.caption).foregroundStyle(.secondary)
                    Text("+\(run.added)  ↻\(run.updated)  −\(run.deleted)  跳过 \(run.skipped)  错误 \(run.errors)")
                        .font(.caption2).foregroundStyle(.secondary)
                }.padding(.vertical, 5).frame(minHeight: 42).contentShape(Rectangle()).tag(run.id)
            }.frame(minWidth: 240, idealWidth: 275, maxWidth: 320)
            VStack(alignment: .leading, spacing: 10) {
                if let run = selected {
                    Text(run.ruleName).font(.headline)
                    Text("\(run.dryRun ? "Dry-Run · " : "")\(run.status.title) · \(String(format: "%.2f", run.durationSeconds)) 秒 · \(ByteCountFormatter.string(fromByteCount: run.bytesTransferred, countStyle: .file)) · APFS 克隆 \(run.apfsClonedCount) 次")
                        .font(.caption).foregroundStyle(.secondary)
                    if run.omittedEventCount > 0 { Text("已省略 \(run.omittedEventCount) 条较早明细").font(.caption).foregroundStyle(.secondary) }
                    List(run.events) { event in
                        VStack(alignment: .leading, spacing: 3) {
                            Text("\(event.action.title) · \(event.relativePath.isEmpty ? "本次运行" : event.relativePath)").font(.caption).textSelection(.enabled)
                            Text(event.message).font(.caption2).foregroundStyle(event.isError ? .red : .secondary).textSelection(.enabled)
                        }.padding(.vertical, 3)
                    }
                } else { ContentUnavailableView("同步历史与日志", systemImage: "clock.arrow.circlepath", description: Text("保留最近 100 次运行，每次最多 2,000 条文件明细。")) }
            }.padding(12).frame(maxWidth: .infinity, maxHeight: .infinity)
        }.padding(8)
    }
}

struct SettingsView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var engine: SyncCoordinator
    private func binding(_ key: WritableKeyPath<AppConfig, Bool>) -> Binding<Bool> {
        Binding(get: { engine.config[keyPath: key] }, set: { value in
            var config = engine.config; config[keyPath: key] = value
            do { try engine.updateConfig(config) } catch { engine.errorMessage = error.localizedDescription }
        })
    }
    var body: some View {
        Form {
            Section("通用") {
                Toggle("开机自启", isOn: model.loginBinding)
                    .onAppear(perform: model.refreshLogin)
                Toggle("APFS 零空间克隆", isOn: binding(\.useAPFSClone))
                Text("同一 APFS 卷优先使用写时复制，其他磁盘自动回退到原子复制。文件修改后仍会占用空间。").font(.caption).foregroundStyle(.secondary)
                Toggle("接入 ToolHub 统一菜单栏", isOn: binding(\.joinToolHub))
                Text("默认独立显示菜单栏图标。开启后仅在 ToolHub 运行且处于合并模式时隐藏自身图标。").font(.caption).foregroundStyle(.secondary)
            }
            Section("始终忽略") {
                Text(IgnoreMatcher.builtInPatterns.joined(separator: "   ")).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                Text("符号链接与云端占位文件不会被复制；占位文件请先在云盘客户端设为本地可用。").font(.caption).foregroundStyle(.secondary)
            }
            Section("数据与隐私") {
                Text("配置、状态索引和最近运行记录保存在本机 Application Support/SwiftSync。SwiftSync 不连接云端 API。")
                    .font(.caption).foregroundStyle(.secondary)
                Button("在访达中打开配置目录") {
                    let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/SwiftSync")
                    do { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true); NSWorkspace.shared.open(url) }
                    catch { engine.errorMessage = error.localizedDescription }
                }
            }
        }.formStyle(.grouped).padding(4)
    }
}

@MainActor
func setLogin(_ enabled: Bool, engine: SyncCoordinator) {
    guard !engine.isLoading else { engine.errorMessage = "正在加载配置，请稍候。"; return }
    do {
        let previous = LaunchAtLogin.isEnabled
        try LaunchAtLogin.setEnabled(enabled)
        var config = engine.config; config.launchAtLogin = enabled
        do { try engine.updateConfig(config) }
        catch { try? LaunchAtLogin.setEnabled(previous); throw error }
    } catch { engine.errorMessage = error.localizedDescription }
}
