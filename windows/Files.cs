using System;
using System.IO;
using System.Collections.Generic;
using System.Text;
using System.Linq;
using System.Text.RegularExpressions;
using System.ComponentModel;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;
using System.Web.Script.Serialization;

namespace SwiftSync {
    class Rule {
        public string Id = Guid.NewGuid().ToString("N"), Name, Source, Destination, Ignore = "";
        public bool ArchiveExtras, Watch, Enabled;
        public int Minutes = 15;
        public override string ToString() { return Name; }
        public void Validate(IEnumerable<Rule> others) {
            if (String.IsNullOrWhiteSpace(Name) || !Regex.IsMatch(Id, "^[a-f0-9]{32}$") || Ignore == null ||
                Minutes < 0 || Minutes > 1440) throw new InvalidDataException("规则名称或参数无效。");
            Source = Files.Root(Source); Destination = Files.Root(Destination);
            if (Files.Overlap(Source,Destination)) throw new InvalidDataException("源与目标不能重叠。");
            foreach (var other in others.Where(x => x.Id != Id)) {
                if (Files.Overlap(Source, other.Destination) || Files.Overlap(Destination,other.Source) ||
                    Files.Overlap(Destination,other.Destination)) throw new InvalidDataException("目录与规则「" + other.Name + "」重叠。");
            }
        }
        public Rule Copy() { return (Rule)MemberwiseClone(); }
    }

    class Settings {
        public List<Rule> Rules = new List<Rule>();
        public bool Paused;
        public List<string> History = new List<string>();
        public static string TestRoot; public static string Home { get { return TestRoot ?? ToolBridge.DataDir; } }
        static string Config { get { return Path.Combine(Home,"config.json"); } }
        public static Settings Load() {
            string json;
            try { json = File.ReadAllText(Config,new UTF8Encoding(false,true)); }
            catch (FileNotFoundException) { return new Settings(); }
            var serializer = new JavaScriptSerializer();
            var obj = serializer.Deserialize<Dictionary<string,object>>(json);
            if (!obj.ContainsKey("Rules") || !obj.ContainsKey("Paused") || !obj.ContainsKey("History"))
                throw new InvalidDataException("配置不完整，已停止自动同步。");
            if (!(obj["Paused"] is bool) || !(obj["Rules"] is System.Collections.IList))
                throw new InvalidDataException("配置格式错误，已停止自动同步。");
            foreach (var item in (System.Collections.IList)obj["Rules"]) {
                var row = item as Dictionary<string,object>;
                if (row == null || new[] { "Id","Name","Source","Destination","Ignore" }.Any(k => !row.ContainsKey(k) || !(row[k] is string)) ||
                    new[] { "ArchiveExtras","Watch","Enabled" }.Any(k => !row.ContainsKey(k) || !(row[k] is bool)) ||
                    !row.ContainsKey("Minutes") || !(row["Minutes"] is int))
                    throw new InvalidDataException("规则字段错误，已停止自动同步。");
            }
            var value = serializer.ConvertToType<Settings>(obj);
            if (value.Rules.Select(x => x.Id).Distinct().Count() != value.Rules.Count || value.History == null)
                throw new InvalidDataException("配置损坏，已停止自动同步。");
            foreach (var rule in value.Rules) rule.Validate(value.Rules);
            return value;
        }
        public void Save() {
            var json = new JavaScriptSerializer().Serialize(this);
            var tmp = Config + "." + Guid.NewGuid().ToString("N") + ".tmp";
            try {
                using (var stream = new FileStream(tmp, FileMode.CreateNew, FileAccess.Write)) {
                    var bytes = Encoding.UTF8.GetBytes(json);
                    stream.Write(bytes,0,bytes.Length); stream.Flush(true);
                }
                if (File.Exists(Config)) File.Replace(tmp,Config,null); else File.Move(tmp,Config);
            } finally { if (File.Exists(tmp)) File.Delete(tmp); }
        }
    }

    // Open metadata with OPEN_REPARSE_POINT, so inspecting an offline placeholder
    // or a junction does not follow it or request its contents.
    class Entry {
        public string Id;
        public long Size, Modified;
        public bool Folder, Protected;
        public string Stamp { get { return Id + ":" + Size + ":" + Modified + ":" + Folder + ":" + Protected; } }
        public void Check(string path, bool identityOnly = false) {
            var actual = Files.Inspect(path);
            if (actual.Protected || actual.Id != Id || actual.Folder != Folder || (!identityOnly && actual.Stamp != Stamp))
                throw new IOException("已变化，请重新预览：" + path);
        }
    }
    static class Files {
        [StructLayout(LayoutKind.Sequential)] struct Info {
            public uint Attr, CreateLow, CreateHigh, ReadLow, ReadHigh, WriteLow, WriteHigh, Volume,
                SizeHigh, SizeLow, Links, IndexHigh, IndexLow;
        }
        [StructLayout(LayoutKind.Sequential)] struct TagInfo { public uint Attr, Tag; }

