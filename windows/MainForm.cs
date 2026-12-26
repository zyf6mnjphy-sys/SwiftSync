using System;
using System.IO;
using System.Linq;
using System.Drawing;
using System.Diagnostics;
using System.Windows.Forms;
using System.Collections.Generic;
using System.Threading;
using System.Threading.Tasks;

namespace SwiftSync {
    sealed partial class MainForm : Window {
        Settings settings;
        readonly ListBox rules;
        readonly Label status,message,name,mode,counters,info,detail;
        readonly TextBox source,destination,logEntry;
        readonly Button pause,cancel,approve,first;
        readonly DeskButton previewButton,syncButton;
        readonly Control emptyRules,onboarding,route,blank,meter,historyBlank;
        readonly List<Button> actions=new List<Button>();
        readonly ListView changes;
        readonly ListBox history;
        readonly TabControl tabs;
        readonly List<Button> filters=new List<Button>();
        readonly List<int> shown=new List<int>();
        static readonly string[] filterNames={ "全部","新增","覆盖","归档","跳过" };
        int filter;
        readonly List<FileSystemWatcher> watchers = new List<FileSystemWatcher>();
        readonly Dictionary<string,DateTime> scheduled = new Dictionary<string,DateTime>(), events = new Dictionary<string,DateTime>();
        readonly HashSet<string> blocked = new HashSet<string>();
        readonly System.Windows.Forms.Timer timer = new System.Windows.Forms.Timer { Interval = 1000 };
        CancellationTokenSource active;
        Plan displayed;
        volatile string progress = "";
        bool stopping;
        string summary = "等待预览";
        Rule Current { get { return rules.SelectedItem as Rule; } }

