using System;
using System.IO;
using System.Linq;
using System.Collections.Generic;
using System.Text.RegularExpressions;
using System.Threading;
using System.Security.Cryptography;

namespace SwiftSync {
    enum Operation { Create, Add, Replace, Archive, Skip }

    sealed class Change {
        public string Relative, Note;
        public Entry Source, Target;
        public Operation Kind;
        public string Label { get { return new[] { "建目录", "新增", "覆盖并备份", "移至归档", "跳过" }[(int)Kind]; } }
        public string Stamp {
            get { return Relative + "|" + Kind + "|" + (Source == null ? "" : Source.Stamp) + "|" + (Target == null ? "" : Target.Stamp); }
        }
    }

    sealed class Plan {
        public readonly Rule Rule;
        public readonly Entry From, To;
        public readonly List<Change> Changes = new List<Change>();
        public int Count, FilesScanned;
        public bool Retry;
        public int Archives { get { return Changes.Count(x => x.Kind == Operation.Archive); } }
        public int Writes { get { return Changes.Count(x => x.Kind != Operation.Skip && x.Kind != Operation.Archive); } }
        public string Summary {
            get { return String.Format("扫描 {0} · 写入 {1} · 归档 {2} · 跳过 {3}", FilesScanned,Writes,Archives,Changes.Count(x => x.Kind == Operation.Skip)); }
        }
        public Plan(Rule rule) {
            Rule = rule.Copy();
            From = Files.VerifyRoot(rule.Source); To = Files.VerifyRoot(rule.Destination);
            if (From.Id == To.Id) throw new InvalidDataException("源与目标相同。");
        }
        public bool Same(Plan reviewed) {
            return reviewed != null && Rule.Id == reviewed.Rule.Id && Rule.Source == reviewed.Rule.Source &&
                Rule.Destination == reviewed.Rule.Destination && From.Id == reviewed.From.Id && To.Id == reviewed.To.Id &&
                Changes.Select(x => x.Stamp).SequenceEqual(reviewed.Changes.Select(x => x.Stamp));
        }
    }

    sealed class Mirror {
        internal const string BuiltIn = ".DS_Store;.nutstore*;.symlinks;.Trash;.shortcut-targets-by-id;.swiftsync-tmp-*;.SwiftSync_Trash;._*;*.part;*.crdownload;*.download;~$*;desktop.ini;Thumbs.db;System Volume Information;$RECYCLE.BIN";
        static readonly StringComparer Names = StringComparer.OrdinalIgnoreCase;
        readonly CancellationToken token;
        readonly Action<string> progress;
        readonly Action<int,int> counters;
        readonly List<Regex> filters = new List<Regex>();
        DateTime reported = DateTime.MinValue;

