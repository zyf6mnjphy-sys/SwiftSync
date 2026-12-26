import Foundation
import AppKit
import Combine

public struct RuleRuntime: Sendable {
    public var running = false
    public var needsReview = false
    public var message: String?
    public var lastRun: SyncRunRecord?
    public var fileCount: Int = 0
    public init() {}
}

/// Only the visible progress row observes this object; progress never publishes the coordinator.
@MainActor
public final class RuleProgressState: ObservableObject {
    @Published public private(set) var progress: SyncProgress?
    func update(_ value: SyncProgress?) { if progress != value { progress = value } }
}

/// Scheduling and UI state live on one actor; disk scanning/copying always runs off the main thread.
@MainActor
public final class SyncCoordinator: ObservableObject {
    @Published public private(set) var config: AppConfig
    @Published public private(set) var history: [SyncRunRecord]
    @Published public private(set) var recentEvents: [RecentActivity] = []
    @Published public private(set) var isLoading = true
    @Published public private(set) var runtime: [UUID: RuleRuntime] = [:]
    @Published public private(set) var previews: [UUID: SyncPlan] = [:]
    @Published public private(set) var reviews: [UUID: PreviewSnapshot] = [:]
    @Published public var errorMessage: String?
    public var onChange: (() -> Void)?
    private let store: ConfigStore
    private let planner: SyncPlanner
    private var jobs: [UUID: Task<Void, Never>] = [:]
    private var pending = Set<UUID>()
    private var delays: [UUID: Task<Void, Never>] = [:]
    private var watchers: [UUID: FSEventsWatcher] = [:]
    private var nextReconcile: [UUID: Date] = [:]
    private var timer: Timer?
    private var wakeObserver: NSObjectProtocol?
    private var started = false
    private var configReadable = true
    private var initialization: Task<Void, Never>?
    private var progressStates: [UUID: RuleProgressState] = [:]
    private var historyRevision: UInt64 = 0
    private var deferredSync = Set<UUID>()
    private var deferredPreview = Set<UUID>()
    private var syncAllWhenReady = false

    public init(store: ConfigStore = ConfigStore(), planner: SyncPlanner = SyncPlanner()) {
        self.store = store; self.planner = planner
        config = AppConfig(); history = []
        let bootstrap = Task.detached(priority: .utility) { () -> Bootstrap in
            var result = Bootstrap()
            do { result.config = try store.loadConfig() }
            catch { result.readable = false; result.error = "配置读取失败，已停止自动同步：\(error.localizedDescription)" }
            do { result.history = try store.historyState() }
            catch { result.error = "历史记录读取失败：\(error.localizedDescription)" }
            for rule in result.config.rules {
                var state = RuleRuntime()
                state.lastRun = result.history?.records.first { $0.ruleID == rule.id && !$0.dryRun }
                state.needsReview = state.lastRun?.status == .massDeleteBlocked
                do { state.fileCount = try store.loadSnapshot(ruleID: rule.id)?.fileCount ?? 0 }
                catch { state.message = "快照读取失败：\(error.localizedDescription)" }
                result.runtime[rule.id] = state
            }
            return result
        }
        initialization = Task { [weak self] in
            let result = await bootstrap.value
            guard let self else { return }
            self.config = result.config; self.configReadable = result.readable
            self.runtime = result.runtime
            if let history = result.history { self.applyHistory(history) }
            self.errorMessage = result.error; self.isLoading = false
            self.onChange?()
            let sync = self.deferredSync, preview = self.deferredPreview, all = self.syncAllWhenReady
            self.deferredSync.removeAll(); self.deferredPreview.removeAll(); self.syncAllWhenReady = false
            if all { self.syncAll() } else { for id in sync { self.sync(id) } }
            for id in preview { self.preview(id) }
        }
    }

    private struct Bootstrap: Sendable {
        var config = AppConfig()
        var history: HistoryUpdate?
        var runtime: [UUID: RuleRuntime] = [:]
        var readable = true
        var error: String?
    }
    public func waitUntilReady() async { await initialization?.value }
    public func progressState(for id: UUID) -> RuleProgressState {
        if let state = progressStates[id] { return state }
        let state = RuleProgressState(); progressStates[id] = state; return state
    }

