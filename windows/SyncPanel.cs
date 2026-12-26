using System;
using System.IO;
using System.Drawing;
using System.Diagnostics;
using System.Collections.Generic;
using System.Linq;
using System.Windows.Forms;

namespace SwiftSync {
    sealed partial class MainForm {
        string workingRule;
        bool isPreview, lastIssue;
        int firstRule;
        volatile int scanned, written, workload;
        const int PerPage = 3;
        static readonly Color Amber = Color.FromArgb(251,194,98), Rose = Color.FromArgb(255,132,126);

        // Only used by --smoke-test. Empty folders live under the bridge's
        // disposable test root. No profile, saved path or watcher is used.
        void SeedTrayExample() {
            if (!ToolBridge.Smoke) throw new InvalidOperationException();
            for (var i=0; i<2; ++i) {
                var r = new Rule { Name = i==0 ? "工作文档" : "照片备份",
                    Source = Path.Combine(ToolBridge.DataDir,i==0 ? "项目" : "照片"),
                    Destination = Path.Combine(ToolBridge.DataDir,i==0 ? "工作存档" : "照片存档"),
                    Enabled = i==0, Watch = i==0, ArchiveExtras = i==1 };
                settings.Rules.Add(r);
            }
            blocked.Add(settings.Rules[1].Id);
        }

        bool Available { get { return active==null && Enabled && !stopping; } }

        void TrayAction(Action action) {
            if (!Available) return;
            try { action(); }
            catch (Exception ex) { MessageBox.Show(ex.Message,"SwiftSync",MessageBoxButtons.OK,MessageBoxIcon.Warning); }
        }
        void PickRule(Rule r, Action next) {
            TrayAction(() => {
                if (!settings.Rules.Contains(r)) return;
                ToolBridge.Show();
                rules.SelectedItem = r;
                tabs.SelectedIndex = 0;
                next();
            });
        }
        void OpenTarget(Rule r) {
            TrayAction(() => {
                Files.VerifyRoot(r.Destination);
                Process.Start("explorer.exe","\"" + r.Destination + "\"");
            });
        }
        void History() {
            ToolBridge.Show();
            tabs.SelectedIndex = 1;
        }
        string ScheduleText() {
            if (settings.Paused) return "自动同步已暂停";
            var due = scheduled.Concat(events).Where(kv => !blocked.Contains(kv.Key))
                .Select(kv => kv.Value).DefaultIfEmpty(DateTime.MaxValue).Min();
            if (due != DateTime.MaxValue)
                return due <= DateTime.UtcNow ? "等待执行" : "下次检查  " + due.ToLocalTime().ToString("HH:mm");
            if (settings.Rules.Any(r=>r.Enabled && r.Watch && !blocked.Contains(r.Id))) return "按文件变化同步";
            return blocked.Count > 0 ? "归档前需确认" : "手动同步";
        }
        string LastTime() {
            DateTime stamp;
            if (settings.History.Count == 0) return "暂无记录";
            string first = settings.History[0] ?? "";
            return first.Length >= 19 && DateTime.TryParse(first.Substring(0,19),out stamp) ?
                stamp.ToString(stamp.Date==DateTime.Today ? "HH:mm" : "M/d HH:mm") : "";
        }

        void PaintTray(TrayPanel p) {
            int n = settings.Rules.Count;
            bool busy = active != null;
            string badge = busy ? (isPreview ? "正在预览" : "同步中") : lastIssue ? "需要检查" :
                blocked.Count > 0 ? "等待审核" : settings.Paused ? "已暂停" : n==0 ? "未配置" : "就绪";
            Color badgeColor = busy ? TrayPanel.Accent : lastIssue ? Rose : blocked.Count > 0 ? Amber :
                settings.Paused || n==0 ? TrayPanel.Muted : TrayPanel.Green;
            int y = ToolPanel.Header(p,badge,badgeColor);

            // Peek never reveals a rule name, folder name, path or log message.
            if (n==0) y = Intro(p,y);
            else y = Counts(p,y,busy);
            if (p.Preview) {
                if (n>0) {
                    p.Text(ScheduleText(),18,y,145,21,12,TrayPanel.Muted);
                    p.Text("最近活动  " + LastTime(),159,y,131,21,12,TrayPanel.Muted,false,2);
                    y += 23;
                }
                ToolPanel.Footer(p,y);
                return;
            }

            bool available = Available;
            if (busy) {
                p.Button("停止当前操作",16,y,332,30,() => { if (active!=null) active.Cancel(); },false);
                y += 39;
            } else if (n>0) {
                p.Text(ScheduleText(),18,y,190,27,12,TrayPanel.Muted);
                p.Button(settings.Paused ? "恢复自动同步" : "暂停自动同步",211,y,137,28,
                    available ? (Action)(() => TrayAction(TogglePause)) : null,false);
                y += 40;
            }
            if (n>0) {
                if (firstRule >= n) firstRule = Math.Max(0,(n-1)/PerPage*PerPage);
                foreach (var r in settings.Rules.Skip(firstRule).Take(PerPage)) y = RuleCard(p,r,y);
                if (n>PerPage) {
                    p.Text(String.Format("{0}–{1} / {2}", firstRule+1,Math.Min(firstRule+PerPage,n),n),18,y,150,26,12,TrayPanel.Muted);
                    p.Button("上一页",212,y,65,26,firstRule==0 ? null : (Action)(() => firstRule-=PerPage),false);
                    p.Button("下一页",283,y,65,26,firstRule+PerPage>=n ? null : (Action)(() => firstRule+=PerPage),false);
                    y += 36;
                }
            }
            p.Button("＋ 新建规则",16,y,143,32,available ? (Action)(() => TrayAction(() => { ToolBridge.Show(); Edit(true); })) : null);
            p.Button("运行历史   " + LastTime(),167,y,181,32,History);
            ToolPanel.Footer(p,y+44,"管理同步规则");
        }

