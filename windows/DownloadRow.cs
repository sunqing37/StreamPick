using System.ComponentModel;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace StreamPick;

[Microsoft.UI.Xaml.Data.Bindable]
public sealed partial class DownloadRow : INotifyPropertyChanged
{
    internal Job Job { get; }
    internal string? Output { get; }
    public string Title => Job.Title;
    public string Location => Output ?? new Uri(Job.Request.Source).Host;
    public Symbol Icon => Output != null ? Symbol.Video : Symbol.Download;
    public string Error => Job.Error ?? "";
    public Visibility ErrorVisibility => Job.Error == null ? Visibility.Collapsed : Visibility.Visible;
    public string ActionLabel { get; }
    public string ActionName => $"{ActionLabel} {Title}";
    public Visibility ActionVisibility => ActionLabel.Length == 0 ? Visibility.Collapsed : Visibility.Visible;
    public Visibility MenuVisibility { get; }
    public Visibility ProgressVisibility { get; }
    public string Detail { get; private set; }
    public double Percent { get; private set; }
    public bool Busy { get; private set; }
    public event PropertyChangedEventHandler? PropertyChanged;

    internal DownloadRow(Job job, bool running)
    {
        Job = job;
        Output = job.Output;
        MenuVisibility = running ? Visibility.Collapsed : Visibility.Visible;
        ProgressVisibility = running ? Visibility.Visible : Visibility.Collapsed;
        Busy = running;
        ActionLabel = running ? job.Output != null ? "取消转码" : job.Plan == null ? "停止" : "暂停"
            : job.Output != null ? "播放"
            : job.State switch { "待选轨" => "选择画质", "已暂停" => "继续", "失败" => "重试", _ => "" };
        if (Output != null)
        {
            var details = new List<string> { job.State, Path.GetExtension(Output).TrimStart('.').ToUpperInvariant() };
            if (job.Plan?.Video.Height > 0) details.Add($"{job.Plan.Video.Height}p");
            if (job.Plan is { Duration: > 0 } plan && plan.Duration < TimeSpan.MaxValue.TotalSeconds)
                details.Add(Clock(TimeSpan.FromSeconds(plan.Duration)));
            if (job.ResumeTicks > 0)
                details.Add($"观看至 {Clock(TimeSpan.FromTicks(job.ResumeTicks))}");
            Detail = string.Join("  ·  ", details);
        }
        else Detail = $"{job.State}  ·  {Location}";
    }

    internal static string Clock(TimeSpan time) => time.TotalHours >= 1
        ? $"{(int)time.TotalHours}:{time.Minutes:00}:{time.Seconds:00}" : $"{time.Minutes}:{time.Seconds:00}";

    internal void Report(string label, double percent)
    {
        Detail = percent < 0 ? label : $"{label}  {percent:0.#}%";
        Busy = percent < 0;
        Percent = Math.Max(0, percent);
        PropertyChanged?.Invoke(this, new(nameof(Detail)));
        PropertyChanged?.Invoke(this, new(nameof(Busy)));
        PropertyChanged?.Invoke(this, new(nameof(Percent)));
    }
}
