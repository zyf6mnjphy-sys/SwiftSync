# SwiftSync

**Windows 10/11 x64** · [下载 Windows 版](https://github.com/zyf6mnjphy-sys/SwiftSync/releases?q=windows-) · [构建记录](https://github.com/zyf6mnjphy-sys/SwiftSync/actions/workflows/windows-release.yml)

解压 SwiftSync-windows-x64.zip 后双击 Install.cmd，安装到当前用户。需要 .NET Framework 4.8。主窗口或托盘面板按 Ctrl+Shift+U 手动检查更新。运行中每日匿名检查，确认后核对 GitHub 资产大小与 SHA-256，退出、安装并重启。请先保存工作并等待任务结束。安装包未做 Authenticode 签名。

**SwiftSync · macOS**　[下载 Apple Silicon 版](https://github.com/zyf6mnjphy-sys/SwiftSync/releases/latest) · [检查更新与发布说明](MacUpdates.md) · [自动构建](https://github.com/zyf6mnjphy-sys/SwiftSync/actions/workflows/mac-release.yml)

A native macOS menu bar utility that mirrors local cloud folders **one way** into a unified Google Drive **My Drive** folder. No cloud API, account credentials, or third-party packages are needed. Requires macOS 14 or later.

## Build and run

```sh
swift test -Xswiftc -warnings-as-errors
bash scripts/build_app.sh
open dist/SwiftSync.app
```

The packaging script builds a release executable, generates the `.icns` icon with AppKit, sets `com.personal.swiftsync` and `LSUIElement`, and verifies the signature. Set `MAC_TOOLS_SIGN_IDENTITY` or ToolHub’s `SigningIdentitySHA1` to a full SHA-1 certificate fingerprint. The older `SWIFTSYNC_SIGN_IDENTITY` remains a fallback. Without a pin, the script requires the previous Apple signer or a unique valid Apple identity. A failed signing attempt preserves the previous package. Build products are ignored by Git.

Open the menu bar icon, then **新建同步规则**. When Nutstore and Google Drive are detected, the preset opens an editor with `~/Nutstore Files` as source and `<My Drive>/坚果云同步` as destination. Saving a rule does not start a copy. Use **预览** to inspect the changes and **同步** to run. Enabled rules reconcile on subsequent app launches, file events, wake, and the selected interval. Set the interval to `0` and turn off real-time watching for manual operation (launch and wake still reconcile enabled rules). Subfolders can have separate rules.

Use the unified **My Drive / 我的云端硬盘** folder, rather than Google Drive's per-computer “Computers” folder. Google Drive Desktop handles uploading the destination; SwiftSync reports local file operations, not cloud upload completion. Keep files locally available in both cloud clients.

## Safety and deletion

- **Source is authoritative.** Destination-only edits may be replaced. The default comparison uses size and modification time with a 2-second tolerance; SHA-256 checks same-size files when times differ by more than 2 seconds. Changes preserving both size and time are outside this comparison contract.
- Source and destination cannot overlap, including through symlinks. Enabled destination trees cannot overlap other rules or their sources. Symlinks, special files, system junk and cloud temporary files are protected. Descendants of ignored directories remain untouched.
- `lstat` detects APFS `SF_DATALESS` placeholders before reading. These are skipped without requesting hydration. Files still within the stability window (2.5 seconds by default) are skipped and automatically retried. Scan/read errors stop a run; an unavailable source is never treated as an empty folder.
- Copies use descriptor-based APFS `fclonefileat` (the `clonefile` family) first, falling back to a chunked copy. A sibling `.swiftsync-tmp-*` file is flushed and atomically renamed into place; modification time is preserved. Failed/cancelled copies remove their temporary file. Cancellation is cooperative; an in-progress filesystem syscall must return first.
- **Trash** uses `FileManager.trashItem`. **Archive** moves files to `.SwiftSync_Trash/YYYY-MM-DD/<relative path>`, using a unique suffix on collisions. **Additive-only** leaves destination extras intact. Only empty, unprotected directories are pruned; roots and recovery archives are retained.
- A source that becomes empty, or a deletion batch of at least 10 files reaching 30% of the previous/destination baseline, blocks the entire run. Both thresholds are configurable. Review the diff under **预览与审核**, then explicitly choose **确认执行含删除同步**. That approval applies to the reviewed diff only: a fresh scan must match it, or the diff refreshes without executing. A blocked rule remains blocked across restarts.
- Roots and file identities are rechecked during execution. Directory descriptors and `O_NOFOLLOW` prevent writes through substituted symlinks. A failed operation stops the remainder of the run, including later deletions. There is no multi-file transaction: previously completed copies or recovery moves remain completed. Trash is a system URL API, with identity checks immediately before calling it.

## UI and integration

The standalone icon is shown by default. Its 380-point frosted menu uses a borderless keyable `NSPanel`, anchors to the actual status-button screen rectangle, and closes on outside click or Escape. The companion window contains rules, review, history and settings.

**接入 ToolHub 统一菜单栏** is opt-in. Only then does the bridge subscribe to `com.personal.toolhub.*`, identify as `swiftsync`, and read `Library/Application Support/ToolHub/hub_mode.json`. ToolHub commands support panel open/close with external screen anchors, sync/refresh, pause, settings and quit. The standalone icon returns when ToolHub exits or merging is disabled.

**开机自启** writes/removes `~/Library/LaunchAgents/com.personal.swiftsync.plist` for the packaged app at its current location. Move the app to a permanent location before enabling it; toggle the setting again after moving. The agent runs at the next login and is not bootstrapped into the current session.

## Local data and development

Documents are atomically replaced under `~/Library/Application Support/SwiftSync/`:

| File | Purpose |
| --- | --- |
| `config.json` | Rules, global pause, launch-at-login, ToolHub opt-in, clone preference |
| `state/<rule UUID>.json` | Previous synced paths and metadata for restart-safe deletion baselines |
| `history.json` | Last 100 runs, each capped at 2,000 recent file details |

Corrupt configuration blocks automatic operation and is never silently overwritten. Repair the document and restart the app. Inaccessible/corrupt snapshots fail a run rather than discarding its safety baseline. File events are debounced for 3 seconds; per-rule runs serialize and coalesce repeated triggers into one follow-up pass. Scanning, copying, startup loading, snapshot merging, and history encoding/writes run on utility workers. History is cached for the store's lifetime and written once per run; restart after manually editing its file.

Progress is coalesced at 125ms intervals (8 Hz), with first/final delivery and a single buffered UI consumer per rule. Only that rule's progress row observes these ticks. Recent activity is prepared when history changes; hidden management tabs are unmounted. Preview filters use an index built with the plan, displaying 200 rows per page. Confirming a preview executes its entire reviewed diff across all pages. Core clients can await `waitUntilReady()` before editing configuration; sync/preview requests arriving during startup are queued.

`SwiftSyncCore` owns models, planning, filesystem operations, discovery, persistence, watching and scheduling. `SwiftSync` owns SwiftUI/AppKit windows and system integration. `SwiftSyncTests` uses isolated temporary folders, including an actual Trash round-trip with cleanup of its uniquely named test file. Tests do not sync real cloud folders.

There is no network sync or notarization step in the build, and no automatic Git push. See [verification notes](docs/verification.md) for acceptance evidence, performance measurements and limits.

## Windows x64

The native Chinese WinForms application runs on Windows 10/11 with .NET Framework 4.8. Build and install from the repository root in PowerShell.

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\windows\install.ps1 -Launch
```

The installer builds the executable, runs isolated filesystem and window tests, and creates a per-user Start menu shortcut. For tests without installation use `windows\build.ps1 -Test`. Uninstall via Settings or `windows\uninstall.ps1`. Rules and history are retained in `%LOCALAPPDATA%\SwiftSync\config.json`.

1. Choose **新建规则** and select two existing local folders. Use a dedicated target. Only locally available content is supported. Stock Windows path-length and filesystem limitations apply. Avoid mapped shares, junctions and filesystem aliases.
2. Select a rule in the sidebar. Check the source and destination, then use **预览差异** to filter additions, replacements, archives and skipped paths. Double-click a row to read the complete relative path and reason. Filters only change what's displayed. **同步** applies the full rule, with the source taking precedence. Closing the window keeps the system tray app running. Use the tray menu to exit.
3. Rules default to manual operation. Enable **自动同步** for the next launch, interval checks or debounced source events. A timer of zero disables interval checks. **暂停自动同步** leaves manual runs available. Preview from ToolHub or with `--preview`.
4. The default retains target-only files. If archiving extras is enabled, **every** batch with target-only files blocks before copying until explicitly approved. This includes empty-source and mass-removal cases. Check the full preview before **确认执行含归档同步**. The app rescans and rejects a changed plan. Archives and previous versions of overwritten files remain under `.SwiftSync_Trash/YYYY-MM-DD` on the target. Monitor available space. Empty target directories are retained.

Use **运行历史** to inspect recent results. **设置** shows the current schedule, pause control, built-in exclusions and a shortcut to the local configuration folder. The rule editor groups paths, file protection and scheduling separately.

Hover over the system tray icon for counts, scheduling and live progress. The preview omits rule names, file paths and activity details. Click either mouse button to see each rule and its source and target folder names. The panel can pause or resume automatic runs, stop the current operation, add or edit rules, open a target and show activity history. **预览** scans the selected rule. **同步** starts a manual run with the same checks as the management window. **审核** opens a fresh preview for blocked rules. Archive approvals stay in the management window.

Run the executable without arguments or with `--panel` to open the panel. ToolHub's app name does the same. The Start menu shortcut, ToolHub's arrow and `--show` open the management window. In the panel use Tab or the arrow keys to navigate, Enter to select, and Escape to close.

The scanner excludes links, offline/recall placeholders, common temporary files, recovery directories and user-defined glob patterns (separate with semicolons). Copies use a flushed sibling temporary file and filesystem move or replace. A target that cannot support these operations fails the run. The comparison uses size and modification time with a two-second tolerance and SHA-256 for equal-size files beyond that tolerance. Changes preserving both size and time can be missed. Files newer than 2.5 seconds are skipped and retried on automatic runs.

Windows checks file identities, root paths and ancestor attributes before writes. Use trusted folders only. Concurrent path replacement during a filesystem call cannot be ruled out. Failed and cancelled runs may have completed earlier actions. Windows uses ordinary buffered copies, a recovery folder and a 100-run activity history. APFS cloning, Finder Trash, automatic cloud-folder detection, wake notifications and Mac snapshot files are specific to the macOS implementation. The app reports local operations only.
