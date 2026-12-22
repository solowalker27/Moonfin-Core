using System.Text;
using MediaBrowser.Common.Configuration;
using MediaBrowser.Common.Plugins;
using MediaBrowser.Controller;
using MediaBrowser.Controller.Plugins;
using MediaBrowser.Controller.Providers;
using MediaBrowser.Controller.Subtitles;
using MediaBrowser.Model.Plugins;
using MediaBrowser.Model.Providers;
using MediaBrowser.Model.Serialization;
using Microsoft.Extensions.DependencyInjection;

namespace Moonfin.Integration;

public sealed class Plugin(IApplicationPaths paths, IXmlSerializer serializer)
    : BasePlugin<BasePluginConfiguration>(paths, serializer)
{
    public override string Name => "Moonfin Subtitle Fixture";
    public override Guid Id => Guid.Parse("47ed3d09-c93b-4c5c-989b-d8f3112393be");
}

public sealed class RegisterFixtureSubtitleProvider : IPluginServiceRegistrator
{
    public void RegisterServices(IServiceCollection services, IServerApplicationHost applicationHost)
        => services.AddSingleton<ISubtitleProvider, TestSubtitleProvider>();
}

public sealed class TestSubtitleProvider : ISubtitleProvider
{
    public string Name => "Moonfin Subtitle Fixture";
    public IEnumerable<VideoContentType> SupportedMediaTypes => [VideoContentType.Movie];

    public async Task<IEnumerable<RemoteSubtitleInfo>> Search(SubtitleSearchRequest request, CancellationToken cancellationToken)
    {
        IEnumerable<RemoteSubtitleInfo> result = request switch
        {
            { IsAutomated: false, Language: "eng", Name: "Moonfin EDL Fixture" } =>
                [new RemoteSubtitleInfo {
                    Id = "local+caption=opaque", Name = "Moonfin integration subtitle", Format = "srt",
                    ProviderName = Name, ThreeLetterISOLanguageName = "eng",
                }],
            { IsAutomated: false, Language: "fre", Name: "Moonfin EDL Fixture" }
                when request.MediaPath?.EndsWith(" - Z Extended.mp4", StringComparison.Ordinal) == true =>
                [new RemoteSubtitleInfo {
                    Id = "local+french=opaque", Name = "Moonfin integration French subtitle", Format = "srt",
                    ProviderName = Name, ThreeLetterISOLanguageName = "fra",
                }],
            { IsAutomated: false, Language: "ger", Name: "Moonfin EDL Fixture" }
                when request.MediaPath?.EndsWith(" - Z Extended.mp4", StringComparison.Ordinal) == true =>
                [new RemoteSubtitleInfo {
                    Id = "local+german=opaque", Name = "Moonfin integration German subtitle", Format = "srt",
                    ProviderName = Name, ThreeLetterISOLanguageName = "deu",
                }],
            _ => [],
        };
        if (request is { IsAutomated: false, Language: "ger", Name: "Moonfin EDL Fixture" })
        {
            await Task.Delay(500, cancellationToken);
        }
        return result;
    }

    public Task<SubtitleResponse> GetSubtitles(string id, CancellationToken cancellationToken)
    {
        var (language, cue) = id switch
        {
            "local+caption=opaque" => ("eng", "Subtitle from stock Jellyfin"),
            "local+french=opaque" => ("fra", "Sous-titre de Jellyfin"),
            "local+german=opaque" => ("deu", "Untertitel von Jellyfin"),
            _ => throw new ArgumentException("Unknown fixture subtitle", nameof(id)),
        };
        return Task.FromResult(new SubtitleResponse {
            Format = "srt", Language = language,
            Stream = new MemoryStream(Encoding.UTF8.GetBytes($"1\n00:00:04,000 --> 00:00:32,000\n{cue}\n")),
        });
    }
}