        int Counts(TrayPanel p,int y,bool busy) {
            int width=p.Width-32, col=width/3;
            p.Box(16,y,width,busy ? 112 : 75,12,TrayPanel.Surface);
            int[] counts = { settings.Rules.Count, settings.Rules.Count(x=>x.Enabled), blocked.Count };
            string[] labels = { "同步规则","自动规则","待审核" };
            Color[] tones = { TrayPanel.Ink, settings.Paused ? TrayPanel.Muted : TrayPanel.Accent, blocked.Count>0 ? Amber : TrayPanel.Green };
            for (int i=0; i<3; ++i) {
                int x=16+i*col;
                if (i!=0) p.Box(x,y+20,1,34,0,TrayPanel.Line);
                p.Text(counts[i].ToString(),x,y+8,col,31,23,tones[i],true,1);
                p.Text(labels[i],x,y+40,col,23,12,TrayPanel.Muted,false,1);
            }
            if (!busy) return y+10+75;
            int total=workload, complete=written;
            p.Text(total==0 ? "扫描文件夹" : "正在写入",30,y+67,110,20,12,TrayPanel.Accent,true);
            p.Text(total==0 ? scanned+" 项" : complete+" / "+total+" 项",132,y+67,p.Width-162,20,12,TrayPanel.Muted,false,2);
            if (total>0) ToolPanel.Meter(p,30,y+94,width-28,(double)complete/total,TrayPanel.Accent);
            else {
                // A scan cannot promise a total. Use a short moving segment.
                p.Box(30,y+94,width-28,5,3,TrayPanel.Line);
                p.Box(30+(scanned%9)*(width-74)/8,y+94,46,5,3,TrayPanel.Accent);
            }
            return y+122;
        }

        static int Intro(TrayPanel p,int y) {
            int center=p.Width/2;
            p.Box(16,y,p.Width-32,130,12,TrayPanel.Surface);
            string[] stages = { "选择文件夹","预览差异","单向同步" };
            string[] icons = { "\uE8B7","\uE721","\uE72C" };
            for (int i=0; i<3; ++i) {
                int x=center+(i-1)*90;
                if (i!=0) p.Symbol("\uE72A",x-53,y+26,16,TrayPanel.Muted);
                p.Box(x-18,y+16,36,36,18,i<2 ? Color.FromArgb(44,68,93) : Color.FromArgb(36,74,67));
                p.Symbol(icons[i],x-9,y+25,18,i<2 ? TrayPanel.Accent : TrayPanel.Green);
                p.Text(stages[i],x-44,y+57,88,22,12,TrayPanel.Ink,true,1);
            }
            p.Rule(32,y+88,p.Width-64);
            p.Text("保留被覆盖的旧版本，归档前需确认",22,y+96,p.Width-44,22,12,TrayPanel.Muted,false,1);
            return y+142;
        }

        int RuleCard(TrayPanel p,Rule rule,int y) {
            bool review=blocked.Contains(rule.Id), current=active!=null && workingRule==rule.Id;
            string state=current ? (isPreview ? "预览中" : "执行中") : review ? "待审核" :
                rule.Enabled ? settings.Paused ? "已暂停" : rule.Watch ? "实时监听" : "每 "+rule.Minutes+" 分钟" : "手动";
            Color stateColor=current ? TrayPanel.Accent : review ? Amber :
                rule.Enabled && !settings.Paused ? TrayPanel.Green : TrayPanel.Muted;
            p.Box(16,y,332,112,11,TrayPanel.Surface);
            p.Box(29,y+18,7,7,4,stateColor);
            p.Text(rule.Name,44,y+8,190,26,14,TrayPanel.Ink,true);
            p.Text(state,235,y+8,100,26,12,stateColor,false,2);
            p.Symbol("\uE8B7",29,y+43,15,TrayPanel.Muted);
            p.Text(Path.GetFileName(rule.Source),52,y+39,109,23,12,TrayPanel.Muted);
            p.Symbol("\uE72A",171,y+43,15,TrayPanel.Accent);
            p.Symbol("\uE8B7",200,y+43,15,TrayPanel.Muted);
            p.Text(Path.GetFileName(rule.Destination),223,y+39,113,23,12,TrayPanel.Muted);
            Button(p,rule,review ? "审核" : "预览",27,y+72,67,() => PickRule(rule, () => Run(rule,false,false)),true,TrayPanel.Accent);
            Button(p,rule,"同步",100,y+72,67,() => PickRule(rule, () => Run(rule,true,false)),!review,TrayPanel.Ink);
            Button(p,rule,"编辑",173,y+72,67,() => PickRule(rule, () => Edit(false)),true,TrayPanel.Ink);
            Button(p,rule,"打开目标",246,y+72,91,() => OpenTarget(rule),true,TrayPanel.Ink);
            return y+121;
        }

        void Button(TrayPanel p,Rule r,string title,int x,int y,int width,Action run,bool enabled,Color tone) {
            bool canRun = Available && enabled;
            bool hot = p.Hit(r.Name+"  "+title,x,y,width,28,canRun ? run : null);
            p.Box(x,y,width,28,7,hot ? TrayPanel.Hover : TrayPanel.Line);
            p.Text(title,x,y,width,28,12,canRun ? tone : TrayPanel.Muted,false,1);
        }
    }
}
