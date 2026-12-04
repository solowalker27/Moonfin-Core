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

    public Task<IEnumerable<RemoteSubtitleInfo>> Search(SubtitleSearchRequest request, CancellationToken cancellationToken)
    {
        IEnumerable<RemoteSubtitleInfo> result =
            request is { IsAutomated: false, Language: "eng", Name: "Moonfin EDL Fixture" }
            ? [new RemoteSubtitleInfo {
                Id = "local+caption=opaque", Name = "Moonfin integration subtitle", Format = "srt",
                ProviderName = Name, ThreeLetterISOLanguageName = "eng",
            }]
            : [];
        return Task.FromResult(result);
    }

    public Task<SubtitleResponse> GetSubtitles(string id, CancellationToken cancellationToken)
    {
        if (id != "local+caption=opaque") { throw new ArgumentException("Unknown fixture subtitle", nameof(id)); }
        return Task.FromResult(new SubtitleResponse {
            Format = "srt", Language = "eng",
            Stream = new MemoryStream(Encoding.UTF8.GetBytes("1\n00:00:04,000 --> 00:00:32,000\nSubtitle from stock Jellyfin\n")),
        });
    }
}
