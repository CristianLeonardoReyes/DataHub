using Npgsql;

namespace DataGlobal.DataHub.Repository;

public class DapperContext(string connectionString)
{
    public NpgsqlConnection CreateConnection() => new(connectionString);
}
