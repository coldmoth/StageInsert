using System.ComponentModel;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using StageInsert.Core.ViewModels;
using StageInsert.Interop;

namespace StageInsert.App.Controls;

public partial class ChainStripControl : UserControl
{
    private MainWindow? owner;
    private ChainViewModel? chain;
    private bool syncingRoutes;

    public ChainStripControl()
    {
        InitializeComponent();
        InputMeter.ResetRequested += () => ResetPeak(InputMeter, NativeConstants.SI_PEAK_RESET_IN);
        OutputMeter.ResetRequested += () => ResetPeak(OutputMeter, NativeConstants.SI_PEAK_RESET_OUT);
    }

    private void StripLoaded(object sender, RoutedEventArgs e)
    {
        owner = Window.GetWindow(this) as MainWindow;
        if (owner is not null)
        {
            owner.ChannelsChanged += UpdateRoutes;
            owner.MetersPolled += UpdateMeters;
        }
        BindChain(DataContext as ChainViewModel);
    }

    private void StripUnloaded(object sender, RoutedEventArgs e)
    {
        BindChain(null);
        if (owner is not null)
        {
            owner.ChannelsChanged -= UpdateRoutes;
            owner.MetersPolled -= UpdateMeters;
        }
        owner = null;
    }

    private void ChainChanged(object sender, DependencyPropertyChangedEventArgs e)
    {
        if (IsLoaded)
            BindChain(e.NewValue as ChainViewModel);
    }

    private void BindChain(ChainViewModel? next)
    {
        if (chain is not null)
            chain.PropertyChanged -= ChainPropertyChanged;
        chain = next;
        if (chain is null)
            return;
        chain.PropertyChanged += ChainPropertyChanged;
        InputMeter.Reset();
        OutputMeter.Reset();
        UpdateRoutes();
        UpdateMeters();
    }

    private void ChainPropertyChanged(object? sender, PropertyChangedEventArgs e)
    {
        switch (e.PropertyName)
        {
            case nameof(ChainViewModel.Stereo):
            case nameof(ChainViewModel.Input):
            case nameof(ChainViewModel.Output):
                UpdateRoutes();
                break;
        }
    }

    private void UpdateMeters()
    {
        if (chain is null)
            return;
        var meter = chain.Meter;
        var latched = chain.PeakHold;
        InputMeter.UpdateLevels(meter?.in_peak_l ?? 0, meter?.in_peak_r ?? 0, chain.Stereo,
            latched?.in_max ?? 0, latched is { in_clipped: not 0 });
        OutputMeter.UpdateLevels(meter?.out_peak_l ?? 0, meter?.out_peak_r ?? 0, chain.Stereo,
            latched?.out_max ?? 0, latched is { out_clipped: not 0 });
    }

    private void ResetPeak(StereoMeterControl meter, uint mask)
    {
        if (chain?.ResetPeaks(mask) == true)
            meter.Reset();
    }

    private sealed record RouteOption(int Channel, string Label);

    private static string ChannelLabel(int channel, bool stereo) =>
        stereo ? $"{channel + 1}-{channel + 2}" : $"{channel + 1}";

    private static void PopulateRoutes(ComboBox box, bool stereo, int count, int selected)
    {
        var options = new List<RouteOption> { new(-1, "Off") };
        var width = stereo ? 2 : 1;
        for (var channel = 0; channel + width <= count; channel += width)
            options.Add(new(channel, ChannelLabel(channel, stereo)));

        // Preserve routes from existing sessions, including offset pairs and disconnected devices.
        if (selected >= 0 && options.All(option => option.Channel != selected))
            options.Add(new(selected, ChannelLabel(selected, stereo) + (selected + width > count ? " (offline)" : "")));

        box.ItemsSource = options;
        box.SelectedValue = selected;
    }

    private void UpdateRoutes()
    {
        if (owner is null || chain is null)
            return;
        syncingRoutes = true;
        try
        {
            PopulateRoutes(InputRoute, chain.Stereo, owner.Channels.Inputs, chain.Input);
            PopulateRoutes(OutputRoute, chain.Stereo, owner.Channels.Outputs, chain.Output);
            InputRoute.IsEnabled = !chain.IsBus;
        }
        finally { syncingRoutes = false; }
    }

    private void RouteChanged(object sender, SelectionChangedEventArgs e)
    {
        if (syncingRoutes || chain is null || InputRoute.SelectedValue is not int input || OutputRoute.SelectedValue is not int output)
            return;
        if (!chain.SetRouting(chain.Stereo, input, output))
            UpdateRoutes();
    }

    private void StereoClick(object sender, RoutedEventArgs e)
    {
        if (chain is null || owner is null)
            return;
        var stereo = StereoButton.IsChecked == true;
        if (!chain.SetRouting(stereo, chain.Input, chain.Output))
            StereoButton.GetBindingExpression(ToggleButton.IsCheckedProperty)?.UpdateTarget();
    }

    private void NameKeyDown(object sender, KeyEventArgs e)
    {
        if (e.Key != Key.Enter || sender is not TextBox box)
            return;
        CommitName(box);
        box.MoveFocus(new TraversalRequest(FocusNavigationDirection.Next));
        e.Handled = true;
    }

    private void NameLostFocus(object sender, KeyboardFocusChangedEventArgs e) => CommitName((TextBox)sender);

    private static void CommitName(TextBox box)
    {
        var binding = box.GetBindingExpression(TextBox.TextProperty);
        binding?.UpdateSource();
        binding?.UpdateTarget();
    }

    private void TrimMouseDown(object sender, MouseButtonEventArgs e)
    {
        if (e.ClickCount != 2 || chain is null)
            return;
        chain.TrimDb = 0;
        e.Handled = true;
    }

    private void MixMouseDown(object sender, MouseButtonEventArgs e)
    {
        if (e.ClickCount != 2 || chain is null)
            return;
        chain.Mix = 1;
        e.Handled = true;
    }

    private void RemoveClick(object sender, RoutedEventArgs e)
    {
        if (chain is not null)
            owner?.RemoveChain(chain);
    }

    private void SlotClick(object sender, RoutedEventArgs e)
    {
        if (chain is not null && ((Button)sender).DataContext is SlotViewModel slot)
            owner?.ActivateSlot(chain, slot);
    }

    private void UnloadClick(object sender, RoutedEventArgs e)
    {
        if (((Button)sender).DataContext is SlotViewModel slot)
            owner?.UnloadSlot(slot);
    }
}