        public Mirror(CancellationToken token, Action<string> progress, Action<int,int> counters = null) {
            this.token = token; this.progress = progress; this.counters = counters;
        }
        void Report(string message) {
            if (DateTime.UtcNow - reported < TimeSpan.FromMilliseconds(150)) return;
            reported = DateTime.UtcNow; progress(message);
        }
        void Configure(Rule r, IEnumerable<Rule> others) {
            r.Validate(others);
            if (Files.Overlap(r.Destination,Settings.Home) || Files.Overlap(r.Source,Settings.Home) ||
                Files.Overlap(r.Destination, AppDomain.CurrentDomain.BaseDirectory))
                throw new InvalidDataException("同步路径包含程序或配置目录。");
            filters.Clear();
            foreach (var raw in (BuiltIn + ";" + r.Ignore).Split(';')) {
                string pattern = raw.Trim().Replace('\\','/').Trim('/');
                if (pattern.Length == 0) continue;
                string expr = Regex.Escape(pattern).Replace(@"\*\*/","(?:.*/)?").Replace(@"\*\*",".*").Replace(@"\*","[^/]*").Replace(@"\?","[^/]");
                filters.Add(new Regex((pattern.Contains("/") ? "^" : "(?:^|/)") + expr + "$",
                    RegexOptions.IgnoreCase | RegexOptions.CultureInvariant,TimeSpan.FromSeconds(1)));
            }
        }
        void Scan(string root, string prefix, Dictionary<string,Entry> result, Plan plan) {
            token.ThrowIfCancellationRequested();
            string dir = prefix == "" ? root : Files.Join(root,prefix);
            Entry before = Files.Inspect(dir);
            if (!before.Folder || before.Protected) throw new IOException("目录不可用：" + dir);
            foreach (var file in Directory.EnumerateFileSystemEntries(dir)) {
                token.ThrowIfCancellationRequested();
                string path = file.Substring(root.Length + 1);
                string rel = path.Replace('\\','/');
                if (filters.Any(x => x.IsMatch(rel))) continue;
                if (file != Files.Join(root,path) || result.ContainsKey(path)) throw new IOException("重名或无效路径：" + path);
                var e = Files.Inspect(file);
                result.Add(path,e);
                Report("扫描 " + (++plan.FilesScanned) + "  ·  " + path);
                if (counters != null) counters(plan.FilesScanned,0);
                if (e.Folder && !e.Protected) Scan(root,path,result,plan);
            }
            before.Check(dir);
        }
        static bool Blocked(string path, Dictionary<string,Entry> tree) {
            for (string p = Path.GetDirectoryName(path); !String.IsNullOrEmpty(p); p = Path.GetDirectoryName(p)) {
                Entry e;
                if (tree.TryGetValue(p,out e) && (!e.Folder || e.Protected)) return true;
            }
            return false;
        }
        byte[] Digest(string path, Entry e) {
            token.ThrowIfCancellationRequested();
            Files.Ancestors(Path.GetDirectoryName(path),false);
            e.Check(path);
            using (var stream = File.OpenRead(path))
            using (var sha = SHA256.Create()) {
                var buffer = new byte[256 * 1024];
                int n;
                while ((n = stream.Read(buffer,0,buffer.Length)) != 0) {
                    token.ThrowIfCancellationRequested(); sha.TransformBlock(buffer,0,n,null,0);
                }
                sha.TransformFinalBlock(buffer,0,0);
                e.Check(path); return sha.Hash;
            }
        }
        public Plan Preview(Rule r, IEnumerable<Rule> others) {
            Configure(r,others);
            var plan = new Plan(r);
            var src = new Dictionary<string,Entry>(Names); var dst = new Dictionary<string,Entry>(Names);
            Scan(r.Source,"",src,plan); Scan(r.Destination,"",dst,plan);
            foreach (var path in src.Keys.OrderBy(x => x,Names)) {
                token.ThrowIfCancellationRequested();
                Entry a = src[path], b;
                dst.TryGetValue(path,out b);
                var change = new Change { Relative = path, Source = a, Target = b, Kind = Operation.Skip };
                if (a.Protected || (b != null && b.Protected) || Blocked(path,dst)) change.Note = "占位文件、链接或受保护路径";
                else if (b != null && b.Folder != a.Folder) change.Note = "目录与文件类型冲突";
                else if (a.Folder) {
                    if (b != null) continue;
                    change.Kind = Operation.Create;
                } else if (DateTime.UtcNow - DateTime.FromFileTimeUtc(a.Modified) < TimeSpan.FromSeconds(2.5)) {
                    change.Note = "文件尚未稳定"; plan.Retry = true;
                } else if (b == null) change.Kind = Operation.Add;
                else {
                    if (a.Size == b.Size) {
                        if (Math.Abs(a.Modified - b.Modified) <= TimeSpan.FromSeconds(2).Ticks) continue;
                        if (Digest(Files.Join(r.Source,path),a).SequenceEqual(Digest(Files.Join(r.Destination,path),b))) continue;
                    }
                    change.Kind = Operation.Replace;
                    change.Note = "目标原文件将保留在归档中";
                }
                plan.Changes.Add(change);
            }
            if (r.ArchiveExtras) foreach (var path in dst.Keys.OrderBy(x => x,Names)) {
                token.ThrowIfCancellationRequested();
                var e = dst[path];
                if (src.ContainsKey(path) || Blocked(path,src) || e.Folder || e.Protected) continue;
                plan.Changes.Add(new Change { Relative = path, Target = e, Kind = Operation.Archive, Note = "仅在目标中存在" });
            }
            plan.From.Check(r.Source); plan.To.Check(r.Destination);
            return plan;
        }

