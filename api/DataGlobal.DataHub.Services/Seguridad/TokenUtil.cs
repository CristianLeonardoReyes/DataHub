using System.Security.Cryptography;
using System.Text;

namespace DataGlobal.DataHub.Services.Seguridad;

public static class TokenUtil
{
    /// <summary>32 bytes aleatorios en hex minúsculas (64 caracteres).</summary>
    public static string Generar() => Convert.ToHexStringLower(RandomNumberGenerator.GetBytes(32));

    /// <summary>SHA-256 del token (UTF-8) en hex minúsculas; equivale a encode(sha256(convert_to(token, 'UTF8')), 'hex') de PostgreSQL.</summary>
    public static string Hash(string token) => Convert.ToHexStringLower(SHA256.HashData(Encoding.UTF8.GetBytes(token)));
}