        public MainForm() : base("SwiftSync",1054,676,940,585) {
            settings=Settings.Load();
            Brand(Root,21,18,"SwiftSync");
            LabelAt(Root,"单向文件同步",197,21,115,31,13,false,Desk.Muted);
            counters=LabelAt(Root,"",335,20,424,32,13,false,Desk.Green,Across);
            counters.TextAlign=ContentAlignment.MiddleRight;
            pause=Btn(Root,"暂停自动同步",775,18,134,TogglePause,false,TR,36);
            actions.Add(Btn(Root,"＋ 新建规则",919,18,116,()=>Edit(true),true,TR,36));
            var rail=Card(Root,16,74,222,548,Down);
            LabelAt(rail,"同步规则",16,13,160,29,15,true);
            rules=List(rail,"同步规则",9,53,204,417,66,Down,DrawRule);
            rules.SelectedIndexChanged+=delegate { SelectRule(); };
            rules.DoubleClick+=delegate { if (Available && Current!=null) Guard(()=>Edit(false)); };
            actions.Add(Btn(rail,"编辑规则",13,497,91,()=>Edit(false),false,BL));
            actions.Add(Btn(rail,"移除",114,497,94,Remove,false,BL));
            emptyRules=Art(rail,11,53,200,215,TL,(p,w,h)=> {
                if (settings.Rules.Count>0) return;
                FolderMark(p,78,43,Desk.Muted);
                p.Text("尚无同步规则",0,91,w,26,14,Desk.Ink,true,1);
                p.Text("默认只在手动操作时同步",0,120,w,23,12,Desk.Muted,false,1);
            });

            var card=Card(Root,254,74,784,164,Across);
            route=card;
            name=LabelAt(card,"",18,11,315,32,18,true,null,Across);
            mode=LabelAt(card,"",343,14,422,28,12,false,Desk.Muted,TR);
            mode.TextAlign=ContentAlignment.MiddleRight;
            Art(card,18,56,95,89,TL,(p,w,h)=> {
                p.Box(13,13,1,63,0,Desk.Rim);
                p.Box(3,5,21,21,11,Color.FromArgb(42,80,123));
                p.Box(3,52,21,21,11,Color.FromArgb(34,90,81));
                p.Box(10,12,7,7,4,Desk.Accent); p.Box(10,59,7,7,4,Desk.Green);
                p.Symbol("\uE70D",5,30,17,Desk.Muted);
                p.Text("源目录",36,0,58,32,13,Desk.Accent,true);
                p.Text("目标",36,47,58,32,13,Desk.Green,true);
            });
            source=Field(card,"源文件夹",115,55,549,"",Across,34,false,true);
            destination=Field(card,"目标文件夹",115,102,549,"",Across,34,false,true);
            actions.Add(Btn(card,"打开源",675,55,92,()=>OpenFolder(Current.Source),false,TR));
            actions.Add(Btn(card,"打开目标",675,102,92,()=>OpenFolder(Current.Destination),false,TR));
            onboarding=Art(Root,254,74,784,164,Across,DrawIntro);
            first=Btn(onboarding,"新建第一条规则",595,106,167,()=>Edit(true),true,TR,37);


            tabs=Add(Root,new DeskTabs(),254,254,784,368,Stretch);
            TabPage review=new TabPage("预览与审核"), log=new TabPage("运行历史"), options=new TabPage("设置");
            tabs.TabPages.Add(review); tabs.TabPages.Add(log); tabs.TabPages.Add(options);
            var pageHandle=tabs.Handle;
            tabs.PerformLayout();
            int tw=(int)(tabs.DisplayRectangle.Width/ScaleFactor),th=(int)(tabs.DisplayRectangle.Height/ScaleFactor);
            previewButton=Btn(review,"预览差异",4,10,106,()=>Run(Current,false,false),true);
            syncButton=Btn(review,"同步",119,10,90,()=>Run(Current,true,false));
            actions.Add(previewButton); actions.Add(syncButton);
            cancel=Btn(review,"停止",218,10,74,()=>{ if (active!=null) active.Cancel(); });
            message=LabelAt(review,"",305,9,tw-309,36,13,false,Desk.Muted,Across);
            message.TextAlign=ContentAlignment.MiddleRight;
            meter=Art(review,4,51,tw-8,6,Across,(p,w,h)=> {
                if (active==null) return;
                int total=workload;
                if (total==0) {
                    p.Box(0,0,w,5,3,Desk.Rim);
                    p.Box((scanned%9)*(w-48)/8,0,48,5,3,Desk.Accent);
                } else ToolPanel.Meter(p,0,0,w,(double)written/total,Desk.Green);
            });
            for (int i=0;i<filterNames.Length;i++) {
                int index=i;
                filters.Add(Btn(review,filterNames[i],4+i*104,66,97,()=>SelectFilter(index),false,TL,30));
            }
            changes=Add(review,new ListView { View=View.Details,FullRowSelect=true,VirtualMode=true,
                HideSelection=false,MultiSelect=false,BackColor=Desk.Field,ForeColor=Desk.Ink,ShowItemToolTips=true,
                AccessibleName="文件差异" },4,106,tw-8,th-171,Stretch);
            changes.Columns.Add("操作",U(101)); changes.Columns.Add("相对路径",U(tw-358)); changes.Columns.Add("说明",U(216));
            changes.Resize+=delegate { ResizeColumns(); };
            changes.RetrieveVirtualItem+=(s,e)=> {
                if (displayed==null || e.ItemIndex>=shown.Count) { e.Item=new ListViewItem(""); return; }
                var item=displayed.Changes[shown[e.ItemIndex]];
                e.Item=new ListViewItem(new[]{item.Label,item.Relative,item.Note ?? ""}) {
                    ToolTipText=item.Relative, ForeColor=item.Kind==Operation.Archive ? Amber : item.Kind==Operation.Skip ?
                        Desk.Muted : item.Kind==Operation.Replace ? Desk.Accent : Desk.Green };
            };
            changes.DoubleClick+=delegate {
                if (displayed==null || changes.SelectedIndices.Count==0) return;
                var item=displayed.Changes[shown[changes.SelectedIndices[0]]];
                using (var d=new Detail(item)) d.ShowDialog(this);
            };
            blank=Art(review,4,65,tw-8,th-126,Stretch,DrawEmpty);
            detail=LabelAt(review,"",4,th-53,tw-192,44,12,false,Desk.Muted,BottomRow);
            approve=Btn(review,"确认执行含归档同步",tw-179,th-48,174,Approve,false,BR,37);
            approve.ForeColor=Amber;
            tabs.SelectedIndex=1;
            LabelAt(log,"最近 100 次操作",5,13,231,32,15,true);
            history=List(log,"运行历史",4,59,tw-8,th-174,53,Stretch,(p,i,w,selected)=> {
                var record=(string)history.Items[i];
                p.Text(record.Length>=20 ? record.Substring(20).Trim() : record,13,0,w-26,28,13,Desk.Ink,true);
                p.Text(record.Length>=19 ? record.Substring(0,19) : "",13,26,w-26,22,12,Desk.Muted);
            });
            logEntry=Field(log,"记录详情",4,th-102,tw-8,"",BottomRow,92,true,true);
            history.SelectedIndexChanged+=delegate { logEntry.Text=history.SelectedItem as string ?? ""; };
            historyBlank=Art(log,4,59,tw-8,th-73,Stretch,(p,w,h)=> {
                int center=h/2;
                p.Box(w/2-26,center-68,52,52,26,Desk.Card);
                p.Symbol("\uE81C",w/2-14,center-56,28,Desk.Accent);
                p.Text("暂无运行记录",0,center-6,w,30,16,Desk.Ink,true,1);
                p.Text("预览和同步的结果会保存在本机。",0,center+25,w,24,13,Desk.Muted,false,1);
            });
            tabs.SelectedIndex=2;
            var general=Card(options,4,13,tw-8,82,Across);
            LabelAt(general,"自动同步",16,9,211,27,15,true);
            info=LabelAt(general,"",16,39,tw-204,29,12,false,Desk.Muted,Across);
            var opt=Btn(general,"",tw-165,24,139,TogglePause,false,TR);
            pause.TextChanged+=delegate { opt.Text=pause.Text; };
            pause.EnabledChanged+=delegate { opt.Enabled=pause.Enabled; };
            opt.Text=pause.Text;
            var safety=Card(options,4,106,tw-8,99,Across);
            LabelAt(safety,"文件保护",16,9,300,26,15,true);
            LabelAt(safety,"目标的旧版本保存在 .SwiftSync_Trash，归档目标独有文件前须逐批确认。",16,36,tw-54,25,12,false,Desk.Muted,Across);
            LabelAt(safety,"跳过链接、占位文件与临时文件。可在每条规则中补充忽略模式。",16,61,tw-183,25,12,false,Desk.Muted,Across);
            Btn(safety,"查看内置排除",tw-165,50,139,()=> { using (var d=new Exclusions()) d.ShowDialog(this); },false,TR);
            var data=Card(options,4,216,tw-8,86,Across);
            LabelAt(data,"本地数据",16,9,300,26,15,true);
            LabelAt(data,"规则与最近 100 条记录保存在本机，不连接云端 API。",16,38,tw-190,29,12,false,Desk.Muted,Across);
            Btn(data,"打开配置目录",tw-165,25,139,()=>OpenFolder(Settings.Home),false,TR);
            options.AutoScroll=true;
            options.AutoScrollMinSize=new Size(0,U(313));
            tabs.SelectedIndex=0;
            status=LabelAt(Root,"",21,634,1015,30,12,false,Desk.Muted,BottomRow);
            ToolBridge.Status = () => String.Format("{0} 条规则 · {1}", settings.Rules.Count,
                active != null ? "处理中" : settings.Paused ? "已暂停" :
                blocked.Count > 0 ? "等待审核" : "就绪");
            ToolBridge.Action = cmd => {
                if (cmd == "preview") { ToolBridge.Show(); Run(Current,false,false); }
            };
            ToolBridge.PaintTray = PaintTray;
            timer.Tick += delegate { Tick(); };
            FormClosing += (s,e) => {
                if (ToolBridge.Quitting && active != null) { stopping = true; active.Cancel(); e.Cancel = true; }
            };
            FormClosed += delegate { timer.Dispose(); foreach (var w in watchers) w.Dispose(); };
            // FileSystemWatcher marshals events through this window even when
            // started with --tray. Create its handle before enabling events.
            var handle = Handle;
            if (ToolBridge.Smoke) SeedTrayExample();
            Reload(0,true);
            if (!ToolBridge.Smoke) timer.Start();
            Shown+=delegate { ResizeColumns(); };
            Desk.Apply(this);
        }
        static void OpenFolder(string path) {
            Files.VerifyRoot(path);
            Process.Start("explorer.exe","\""+path+"\"");
        }
        static void FolderMark(TrayPanel p,int x,int y,Color tone) {
            p.Box(x,y,18,14,4,tone);
            p.Box(x,y+5,43,27,5,tone);
            p.Box(x+4,y+12,35,2,1,Color.FromArgb(120,Desk.Field));
        }
        void DrawIntro(TrayPanel p,int w,int h) {
            p.Box(0,0,w,h,12,Desk.Card);
            FolderMark(p,25,32,Desk.Accent);
            p.Symbol("\uE72A",77,36,26,Desk.Muted);
            FolderMark(p,113,32,Desk.Green);
            p.Text("选择两个文件夹，先预览差异",185,20,w-206,36,18,Desk.Ink,true);
            p.Text("指定独立目标目录，同名文件以源目录为准。",185,55,w-206,27,13,Desk.Muted);
            p.Rule(20,94,w-40);
            p.Text("保留被覆盖的旧版本，目标独有文件默认不动。",24,107,w-232,35,13,Desk.Green);
        }
        void DrawRule(TrayPanel p,int index,int w,bool selected) {
            var r=(Rule)rules.Items[index];
            bool running=active!=null && r.Id==workingRule, needs=blocked.Contains(r.Id);
            var color=running ? Desk.Accent : needs ? Amber : settings.Paused || !r.Enabled ? Desk.Muted : Desk.Green;
            p.Box(12,18,8,8,4,color);
            p.Text(r.Name,31,9,w-41,25,14,Desk.Ink,true);
            string state=running ? (isPreview ? "正在预览" : "同步中") : needs ? "等待归档审核" :
                !r.Enabled ? "仅手动" : settings.Paused ? "已暂停" : r.Watch ? "监听文件变化" : "每 "+r.Minutes+" 分钟";
            p.Text(state,31,33,w-42,24,12,color);
        }
        void DrawEmpty(TrayPanel p,int w,int h) {
            int y=h/2;
            if (h>135) {
                p.Box(w/2-26,y-62,52,52,26,Desk.Card);
                p.Symbol(displayed!=null ? "\uE73E" : "\uE721",w/2-14,y-50,28,Desk.Accent);
            } else y-=26;
            string title=active!=null ? (workload>0 ? "正在写入文件" : "正在核对文件") : displayed!=null ? "没有文件差异" :
                Current==null ? "从新建同步规则开始" : "先预览，再同步";
            p.Text(title,0,y,w,28,16,Desk.Ink,true,1);
            p.Text(active!=null ? (workload>0 ? written+" / "+workload+" 项" : "已扫描 "+scanned+" 项") :
                displayed!=null ? "已扫描 "+displayed.FilesScanned+" 项。" : "预览只读取文件，会列出新增、覆盖、归档和跳过的项目。",
                0,y+32,w,24,13,Desk.Muted,false,1);
        }
        void UpdateLog() {
            history.BeginUpdate();
            history.Items.Clear(); history.Items.AddRange(settings.History.ToArray());
            if (history.Items.Count!=0) history.SelectedIndex=0;
            history.EndUpdate();
            logEntry.Parent.Visible=history.Visible=history.Items.Count!=0;
            historyBlank.Visible=history.Items.Count==0;
        }
        void Summary() {
            counters.Text=settings.Rules.Count+" 条规则   ·   "+settings.Rules.Count(x=>x.Enabled)+" 条自动   ·   "+blocked.Count+" 条待审核";
            counters.ForeColor=blocked.Count>0 ? Amber : Desk.Green;
            info.Text=ScheduleText()+"   ·   暂停期间仍可手动执行";
            pause.Text=settings.Paused ? "恢复自动同步" : "暂停自动同步";
            rules.Invalidate(); meter.Invalidate(); blank.Invalidate();
        }
        void Reload(int index, bool startup = false) {
            foreach (var w in watchers) w.Dispose();
            watchers.Clear(); scheduled.Clear(); events.Clear();
            UpdateLog();
            rules.Items.Clear(); rules.Items.AddRange(settings.Rules.ToArray());
            if (rules.Items.Count > 0) rules.SelectedIndex = Math.Min(rules.Items.Count-1,Math.Max(0,index));
            SelectRule();
            status.Text="最近活动   "+LastTime()+"     ·     "+ScheduleText();
            if (settings.Paused || ToolBridge.Smoke) return;
            string previous=status.Text;
            foreach (var r in settings.Rules.Where(x => x.Enabled)) {
                if (startup) scheduled[r.Id] = DateTime.UtcNow.AddSeconds(5);
                else Schedule(r);
                if (!r.Watch) continue;
                try {
                    Files.VerifyRoot(r.Source);
                    var w = new FileSystemWatcher(r.Source) { IncludeSubdirectories = true, SynchronizingObject = this };
                    watchers.Add(w);
                    FileSystemEventHandler signal = (s,e) => events[r.Id] = DateTime.UtcNow.AddSeconds(3);
                    w.Changed += signal; w.Created += signal; w.Deleted += signal;
                    w.Renamed += (s,e) => signal(s,e);
                    w.Error += (s,e) => {
                        status.Text = "目录监听出错，请检查并重新保存：" + r.Name;
                        events[r.Id] = DateTime.UtcNow.AddSeconds(3);
                    };
                    w.EnableRaisingEvents = true;
                } catch (Exception ex) { status.Text = "无法监听 " + r.Name + " · " + ex.Message; }
            }
            if (status.Text==previous) status.Text="最近活动   "+LastTime()+"     ·     "+ScheduleText();
        }
        void Schedule(Rule r) {
            if (r.Enabled && r.Minutes > 0) scheduled[r.Id] = DateTime.UtcNow.AddMinutes(r.Minutes);
            else scheduled.Remove(r.Id);
        }
        void Tick() {
            if (active != null) { if (progress != "") status.Text=progress; meter.Invalidate(); blank.Invalidate(); return; }
            if (tabs.SelectedIndex==2) info.Text=ScheduleText()+"   ·   暂停期间仍可手动执行";
            if (settings.Paused || !Enabled || stopping) return;
            foreach (var r in settings.Rules.Where(x => x.Enabled && !blocked.Contains(x.Id))) {
                DateTime due;
                if ((events.TryGetValue(r.Id,out due) && due <= DateTime.UtcNow) ||
                    (scheduled.TryGetValue(r.Id,out due) && due <= DateTime.UtcNow)) {
                    Run(r,true,true); break;
                }
            }
        }
        void SelectRule() {
            var r=Current;
            route.Visible=rules.Visible=r!=null;
            emptyRules.Visible=onboarding.Visible=first.Visible=r==null;
            if (r!=null) {
                name.Text=r.Name;
                mode.Text=(r.Enabled ? "自动同步" : "手动同步")+"   ·   "+(r.ArchiveExtras ? "归档目标独有文件" : "保留目标独有文件");
                source.Text=r.Source; destination.Text=r.Destination;
                source.SelectionStart=source.TextLength; source.ScrollToCaret();
                destination.SelectionStart=destination.TextLength; destination.ScrollToCaret();
            }
            Display(null);
            Buttons();
        }
        void ResizeColumns() {
            if (changes.Columns.Count!=3 || !changes.IsHandleCreated) return;
            int width=Math.Max(U(140),changes.ClientSize.Width-changes.Columns[0].Width-changes.Columns[2].Width);
            if (changes.Columns[1].Width!=width) changes.Columns[1].Width=width;
        }
        static int FilterGroup(Change c) {
            return c.Kind==Operation.Replace ? 2 : c.Kind==Operation.Archive ? 3 : c.Kind==Operation.Skip ? 4 : 1;
        }
        void SelectFilter(int selected) {
            filter=selected;
            changes.VirtualListSize=0;
            shown.Clear();
            if (displayed!=null) for (int i=0;i<displayed.Changes.Count;i++)
                if (filter==0 || FilterGroup(displayed.Changes[i])==filter) shown.Add(i);
            changes.VirtualListSize=shown.Count;
            ResizeColumns();
            for (int i=0;i<filters.Count;i++) {
                filters[i].BackColor=i==filter ? Color.FromArgb(47,65,88) : Desk.Card;
                filters[i].ForeColor=i==filter ? Desk.Accent : Desk.Ink;
            }
        }
        void Display(Plan plan) {
            displayed=plan;
            SelectFilter(0);
            bool show=plan!=null && plan.Changes.Count>0;
            previewButton.Primary=plan==null || plan.Archives>0;
            syncButton.Primary=plan!=null && plan.Count==0 && plan.Archives==0 && plan.Writes!=0;
            blank.Visible=!show; changes.Visible=show;
            ResizeColumns();
            foreach (var b in filters) b.Visible=show;
            if (plan!=null) {
                var counts=new int[5];
                foreach (var c in plan.Changes) counts[FilterGroup(c)]++;
                counts[0]=plan.Changes.Count;
                for (int i=0;i<counts.Length;i++) filters[i].Text=filterNames[i]+"  "+counts[i];
                message.Text=plan.Summary;
                detail.Text=plan.Archives>0 && plan.Count==0 ? "审核全部差异。确认时会重新检查整个计划，与当前筛选无关。" :
                    show ? "双击一项查看完整相对路径和原因。同步前将重新扫描。" : "已核对源目录和目标目录";
                detail.ForeColor=plan.Archives>0 && plan.Count==0 ? Amber : Desk.Muted;
                tabs.SelectedIndex=0;
            } else {
                message.Text=Current==null ? "" : active!=null ? (isPreview ? "正在预览" : "正在同步") : blocked.Contains(Current.Id) ? "等待审核，先检查最新差异" : "预览不会写入文件";
                detail.ForeColor=Desk.Muted;
                detail.Text=Current==null ? "自动同步默认关闭。" : "被覆盖的旧版本保存在目标目录的 .SwiftSync_Trash 下。";
            }
            blank.Invalidate();
        }
        void Buttons() {
            for (int i=0;i<actions.Count;i++) actions[i].Enabled=active==null && (i==0 || Current!=null);
            rules.Enabled=pause.Enabled=active==null;
            cancel.Enabled=active!=null;
            approve.Visible=displayed!=null && displayed.Count==0 && displayed.Archives>0;
            approve.Enabled=active==null;
            Summary();
        }
        void Persist(int index) {
            try { settings.Save(); }
            catch { settings = Settings.Load(); Reload(index); throw; }
            Reload(index);
        }
        void TogglePause() { settings.Paused = !settings.Paused; Persist(rules.SelectedIndex); }
        void Edit(bool create) {
            var rule = create ? new Rule() : Current.Copy();
            using (var editor = new EditRule(rule,settings)) {
                if (editor.ShowDialog(this) != DialogResult.OK) return;
            }
            if (create) settings.Rules.Add(rule); else settings.Rules[rules.SelectedIndex] = rule;
            blocked.Remove(rule.Id); Persist(settings.Rules.IndexOf(rule));
        }
        void Remove() {
            if (MessageBox.Show(this,"仅移除同步规则，保留所有文件。是否继续？","SwiftSync",MessageBoxButtons.YesNo,
                MessageBoxIcon.Question,MessageBoxDefaultButton.Button2) != DialogResult.Yes) return;
            int index = rules.SelectedIndex;
            blocked.Remove(Current.Id);
            settings.Rules.RemoveAt(index); Persist(index);
        }
        void Approve() {
            var plan = displayed;
            if (plan==null || plan.Count>0 || plan.Archives==0 || Current==null || Current.Id!=plan.Rule.Id) return;
            if (MessageBox.Show(this,String.Format("执行当前预览的全部 {0} 项写入，并将 {1} 个目标独有文件移至 .SwiftSync_Trash？\r\n{2}",
                    plan.Writes,plan.Archives,plan.Rule.Destination),"确认含归档同步",MessageBoxButtons.YesNo,
                    MessageBoxIcon.Warning,MessageBoxDefaultButton.Button2) == DialogResult.Yes) Run(Current,true,false,plan);
        }
        async void Run(Rule r, bool execute, bool automatic, Plan reviewed = null) {
            if (active != null || r == null || !Enabled || stopping) return;
            active = new CancellationTokenSource();
            workingRule = r.Id; scanned = written = workload = 0;
            isPreview = !execute;
            Buttons(); progress = ""; status.Text = "正在扫描  ·  " + r.Name;
            if (execute) { events.Remove(r.Id); Schedule(r); }
            if (!automatic) { tabs.SelectedIndex=0; Display(null); approve.Visible=false; }
            Plan plan = null;
            bool stale = false, pending = false;
            var mirror = new Mirror(active.Token, x => progress = x, (count,total) => {
                if (total == 0) scanned = count;
                else { written = count; workload = total; }
            });
            try {
                await Task.Run(() => {
                    plan = mirror.Preview(r.Copy(),settings.Rules);
                    stale = reviewed != null && !plan.Same(reviewed);
                    pending = plan.Archives > 0 && reviewed == null;
                    if (execute && !stale && !pending) mirror.Execute(plan,reviewed);
                });
                if (!automatic || (Current == r && displayed == null)) Display(plan);
                lastIssue = false;
                if (pending || stale) {
                    if (execute) blocked.Add(r.Id);
                    summary = r.Name + (stale ? " · 预览已变化，请重新审核" : " · 有待归档文件，请审核后确认");
                } else {
                    if (execute) {
                        blocked.Remove(r.Id);
                        if (r.Enabled && plan.Retry) events[r.Id] = DateTime.UtcNow.AddSeconds(4);
                    }
                    summary = r.Name + (execute ? " · 已执行 " + plan.Count + " 项" : " · 预览完成");
                }
            } catch (Exception ex) {
                lastIssue = !(ex is OperationCanceledException);
                summary = r.Name + " · " + (ex is OperationCanceledException ? "已停止" : ex.Message);
                if (plan != null && plan.Count > 0) summary += " · 已执行 " + plan.Count + " 项";
            } finally {
                status.Text = summary;
                settings.History.Insert(0,DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss") + "  " + summary);
                if (settings.History.Count > 100) settings.History.RemoveRange(100,settings.History.Count-100);
                UpdateLog();
                try { settings.Save(); } catch (Exception ex) {
                    lastIssue = true;
                    settings.Paused = true; status.Text = "无法保存，已暂停自动同步 · " + ex.Message;
                }
                active.Dispose(); active = null;
                if (displayed==null) Display(null);
                Buttons();
                if (stopping) ToolBridge.Quit();
            }
        }
    }
}
