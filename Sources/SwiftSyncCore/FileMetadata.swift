import Foundation
import Darwin
import CryptoKit

public struct FileMetadata: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case file, directory, symlink, other }
    public var kind: Kind
    public var size: Int64
    public var modificationTime: Date
    public var inode: UInt64
    public var device: Int32
    public var flags: UInt32
    public var isPlaceholder: Bool { flags & UInt32(SF_DATALESS) != 0 }

    public static func read(_ url: URL) throws -> FileMetadata {
        var info = stat()
        guard lstat(url.path, &info) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        return from(info)
    }
    static func readDescriptor(_ fd: Int32) throws -> FileMetadata {
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        return from(info)
    }
    private static func from(_ info: stat) -> FileMetadata {
        let type = info.st_mode & S_IFMT
        let kind: Kind = type == S_IFREG ? .file : type == S_IFDIR ? .directory : type == S_IFLNK ? .symlink : .other
        return FileMetadata(kind: kind, size: info.st_size,
                            modificationTime: Date(timeIntervalSince1970: Double(info.st_mtimespec.tv_sec)
                                + Double(info.st_mtimespec.tv_nsec) / 1_000_000_000),
                            inode: info.st_ino, device: info.st_dev, flags: info.st_flags)
    }
    public static func optional(_ url: URL) throws -> FileMetadata? {
        do { return try read(url) }
        catch let error as POSIXError where error.code == .ENOENT { return nil }
    }
    public func sameIdentity(as other: FileMetadata?) -> Bool {
        guard let other else { return false }
        return inode == other.inode && device == other.device && kind == other.kind && !other.isPlaceholder
    }

    public static func sha256(_ url: URL) throws -> SHA256.Digest {
        guard let before = try optional(url), before.kind == .file, !before.isPlaceholder else {
            throw SyncError("文件不是可读取的本地文件：\(url.lastPathComponent)")
        }
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            try Task.checkCancellation()
            let data = try handle.read(upToCount: 1_048_576) ?? Data()
            if data.isEmpty { break }
            hasher.update(data: data)
        }
        guard try read(url) == before else { throw SyncError("读取期间文件变化，请重试：\(url.lastPathComponent)") }
        return hasher.finalize()
    }
}
