using Microsoft.AspNetCore.Components.Web;
using Microsoft.AspNetCore.Components.WebAssembly.Hosting;
using MudBlazor.Services;
using Pianoteq.Client;
using Pianoteq.Pwa;
using Pianoteq.Pwa.Services;
using Blazored.LocalStorage;

var builder = WebAssemblyHostBuilder.CreateDefault(args);
builder.RootComponents.Add<App>("#app");
builder.RootComponents.Add<HeadOutlet>("head::after");

builder.Services.AddScoped(sp => new HttpClient { BaseAddress = new Uri(builder.HostEnvironment.BaseAddress) });

// Add MudBlazor services
builder.Services.AddMudServices();

// Add Blazored LocalStorage
builder.Services.AddBlazoredLocalStorage();

// Pianoteq JSON-RPC is reverse-proxied by nginx at /jsonrpc on the same origin (see nginx.conf)
builder.Services.AddScoped(sp => new PianoteqClient(builder.HostEnvironment.BaseAddress));

// Add Favorites service
builder.Services.AddScoped<FavoritesService>();

await builder.Build().RunAsync();
