using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Windows.Media.Core;
using Windows.Media.Playback;
using Windows.Storage;
using Windows.System;

namespace StreamPick;

public sealed partial class MainWindow
{
    private readonly Microsoft.UI.Dispatching.DispatcherQueue uiQueue =
        Microsoft.UI.Dispatching.DispatcherQueue.GetForCurrentThread();
    private readonly DispatcherTimer hideExit = new() { Interval = TimeSpan.FromSeconds(3) };
    private Job? playing;
    private MediaPlayer? player;
    private MediaSource? playbackSource;
    private MediaPlayerElement? video;
    private bool fullScreen, mediaOpened;

    private async void Play(Job job)
    {
        if (dialogOpen || playing != null || job.Output is not { } path) return;
        if (!File.Exists(path)) { Warn("找不到视频，请确认文件未被移动或删除。"); return; }

        playing = job;
        PlayingTitle.Text = job.Title;
        PlaybackError.IsOpen = false;
        LibraryView.Visibility = Visibility.Collapsed;
        PlaybackView.Visibility = Visibility.Visible;
        BackButton.Focus(FocusState.Programmatic);
        MediaPlayer? current = null;
        try
        {
            // Media Foundation may be missing on Windows N. Only load it on demand.
            current = player = new MediaPlayer { AutoPlay = false };
            var file = await StorageFile.GetFileFromPathAsync(path);
            if (current != player) return;
            video = new MediaPlayerElement
            {
                IsTabStop = true,
                AreTransportControlsEnabled = true,
                TransportControls = new MediaTransportControls
                {
                    IsCompact = false,
                    IsSkipBackwardButtonVisible = true, IsSkipBackwardEnabled = true,
                    IsSkipForwardButtonVisible = true, IsSkipForwardEnabled = true,
                    IsPlaybackRateButtonVisible = true, IsPlaybackRateEnabled = true,
                    IsVolumeButtonVisible = true, IsVolumeEnabled = true,
                    IsSeekBarVisible = true, IsSeekEnabled = true
                }
            };
            video.SetMediaPlayer(current);
            VideoHost.Children.Add(video);
            current.MediaOpened += MediaOpened;
            current.MediaFailed += MediaFailed;
            current.MediaEnded += MediaEnded;
            playbackSource = MediaSource.CreateFromStorageFile(file);
            current.Source = playbackSource;
        }
        catch (Exception)
        {
            if (playing == job && player == current && !closing) PlaybackFailed();
        }
    }

    private void MediaOpened(MediaPlayer sender, object args) => uiQueue.TryEnqueue(() =>
    {
        if (player != sender || playing == null) return;
        try
        {
            var session = sender.PlaybackSession;
            var resume = TimeSpan.FromTicks(playing.ResumeTicks);
            if (session.CanSeek && resume > TimeSpan.Zero && resume < session.NaturalDuration)
                session.Position = resume;
            mediaOpened = true;
            sender.Play();
            video?.Focus(FocusState.Programmatic);
        }
        catch (Exception) { PlaybackFailed(); }
    });

    private void MediaEnded(MediaPlayer sender, object args) => uiQueue.TryEnqueue(() =>
    {
        if (player != sender || playing == null) return;
        playing.ResumeTicks = 0;
        Save();
    });

    private void MediaFailed(MediaPlayer sender, MediaPlayerFailedEventArgs args) => uiQueue.TryEnqueue(() =>
    {
        if (player == sender) PlaybackFailed();
    });

    private void PlaybackFailed()
    {
        StopPlayback();
        PlaybackError.Message = "Windows 无法播放此视频。请尝试外部打开，或返回下载列表，在「更多操作」中导出为 MP4。";
        PlaybackError.IsOpen = true;
        BackButton.Focus(FocusState.Programmatic);
    }

    private async void OpenExternal(object sender, RoutedEventArgs e)
    {
        if (playing?.Output is not { } path) return;
        try
        {
            player?.Pause();
            var file = await StorageFile.GetFileFromPathAsync(path);
            if (playing?.Output != path || closing) return;
            if (await Launcher.LaunchFileAsync(file)) return;
        }
        catch (Exception) { /* Show a recoverable error in the current view. */ }
        if (playing?.Output != path || closing) return;
        PlaybackError.Message = "无法外部打开，请检查视频文件和系统默认播放器。";
        PlaybackError.IsOpen = true;
    }

    private void StopPlayback()
    {
        hideExit.Stop();
        if (fullScreen && !closing) SetFullScreen(false);
        var current = player;
        player = null;
        if (current == null) return;
        current.MediaOpened -= MediaOpened;
        current.MediaFailed -= MediaFailed;
        current.MediaEnded -= MediaEnded;
        try
        {
            if (mediaOpened && playing != null)
            {
                var session = current.PlaybackSession;
                var position = session.Position;
                playing.ResumeTicks = session.NaturalDuration - position > TimeSpan.FromSeconds(2)
                    ? position.Ticks : 0;
            }
            current.Pause();
            video?.SetMediaPlayer(null);
            current.Source = null;
        }
        catch (Exception) { /* A failed decoder may already have closed the playback session. */ }
        finally
        {
            VideoHost.Children.Clear();
            video = null;
            mediaOpened = false;
            current.Dispose();
            playbackSource?.Dispose();
            playbackSource = null;
        }
    }

    private void BackToLibrary(object sender, RoutedEventArgs e)
    {
        StopPlayback();
        playing = null;
        PlaybackView.Visibility = Visibility.Collapsed;
        LibraryView.Visibility = Visibility.Visible;
        Save();
        Render();
        Items.Focus(FocusState.Programmatic);
    }

    // WinUI 3's transport template does not expose a full-window button.
    private void ToggleFullScreen(object sender, RoutedEventArgs e) => SetFullScreen(!fullScreen);

    private void SetFullScreen(bool enabled)
    {
        if (enabled && player == null) return;
        AppWindow.SetPresenter(enabled ? AppWindowPresenterKind.FullScreen : AppWindowPresenterKind.Default);
        fullScreen = enabled;
        PlaybackHeader.Visibility = enabled ? Visibility.Collapsed : Visibility.Visible;
        ExitFullScreen.Visibility = enabled ? Visibility.Visible : Visibility.Collapsed;
        hideExit.Stop();
        if (enabled)
        {
            video?.Focus(FocusState.Programmatic);
            hideExit.Start();
        }
        else BackButton.Focus(FocusState.Programmatic);
    }

    private void PlayerPointerMoved(object sender, PointerRoutedEventArgs e)
    {
        if (!fullScreen) return;
        ExitFullScreen.Visibility = Visibility.Visible;
        hideExit.Stop();
        hideExit.Start();
    }

    private void PlayerKey(object sender, KeyRoutedEventArgs e)
    {
        if (e.Key == VirtualKey.F11 || e.Key == VirtualKey.Escape && fullScreen)
            SetFullScreen(!fullScreen);
        else if (e.Key == VirtualKey.Escape)
            BackToLibrary(sender, e);
        else return;
        e.Handled = true;
    }
}
