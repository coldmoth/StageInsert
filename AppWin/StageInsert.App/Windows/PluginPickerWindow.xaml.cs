using System.ComponentModel;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using StageInsert.Core.ViewModels;
using StageInsert.Interop;

namespace StageInsert.App.Windows;

public partial class PluginPickerWindow : Window
{
    private readonly MainWindow rack;
    private readonly MainViewModel model;

    internal PluginPickerWindow(MainWindow rack, MainViewModel model)
    {
        this.rack = rack;
        this.model = model;
        Owner = rack;
        InitializeComponent();
        DarkTitleBar.Attach(this);
        model.PluginPicker.Search = "";
        DataContext = model.PluginPicker;
        model.PropertyChanged += ModelChanged;
        Closed += (_, _) => model.PropertyChanged -= ModelChanged;
        Loaded += (_, _) => SearchBox.Focus();
        UpdateScan();
    }

    internal PluginInfo? SelectedPlugin { get; private set; }

    private void ModelChanged(object? sender, PropertyChangedEventArgs e)
    {
        if (e.PropertyName is nameof(MainViewModel.IsScanning) or nameof(MainViewModel.ScanProgress))
            UpdateScan();
    }

    private void UpdateScan()
    {
        ScanButton.IsEnabled = !model.IsScanning;
        ScanArea.Visibility = model.IsScanning ? Visibility.Visible : Visibility.Collapsed;
        ScanStatus.Text = model.ScanProgress is { } progress
            ? $"VST3 {progress.Completed}/{progress.Total}" : "Scanning VST3…";
        ScanStatus.ToolTip = model.ScanProgress?.Candidate;
    }

    private async void ScanClick(object sender, RoutedEventArgs e) => await rack.ScanAsync();
    private void CancelScanClick(object sender, RoutedEventArgs e) => rack.CancelScan();
    private void SelectionChanged(object sender, SelectionChangedEventArgs e) => LoadButton.IsEnabled = Results.SelectedItem is PluginInfo;
    private void LoadClick(object sender, RoutedEventArgs e) => LoadSelection();

    private void ResultDoubleClick(object sender, MouseButtonEventArgs e)
    {
        if (e.OriginalSource is DependencyObject source
            && ItemsControl.ContainerFromElement(Results, source) is ListBoxItem { DataContext: PluginInfo })
            LoadSelection();
    }

    private void LoadSelection()
    {
        if (Results.SelectedItem is not PluginInfo plugin)
            return;
        SelectedPlugin = plugin;
        DialogResult = true;
    }
}
