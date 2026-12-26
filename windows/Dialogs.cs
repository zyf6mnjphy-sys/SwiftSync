using System;
using System.IO;
using System.Linq;
using System.Drawing;
using System.Windows.Forms;

namespace SwiftSync {
    sealed class Detail : Window {
        internal Detail(Change item) : base("文件差异",550,313) {
            Brand(Root,20,16,item.Label);
            LabelAt(Root,"相对路径",21,64,200,26,13,true);
            Field(Root,"相对路径",20,94,510,item.Relative,TL,87,true,true);
            LabelAt(Root,item.Note ?? "按源目录内容写入目标目录",21,190,503,50,13,false,Desk.Muted);
            CancelAt(444,257,"关闭"); ActiveControl=(Control)CancelButton;
            Desk.Apply(this);
        }
    }

    sealed class Exclusions : Window {
        internal Exclusions() : base("内置排除",514,464) {
            Brand(Root,21,17,"内置排除");
            LabelAt(Root,"始终跳过下列模式，以及链接、云端占位文件和受保护的路径。",22,65,473,26,12,false,Desk.Muted);
            Field(Root,"忽略模式",21,101,472,Mirror.BuiltIn.Replace(";","\r\n"),TL,289,true,true);
            CancelAt(407,409,"关闭"); ActiveControl=(Control)CancelButton;
            Desk.Apply(this);
        }
    }

    sealed class EditRule : Window {
        TextBox Folder(Control parent,string label,string value,int y,Color tone) {
            LabelAt(parent,label,17,y,85,34,13,true,tone);
            var input=Field(parent,label,108,y,409,value ?? "");
            Btn(parent,"浏览",528,y,94,()=> {
                using (var d=new FolderBrowserDialog { Description=label, SelectedPath=input.Text }) {
                    if (d.ShowDialog(this)==DialogResult.OK) input.Text=d.SelectedPath;
                }
            });
            return input;
        }
        public EditRule(Rule r, Settings settings) : base("单向同步规则",682,629) {
            Brand(Root,21,16,settings.Rules.Any(x=>x.Id==r.Id) ? "编辑同步规则" : "新建同步规则");
            LabelAt(Root,"先预览差异，再手动执行首次同步。",326,20,332,30,12,false,Desk.Muted).TextAlign=ContentAlignment.MiddleRight;
            var route=Card(Root,20,68,642,206);
            LabelAt(route,"规则名称",17,15,85,34);
            var name=Field(route,"规则名称",108,15,514,r.Name ?? "");
            var src=Folder(route,"源文件夹",r.Source,62,Desk.Accent);
            var dst=Folder(route,"目标文件夹",r.Destination,109,Desk.Green);
            LabelAt(route,"源文件会覆盖目标同名文件，旧版本保存在目标的 .SwiftSync_Trash 下。",18,157,602,31,12,false,Desk.Muted);

            var rules=Card(Root,20,286,642,156);
            LabelAt(rules,"排除模式",17,14,92,34);
            var ignore=Field(rules,"排除模式",108,14,514,r.Ignore);
            LabelAt(rules,"用分号分隔，支持 *、? 和 **。例如  *.tmp;cache;build/**/logs",109,54,500,24,12,false,Desk.Muted);
            var archive=Toggle(rules,"将目标独有的文件移至归档",r.ArchiveExtras,17,85,352);
            var policy=LabelAt(rules,"",62,118,549,26,12,false,Desk.Muted);
            Action describe=()=> {
                policy.Text=archive.Checked ? "每批都需要审核和确认，确认前不会执行任何写入。" : "保留所有只在目标目录存在的文件。";
                policy.ForeColor=archive.Checked ? Color.FromArgb(251,194,98) : Desk.Muted;
            };
            archive.CheckedChanged+=delegate { describe(); }; describe();

            var auto=Card(Root,20,454,642,104);
            var enabled=Toggle(auto,"启用自动同步",r.Enabled,17,10,203);
            var watch=Toggle(auto,"监听源目录",r.Watch,230,10,184);
            LabelAt(auto,"间隔",422,10,43,33,12,false,Desk.Muted);
            var minutes=Field(auto,"同步间隔，单位为分钟",466,10,78,r.Minutes.ToString());
            LabelAt(auto,"分钟",554,10,68,33,12,false,Desk.Muted);
            var timing=LabelAt(auto,"",17,51,604,37,12,false,Desk.Muted);
            Action schedule=()=> {
                minutes.Enabled=watch.Enabled=enabled.Checked;
                timing.Text=enabled.Checked ? "启动应用时检查一次。监听延迟 3 秒，间隔设为 0 可关闭定时检查。" :
                    "仅在手动执行时同步。保存规则不会立即复制文件。";
            };
            enabled.CheckedChanged+=delegate { schedule(); }; schedule();
            CancelAt(451,576);
            AcceptButton=Btn(Root,"保存规则",548,576,114,()=> {
                r.Name=name.Text.Trim(); r.Source=src.Text.Trim(); r.Destination=dst.Text.Trim();
                r.Ignore=ignore.Text.Trim(); r.Watch=watch.Checked; r.Enabled=enabled.Checked;
                int interval;
                if (!Int32.TryParse(minutes.Text,out interval) || interval<0 || interval>1440) {
                    if (r.Enabled) throw new InvalidDataException("请输入 0 到 1440 之间的整数。");
                    interval=r.Minutes;
                }
                r.Minutes=interval; r.ArchiveExtras=archive.Checked;
                if (r.Enabled && !r.Watch && r.Minutes == 0) throw new InvalidDataException("启用自动同步时请选择监听或定时。");
                r.Validate(settings.Rules);
                var a = Files.VerifyRoot(r.Source); var b = Files.VerifyRoot(r.Destination);
                if (a.Id == b.Id) throw new InvalidDataException("源与目标相同。");
                DialogResult = DialogResult.OK;
            },true);
            Desk.Apply(this);
        }
    }


}
