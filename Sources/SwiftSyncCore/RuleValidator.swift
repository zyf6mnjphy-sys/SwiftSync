import Foundation
import Darwin

public enum RuleValidator {
    public static func canonicalURL(_ path: String) -> URL {
        // Foundation can retain /var and fail to resolve a symlink when the final child is missing.
        // Resolve the longest existing ancestor with POSIX realpath, then append missing components.
        var ancestor = URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL
        var suffix: [String] = []
        while true {
            if let resolved = realpath(ancestor.path, nil) {
                defer { free(resolved) }
                var result = URL(fileURLWithPath: String(cString: resolved))
                for component in suffix.reversed() { result.appendPathComponent(component) }
                // Do not standardize again: Foundation rewrites /private/var back to the /var symlink.
                return result
            }
            guard ancestor.path != "/" else { return ancestor }
            suffix.append(ancestor.lastPathComponent)
            ancestor.deleteLastPathComponent()
        }
    }
    public static func contains(_ parent: URL, _ child: URL) -> Bool {
        let p = parent.pathComponents, c = child.pathComponents
        return c.count >= p.count && Array(c.prefix(p.count)) == p
    }
    public static func validate(_ rule: SyncRule, among rules: [SyncRule] = []) throws {
        guard !rule.sourcePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !rule.destinationPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw SyncError("请选择源文件夹和目标文件夹。")
        }
        let source = canonicalURL(rule.sourcePath), target = canonicalURL(rule.destinationPath)
        guard source.path != "/", target.path != "/" else { throw SyncError("不能同步文件系统根目录。") }
        if let sourceInfo = try? FileMetadata.read(source), let targetInfo = try? FileMetadata.read(target),
           sourceInfo.sameIdentity(as: targetInfo) { throw SyncError("源和目标是同一个目录。") }
        guard !contains(source, target), !contains(target, source) else {
            throw SyncError("源与目标不能相同，也不能互相嵌套（包含符号链接）。")
        }
        guard rule.stabilityDelaySeconds.isFinite, (0...3600).contains(rule.stabilityDelaySeconds),
              (1...100).contains(rule.massDeleteThresholdPercent), rule.massDeleteMinFiles >= 1,
              [0, 15, 30, 60].contains(rule.reconcileIntervalMinutes) else {
            throw SyncError("稳定等待、定时检查或批量删除阈值无效。")
        }
        if rule.enabled {
            for other in rules where other.enabled && other.id != rule.id {
                let otherTarget = canonicalURL(other.destinationPath)
                guard !contains(target, otherTarget), !contains(otherTarget, target) else {
                    throw SyncError("目标与规则「\(other.name)」的目标目录重叠。")
                }
                let otherSource = canonicalURL(other.sourcePath)
                // Prevent a cross-rule feedback loop and protect another rule's source.
                guard !contains(target, otherSource), !contains(otherSource, target),
                      !contains(otherTarget, source), !contains(source, otherTarget) else {
                    throw SyncError("规则「\(other.name)」的源与此目标重叠，可能形成同步循环。")
                }
            }
        }
    }
}
