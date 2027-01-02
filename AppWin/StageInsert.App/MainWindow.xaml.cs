using System.Collections.Specialized;
using System.ComponentModel;
using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Threading;
using Microsoft.Win32;
using StageInsert.App.Windows;
using StageInsert.Core.ViewModels;
using StageInsert.Interop;

namespace StageInsert.App;

public partial class MainWindow : Window
{
    private const string SessionFilter = "StageInsert Session (*.stageinsert)|*.stageinsert";
    private readonly MainViewModel model;
    private readonly PluginEditorManager editors;
    private readonly DispatcherTimer poll;
    private CancellationTokenSource? scanCancellation;
    private Task? scanTask;
    private bool syncingDevices;
    private bool closingAfterScan;
    private bool confirmedClose;
    private int editorPollTicks;
    private (int Inputs, int Outputs) channels;

    internal MainWindow(IEngineClient engine)
    {
        model = new MainViewModel(engine);
        InitializeComponent();
        DarkTitleBar.Attach(this);
        DataContext = model;
        editors = new PluginEditorManager(this, engine, ShowWarning);
        model.PropertyChanged += ModelChanged;
        ((INotifyCollectionChanged)model.Chains).CollectionChanged += (_, _) => editors.CloseRemovedChains(model.Chains);

        engine.StartDefaultDevice();
        model.New();
        model.LoadCachedPlugins();
        model.RefreshAudioStatus();
        if (model.AudioStatus is { is_running: not 0 } status)
            InitializeDeviceSelection(status);
        RefreshDeviceControls();
        if (!model.IsAudioRunning)
            ShowWarning("Audio is disconnected. Select an audio device and click Apply.");

        poll = new DispatcherTimer(DispatcherPriority.Background, Dispatcher)
        {
            Interval = TimeSpan.FromMilliseconds(20)
        };
        poll.Tick += (_, _) =>
        {
            model.Poll();
            MetersPolled?.Invoke();
            if (++editorPollTicks == 10)
            {
                editorPollTicks = 0;
                editors.RefreshTelemetry();
            }
        };
        poll.Start();
    }

    internal (int Inputs, int Outputs) Channels => channels;
    internal event Action? ChannelsChanged;
    internal event Action? MetersPolled;

    private void ModelChanged(object? sender, PropertyChangedEventArgs e)
    {
        switch (e.PropertyName)
        {
            case nameof(MainViewModel.IsDirty):
            case nameof(MainViewModel.SessionPath):
                var session = Path.GetFileNameWithoutExtension(model.SessionPath) ?? "Untitled";
                Title = $"{session}{(model.IsDirty ? "*" : "")} · StageInsert";
                break;
            case nameof(MainViewModel.Warnings):
                ShowWarning(string.Join("  •  ", model.Warnings));
                break;
            case nameof(MainViewModel.AudioStatus):
                var available = (model.AudioStatus?.input_channels ?? 0, model.AudioStatus?.output_channels ?? 0);
                if (channels != available)
                {
                    channels = available;
                    ChannelsChanged?.Invoke();
                }
                break;
            case nameof(MainViewModel.IsScanning):
            case nameof(MainViewModel.ScanProgress):
                UpdateScanControls();
                break;
        }
    }

    private unsafe void InitializeDeviceSelection(SIAudioStatus status)
    {
        model.InputDevice = Utf8Fixed.Read(status.input_device, 128);
        model.OutputDevice = Utf8Fixed.Read(status.output_device, 128);
        model.SampleRate = status.sample_rate;
        model.BufferSize = status.buffer_size;
    }

    private sealed record DeviceOption(string? Name, string Label);

    private IEnumerable<DeviceOption> DeviceOptions(string? selected, IEnumerable<AudioDevice> available)
    {
        yield return new(null, "Default");
        yield return new("", "Off");
        var names = available.Select(device => device.Name).Distinct().ToArray();
        if (!string.IsNullOrEmpty(selected) && !names.Contains(selected))
            yield return new(selected, $"{selected} (unavailable)");
        foreach (var name in names)
            yield return new(name, name);
    }

