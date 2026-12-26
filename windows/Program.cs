using System;
using System.IO;
using System.Linq;
using System.Threading;
using System.Collections.Generic;

namespace SwiftSync {
    static class Program {
        [STAThread] static int Main(string[] args) {
            if (args.Contains("--self-test")) {
                try { SelfTest(); return 0; } catch (Exception e) { Console.Error.WriteLine(e); return 1; }
            }
            return ToolBridge.Run(args, () => new MainForm());
        }
        static void Assert(bool ok,string detail) { if (!ok) throw new Exception(detail); }
        static void Reject(Action action) {
            try { action(); } catch (IOException) { return; } catch (InvalidDataException) { return; }
            throw new Exception("Expected rejection");
        }
        static void Stable(string path,string text,int days) {
            File.WriteAllText(path,text);
            File.SetLastWriteTimeUtc(path,DateTime.UtcNow.AddDays(-days));
        }
        static void SelfTest() {
            string root = Path.Combine(Path.GetTempPath(),"SwiftSync-test-" + Guid.NewGuid().ToString("N"));
            string a = Path.Combine(root,"src"), b = Path.Combine(root,"dst");
            Settings.TestRoot = Path.Combine(root,"config");
            Directory.CreateDirectory(root);
            try {
                Directory.CreateDirectory(Settings.TestRoot);
                Directory.CreateDirectory(Path.Combine(a,"项目"));
                Directory.CreateDirectory(b);
                var rule = new Rule { Name = "演示", Source = a, Destination = b, Ignore = "ignore/*.temp;cache" };
                var settings = new Settings(); settings.Rules.Add(rule); settings.Save();
                Assert(Settings.Load().Rules.Single().Name == rule.Name,"config roundtrip");
                var mirror = new Mirror(CancellationToken.None,_ => {});
                Func<Plan> preview = () => mirror.Preview(rule,settings.Rules);
                var nested = rule.Copy(); nested.Destination = Path.Combine(a,"nested");
                Reject(() => mirror.Preview(nested,settings.Rules));
                var cross = new Rule { Name = "cross", Source = b, Destination = Path.Combine(root,"other") };
                Reject(() => cross.Validate(settings.Rules));
                var src = Path.Combine(a,@"项目\file.txt"); var dst = Path.Combine(b,@"项目\file.txt");
                Stable(src,"hello",2);
                Stable(Path.Combine(a,"temp.crdownload"),"skip",1);
                var extra = Path.Combine(b,"extra.dat");
                Stable(extra,"extra",1);
                var p = preview();
                Assert(p.Writes == 2 && p.Archives == 0 && !File.Exists(dst),"preview");
                mirror.Execute(p,null);
                Assert(File.ReadAllText(dst) == "hello" && File.Exists(extra) && preview().Writes == 0,"copy");
                Stable(src,"world",1);
                p = preview();
                Assert(p.Writes == 1,"same size hash");
                mirror.Execute(p,null);
                Assert(File.ReadAllText(dst) == "world","update");
                string archive = Path.Combine(b,".SwiftSync_Trash");
                Assert(File.ReadAllText(Directory.GetFiles(archive,"file.txt",SearchOption.AllDirectories).Single()) == "hello","backup");
                rule.ArchiveExtras = true;
                var proposed = preview();
                Assert(proposed.Archives == 1,"archive review");
                Reject(() => mirror.Execute(proposed,null));
                Stable(extra,"changed",1);
                Reject(() => mirror.Execute(preview(),proposed));
                Assert(File.Exists(extra),"stale diff");
                var revised = preview();
                mirror.Execute(preview(),revised);
                Assert(!File.Exists(extra) && Directory.GetFiles(archive,"extra.dat",SearchOption.AllDirectories).Length == 1,"archive");
                Stable(src,"new data",1);
                var oldPlan = preview();
                Stable(dst,"user changes",1);
                Reject(() => mirror.Execute(oldPlan,null));
                Assert(File.ReadAllText(dst) == "user changes","concurrent edit");
                var stop = new CancellationTokenSource(); stop.Cancel();
                try { new Mirror(stop.Token,_ => {}).Preview(rule,settings.Rules); throw new Exception("Did not cancel"); }
                catch (OperationCanceledException) { }
                Directory.Move(a,Path.Combine(root,"unavailable"));
                Reject(() => preview());
                Assert(File.Exists(dst),"missing source must preserve destination");
                Directory.CreateDirectory(a);
                var empty = preview();
                Assert(empty.Archives == 1, "empty source review");
                Reject(() => mirror.Execute(empty,null));
                Assert(File.ReadAllText(dst) == "user changes","empty source without approval");
                File.WriteAllText(Path.Combine(Settings.TestRoot,"config.json"),"{}");
                Reject(() => Settings.Load());
            } finally { Directory.Delete(root,true); }
        }
    }
}
