using StageInsert.Interop;

namespace StageInsert.Core.ViewModels;

public sealed class PluginPickerViewModel : ObservableObject
{
    private IReadOnlyList<PluginInfo> plugins = [];
    private IReadOnlyList<PluginInfo> results = [];
    private string search = "";
    private string? category;
    private bool includeInstruments;

    public string Search
    {
        get => search;
        set { if (SetProperty(ref search, value ?? "")) Filter(); }
    }

    public string? Category
    {
        get => category;
        set { if (SetProperty(ref category, value)) Filter(); }
    }

    public bool IncludeInstruments
    {
        get => includeInstruments;
        set { if (SetProperty(ref includeInstruments, value)) Filter(); }
    }

    public IReadOnlyList<string> Categories { get; private set; } = [];
    public IReadOnlyList<PluginInfo> Results
    {
        get => results;
        private set => SetProperty(ref results, value);
    }

    public void Refresh(IEnumerable<PluginInfo> source)
    {
        plugins = source.Where(plugin => IsVst3(plugin.Format)).ToArray();
        Categories = plugins.Select(plugin => plugin.Category).Where(value => value.Length > 0)
            .Distinct(StringComparer.OrdinalIgnoreCase).Order(StringComparer.OrdinalIgnoreCase).ToArray();
        Notify(nameof(Categories));
        Filter();
    }

    internal static bool IsVst3(string format) => string.Equals(format, "VST3", StringComparison.OrdinalIgnoreCase);

    private void Filter()
    {
        var terms = Search.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries);
        Results = plugins.Where(plugin => (IncludeInstruments || !plugin.IsInstrument)
                && (string.IsNullOrEmpty(Category) || string.Equals(plugin.Category, Category, StringComparison.OrdinalIgnoreCase))
                && terms.All(term => plugin.Name.Contains(term, StringComparison.OrdinalIgnoreCase)
                    || plugin.Manufacturer.Contains(term, StringComparison.OrdinalIgnoreCase)
                    || plugin.Category.Contains(term, StringComparison.OrdinalIgnoreCase)))
            .OrderBy(plugin => plugin.Name, StringComparer.OrdinalIgnoreCase)
            .ThenBy(plugin => plugin.Identifier, StringComparer.Ordinal)
            .ToArray();
    }
}
