using Microsoft.AspNetCore.Diagnostics;
using System.Security.Claims;
using System.Text;
using System.Threading.RateLimiting;
using Azure.Storage.Blobs;
using DataGlobal.DataHub.Api.Controllers;
using DataGlobal.DataHub.Api.Middleware;
using DataGlobal.DataHub.Common.Models;
using DataGlobal.DataHub.Common.Settings;
using DataGlobal.DataHub.Repository;
using DataGlobal.DataHub.Repository.Implementations;
using DataGlobal.DataHub.Repository.Interfaces;
using DataGlobal.DataHub.Services.Almacen;
using DataGlobal.DataHub.Services.Correo;
using DataGlobal.DataHub.Services.Services.Implementations;
using DataGlobal.DataHub.Services.Services.Interfaces;
using Microsoft.AspNetCore.Authentication.JwtBearer;
using Microsoft.AspNetCore.HttpOverrides;
using Microsoft.Extensions.Options;
using Microsoft.IdentityModel.Tokens;

var builder = WebApplication.CreateBuilder(args);
var config = builder.Configuration;

// RNF-05: fuera de Development, un JSON por línea con los scopes de hosting (TraceId, RequestId, RequestPath sin query).
if (!builder.Environment.IsDevelopment())
{
    builder.Logging.ClearProviders();
    builder.Logging.AddJsonConsole(o =>
    {
        o.IncludeScopes = true;
        o.UseUtcTimestamp = true;
        o.TimestampFormat = "yyyy-MM-ddTHH:mm:ss.fffZ";
    });
}

builder.Services.AddControllers();
builder.Services.AddOpenApi();
builder.Services.AddProblemDetails();
builder.Services.AddExceptionHandler<SolicitudInvalidaHandler>();
builder.Services.AddHealthChecks();
builder.Services.AddSingleton(sp => new DapperContext(sp.GetRequiredService<IConfiguration>().GetConnectionString("DataHub") ?? string.Empty));

// Opciones (se leen al resolverlas, no al arrancar).
builder.Services.AddOptions<JwtOpciones>().Bind(config.GetSection("Jwt"))
    .Validate(o => Encoding.UTF8.GetByteCount(o.Clave) >= 32, "Jwt:Clave debe tener al menos 32 bytes (user-secrets).")
    .ValidateOnStart(); // sin clave la API no arranca, en vez de responder 500 a todo
builder.Services.Configure<CorreoOpciones>(config.GetSection("Correo"));
builder.Services.AddOptions<SesEmailSettings>().Bind(config.GetSection("SesEmailSettings"))
    .Validate(o => config["Correo:Modo"] != "Ses" || (!string.IsNullOrWhiteSpace(o.Region) && !string.IsNullOrWhiteSpace(o.Aws_from_address)),
        "Con Correo:Modo=Ses, SesEmailSettings:Region y SesEmailSettings:Aws_from_address son obligatorios.")
    .ValidateOnStart();
builder.Services.Configure<AppOpciones>(config.GetSection("App"));
builder.Services.Configure<ArchivosOpciones>(config.GetSection("Archivos"));

// Acceso
builder.Services.AddScoped<IUsuarioRepository, UsuarioRepository>();
builder.Services.AddScoped<IUsuarioTokenRepository, UsuarioTokenRepository>();
builder.Services.AddScoped<IAuthService, AuthService>();
builder.Services.AddScoped<IClienteRepository, ClienteRepository>();
builder.Services.AddScoped<IClienteService, ClienteService>();
builder.Services.AddScoped<IUsuarioService, UsuarioService>();
builder.Services.AddScoped<IWorkspaceRepository, WorkspaceRepository>();
builder.Services.AddScoped<IEspacioRepository, EspacioRepository>();
builder.Services.AddScoped<IColeccionRepository, ColeccionRepository>();
builder.Services.AddScoped<IPaginaRepository, PaginaRepository>();
builder.Services.AddScoped<IAdjuntoRepository, AdjuntoRepository>();
builder.Services.AddScoped<IWorkspaceService, WorkspaceService>();
builder.Services.AddScoped<IEspacioService, EspacioService>();
builder.Services.AddScoped<IColeccionService, ColeccionService>();
builder.Services.AddScoped<IPaginaService, PaginaService>();
builder.Services.AddScoped<IAdjuntoService, AdjuntoService>();
builder.Services.AddSingleton<IAlmacenArchivos>(sp => new AlmacenAzureBlob(
    sp.GetRequiredService<IConfiguration>().GetConnectionString("AzureBlobStorage") ?? string.Empty,
    sp.GetRequiredService<IOptions<ArchivosOpciones>>().Value.Contenedor));
