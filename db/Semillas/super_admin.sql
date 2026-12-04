-- Crea un Super admin invitado y devuelve su enlace de aceptación (pruebas y producción; no es migración).
-- Requiere todas las migraciones aplicadas. No guarda contraseñas: la persona la define al aceptar.
--
-- Antes de ejecutar, edita los tres valores del bloque "datos":
--   correo   correo real de la persona (único en Usuario).
--   nombre   nombre visible.
--   url_base URL pública de la app, sin "/" final:
--            local  http://localhost:5173
--            pruebas/producción  https://<dominio de la Web App>
--
-- El enlace vale 72 h y equivale a una credencial: entrégalo solo a esa persona, por un canal privado.
-- Es una sola instrucción: si el correo ya existe, falla con uq_usuario_correo y no crea nada.

WITH datos AS (
  SELECT lower(trim('nombre.apellido@empresa.com')) AS correo,
         trim('Super admin')                        AS nombre,
         rtrim('https://<dominio>', '/')            AS url_base,
         -- 64 caracteres hexadecimales aleatorios (dos UUID v4).
         replace(gen_random_uuid()::text, '-', '') || replace(gen_random_uuid()::text, '-', '') AS token
),
usuario AS (
  INSERT INTO Usuario (ClienteId, Correo, Nombre, Perfil, Estado)
  SELECT NULL, correo, nombre, 'super_admin', 'invitado' FROM datos
  RETURNING Id
),
invitacion AS (
  -- Se guarda solo el hash SHA-256 del token, como hace la API.
  INSERT INTO UsuarioToken (UsuarioId, Tipo, TokenHash, FechaExpiracion)
  SELECT u.Id, 'invitacion', encode(sha256(convert_to(d.token, 'UTF8')), 'hex'), utc_ahora() + interval '72 hours'
  FROM usuario u, datos d
  RETURNING FechaExpiracion
)
SELECT d.correo AS Correo,
       d.url_base || '/aceptar-invitacion?token=' || d.token AS Enlace,
       i.FechaExpiracion AS VenceUtc
FROM datos d, invitacion i;