        public void Execute(Plan plan, Plan approved) {
            if (plan.Archives != 0 && !plan.Same(approved)) throw new IOException("归档操作未经审核，或预览已变化。");
            int done = 0, total = plan.Writes + plan.Archives;
            if (counters != null && total > 0) counters(0,total);
            foreach (var c in plan.Changes.Where(x => x.Kind != Operation.Skip)) {
                token.ThrowIfCancellationRequested();
                Report(String.Format("{0}/{1}  {2}  {3}",++done,total,c.Label,c.Relative));
                var src = Files.Join(plan.Rule.Source,c.Relative);
                var dst = Files.Join(plan.Rule.Destination,c.Relative);
                Check(plan,c,src,dst);
                switch (c.Kind) {
                    case Operation.Create:
                        Directory.CreateDirectory(dst); Files.Ancestors(dst,false); break;
                    case Operation.Archive:
                        var recovery = Files.Recovery(plan.Rule.Destination,c.Relative);
                        Check(plan,c,src,dst); File.Move(dst,recovery); break;
                    default: Copy(plan,c,src,dst); break;
                }
                plan.Count++;
                if (counters != null) counters(plan.Count,total);
            }
        }
        void Check(Plan p, Change c, string src, string dst) {
            token.ThrowIfCancellationRequested();
            p.From.Check(p.Rule.Source,true); p.To.Check(p.Rule.Destination,true);
            var parent = Path.GetDirectoryName(src);
            if (c.Source == null) {
                // A missing ancestor is a valid reason for a destination-only file.
                while (parent.Length > p.Rule.Source.Length && Files.Inspect(parent,true) == null)
                    parent = Path.GetDirectoryName(parent);
            }
            Files.Ancestors(parent,false);
            Files.Ancestors(Path.GetDirectoryName(dst),false);
            Files.Expect(src,c.Source); Files.Expect(dst,c.Target);
        }
        void Copy(Plan p, Change c, string src, string dst) {
            string temp = Path.Combine(Path.GetDirectoryName(dst),".swiftsync-tmp-" + Guid.NewGuid().ToString("N"));
            bool ours = false;
            try {
                using (var input = File.Open(src,FileMode.Open,FileAccess.Read,FileShare.Read))
                using (var output = new FileStream(temp,FileMode.CreateNew,FileAccess.Write,FileShare.None)) {
                    ours = true;
                    var bytes = new byte[512 * 1024];
                    int n;
                    while ((n = input.Read(bytes,0,bytes.Length)) > 0) {
                        token.ThrowIfCancellationRequested();
                        output.Write(bytes,0,n);
                        Report("复制  " + c.Relative + "  " + (output.Position / 1024) + " KB");
                    }
                    if (output.Length != c.Source.Size) throw new IOException("复制长度不一致");
                    output.Flush(true);
                }
                File.SetLastWriteTimeUtc(temp, DateTime.FromFileTimeUtc(c.Source.Modified));
                var backup = c.Target == null ? null : Files.Recovery(p.Rule.Destination,c.Relative);
                Check(p,c,src,dst);
                if (backup == null) File.Move(temp,dst); else File.Replace(temp,dst,backup);
                ours = false;
            } finally { if (ours) File.Delete(temp); }
        }
    }
}