    private void RefreshDeviceControls()
    {
        model.RefreshDevices();
        syncingDevices = true;
        try
        {
            SetDeviceBox(InputDeviceBox, model.InputDevice, model.Devices.Where(device => device.InputChannels > 0));
            SetDeviceBox(OutputDeviceBox, model.OutputDevice, model.Devices.Where(device => device.OutputChannels > 0));
            UpdateRates(model.SampleRate, model.BufferSize);
        }
        finally { syncingDevices = false; }
    }

    private void SetDeviceBox(ComboBox box, string? selected, IEnumerable<AudioDevice> devices)
    {
        var options = DeviceOptions(selected, devices).ToArray();
        box.ItemsSource = options;
        box.SelectedItem = options.First(option => option.Name == selected);
    }

    private void DeviceSelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (syncingDevices || InputDeviceBox?.SelectedItem is not DeviceOption input
            || OutputDeviceBox?.SelectedItem is not DeviceOption output)
            return;
        var rate = (double?)RateBox.SelectedItem ?? 0;
        var buffer = (int?)BufferBox.SelectedItem ?? 0;
        model.InputDevice = input.Name;
        model.OutputDevice = output.Name;
        UpdateRates(rate, buffer);
    }

    private void UpdateRates(double rate, int buffer)
    {
        var rates = model.Capabilities?.SampleRates;
        var buffers = model.Capabilities?.BufferSizes;
        RateBox.ItemsSource = rates;
        BufferBox.ItemsSource = buffers;
        RateBox.SelectedItem = rates?.Contains(rate) == true ? rate : null;
        BufferBox.SelectedItem = buffers?.Contains(buffer) == true ? buffer : null;
        if (RateBox.SelectedIndex < 0 && rates is { Count: > 0 })
            RateBox.SelectedItem = rates.Contains(48000) ? 48000d : rates[0];
        if (BufferBox.SelectedIndex < 0 && buffers is { Count: > 0 })
            BufferBox.SelectedItem = buffers.Contains(128) ? 128 : buffers[0];
    }

    private void ApplyDeviceClick(object sender, RoutedEventArgs e)
    {
        model.SampleRate = (double?)RateBox.SelectedItem ?? 0;
        model.BufferSize = (int?)BufferBox.SelectedItem ?? 0;
        if (model.SelectDevice())
        {
            ShowWarning("");
            RefreshDeviceControls();
        }
    }

    private void RefreshDevicesClick(object sender, RoutedEventArgs e)
    {
        model.SampleRate = (double?)RateBox.SelectedItem ?? model.SampleRate;
        model.BufferSize = (int?)BufferBox.SelectedItem ?? model.BufferSize;
        RefreshDeviceControls();
    }

    private void ResetCpuClick(object sender, RoutedEventArgs e) => model.ResetPeakCpu();
    private void ResetDropoutsClick(object sender, RoutedEventArgs e) => model.ResetDropouts();
    private void DismissClick(object sender, RoutedEventArgs e) => ShowWarning("");

    private void ShowWarning(string message)
    {
        WarningText.Text = message;
        WarningArea.Visibility = message.Length == 0 ? Visibility.Collapsed : Visibility.Visible;
    }

    private void UpdateScanControls()
    {
        ScanButton.IsEnabled = !model.IsScanning;
        var progress = model.ScanProgress;
        ScanLabel.Text = progress is null ? "Scanning VST3…" : $"VST3 {progress.Completed}/{progress.Total}";
        ScanLabel.ToolTip = progress?.Candidate;
        ScanProgress.Maximum = Math.Max(progress?.Total ?? 0, 1);
        ScanProgress.Value = progress?.Completed ?? 0;
    }

    internal Task ScanAsync()
    {
        if (scanTask is { IsCompleted: false })
            return scanTask;
        scanTask = RunScanAsync();
        return scanTask;
    }

    private async Task RunScanAsync()
    {
        using var cancellation = new CancellationTokenSource();
        scanCancellation = cancellation;
        try
        {
            await model.ScanPluginsAsync(cancellationToken: cancellation.Token);
        }
        catch (OperationCanceledException) when (cancellation.IsCancellationRequested)
        {
            ShowWarning("VST3 scan cancelled.");
        }
        catch (UnauthorizedAccessException error)
        {
            ShowWarning($"VST3 scan failed. {error.Message}");
        }
        finally { scanCancellation = null; }
    }

    private async void ScanClick(object sender, RoutedEventArgs e) => await ScanAsync();
    private void CancelScanClick(object sender, RoutedEventArgs e) => CancelScan();
    internal void CancelScan() => scanCancellation?.Cancel();

    internal void ActivateSlot(ChainViewModel chain, SlotViewModel slot)
    {
        if (slot.IsOccupied)
            editors.Open(chain, slot);
        else
        {
            var picker = new PluginPickerWindow(this, model);
            if (picker.ShowDialog() == true && picker.SelectedPlugin is { } plugin)
                slot.Load(plugin);
        }
    }

    internal void UnloadSlot(SlotViewModel slot)
    {
        editors.Close(slot.InstanceId);
        slot.Unload();
    }

    internal void RemoveChain(ChainViewModel chain)
    {
        editors.CloseChain(chain);
        model.RemoveChain(chain);
    }

    private void NewClick(object sender, RoutedEventArgs e) => NewSession();
    private void OpenClick(object sender, RoutedEventArgs e) => OpenSession();
    private void SaveClick(object sender, RoutedEventArgs e) => SaveSession();
    private void SaveAsClick(object sender, RoutedEventArgs e) => SaveSession(saveAs: true);

    private bool ConfirmDiscard()
    {
        CommitFocusedEdit();
        return !model.IsDirty || MessageBox.Show(this, "Discard unsaved session changes?", "StageInsert",
            MessageBoxButton.YesNo, MessageBoxImage.Warning, MessageBoxResult.No) == MessageBoxResult.Yes;
    }

    private static void CommitFocusedEdit()
    {
        if (Keyboard.FocusedElement is TextBox name)
            name.GetBindingExpression(TextBox.TextProperty)?.UpdateSource();
    }

    private void NewSession()
    {
        if (!ConfirmDiscard())
            return;
        editors.CloseAll();
        model.New();
        RefreshDeviceControls();
    }

    private void OpenSession()
    {
        if (!ConfirmDiscard())
            return;
        var dialog = new OpenFileDialog { Filter = SessionFilter, DefaultExt = ".stageinsert" };
        if (dialog.ShowDialog(this) != true)
            return;
        editors.CloseAll();
        model.Open(dialog.FileName);
        RefreshDeviceControls();
    }

    private void SaveSession(bool saveAs = false)
    {
        CommitFocusedEdit();
        if (!saveAs && model.SessionPath is not null)
        {
            model.Save();
            return;
        }
        var dialog = new SaveFileDialog
        {
            Filter = SessionFilter, DefaultExt = ".stageinsert", AddExtension = true,
            FileName = Path.GetFileName(model.SessionPath) ?? "Untitled.stageinsert"
        };
        if (dialog.ShowDialog(this) == true)
            model.SaveAs(dialog.FileName);
    }

    private void WindowKeyDown(object sender, KeyEventArgs e)
    {
        if (e.Key == Key.Escape)
        {
            e.Handled = !e.IsRepeat && editors.CloseFrontmost();
            return;
        }

        switch (e.Key, Keyboard.Modifiers)
        {
            case (Key.N, ModifierKeys.Control): NewSession(); break;
            case (Key.O, ModifierKeys.Control): OpenSession(); break;
            case (Key.S, ModifierKeys.Control): SaveSession(); break;
            case (Key.S, ModifierKeys.Control | ModifierKeys.Shift): SaveSession(saveAs: true); break;
            default: return;
        }
        e.Handled = true;
    }

    private async void WindowClosing(object? sender, CancelEventArgs e)
    {
        if (confirmedClose)
        {
            editors.CloseAll();
            return;
        }
        e.Cancel = closingAfterScan || !ConfirmDiscard();
        if (e.Cancel)
            return;
        if (scanTask is not { IsCompleted: false } pending)
        {
            editors.CloseAll();
            return;
        }

        e.Cancel = true;
        closingAfterScan = true;
        IsEnabled = false;
        CancelScan();
        await pending;
        confirmedClose = true;
        Close();
    }

    private void WindowClosed(object? sender, EventArgs e)
    {
        poll.Stop();
        editors.Dispose();
    }
}