    public var summary: String {
        if isLoading { return "正在加载…" }
        if runtime.values.contains(where: { $0.running }) { return "同步中" }
        if runtime.values.contains(where: { $0.needsReview }) { return "需确认删除" }
        if config.globalPaused { return "已暂停" }
        return "监控中"
    }
    public var isBusy: Bool { isLoading || !jobs.isEmpty }
    public func state(for id: UUID) -> RuleRuntime { runtime[id] ?? RuleRuntime() }
    public func start() {
        guard !started else { return }; started = true
        if !isLoading { startPrepared(); return }
        Task { [weak self] in
            await self?.waitUntilReady()
            guard let self, self.started, self.configReadable else { return }
            self.startPrepared()
        }
    }
    private func startPrepared() {
        guard configReadable, timer == nil else { return }
        configureSchedules()
        timer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.reconcileIfDue() }
        }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification,
                                                                       object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.syncAll() }
        }
        syncAll()
    }
    public func stop() {
        started = false; timer?.invalidate(); timer = nil
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        wakeObserver = nil
        watchers.removeAll()
        delays.values.forEach { $0.cancel() }; delays.removeAll()
        jobs.values.forEach { $0.cancel() }; pending.removeAll()
        deferredSync.removeAll(); deferredPreview.removeAll(); syncAllWhenReady = false
    }
    public func updateConfig(_ newConfig: AppConfig) throws {
        guard !isLoading else { throw SyncError("正在加载配置，请稍候。") }
        guard configReadable else { throw SyncError("原配置损坏；请先在 Application Support/SwiftSync 修复 config.json。") }
        for rule in newConfig.rules { try RuleValidator.validate(rule, among: newConfig.rules) }
        try store.saveConfig(newConfig)
        let previous = config; config = newConfig
        for (id, job) in jobs where previous.rules.first(where: { $0.id == id }) != newConfig.rules.first(where: { $0.id == id })
            || newConfig.globalPaused { job.cancel(); pending.remove(id) }
        for rule in newConfig.rules where previous.rules.first(where: { $0.id == rule.id }) != rule {
            previews.removeValue(forKey: rule.id)
            reviews.removeValue(forKey: rule.id)
            runtime[rule.id, default: RuleRuntime()].needsReview = false
        }
        runtime = runtime.filter { id, _ in newConfig.rules.contains { $0.id == id } }
        if started { configureSchedules() }
        onChange?()
    }
    public func saveRule(_ rule: SyncRule) throws {
        guard jobs[rule.id] == nil else { throw SyncError("请先取消此规则的运行，再修改文件夹或选项。") }
        var updated = config
        if let index = updated.rules.firstIndex(where: { $0.id == rule.id }) { updated.rules[index] = rule }
        else { updated.rules.append(rule) }
        try updateConfig(updated)
        // Saving confirms a rule, but does not silently copy data from the editor.
    }
    public func removeRule(_ id: UUID) throws {
        guard jobs[id] == nil else { throw SyncError("请先取消此规则的运行。") }
        var updated = config; updated.rules.removeAll { $0.id == id }; try updateConfig(updated)
        previews.removeValue(forKey: id)
        reviews.removeValue(forKey: id); progressStates.removeValue(forKey: id)
    }
    public func setEnabled(_ id: UUID, enabled: Bool) {
        var updated = config
        guard let index = updated.rules.firstIndex(where: { $0.id == id }) else { return }
        updated.rules[index].enabled = enabled
        do { try updateConfig(updated) } catch { errorMessage = error.localizedDescription }
    }
    public func togglePause() {
        var updated = config; updated.globalPaused.toggle()
        do { try updateConfig(updated); if !updated.globalPaused { syncAll() } }
        catch { errorMessage = error.localizedDescription }
    }
    public func syncAll() {
        if isLoading { syncAllWhenReady = true; return }
        for rule in config.rules where rule.enabled { sync(rule.id) }
    }
    public func sync(_ id: UUID) {
        if isLoading { deferredSync.insert(id); return }
        guard !config.globalPaused, configReadable,
              let rule = config.rules.first(where: { $0.id == id && $0.enabled }), !state(for: id).needsReview else { return }
        if jobs[id] != nil { pending.insert(id); return }
        launch(rule, previewOnly: false, reviewed: nil)
    }
    public func preview(_ id: UUID) {
        if isLoading { deferredPreview.insert(id); return }
        guard configReadable, let rule = config.rules.first(where: { $0.id == id }), jobs[id] == nil else { return }
        launch(rule, previewOnly: true, reviewed: nil)
    }
    public func confirmPreview(_ id: UUID) {
        guard let plan = previews[id], jobs[id] == nil else { return }
        guard config.rules.first(where: { $0.id == id }) == plan.rule else {
            errorMessage = "规则已修改，请重新预览。"; return
        }
        launch(plan.rule, previewOnly: false, reviewed: plan)
    }
    public func cancel(_ id: UUID) { pending.remove(id); delays.removeValue(forKey: id)?.cancel(); jobs[id]?.cancel() }

    private func launch(_ rule: SyncRule, previewOnly: Bool, reviewed: SyncPlan?) {
        let id = rule.id
        delays.removeValue(forKey: id)?.cancel()
        var state = state(for: id); state.running = true; state.message = "正在扫描…"
        runtime[id] = state
        let progress = progressState(for: id)
        progress.update(SyncProgress(currentFile: "", completedItems: 0, totalItems: 0, bytesProcessed: 0, phase: .scanning))
        let channel = AsyncStream<SyncProgress>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let throttler = ProgressThrottler<SyncProgress> { channel.continuation.yield($0) }
        let planner = self.planner, store = self.store, clone = config.useAPFSClone, allRules = config.rules
        jobs[id] = Task { [weak self] in
            // One consumer per run, with one buffered value. A busy UI cannot accumulate progress Tasks.
            let consumer = Task { @MainActor in
                for await value in channel.stream { progress.update(value) }
            }
            let work = Task.detached(priority: .utility) {
                defer { throttler.finish(); channel.continuation.finish() }
                return SyncJob.run(rule: rule, allRules: allRules, planner: planner, store: store,
                                   useClone: clone, previewOnly: previewOnly, reviewed: reviewed,
                                   report: { throttler.submit($0) })
            }
            let result = await withTaskCancellationHandler(operation: { await work.value }, onCancel: { work.cancel() })
            // Drain the final value before clearing progress and before permitting a coalesced next run.
            await consumer.value
            guard let self else { return }
            if let history = result.history { self.applyHistory(history) }
            if self.config.rules.contains(where: { $0.id == id }) {
                if let plan = result.plan { self.previews[id] = plan }
                if let review = result.review { self.reviews[id] = review }
                var state = self.state(for: id)
                state.running = false; state.message = result.message
                if let record = result.record, !previewOnly {
                    state.lastRun = record; state.needsReview = record.status == .massDeleteBlocked
                    if let fileCount = result.fileCount { state.fileCount = fileCount }
                    if result.plan?.needsFollowUpRetry == true && record.status == .succeeded {
                        state.message = "等待文件写入稳定，稍后重试"
                        self.schedule(id, after: max(3, rule.stabilityDelaySeconds + 0.5))
                    }
                }
                self.runtime[id] = state
            }
            if let error = result.error { self.errorMessage = error }
            if result.staleReview { self.errorMessage = "预览后文件已变化。已刷新差异，请检查后再次确认。" }
            progress.update(nil)
            self.jobs.removeValue(forKey: id)
            self.onChange?()
            if self.pending.remove(id) != nil { self.sync(id) }
        }
        onChange?()
    }
    private func applyHistory(_ update: HistoryUpdate) {
        // Detached jobs for different rules can return out of order; never publish an older cache.
        guard update.revision >= historyRevision else { return }
        historyRevision = update.revision
        history = update.records; recentEvents = update.recentEvents
    }
    private func configureSchedules() {
        watchers.removeAll(); delays.values.forEach { $0.cancel() }; delays.removeAll(); nextReconcile.removeAll()
        guard !config.globalPaused else { return }
        for rule in config.rules where rule.enabled {
            if rule.reconcileIntervalMinutes > 0 {
                nextReconcile[rule.id] = Date().addingTimeInterval(Double(rule.reconcileIntervalMinutes) * 60)
            }
            if rule.watchFSEvents {
                do {
                    let id = rule.id
                    watchers[id] = try FSEventsWatcher(path: RuleValidator.canonicalURL(rule.sourcePath).path) { [weak self] in
                        Task { @MainActor in self?.schedule(id, after: 3) }
                    }
                } catch { runtime[rule.id, default: RuleRuntime()].message = error.localizedDescription }
            }
        }
    }
    private func schedule(_ id: UUID, after seconds: Double) {
        guard started, !config.globalPaused, !state(for: id).needsReview else { return }
        delays.removeValue(forKey: id)?.cancel()
        delays[id] = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(seconds)); try Task.checkCancellation() }
            catch { return }
            self?.delays.removeValue(forKey: id); self?.sync(id)
        }
    }
    func reconcileIfDue(now: Date = Date()) {
        for (id, date) in nextReconcile where date <= now {
            if let rule = config.rules.first(where: { $0.id == id }) {
                nextReconcile[id] = now.addingTimeInterval(Double(rule.reconcileIntervalMinutes) * 60)
                sync(id)
            }
        }
    }
}
