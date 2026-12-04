using System.Collections.Concurrent;
using System.Reflection;
using Dapper;

namespace DataGlobal.DataHub.Repository;

/// <summary>
/// Acceso a datos solo por funciones de PostgreSQL (db/Migraciones). Cada llamada se arma como
/// <c>SELECT * FROM fn(p_A =&gt; @p_A, ...)</c> con los nombres de las propiedades del objeto de parámetros,
/// así el orden en que se declaran no importa.
/// </summary>
public abstract class BaseRepository(DapperContext context)
{
    private static readonly ConcurrentDictionary<(string, Type), string> Llamadas = new();

    private static string Llamada(string fn, object? parametros)
    {
        if (parametros is null) return $"SELECT * FROM {fn}()";
        return Llamadas.GetOrAdd((fn, parametros.GetType()), clave =>
        {
            var args = clave.Item2.GetProperties(BindingFlags.Public | BindingFlags.Instance)
                .Select(p => $"{p.Name} => @{p.Name}");
            return $"SELECT * FROM {clave.Item1}({string.Join(", ", args)})";
        });
    }

    protected async Task<IReadOnlyList<T>> QueryListAsync<T>(string fn, object? parametros = null)
    {
        await using var cn = context.CreateConnection();
        var filas = await cn.QueryAsync<T>(Llamada(fn, parametros), parametros);
        return filas.AsList();
    }

    protected async Task<T?> QueryFirstOrNullAsync<T>(string fn, object? parametros = null)
    {
        await using var cn = context.CreateConnection();
        return await cn.QueryFirstOrDefaultAsync<T>(Llamada(fn, parametros), parametros);
    }

    /// <summary>
    /// Para funciones que devuelven varios resultados (SETOF refcursor): abre los cursores en una
    /// transacción y deja que <paramref name="leer"/> los consuma en orden, como result sets.
    /// </summary>
    protected async Task<T> QueryMultipleAsync<T>(string fn, object? parametros, Func<SqlMapper.GridReader, Task<T>> leer)
    {
        await using var cn = context.CreateConnection();
        await cn.OpenAsync();
        await using var tx = await cn.BeginTransactionAsync();
        var cursores = (await cn.QueryAsync<string>(Llamada(fn, parametros), parametros, tx)).AsList();
        var fetch = string.Join(" ", cursores.Select(c => $"FETCH ALL FROM \"{c.Replace("\"", "\"\"")}\";"));
        T resultado;
        await using (var grid = await cn.QueryMultipleAsync(fetch, transaction: tx))
            resultado = await leer(grid);
        await tx.CommitAsync();
        return resultado;
    }

    /// <summary>Ejecuta una función sin resultado (o cuyo resultado no interesa).</summary>
    protected async Task ExecuteAsync(string fn, object? parametros = null)
    {
        await using var cn = context.CreateConnection();
        await cn.ExecuteAsync(Llamada(fn, parametros), parametros);
    }

    /// <summary>Ejecuta la función y devuelve la primera columna de la primera fila.</summary>
    protected async Task<T?> ExecuteScalarAsync<T>(string fn, object? parametros = null)
    {
        await using var cn = context.CreateConnection();
        return await cn.ExecuteScalarAsync<T>(Llamada(fn, parametros), parametros);
    }
}