builder.Services.AddScoped<UsuarioActual>();
builder.Services.AddSingleton<IEnviadorCorreo>(sp =>
{
    var o = sp.GetRequiredService<IOptions<CorreoOpciones>>().Value;
    return o.Modo switch
    {
        "Ses" => new EnviadorCorreoSes(sp.GetRequiredService<IOptions<SesEmailSettings>>().Value),
        "Archivo" => new EnviadorCorreoArchivo(o.Carpeta ??
            Path.GetFullPath(Path.Combine(sp.GetRequiredService<IWebHostEnvironment>().ContentRootPath, "..", "..", "correos-dev"))),
        _ => throw new InvalidOperationException("Correo:Modo debe ser Archivo o Ses.")
    };
});

builder.Services.AddAuthentication(JwtBearerDefaults.AuthenticationScheme).AddJwtBearer();
builder.Services.AddOptions<JwtBearerOptions>(JwtBearerDefaults.AuthenticationScheme)
    .Configure<IOptions<JwtOpciones>>((o, jwt) =>
    {
        o.MapInboundClaims = false;
        o.TokenValidationParameters = new TokenValidationParameters
        {
            ValidIssuer = jwt.Value.Emisor,
            ValidAudience = jwt.Value.Audiencia,
            IssuerSigningKey = new SymmetricSecurityKey(Encoding.UTF8.GetBytes(jwt.Value.Clave)),
            ValidAlgorithms = [SecurityAlgorithms.HmacSha256],
            ClockSkew = TimeSpan.Zero
        };
        o.Events = new JwtBearerEvents
        {
            OnMessageReceived = ctx =>
            {
                ctx.Token = ctx.Request.Cookies[AuthController.Cookie];
                return Task.CompletedTask;
            },
            // 401 con ProblemDetails, igual que el resto de errores de la API.
            OnChallenge = async ctx =>
            {
                ctx.HandleResponse();
                ctx.Response.StatusCode = StatusCodes.Status401Unauthorized;
                await ctx.HttpContext.RequestServices.GetRequiredService<IProblemDetailsService>().TryWriteAsync(new()
                {
                    HttpContext = ctx.HttpContext,
                    ProblemDetails = { Status = 401, Title = "No autenticado", Detail = "Inicia sesión para continuar." }
                });
            },
            // RF-ACC-06 / PRD 9.3: el usuario debe existir y estar activo en cada petición.
            OnTokenValidated = async ctx =>
            {
                var sp = ctx.HttpContext.RequestServices;
                var u = Guid.TryParse(ctx.Principal?.FindFirstValue("usuarioId"), out var guid)
                    ? await sp.GetRequiredService<IAuthService>().ObtenerActivoAsync(guid)
                    : null;
                if (u is null) { ctx.Fail("Usuario inexistente o inactivo."); return; }

                var actual = sp.GetRequiredService<UsuarioActual>();
                actual.Id = u.Id;
                actual.Guid = u.Guid;
                actual.ClienteId = u.ClienteId;
                actual.ClienteGuid = u.ClienteGuid;
                actual.ClienteNombre = u.ClienteNombre;
                // RN-02: solo el Super admin elige cliente; si el elegido ya no existe o se desactivó, queda sin cliente.
                if (u.Perfil == "super_admin" && Guid.TryParse(ctx.Principal?.FindFirstValue("clienteId"), out var cg)
                    && await sp.GetRequiredService<IAuthService>().ObtenerClienteActivoAsync(cg) is { } c)
                {
                    actual.ClienteId = c.Id;
                    actual.ClienteGuid = c.Guid;
                    actual.ClienteNombre = c.Nombre;
                }
                actual.Correo = u.Correo;
                actual.Nombre = u.Nombre;
                actual.Perfil = u.Perfil;

                // Sesión deslizante: renueva la cookie con el uso y publica el vencimiento vigente.
                // No en logout ni en cliente-operando (esa ruta re-emite su propia cookie; evita dos Set-Cookie).
                var expira = DateTimeOffset.FromUnixTimeSeconds(long.Parse(ctx.Principal!.FindFirstValue("exp")!)).UtcDateTime;
                if (!ctx.Request.Path.StartsWithSegments("/api/v1/auth/logout")
                    && !ctx.Request.Path.StartsWithSegments("/api/v1/auth/cliente-operando")
                    && sp.GetRequiredService<IAuthService>().RenovarSiCorresponde(ctx.Principal!) is { } nueva)
                {
                    ctx.Response.Cookies.Append(AuthController.Cookie, nueva.Token, AuthController.OpcionesCookie(nueva));
                    expira = nueva.Expira;
                }
                actual.SesionExpira = expira;
                ctx.Response.Headers["X-Sesion-Expira"] = DateTime.SpecifyKind(expira, DateTimeKind.Utc).ToString("o");
            }
        };
    });
builder.Services.AddAuthorization();