        [DllImport("kernel32.dll",SetLastError=true,CharSet=CharSet.Unicode)]
        static extern SafeFileHandle CreateFile(string name, uint access, uint share, IntPtr security, uint mode, uint flags, IntPtr template);
        [DllImport("kernel32.dll",SetLastError=true)]
        static extern bool GetFileInformationByHandle(SafeFileHandle h, out Info i);
        [DllImport("kernel32.dll",SetLastError=true)]
        static extern bool GetFileInformationByHandleEx(SafeFileHandle h, int kind, out TagInfo i, int length);
        [DllImport("kernel32.dll",SetLastError=true,CharSet=CharSet.Unicode)]
        static extern uint GetFinalPathNameByHandle(SafeFileHandle h, StringBuilder name, uint length, uint flags);

        static IOException Error(string path, int code) { return new IOException(path + " · " + new Win32Exception(code).Message); }
        public static Entry Inspect(string path, bool optional = false, bool canonical = false) {
            using (var h = CreateFile(path,0,7,IntPtr.Zero,3,0x02200000,IntPtr.Zero)) {
                if (h.IsInvalid) {
                    int code = Marshal.GetLastWin32Error();
                    if (optional && (code == 2 || code == 3)) return null;
                    throw Error(path,code);
                }
                Info i;
                if (!GetFileInformationByHandle(h,out i)) throw Error(path,Marshal.GetLastWin32Error());
                bool directory = (i.Attr & 0x10) != 0;
                // Offline, recall-on-open, recall-on-data-access and device objects.
                bool skip = (i.Attr & (0x1000 | 0x40000 | 0x400000 | 0x40)) != 0;
                if ((i.Attr & 0x400) != 0) {
                    TagInfo tag;
                    if (!GetFileInformationByHandleEx(h,9,out tag,8) || (tag.Tag & 0xffff0fff) != 0x9000001a) skip = true;
                }
                if (canonical) {
                    var buffer = new StringBuilder(32768);
                    uint length = GetFinalPathNameByHandle(h,buffer,(uint)buffer.Capacity,0);
                    if (length == 0 || length >= buffer.Capacity ||
                        !String.Equals(buffer.ToString(),@"\\?\" + path, StringComparison.OrdinalIgnoreCase))
                        throw new IOException("请使用实际目录路径，避免别名和映射路径：" + path);
                }
                return new Entry { Folder = directory, Protected = skip,
                    Id = String.Format("{0:x8}{1:x8}{2:x8}",i.Volume,i.IndexHigh,i.IndexLow),
                    Modified = ((long)i.WriteHigh << 32) + i.WriteLow, Size = ((long)i.SizeHigh << 32) + i.SizeLow };
            }
        }
        public static string Root(string path) {
            if (String.IsNullOrWhiteSpace(path) || !Regex.IsMatch(path, @"^[A-Za-z]:[\\/]") ||
                path.Substring(2).Contains(':')) throw new InvalidDataException("请选择本机绝对目录。");
            string full = Path.GetFullPath(path).TrimEnd('\\');
            if (full.Length < 4) throw new InvalidDataException("不支持磁盘根目录。");
            return full;
        }
        public static bool Overlap(string a,string b) {
            a = Root(a) + "\\"; b = Root(b) + "\\";
            return a.StartsWith(b,StringComparison.OrdinalIgnoreCase) || b.StartsWith(a,StringComparison.OrdinalIgnoreCase);
        }
        public static Entry VerifyRoot(string path) {
            Ancestors(path,false);
            var e = Inspect(path,false,true);
            if (!e.Folder || e.Protected) throw new IOException("目录不可用：" + path);
            return e;
        }
        // Recheck each parent before operations, and only create one level at a time.
        public static void Ancestors(string path, bool create) {
            string current = Path.GetPathRoot(path);
            foreach (string part in path.Substring(current.Length).Split('\\')) {
                current = Path.Combine(current,part);
                var e = Inspect(current,create);
                if (e == null) { Directory.CreateDirectory(current); e = Inspect(current); }
                if (!e.Folder || e.Protected) throw new IOException("目录不可用或为链接：" + current);
            }
        }
        public static string Join(string root, string relative) {
            string path = Path.GetFullPath(Path.Combine(root,relative));
            if (!path.StartsWith(root + "\\",StringComparison.OrdinalIgnoreCase) || path != root + "\\" + relative)
                throw new IOException("路径无法规范化：" + relative);
            return path;
        }
        public static void Expect(string path, Entry original) {
            if (original != null) original.Check(path);
            else if (Inspect(path,true) != null) throw new IOException("路径已存在：" + path);
        }
        public static string Recovery(string root, string relative) {
            string dir = Path.Combine(root,".SwiftSync_Trash",DateTime.Now.ToString("yyyy-MM-dd"));
            string path = Join(dir,relative);
            Ancestors(Path.GetDirectoryName(path),true);
            if (Inspect(path,true) != null) path += "." + Guid.NewGuid().ToString("N");
            return path;
        }
    }
}
