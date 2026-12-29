using Azure.Core;
using Azure.Identity;
using Azure.Storage.Blobs;

var builder = WebApplication.CreateBuilder(args);

builder.Services.AddControllersWithViews();

// Add services to the container.
var blobServiceUri = builder.Configuration["BlobStorage:ServiceUri"]
                        ?? throw new InvalidOperationException("BlobStorage:ServiceUri is not configured in appsettings.json.");

//JLopez-2026/DEC/28: For User Managed Identity (UMI) authentication, we need to retrieve the client ID of the UMI from the configuration.
var clientId = builder.Configuration["BlobStorage:ClientId"];
TokenCredential credential = builder.Environment.IsDevelopment()
    ? new AzureCliCredential()
    : new DefaultAzureCredential(new DefaultAzureCredentialOptions
        {
            ManagedIdentityClientId = string.IsNullOrWhiteSpace(clientId) ? null : clientId
        });

builder.Services.AddSingleton(
    new BlobServiceClient(new Uri(blobServiceUri), credential));

var app = builder.Build();

// Configure the HTTP request pipeline.
if (!app.Environment.IsDevelopment())
{
    // The default HSTS value is 30 days. You may want to change this for production scenarios, see https://aka.ms/aspnetcore-hsts.
    app.UseHsts();
}

app.UseHttpsRedirection();
app.UseStaticFiles();
app.UseRouting();


app.MapControllerRoute(
    name: "default",
    pattern: "{controller}/{action=Index}/{id?}");

app.MapFallbackToFile("index.html");

app.Run();