// RNF-03: ventana fija por IP.
builder.Services.AddRateLimiter(o =>
{
    o.RejectionStatusCode = StatusCodes.Status429TooManyRequests;
    o.OnRejected = async (ctx, _) =>
    {
        await ctx.HttpContext.RequestServices.GetRequiredService<IProblemDetailsService>().TryWriteAsync(new()
        {
            HttpContext = ctx.HttpContext,
            ProblemDetails = { Status = 429, Title = "Demasiadas solicitudes", Detail = "Intenta de nuevo en un minuto." }
        });
    };
    o.AddPolicy("login", c => Ventana(c, 10));
    o.AddPolicy("olvide", c => Ventana(c, 5));
    o.AddPolicy("token", c => Ventana(c, 10)); // aceptar invitación y restablecer comparten el cupo
    o.AddPolicy("subida", c => RateLimitPartition.GetFixedWindowLimiter(c.User.FindFirstValue("usuarioId") ?? c.Connection.RemoteIpAddress?.ToString() ?? "desconocida",
        _ => new FixedWindowRateLimiterOptions { PermitLimit = 30, Window = TimeSpan.FromMinutes(1), QueueLimit = 0 })); // por usuario
    o.AddPolicy("busqueda", c => RateLimitPartition.GetFixedWindowLimiter(c.User.FindFirstValue("usuarioId") ?? c.Connection.RemoteIpAddress?.ToString() ?? "desconocida",
        _ => new FixedWindowRateLimiterOptions { PermitLimit = 60, Window = TimeSpan.FromMinutes(1), QueueLimit = 0 })); // por usuario
});

var app = builder.Build();

// ponytail: se confía en cualquier proxy porque Azure App Service entrega por su frontend; si la API se expone directo, fijar KnownProxies.
var reenviadas = new ForwardedHeadersOptions { ForwardedHeaders = ForwardedHeaders.XForwardedFor | ForwardedHeaders.XForwardedProto };
reenviadas.KnownIPNetworks.Clear();
reenviadas.KnownProxies.Clear();
app.UseForwardedHeaders(reenviadas);

// RNF-04. El origen del Blob (para las URL SAS de imágenes, PDF, video y audio) se calcula una vez al arrancar.
var cadenaBlob = app.Configuration.GetConnectionString("AzureBlobStorage");
var origenBlob = string.IsNullOrWhiteSpace(cadenaBlob) ? "" : " " + new BlobServiceClient(cadenaBlob).Uri.GetLeftPart(UriPartial.Authority);
// 'unsafe-inline' en style-src: el editor pone estilos inline.
var csp = "default-src 'self'; script-src 'self'; style-src 'self' 'unsafe-inline' https://fonts.googleapis.com; font-src 'self' https://fonts.gstatic.com; "
    + $"img-src 'self' data: blob:{origenBlob}; media-src 'self' blob:{origenBlob}; frame-src 'self'{origenBlob}; connect-src 'self'; "
    + "object-src 'none'; base-uri 'self'; form-action 'self'; frame-ancestors 'none'";
app.Use((ctx, next) =>
{
    ctx.Response.OnStarting(() =>
    {
        var h = ctx.Response.Headers;
        h["X-Content-Type-Options"] = "nosniff";
        h["Referrer-Policy"] = "no-referrer"; // las URL SAS no deben salir en el Referer
        h["Content-Security-Policy"] = csp;
        return Task.CompletedTask;
    });
    return next();
});

if (!app.Environment.IsDevelopment()) app.UseHsts();

// Las excepciones que traduce SolicitudInvalidaHandler (4xx de negocio, 23505) no se registran: el detalle de PostgreSQL puede llevar el correo.
// Los 500 reales siguen registrándose.
app.UseExceptionHandler(new ExceptionHandlerOptions
{
    SuppressDiagnosticsCallback = c => c.ExceptionHandledBy == ExceptionHandledType.ExceptionHandlerService
});

if (app.Environment.IsDevelopment())
{
    app.MapOpenApi();
}

app.MapHealthChecks("/health");

// El SPA de React se sirve desde wwwroot (puede no existir en desarrollo).
app.UseDefaultFiles();
app.UseStaticFiles();

app.UseAuthentication();
app.UseAuthorization();
app.UseRateLimiter();

// Todo /api exige sesión salvo los [AllowAnonymous]; /health y el SPA quedan fuera.
app.MapControllers().RequireAuthorization();
app.MapFallback("/api/{**path}", () => Results.NotFound()); // una ruta de API inexistente no devuelve el SPA
app.MapFallbackToFile("index.html");

app.Run();

static RateLimitPartition<string> Ventana(HttpContext c, int limite) =>
    RateLimitPartition.GetFixedWindowLimiter(c.Connection.RemoteIpAddress?.ToString() ?? "desconocida",
        _ => new FixedWindowRateLimiterOptions { PermitLimit = limite, Window = TimeSpan.FromMinutes(1), QueueLimit = 0 });

public partial class Program;
