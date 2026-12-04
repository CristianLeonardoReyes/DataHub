using Npgsql;
using Testcontainers.PostgreSql;

namespace DataGlobal.DataHub.Tests.Integration;

/// <summary>
/// PostgreSQL con todas las migraciones de db/Migraciones aplicadas por orden de nombre, en una base
/// nueva por clase de prueba.
/// - Si existe la variable DATAHUB_PRUEBAS_PG (cadena de un servidor donde el usuario puede crear
///   bases; la clave puede venir de pgpass.conf), crea y borra ahí una base temporal. Sirve sin Docker.
/// - Si no, levanta postgres:15 en Docker con Testcontainers (CI).
/// </summary>
public class BaseDatosFixture : IAsyncLifetime
{
    private PostgreSqlContainer? _container;
    private string? _admin;
    private string? _base;

    public string ConnectionString { get; private set; } = "";

    public async ValueTask InitializeAsync()
    {
        _admin = Environment.GetEnvironmentVariable("DATAHUB_PRUEBAS_PG");
        if (string.IsNullOrWhiteSpace(_admin))
        {
            _container = new PostgreSqlBuilder("postgres:15").Build();
            await _container.StartAsync();
            ConnectionString = _container.GetConnectionString();
        }
        else
        {
            _base = $"datahub_prueba_{Guid.NewGuid():N}";
            await using (var cn = new NpgsqlConnection(_admin))
            {
                await cn.OpenAsync();
                await using var cmd = new NpgsqlCommand($"CREATE DATABASE {_base} ENCODING 'UTF8' TEMPLATE template0", cn);
                await cmd.ExecuteNonQueryAsync();
            }
            ConnectionString = new NpgsqlConnectionStringBuilder(_admin) { Database = _base }.ConnectionString;
        }

        var dir = Path.Combine(RaizRepo(), "db", "Migraciones");
        await using var bd = new NpgsqlConnection(ConnectionString);
        await bd.OpenAsync();
        foreach (var archivo in Directory.GetFiles(dir, "*.sql").OrderBy(Path.GetFileName, StringComparer.Ordinal))
        {
            try
            {
                await using var cmd = new NpgsqlCommand(await File.ReadAllTextAsync(archivo), bd);
                await cmd.ExecuteNonQueryAsync();
            }
            catch (PostgresException ex)
            {
                throw new InvalidOperationException($"Falló {Path.GetFileName(archivo)}: {ex.MessageText}", ex);
            }
        }
    }

    public async ValueTask DisposeAsync()
    {
        if (_container is not null)
        {
            await _container.DisposeAsync();
            return;
        }
        if (_base is null || _admin is null) return;
        NpgsqlConnection.ClearAllPools();
        await using var cn = new NpgsqlConnection(_admin);
        await cn.OpenAsync();
        // Sin WITH (FORCE): exige poder terminar procesos ajenos (p. ej. autovacuum). Se reintenta mientras
        // la base siga en uso (55006); si no se logra, queda una base datahub_prueba_* que se puede borrar a mano.
        for (var intento = 1; ; intento++)
        {
            try
            {
                await using var cmd = new NpgsqlCommand($"DROP DATABASE IF EXISTS {_base}", cn);
                await cmd.ExecuteNonQueryAsync();
                return;
            }
            catch (PostgresException ex) when (ex.SqlState == PostgresErrorCodes.ObjectInUse && intento < 20)
            {
                await Task.Delay(500);
            }
            catch (PostgresException ex) when (ex.SqlState == PostgresErrorCodes.ObjectInUse)
            {
                return;
            }
        }
    }

    private static string RaizRepo()
    {
        var dir = new DirectoryInfo(AppContext.BaseDirectory);
        while (dir != null && !Directory.Exists(Path.Combine(dir.FullName, "db", "Migraciones")))
            dir = dir.Parent;
        return dir?.FullName ?? throw new DirectoryNotFoundException("No se encontró db/Migraciones.");
    }
}
