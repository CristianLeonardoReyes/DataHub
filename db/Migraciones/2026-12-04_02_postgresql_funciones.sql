-- Funciones de DataHub en PostgreSQL: reemplazan los 44 procedimientos almacenados de MySQL
-- (db/mysql/Procedimientos). Mismos nombres, parámetros p_<Nombre> y códigos Resultado.
-- Requiere 2026-12-04_01_postgresql_tablas.sql. Re-ejecutable: borra y vuelve a crear las funciones.
-- La API las llama como SELECT * FROM fn(p_A => @p_A, ...); las que devuelven varios resultados
-- devuelven SETOF refcursor y se leen dentro de una transacción (BaseRepository.QueryMultipleAsync).

DO $$
DECLARE f regprocedure;
BEGIN
  FOR f IN SELECT p.oid::regprocedure FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
           WHERE n.nspname = current_schema() AND p.proname IN ('adj_consultarporguid', 'adj_consultarporpagina', 'adj_eliminar', 'adj_insertar', 'cli_consultar', 'cli_consultaroperando', 'cli_consultarporguid', 'cli_editar', 'cli_insertarconadmin', 'col_editar', 'col_eliminar', 'col_insertar', 'esp_editar', 'esp_eliminar', 'esp_insertar', 'eti_consultar', 'pag_consultarbusqueda', 'pag_consultarporguid', 'pag_consultarrecientes', 'pag_editar', 'pag_editarmetadata', 'pag_eliminar', 'pag_insertar', 'pco_consultar', 'pco_editar', 'usu_consultar', 'usu_consultarporcorreo', 'usu_consultarporguid', 'usu_consultarresponsables', 'usu_editaraceptarinvitacion', 'usu_editarcontrasena', 'usu_editarintentofallido', 'usu_editarloginexitoso', 'usu_editarperfilestado', 'usu_editarreenviarinvitacion', 'usu_insertarinvitado', 'uto_editarinvalidarpendientes', 'uto_insertar', 'wkm_consultar', 'wkm_editar', 'wks_consultararbol', 'wks_editar', 'wks_eliminar', 'wks_insertar')
  LOOP
    EXECUTE 'DROP FUNCTION ' || f;
  END LOOP;
END $$;

-- ===== adj_consultarPorGuid =====
-- Ruta en el blob y datos de descarga de un adjunto vigente dentro del alcance (sin filas si no se encuentra).
CREATE OR REPLACE FUNCTION adj_consultarPorGuid(
  p_ClienteId bigint,
  p_UsuarioId bigint,
  p_VeTodo boolean,
  p_Guid uuid)
RETURNS TABLE(RutaBlob text, NombreOriginal text, TipoMime text, SubidoPorGuid uuid)
LANGUAGE plpgsql
AS $$
#variable_conflict use_column
BEGIN
  RETURN QUERY
  SELECT a.RutaBlob::text, a.NombreOriginal::text, a.TipoMime::text, u.Guid
  FROM Adjunto a
  JOIN Pagina p ON p.Id = a.PaginaId
  JOIN Workspace w ON w.Id = p.WorkspaceId
  JOIN Usuario u ON u.Id = a.SubidoPor
  WHERE a.Guid = p_Guid AND a.ClienteId = p_ClienteId AND a.FechaEliminacion IS NULL
    AND p.ClienteId = p_ClienteId AND p.FechaEliminacion IS NULL AND w.ClienteId = p_ClienteId AND w.FechaEliminacion IS NULL
    AND (p_VeTodo OR EXISTS (SELECT 1 FROM WorkspaceMiembro m WHERE m.WorkspaceId = w.Id AND m.UsuarioId = p_UsuarioId));
END;
$$;

-- ===== adj_consultarPorPagina =====
-- Adjuntos vigentes de una página: dos cursores en orden (Resultado: 0 = fuera de alcance, 1 = ok; luego la lista).
CREATE OR REPLACE FUNCTION adj_consultarPorPagina(
  p_ClienteId bigint,
  p_UsuarioId bigint,
  p_VeTodo boolean,
  p_PaginaGuid uuid)
RETURNS SETOF refcursor
LANGUAGE plpgsql
AS $$
#variable_conflict use_column
DECLARE
  v_Id bigint;
  c1 refcursor;
  c2 refcursor;
BEGIN
  SELECT p.Id INTO v_Id
  FROM Pagina p JOIN Workspace w ON w.Id = p.WorkspaceId
  WHERE p.Guid = p_PaginaGuid AND p.ClienteId = p_ClienteId AND p.FechaEliminacion IS NULL
    AND w.ClienteId = p_ClienteId AND w.FechaEliminacion IS NULL
    AND (p_VeTodo OR EXISTS (SELECT 1 FROM WorkspaceMiembro m WHERE m.WorkspaceId = w.Id AND m.UsuarioId = p_UsuarioId));

  OPEN c1 FOR SELECT CASE WHEN v_Id IS NULL THEN 0 ELSE 1 END AS Resultado;
  RETURN NEXT c1;

  -- Con v_Id nulo la lista sale vacía, como el SELECT ... WHERE FALSE de MySQL.
  OPEN c2 FOR
  SELECT a.Guid, a.NombreOriginal::text AS NombreOriginal, a.TipoMime::text AS TipoMime, a.TamanoBytes, a.FechaCreacion,
         u.Guid AS SubidoPorGuid, u.Nombre::text AS SubidoPorNombre
  FROM Adjunto a JOIN Usuario u ON u.Id = a.SubidoPor
  WHERE a.PaginaId = v_Id AND a.ClienteId = p_ClienteId AND a.FechaEliminacion IS NULL
  ORDER BY a.FechaCreacion, a.Id;
  RETURN NEXT c2;
END;
$$;

-- ===== adj_eliminar =====
-- Borra lógicamente un adjunto (0 = fuera de alcance, 3 = no es propio y se exigía, 1 = eliminado).
CREATE OR REPLACE FUNCTION adj_eliminar(
  p_ClienteId bigint,
  p_UsuarioId bigint,
  p_VeTodo boolean,
  p_Guid uuid,
  p_SoloPropio boolean)
RETURNS integer
LANGUAGE plpgsql
AS $$
#variable_conflict use_column
DECLARE
  v_Id bigint;
  v_SubidoPor bigint;
BEGIN
  SELECT a.Id, a.SubidoPor INTO v_Id, v_SubidoPor
  FROM Adjunto a
  JOIN Pagina p ON p.Id = a.PaginaId
  JOIN Workspace w ON w.Id = p.WorkspaceId
  WHERE a.Guid = p_Guid AND a.ClienteId = p_ClienteId AND a.FechaEliminacion IS NULL
    AND p.ClienteId = p_ClienteId AND p.FechaEliminacion IS NULL AND w.ClienteId = p_ClienteId AND w.FechaEliminacion IS NULL
    AND (p_VeTodo OR EXISTS (SELECT 1 FROM WorkspaceMiembro m WHERE m.WorkspaceId = w.Id AND m.UsuarioId = p_UsuarioId));
  IF v_Id IS NULL THEN
    RETURN 0;
  ELSIF p_SoloPropio AND v_SubidoPor <> p_UsuarioId THEN
    RETURN 3;
  END IF;

  UPDATE Adjunto SET FechaEliminacion = utc_ahora() WHERE Id = v_Id AND FechaEliminacion IS NULL;
  RETURN 1;
END;
$$;

-- ===== adj_insertar =====
-- Registra un adjunto ya subido al blob en una página del alcance (0 = página fuera de alcance, 1 = creado).
CREATE OR REPLACE FUNCTION adj_insertar(
  p_ClienteId bigint,
  p_UsuarioId bigint,
  p_VeTodo boolean,
  p_PaginaGuid uuid,
  p_Guid uuid,
  p_NombreOriginal text,
  p_RutaBlob text,
  p_TipoMime text,
  p_TamanoBytes bigint)
RETURNS integer
LANGUAGE plpgsql
AS $$
#variable_conflict use_column
DECLARE
  v_Id bigint;
BEGIN
  SELECT p.Id INTO v_Id
  FROM Pagina p JOIN Workspace w ON w.Id = p.WorkspaceId
  WHERE p.Guid = p_PaginaGuid AND p.ClienteId = p_ClienteId AND p.FechaEliminacion IS NULL
    AND w.ClienteId = p_ClienteId AND w.FechaEliminacion IS NULL
    AND (p_VeTodo OR EXISTS (SELECT 1 FROM WorkspaceMiembro m WHERE m.WorkspaceId = w.Id AND m.UsuarioId = p_UsuarioId));
  IF v_Id IS NULL THEN
    RETURN 0;
  END IF;

  INSERT INTO Adjunto (Guid, ClienteId, PaginaId, NombreOriginal, RutaBlob, TipoMime, TamanoBytes, SubidoPor)
  VALUES (p_Guid, p_ClienteId, v_Id, p_NombreOriginal, p_RutaBlob, p_TipoMime, p_TamanoBytes, p_UsuarioId);
  RETURN 1;
END;
$$;

-- ===== cli_consultar =====
-- Lista todos los clientes ordenados por nombre.
CREATE OR REPLACE FUNCTION cli_consultar()
RETURNS TABLE(Guid uuid, Nombre text, Slug text, Activo boolean, FechaCreacion timestamp)
LANGUAGE plpgsql STABLE
AS $$
#variable_conflict use_column
BEGIN
  RETURN QUERY
  SELECT c.Guid, c.Nombre::text, c.Slug::text, c.Activo, c.FechaCreacion
  FROM Cliente c
  ORDER BY c.Nombre, c.Id;
END;
$$;

-- ===== cli_consultarOperando =====
-- Devuelve el cliente sobre el que opera un super admin (Id, Guid, Nombre, Activo).
CREATE OR REPLACE FUNCTION cli_consultarOperando(p_Guid uuid)
RETURNS TABLE(Id bigint, Guid uuid, Nombre text, Activo boolean)
LANGUAGE plpgsql STABLE
AS $$
#variable_conflict use_column
BEGIN
  RETURN QUERY
  SELECT c.Id, c.Guid, c.Nombre::text, c.Activo FROM Cliente c WHERE c.Guid = p_Guid;
END;
$$;

-- ===== cli_consultarPorGuid =====
-- Devuelve un cliente por su Guid.
CREATE OR REPLACE FUNCTION cli_consultarPorGuid(p_Guid uuid)
RETURNS TABLE(Guid uuid, Nombre text, Slug text, Activo boolean, FechaCreacion timestamp)
LANGUAGE plpgsql STABLE
AS $$
#variable_conflict use_column
BEGIN
  RETURN QUERY
  SELECT c.Guid, c.Nombre::text, c.Slug::text, c.Activo, c.FechaCreacion FROM Cliente c WHERE c.Guid = p_Guid;
END;
$$;

-- ===== cli_editar =====
-- Edita nombre, slug y estado de un cliente. 1 = ok, 0 = no existe, 2 = slug duplicado, 4 = nombre duplicado.
CREATE OR REPLACE FUNCTION cli_editar(p_Guid uuid, p_Nombre text, p_Slug text, p_Activo boolean)
RETURNS integer
LANGUAGE plpgsql
AS $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM Cliente c WHERE c.Guid = p_Guid) THEN
    RETURN 0;
  ELSIF EXISTS (SELECT 1 FROM Cliente c WHERE c.Slug = p_Slug AND c.Guid <> p_Guid) THEN
    RETURN 2;
  ELSIF EXISTS (SELECT 1 FROM Cliente c WHERE c.Nombre = p_Nombre AND c.Guid <> p_Guid) THEN
    RETURN 4;
  END IF;

  UPDATE Cliente
  SET Nombre = p_Nombre, Slug = p_Slug, Activo = p_Activo, FechaActualizacion = utc_ahora()
  WHERE Guid = p_Guid;
  RETURN 1;
END;
$$;

-- ===== cli_insertarConAdmin =====
-- Crea un cliente con su primer Admin invitado y el token de invitación en una sola operación.
-- 1 = ok (con ClienteGuid), 2 = slug duplicado, 4 = nombre duplicado, 3 = correo duplicado.
CREATE OR REPLACE FUNCTION cli_insertarConAdmin(p_Nombre text, p_Slug text, p_CorreoAdmin text, p_TokenHash text, p_Horas integer)
RETURNS TABLE(Resultado integer, ClienteGuid uuid)
LANGUAGE plpgsql
AS $$
#variable_conflict use_column
DECLARE
  v_ClienteId bigint;
  v_UsuarioId bigint;
  v_Limite timestamp := clock_timestamp() + interval '15 seconds';
BEGIN
  -- Serializa las altas de clientes y usuarios, como GET_LOCK('datahub_altas', 15); se libera al terminar la transacción.
  WHILE NOT pg_try_advisory_xact_lock(hashtextextended('datahub_altas', 0)) LOOP
    IF clock_timestamp() >= v_Limite THEN
      RAISE EXCEPTION 'Alta de cliente ocupada.' USING ERRCODE = '45000';
    END IF;
    PERFORM pg_sleep(0.05);
  END LOOP;

  IF EXISTS (SELECT 1 FROM Cliente c WHERE c.Slug = p_Slug) THEN
    RETURN QUERY SELECT 2, NULL::uuid;
  ELSIF EXISTS (SELECT 1 FROM Cliente c WHERE c.Nombre = p_Nombre) THEN
    RETURN QUERY SELECT 4, NULL::uuid;
  ELSIF EXISTS (SELECT 1 FROM Usuario u WHERE u.Correo = p_CorreoAdmin) THEN
    RETURN QUERY SELECT 3, NULL::uuid;
  ELSE
    INSERT INTO Cliente (Nombre, Slug) VALUES (p_Nombre, p_Slug)
    RETURNING Id INTO v_ClienteId;
    INSERT INTO Usuario (ClienteId, Correo, Nombre, Perfil, Estado)
    VALUES (v_ClienteId, p_CorreoAdmin, p_CorreoAdmin, 'admin', 'invitado')
    RETURNING Id INTO v_UsuarioId;
    INSERT INTO UsuarioToken (UsuarioId, Tipo, TokenHash, FechaExpiracion)
    VALUES (v_UsuarioId, 'invitacion', p_TokenHash, utc_ahora() + make_interval(hours => p_Horas));
    RETURN QUERY SELECT 1, c.Guid FROM Cliente c WHERE c.Id = v_ClienteId;
  END IF;
END;
$$;

-- ===== col_editar =====
-- Edita una colección y opcionalmente la mueve a p_Posicion (0-based) dentro de su espacio. Resultado 0 no existe o fuera de alcance, 1 ok.
-- Bloquea la fila del espacio (como col_insertar) y luego la colección para serializar las posiciones.
CREATE OR REPLACE FUNCTION col_editar(
  p_ClienteId bigint,
  p_UsuarioId bigint,
  p_VeTodo boolean,
  p_Guid uuid,
  p_Nombre text,
  p_Slug text,
  p_Descripcion text,
  p_Posicion integer)
RETURNS integer
LANGUAGE plpgsql
AS $$
DECLARE
  v_Id bigint;
  v_PadreId bigint;
  v_Otros integer := 0;
  v_Pos integer := 0;
BEGIN
  SELECT x.Id, x.EspacioId INTO v_Id, v_PadreId
  FROM Coleccion x JOIN Espacio e ON e.Id = x.EspacioId JOIN Workspace w ON w.Id = e.WorkspaceId
  WHERE x.Guid = p_Guid AND x.ClienteId = p_ClienteId AND x.FechaEliminacion IS NULL AND e.FechaEliminacion IS NULL
    AND w.ClienteId = p_ClienteId AND w.FechaEliminacion IS NULL
    AND (p_VeTodo OR EXISTS (SELECT 1 FROM WorkspaceMiembro m WHERE m.WorkspaceId = w.Id AND m.UsuarioId = p_UsuarioId));
  IF v_Id IS NULL THEN
    RETURN 0;
  END IF;

  PERFORM 1 FROM Espacio e WHERE e.Id = v_PadreId FOR UPDATE;
  SELECT x.Id INTO v_Id FROM Coleccion x WHERE x.Id = v_Id AND x.FechaEliminacion IS NULL FOR UPDATE;
  IF v_Id IS NULL THEN
    RETURN 0;
  END IF;

  UPDATE Coleccion SET Nombre = p_Nombre, Slug = p_Slug, Descripcion = p_Descripcion, FechaActualizacion = utc_ahora()
  WHERE Id = v_Id;
  IF p_Posicion IS NOT NULL THEN
    SELECT count(*)::int INTO v_Otros FROM Coleccion x
    WHERE x.EspacioId = v_PadreId AND x.FechaEliminacion IS NULL AND x.Id <> v_Id;
    v_Pos := LEAST(GREATEST(p_Posicion, 0), v_Otros);
    UPDATE Coleccion t
    SET Posicion = o.Rn + CASE WHEN o.Rn >= v_Pos THEN 1 ELSE 0 END
    FROM (SELECT x.Id, (ROW_NUMBER() OVER (ORDER BY x.Posicion, x.Id) - 1)::int AS Rn FROM Coleccion x
          WHERE x.EspacioId = v_PadreId AND x.FechaEliminacion IS NULL AND x.Id <> v_Id) o
    WHERE o.Id = t.Id;
    UPDATE Coleccion SET Posicion = v_Pos WHERE Id = v_Id;
  END IF;
  RETURN 1;
END;
$$;

-- ===== col_eliminar =====
-- Borrado lógico de una colección y de sus páginas. Resultado 0 no existe o fuera de alcance, 1 ok.
CREATE OR REPLACE FUNCTION col_eliminar(
  p_ClienteId bigint,
  p_UsuarioId bigint,
  p_VeTodo boolean,
  p_Guid uuid)
RETURNS integer
LANGUAGE plpgsql
AS $$
DECLARE
  v_Id bigint;
  v_Ahora timestamp := utc_ahora();
BEGIN
  SELECT x.Id INTO v_Id
  FROM Coleccion x JOIN Espacio e ON e.Id = x.EspacioId JOIN Workspace w ON w.Id = e.WorkspaceId
  WHERE x.Guid = p_Guid AND x.ClienteId = p_ClienteId AND x.FechaEliminacion IS NULL AND e.FechaEliminacion IS NULL
    AND w.ClienteId = p_ClienteId AND w.FechaEliminacion IS NULL
    AND (p_VeTodo OR EXISTS (SELECT 1 FROM WorkspaceMiembro m WHERE m.WorkspaceId = w.Id AND m.UsuarioId = p_UsuarioId))
  FOR UPDATE OF x;
  IF v_Id IS NULL THEN
    RETURN 0;
  END IF;

  UPDATE Pagina SET FechaEliminacion = v_Ahora WHERE ColeccionId = v_Id AND FechaEliminacion IS NULL;
  UPDATE Coleccion SET FechaEliminacion = v_Ahora WHERE Id = v_Id;
  RETURN 1;
END;
$$;

-- ===== col_insertar =====
-- Crea una colección al final del espacio. Resultado 0 el espacio no existe o está fuera de alcance, 1 ok (devuelve Guid).
-- Bloquea la fila del espacio para serializar las posiciones.
CREATE OR REPLACE FUNCTION col_insertar(
  p_ClienteId bigint,
  p_UsuarioId bigint,
  p_VeTodo boolean,
  p_EspacioGuid uuid,
  p_Nombre text,
  p_Slug text,
  p_Descripcion text)
RETURNS TABLE (Resultado integer, Guid uuid)
LANGUAGE plpgsql
AS $$
#variable_conflict use_column
DECLARE
  v_PadreId bigint;
  v_Id bigint;
BEGIN
  SELECT e.Id INTO v_PadreId FROM Espacio e JOIN Workspace w ON w.Id = e.WorkspaceId
  WHERE e.ClienteId = p_ClienteId AND e.Guid = p_EspacioGuid AND e.FechaEliminacion IS NULL
    AND w.ClienteId = p_ClienteId AND w.FechaEliminacion IS NULL
    AND (p_VeTodo OR EXISTS (SELECT 1 FROM WorkspaceMiembro m WHERE m.WorkspaceId = w.Id AND m.UsuarioId = p_UsuarioId));
  IF v_PadreId IS NOT NULL THEN
    -- Si otro proceso lo eliminó mientras esperábamos el bloqueo, se trata como no existente.
    SELECT e.Id INTO v_PadreId FROM Espacio e WHERE e.Id = v_PadreId AND e.FechaEliminacion IS NULL FOR UPDATE;
  END IF;
  IF v_PadreId IS NULL THEN
    RETURN QUERY SELECT 0, NULL::uuid;
    RETURN;
  END IF;

  INSERT INTO Coleccion (ClienteId, EspacioId, Nombre, Slug, Descripcion, Posicion, CreadoPor)
  SELECT p_ClienteId, v_PadreId, p_Nombre, p_Slug, p_Descripcion, COALESCE(MAX(c.Posicion), -1) + 1, p_UsuarioId
  FROM Coleccion c WHERE c.EspacioId = v_PadreId AND c.FechaEliminacion IS NULL
  RETURNING Id INTO v_Id;
  RETURN QUERY SELECT 1, c.Guid FROM Coleccion c WHERE c.Id = v_Id;
END;
$$;

-- ===== esp_editar =====
-- Edita un espacio y opcionalmente lo mueve a p_Posicion (0-based) dentro de su workspace. Resultado 0 no existe o fuera de alcance, 1 ok.
-- Bloquea la fila del workspace (como esp_insertar) y luego el espacio para serializar las posiciones.
CREATE OR REPLACE FUNCTION esp_editar(
  p_ClienteId bigint,
  p_UsuarioId bigint,
  p_VeTodo boolean,
  p_Guid uuid,
  p_Nombre text,
  p_Slug text,
  p_Descripcion text,
  p_Posicion integer)
RETURNS integer
LANGUAGE plpgsql
AS $$
DECLARE
  v_Id bigint;
  v_PadreId bigint;
  v_Otros integer := 0;
  v_Pos integer := 0;
BEGIN
  SELECT x.Id, x.WorkspaceId INTO v_Id, v_PadreId FROM Espacio x JOIN Workspace w ON w.Id = x.WorkspaceId
  WHERE x.Guid = p_Guid AND x.ClienteId = p_ClienteId AND x.FechaEliminacion IS NULL
    AND w.ClienteId = p_ClienteId AND w.FechaEliminacion IS NULL
    AND (p_VeTodo OR EXISTS (SELECT 1 FROM WorkspaceMiembro m WHERE m.WorkspaceId = w.Id AND m.UsuarioId = p_UsuarioId));
  IF v_Id IS NULL THEN
    RETURN 0;
  END IF;

  PERFORM 1 FROM Workspace w WHERE w.Id = v_PadreId FOR UPDATE;
  SELECT x.Id INTO v_Id FROM Espacio x WHERE x.Id = v_Id AND x.FechaEliminacion IS NULL FOR UPDATE;
  IF v_Id IS NULL THEN
    RETURN 0;
  END IF;

  UPDATE Espacio SET Nombre = p_Nombre, Slug = p_Slug, Descripcion = p_Descripcion, FechaActualizacion = utc_ahora()
  WHERE Id = v_Id;
  IF p_Posicion IS NOT NULL THEN
    SELECT count(*)::int INTO v_Otros FROM Espacio x
    WHERE x.WorkspaceId = v_PadreId AND x.FechaEliminacion IS NULL AND x.Id <> v_Id;
    v_Pos := LEAST(GREATEST(p_Posicion, 0), v_Otros);
    UPDATE Espacio t
    SET Posicion = o.Rn + CASE WHEN o.Rn >= v_Pos THEN 1 ELSE 0 END
    FROM (SELECT x.Id, (ROW_NUMBER() OVER (ORDER BY x.Posicion, x.Id) - 1)::int AS Rn FROM Espacio x
          WHERE x.WorkspaceId = v_PadreId AND x.FechaEliminacion IS NULL AND x.Id <> v_Id) o
    WHERE o.Id = t.Id;
    UPDATE Espacio SET Posicion = v_Pos WHERE Id = v_Id;
  END IF;
  RETURN 1;
END;
$$;

-- ===== esp_eliminar =====
-- Borrado lógico de un espacio y de lo que cuelga (colecciones, páginas). Resultado 0 no existe o fuera de alcance, 1 ok.
CREATE OR REPLACE FUNCTION esp_eliminar(
  p_ClienteId bigint,
  p_UsuarioId bigint,
  p_VeTodo boolean,
  p_Guid uuid)
RETURNS integer
LANGUAGE plpgsql
AS $$
DECLARE
  v_Id bigint;
  v_Ahora timestamp := utc_ahora();
BEGIN
  SELECT x.Id INTO v_Id FROM Espacio x JOIN Workspace w ON w.Id = x.WorkspaceId
  WHERE x.Guid = p_Guid AND x.ClienteId = p_ClienteId AND x.FechaEliminacion IS NULL
    AND w.ClienteId = p_ClienteId AND w.FechaEliminacion IS NULL
    AND (p_VeTodo OR EXISTS (SELECT 1 FROM WorkspaceMiembro m WHERE m.WorkspaceId = w.Id AND m.UsuarioId = p_UsuarioId))
  FOR UPDATE OF x;
  IF v_Id IS NULL THEN
    RETURN 0;
  END IF;

  UPDATE Pagina p SET FechaEliminacion = v_Ahora
  FROM Coleccion c
  WHERE c.Id = p.ColeccionId AND c.EspacioId = v_Id AND p.FechaEliminacion IS NULL;
  UPDATE Coleccion SET FechaEliminacion = v_Ahora WHERE EspacioId = v_Id AND FechaEliminacion IS NULL;
  UPDATE Espacio SET FechaEliminacion = v_Ahora WHERE Id = v_Id;
  RETURN 1;
END;
$$;

-- ===== esp_insertar =====
-- Crea un espacio al final del workspace. Resultado 0 el workspace no existe o está fuera de alcance, 1 ok (devuelve Guid).
-- Bloquea la fila del workspace para serializar las posiciones.
CREATE OR REPLACE FUNCTION esp_insertar(
  p_ClienteId bigint,
  p_UsuarioId bigint,
  p_VeTodo boolean,
  p_WorkspaceGuid uuid,
  p_Nombre text,
  p_Slug text,
  p_Descripcion text)
RETURNS TABLE (Resultado integer, Guid uuid)
LANGUAGE plpgsql
AS $$
#variable_conflict use_column
DECLARE
  v_PadreId bigint;
  v_Id bigint;
BEGIN
  SELECT w.Id INTO v_PadreId FROM Workspace w
  WHERE w.ClienteId = p_ClienteId AND w.Guid = p_WorkspaceGuid AND w.FechaEliminacion IS NULL
    AND (p_VeTodo OR EXISTS (SELECT 1 FROM WorkspaceMiembro m WHERE m.WorkspaceId = w.Id AND m.UsuarioId = p_UsuarioId));
  IF v_PadreId IS NOT NULL THEN
    -- Si otro proceso lo eliminó mientras esperábamos el bloqueo, se trata como no existente.
    SELECT w.Id INTO v_PadreId FROM Workspace w WHERE w.Id = v_PadreId AND w.FechaEliminacion IS NULL FOR UPDATE;
  END IF;
  IF v_PadreId IS NULL THEN
    RETURN QUERY SELECT 0, NULL::uuid;
    RETURN;
  END IF;

  INSERT INTO Espacio (ClienteId, WorkspaceId, Nombre, Slug, Descripcion, Posicion, CreadoPor)
  SELECT p_ClienteId, v_PadreId, p_Nombre, p_Slug, p_Descripcion, COALESCE(MAX(e.Posicion), -1) + 1, p_UsuarioId
  FROM Espacio e WHERE e.WorkspaceId = v_PadreId AND e.FechaEliminacion IS NULL
  RETURNING Id INTO v_Id;
  RETURN QUERY SELECT 1, e.Guid FROM Espacio e WHERE e.Id = v_Id;
END;
$$;

-- ===== eti_consultar =====
-- Hasta 10 etiquetas del cliente que empiezan por el texto (sin tildes ni mayúsculas; '' = todas).
CREATE OR REPLACE FUNCTION eti_consultar(
  p_ClienteId bigint,
  p_Texto text)
RETURNS TABLE(Nombre text)
LANGUAGE plpgsql
AS $$
#variable_conflict use_column
BEGIN
  RETURN QUERY
  SELECT e.Nombre::text FROM Etiqueta e
  WHERE e.ClienteId = p_ClienteId
    AND (p_Texto = '' OR left(e.Nombre, char_length(p_Texto)) = p_Texto)
  ORDER BY e.Nombre
  LIMIT 10;
END;
$$;

-- ===== pag_consultarBusqueda =====
-- Búsqueda de páginas por título y contenido (módulo 8). Cada término es obligatorio y se busca
-- por prefijo, sin tildes ni mayúsculas, en el título o en el texto. El filtro de permisos va en
-- la consulta: una página fuera del alcance nunca sale de la base. Devuelve dos resultados:
-- el total y la página pedida, ordenada por relevancia (el título pesa el doble).
CREATE OR REPLACE FUNCTION pag_consultarBusqueda(
  p_ClienteId bigint,
  p_UsuarioId bigint,
  p_VeTodo boolean,
  p_T1 text, p_T2 text, p_T3 text, p_T4 text,
  p_T5 text, p_T6 text, p_T7 text, p_T8 text,
  p_Primero text,
  p_Desplazamiento integer,
  p_Limite integer)
RETURNS SETOF refcursor
LANGUAGE plpgsql
AS $$
DECLARE
  -- Los términos llegan ya limpios (solo letras y dígitos) desde ConsultaBusqueda.Preparar.
  v_terminos text[] := array_remove(ARRAY[p_T1, p_T2, p_T3, p_T4, p_T5, p_T6, p_T7, p_T8], NULL);
  v_consultas tsquery[];
  v_alguna tsquery;
  v_primero text := lower(f_sin_tildes(COALESCE(p_Primero, '')));
  c_total refcursor;
  c_filas refcursor;
BEGIN
  SELECT COALESCE(array_agg(to_tsquery('simple', f_sin_tildes(t) || ':*')), '{}')
    INTO v_consultas
  FROM unnest(v_terminos) AS t;
  SELECT to_tsquery('simple', string_agg(f_sin_tildes(t) || ':*', ' | '))
    INTO v_alguna
  FROM unnest(v_terminos) AS t;

  OPEN c_total FOR
    SELECT count(*)::int AS Total
    FROM Pagina p
    JOIN Workspace w ON w.Id = p.WorkspaceId
    LEFT JOIN PaginaContenido pc ON pc.PaginaId = p.Id
    WHERE p.ClienteId = p_ClienteId AND p.FechaEliminacion IS NULL
      AND w.ClienteId = p_ClienteId AND w.FechaEliminacion IS NULL
      AND (p_VeTodo OR EXISTS (SELECT 1 FROM WorkspaceMiembro m WHERE m.WorkspaceId = w.Id AND m.UsuarioId = p_UsuarioId))
      AND NOT EXISTS (
        SELECT 1 FROM unnest(v_consultas) AS q
        WHERE NOT (to_tsvector('simple'::regconfig, f_sin_tildes(p.Titulo::text)) @@ q
                   OR COALESCE(to_tsvector('simple'::regconfig, f_sin_tildes(pc.TextoPlano)) @@ q, false)));
  RETURN NEXT c_total;

  OPEN c_filas FOR
    SELECT p.Guid, p.Titulo::text AS Titulo, p.FechaActualizacion,
           w.Nombre::text AS Workspace, e.Nombre::text AS Espacio, c.Nombre::text AS Coleccion,
           pp.Titulo::text AS PaginaPadreTitulo,
           CASE WHEN pc.TextoPlano IS NULL THEN ''
                WHEN v_primero = '' OR strpos(lower(f_sin_tildes(pc.TextoPlano)), v_primero) = 0 THEN left(pc.TextoPlano, 200)
                ELSE substr(pc.TextoPlano, greatest(strpos(lower(f_sin_tildes(pc.TextoPlano)), v_primero) - 80, 1), 200)
           END AS Fragmento
    FROM (
      SELECT p.Id,
             ts_rank(to_tsvector('simple'::regconfig, f_sin_tildes(p.Titulo::text)), v_alguna) * 2
               + COALESCE(ts_rank(to_tsvector('simple'::regconfig, f_sin_tildes(pc.TextoPlano)), v_alguna), 0) AS Puntaje
      FROM Pagina p
      JOIN Workspace w ON w.Id = p.WorkspaceId
      LEFT JOIN PaginaContenido pc ON pc.PaginaId = p.Id
      WHERE p.ClienteId = p_ClienteId AND p.FechaEliminacion IS NULL
        AND w.ClienteId = p_ClienteId AND w.FechaEliminacion IS NULL
        AND (p_VeTodo OR EXISTS (SELECT 1 FROM WorkspaceMiembro m WHERE m.WorkspaceId = w.Id AND m.UsuarioId = p_UsuarioId))
        AND NOT EXISTS (
          SELECT 1 FROM unnest(v_consultas) AS q
          WHERE NOT (to_tsvector('simple'::regconfig, f_sin_tildes(p.Titulo::text)) @@ q
                     OR COALESCE(to_tsvector('simple'::regconfig, f_sin_tildes(pc.TextoPlano)) @@ q, false)))
      ORDER BY Puntaje DESC, p.FechaActualizacion DESC, p.Id DESC
      LIMIT p_Limite OFFSET p_Desplazamiento
    ) t
    JOIN Pagina p ON p.Id = t.Id
    JOIN Workspace w ON w.Id = p.WorkspaceId
    JOIN Coleccion c ON c.Id = p.ColeccionId
    JOIN Espacio e ON e.Id = c.EspacioId
    LEFT JOIN Pagina pp ON pp.Id = p.PaginaPadreId
    LEFT JOIN PaginaContenido pc ON pc.PaginaId = p.Id
    ORDER BY t.Puntaje DESC, p.FechaActualizacion DESC, p.Id DESC;
  RETURN NEXT c_filas;
END;
$$;

-- ===== pag_consultarPorGuid =====
-- Detalle de una página: cuatro cursores en orden (detalle, ancestros desde la raíz, hijas, etiquetas).
CREATE OR REPLACE FUNCTION pag_consultarPorGuid(
  p_ClienteId bigint,
  p_UsuarioId bigint,
  p_VeTodo boolean,
  p_Guid uuid)
RETURNS SETOF refcursor
LANGUAGE plpgsql
AS $$
#variable_conflict use_column
DECLARE
  v_Id bigint;
  v_PadreId bigint;
  c1 refcursor;
  c2 refcursor;
  c3 refcursor;
  c4 refcursor;
BEGIN
  SELECT p.Id, p.PaginaPadreId INTO v_Id, v_PadreId
  FROM Pagina p JOIN Workspace w ON w.Id = p.WorkspaceId
  WHERE p.Guid = p_Guid AND p.ClienteId = p_ClienteId AND p.FechaEliminacion IS NULL
    AND w.ClienteId = p_ClienteId AND w.FechaEliminacion IS NULL
    AND (p_VeTodo OR EXISTS (SELECT 1 FROM WorkspaceMiembro m WHERE m.WorkspaceId = w.Id AND m.UsuarioId = p_UsuarioId));

  OPEN c1 FOR
  SELECT p.Guid, p.Titulo::text AS Titulo, c.Guid AS ColeccionGuid, c.Nombre::text AS ColeccionNombre, pp.Guid AS PaginaPadreGuid,
         p.FechaActualizacion, cr.Guid AS CreadoPorGuid,
         w.Guid AS WorkspaceGuid, w.Nombre::text AS WorkspaceNombre, e.Guid AS EspacioGuid, e.Nombre::text AS EspacioNombre,
         p.Estado::text AS Estado, p.TipoDocumento::text AS TipoDocumento, re.Guid AS ResponsableGuid, re.Nombre::text AS ResponsableNombre,
         p.FechaRevision
  FROM Pagina p
  JOIN Coleccion c ON c.Id = p.ColeccionId
  JOIN Espacio e ON e.Id = c.EspacioId
  JOIN Workspace w ON w.Id = p.WorkspaceId
  JOIN Usuario cr ON cr.Id = p.CreadoPor
  LEFT JOIN Usuario re ON re.Id = p.ResponsableId
  LEFT JOIN Pagina pp ON pp.Id = p.PaginaPadreId
  WHERE p.Id = v_Id;
  RETURN NEXT c1;

  OPEN c2 FOR
  WITH RECURSIVE a AS (
    SELECT q.Id, q.PaginaPadreId, q.Guid, q.Titulo, 1 AS Nivel FROM Pagina q WHERE q.Id = v_PadreId
    UNION ALL
    SELECT q.Id, q.PaginaPadreId, q.Guid, q.Titulo, a.Nivel + 1 FROM Pagina q JOIN a ON q.Id = a.PaginaPadreId)
  SELECT a.Guid, a.Titulo::text AS Titulo FROM a ORDER BY a.Nivel DESC;
  RETURN NEXT c2;

  OPEN c3 FOR
  SELECT h.Guid, h.Titulo::text AS Titulo FROM Pagina h
  WHERE h.PaginaPadreId = v_Id AND h.ClienteId = p_ClienteId AND h.FechaEliminacion IS NULL
  ORDER BY h.Posicion, h.Id;
  RETURN NEXT c3;

  OPEN c4 FOR
  SELECT et.Nombre::text AS Nombre FROM PaginaEtiqueta pe JOIN Etiqueta et ON et.Id = pe.EtiquetaId
  WHERE pe.PaginaId = v_Id ORDER BY et.Nombre;
  RETURN NEXT c4;
END;
$$;

-- ===== pag_consultarRecientes =====
-- Las 10 páginas actualizadas más recientemente dentro del alcance del usuario.
CREATE OR REPLACE FUNCTION pag_consultarRecientes(
  p_ClienteId bigint,
  p_UsuarioId bigint,
  p_VeTodo boolean)
RETURNS TABLE(Guid uuid, Titulo text, Workspace text, Coleccion text, FechaActualizacion timestamp)
LANGUAGE plpgsql
AS $$
#variable_conflict use_column
BEGIN
  RETURN QUERY
  SELECT p.Guid, p.Titulo::text, w.Nombre::text, c.Nombre::text, p.FechaActualizacion
  FROM Pagina p
  JOIN Workspace w ON w.Id = p.WorkspaceId
  JOIN Coleccion c ON c.Id = p.ColeccionId
  WHERE p.ClienteId = p_ClienteId AND p.FechaEliminacion IS NULL
    AND w.ClienteId = p_ClienteId AND w.FechaEliminacion IS NULL
    AND (p_VeTodo OR EXISTS (SELECT 1 FROM WorkspaceMiembro m WHERE m.WorkspaceId = w.Id AND m.UsuarioId = p_UsuarioId))
  ORDER BY p.FechaActualizacion DESC, p.Id DESC
  LIMIT 10;
END;
$$;

-- ===== pag_editar =====
-- Edita título, slug, padre y posición de una página (0 = fuera de alcance, 2 = padre no válido o descendiente).
CREATE OR REPLACE FUNCTION pag_editar(
  p_ClienteId bigint,
  p_UsuarioId bigint,
  p_VeTodo boolean,
  p_Guid uuid,
  p_Titulo text,
  p_Slug text,
  p_PaginaPadreGuid uuid,
  p_Posicion integer)
RETURNS integer
LANGUAGE plpgsql
AS $$
#variable_conflict use_column
DECLARE
  v_Id bigint;
  v_ColeccionId bigint;
  v_PadreActual bigint;
  v_PadreId bigint;
  v_Desc integer := 0;
  v_Final integer;
  v_Otros integer := 0;
  v_Pos integer := 0;
BEGIN
  SELECT p.Id, p.ColeccionId, p.PaginaPadreId INTO v_Id, v_ColeccionId, v_PadreActual
  FROM Pagina p JOIN Workspace w ON w.Id = p.WorkspaceId
  WHERE p.Guid = p_Guid AND p.ClienteId = p_ClienteId AND p.FechaEliminacion IS NULL
    AND w.ClienteId = p_ClienteId AND w.FechaEliminacion IS NULL
    AND (p_VeTodo OR EXISTS (SELECT 1 FROM WorkspaceMiembro m WHERE m.WorkspaceId = w.Id AND m.UsuarioId = p_UsuarioId));
  IF v_Id IS NULL THEN
    RETURN 0;
  END IF;

  PERFORM 1 FROM Coleccion c WHERE c.Id = v_ColeccionId FOR UPDATE;
  SELECT p.PaginaPadreId INTO v_PadreActual FROM Pagina p WHERE p.Id = v_Id FOR UPDATE;

  IF p_PaginaPadreGuid IS NOT NULL THEN
    SELECT p.Id INTO v_PadreId FROM Pagina p
    WHERE p.ClienteId = p_ClienteId AND p.Guid = p_PaginaPadreGuid AND p.ColeccionId = v_ColeccionId AND p.FechaEliminacion IS NULL;
    IF v_PadreId = v_Id THEN
      v_Desc := 1;
    ELSIF v_PadreId IS NOT NULL THEN
      WITH RECURSIVE d AS (
        SELECT h.Id FROM Pagina h WHERE h.PaginaPadreId = v_Id AND h.FechaEliminacion IS NULL
        UNION ALL
        SELECT h.Id FROM Pagina h JOIN d ON h.PaginaPadreId = d.Id WHERE h.FechaEliminacion IS NULL)
      SELECT count(*)::int INTO v_Desc FROM d WHERE d.Id = v_PadreId;
    END IF;
  END IF;
  IF (p_PaginaPadreGuid IS NOT NULL AND v_PadreId IS NULL) OR v_Desc > 0 THEN
    RETURN 2;
  END IF;

  IF v_PadreActual IS DISTINCT FROM v_PadreId THEN
    SELECT COALESCE(MAX(s.Posicion), -1) + 1 INTO v_Final
    FROM (SELECT x.Posicion FROM Pagina x
          WHERE x.ColeccionId = v_ColeccionId AND x.PaginaPadreId IS NOT DISTINCT FROM v_PadreId
            AND x.FechaEliminacion IS NULL AND x.Id <> v_Id
          FOR SHARE) s;
  END IF;

  UPDATE Pagina
  SET Titulo = p_Titulo, Slug = p_Slug, PaginaPadreId = v_PadreId, Posicion = COALESCE(v_Final, Posicion),
      ActualizadoPor = p_UsuarioId, FechaActualizacion = utc_ahora()
  WHERE Id = v_Id;

  IF p_Posicion IS NOT NULL THEN
    SELECT count(*)::int INTO v_Otros FROM Pagina x
    WHERE x.ColeccionId = v_ColeccionId AND x.PaginaPadreId IS NOT DISTINCT FROM v_PadreId AND x.FechaEliminacion IS NULL AND x.Id <> v_Id;
    v_Pos := LEAST(GREATEST(p_Posicion, 0), v_Otros);

    UPDATE Pagina t
    SET Posicion = o.Rn + CASE WHEN o.Rn >= v_Pos THEN 1 ELSE 0 END
    FROM (SELECT x.Id, (ROW_NUMBER() OVER (ORDER BY x.Posicion, x.Id) - 1)::int AS Rn FROM Pagina x
          WHERE x.ColeccionId = v_ColeccionId AND x.PaginaPadreId IS NOT DISTINCT FROM v_PadreId
            AND x.FechaEliminacion IS NULL AND x.Id <> v_Id) o
    WHERE o.Id = t.Id;

    UPDATE Pagina SET Posicion = v_Pos WHERE Id = v_Id;
  END IF;

  RETURN 1;
END;
$$;

-- ===== pag_editarMetadata =====
-- Edita estado, tipo, responsable, fecha de revisión y etiquetas de una página
-- (0 = fuera de alcance, 2 = responsable no válido, 3 = pasar a aprobado sin permiso).
CREATE OR REPLACE FUNCTION pag_editarMetadata(
  p_ClienteId bigint,
  p_UsuarioId bigint,
  p_VeTodo boolean,
  p_Guid uuid,
  p_Estado text,
  p_TipoDocumento text,
  p_ResponsableGuid uuid,
  p_FechaRevision date,
  p_Etiquetas text,
  p_PuedeAprobar boolean)
RETURNS integer
LANGUAGE plpgsql
AS $$
#variable_conflict use_column
DECLARE
  v_Id bigint;
  v_EstadoActual text;
  v_ResponsableId bigint;
  v_Etiquetas jsonb := p_Etiquetas::jsonb;
BEGIN
  SELECT p.Id, p.Estado INTO v_Id, v_EstadoActual
  FROM Pagina p JOIN Workspace w ON w.Id = p.WorkspaceId
  WHERE p.Guid = p_Guid AND p.ClienteId = p_ClienteId AND p.FechaEliminacion IS NULL
    AND w.ClienteId = p_ClienteId AND w.FechaEliminacion IS NULL
    AND (p_VeTodo OR EXISTS (SELECT 1 FROM WorkspaceMiembro m WHERE m.WorkspaceId = w.Id AND m.UsuarioId = p_UsuarioId))
  FOR UPDATE OF p;
  IF v_Id IS NULL THEN
    RETURN 0;
  END IF;

  IF p_ResponsableGuid IS NOT NULL THEN
    SELECT u.Id INTO v_ResponsableId FROM Usuario u
    WHERE u.Guid = p_ResponsableGuid AND u.ClienteId = p_ClienteId AND u.Estado <> 'inactivo';
  END IF;
  IF p_ResponsableGuid IS NOT NULL AND v_ResponsableId IS NULL THEN
    RETURN 2;
  ELSIF p_Estado = 'aprobado' AND v_EstadoActual <> 'aprobado' AND NOT p_PuedeAprobar THEN
    RETURN 3;
  END IF;

  UPDATE Pagina
  SET Estado = p_Estado, TipoDocumento = p_TipoDocumento, ResponsableId = v_ResponsableId, FechaRevision = p_FechaRevision,
      ActualizadoPor = p_UsuarioId, FechaActualizacion = utc_ahora()
  WHERE Id = v_Id;

  -- Como JSON_TABLE(p, '$[*]'): lo que no sea un arreglo no aporta etiquetas.
  IF jsonb_typeof(v_Etiquetas) IS DISTINCT FROM 'array' THEN
    v_Etiquetas := '[]'::jsonb;
  END IF;

  -- Crea las que falten; "Café" y "cafe" son la misma etiqueta por la collation de Etiqueta.Nombre.
  INSERT INTO Etiqueta (ClienteId, Nombre)
  SELECT p_ClienteId, t.Nombre
  FROM jsonb_array_elements_text(v_Etiquetas) WITH ORDINALITY AS t(Nombre, Orden)
  ORDER BY t.Orden
  ON CONFLICT (ClienteId, Nombre) DO NOTHING;

  DELETE FROM PaginaEtiqueta WHERE PaginaId = v_Id;
  INSERT INTO PaginaEtiqueta (PaginaId, EtiquetaId)
  SELECT DISTINCT v_Id, e.Id
  FROM jsonb_array_elements_text(v_Etiquetas) AS t(Nombre)
  JOIN Etiqueta e ON e.ClienteId = p_ClienteId AND e.Nombre = t.Nombre;

  RETURN 1;
END;
$$;

-- ===== pag_eliminar =====
-- Borra lógicamente una página y todas sus subpáginas (0 = fuera de alcance, 3 = no es propia o tiene hijas).
CREATE OR REPLACE FUNCTION pag_eliminar(
  p_ClienteId bigint,
  p_UsuarioId bigint,
  p_VeTodo boolean,
  p_Guid uuid,
  p_SoloPropiaSinHijas boolean)
RETURNS integer
LANGUAGE plpgsql
AS $$
#variable_conflict use_column
DECLARE
  v_Id bigint;
  v_CreadoPor bigint;
  v_Ahora timestamp := utc_ahora();
BEGIN
  SELECT p.Id, p.CreadoPor INTO v_Id, v_CreadoPor
  FROM Pagina p JOIN Workspace w ON w.Id = p.WorkspaceId
  WHERE p.Guid = p_Guid AND p.ClienteId = p_ClienteId AND p.FechaEliminacion IS NULL
    AND w.ClienteId = p_ClienteId AND w.FechaEliminacion IS NULL
    AND (p_VeTodo OR EXISTS (SELECT 1 FROM WorkspaceMiembro m WHERE m.WorkspaceId = w.Id AND m.UsuarioId = p_UsuarioId))
  FOR UPDATE;
  IF v_Id IS NULL THEN
    RETURN 0;
  END IF;

  IF p_SoloPropiaSinHijas AND (v_CreadoPor <> p_UsuarioId
      OR EXISTS (SELECT 1 FROM Pagina h WHERE h.PaginaPadreId = v_Id AND h.FechaEliminacion IS NULL)) THEN
    RETURN 3;
  END IF;

  WITH RECURSIVE d AS (
    SELECT x.Id FROM Pagina x WHERE x.Id = v_Id
    UNION ALL
    SELECT h.Id FROM Pagina h JOIN d ON h.PaginaPadreId = d.Id WHERE h.FechaEliminacion IS NULL)
  UPDATE Pagina t SET FechaEliminacion = v_Ahora
  FROM d
  WHERE d.Id = t.Id;

  RETURN 1;
END;
$$;

-- ===== pag_insertar =====
-- Crea una página al final de su colección o de su página padre (0 = colección fuera de alcance, 2 = padre no válido).
CREATE OR REPLACE FUNCTION pag_insertar(
  p_ClienteId bigint,
  p_UsuarioId bigint,
  p_VeTodo boolean,
  p_ColeccionGuid uuid,
  p_PaginaPadreGuid uuid,
  p_Titulo text,
  p_Slug text)
RETURNS TABLE(Resultado integer, Guid uuid)
LANGUAGE plpgsql
AS $$
#variable_conflict use_column
DECLARE
  v_ColeccionId bigint;
  v_WorkspaceId bigint;
  v_PadreId bigint;
  v_Guid uuid;
BEGIN
  SELECT c.Id, w.Id INTO v_ColeccionId, v_WorkspaceId
  FROM Coleccion c JOIN Espacio e ON e.Id = c.EspacioId JOIN Workspace w ON w.Id = e.WorkspaceId
  WHERE c.ClienteId = p_ClienteId AND c.Guid = p_ColeccionGuid AND c.FechaEliminacion IS NULL
    AND e.FechaEliminacion IS NULL AND w.ClienteId = p_ClienteId AND w.FechaEliminacion IS NULL
    AND (p_VeTodo OR EXISTS (SELECT 1 FROM WorkspaceMiembro m WHERE m.WorkspaceId = w.Id AND m.UsuarioId = p_UsuarioId));
  IF v_ColeccionId IS NULL THEN
    RETURN QUERY SELECT 0, NULL::uuid;
    RETURN;
  END IF;

  -- Serializa las altas en la colección para que la posición calculada no se repita.
  PERFORM 1 FROM Coleccion c WHERE c.Id = v_ColeccionId FOR UPDATE;

  IF p_PaginaPadreGuid IS NOT NULL THEN
    SELECT p.Id INTO v_PadreId FROM Pagina p
    WHERE p.ClienteId = p_ClienteId AND p.Guid = p_PaginaPadreGuid AND p.ColeccionId = v_ColeccionId AND p.FechaEliminacion IS NULL;
  END IF;
  IF p_PaginaPadreGuid IS NOT NULL AND v_PadreId IS NULL THEN
    RETURN QUERY SELECT 2, NULL::uuid;
    RETURN;
  END IF;

  INSERT INTO Pagina (ClienteId, WorkspaceId, ColeccionId, PaginaPadreId, Titulo, Slug, Posicion, CreadoPor, ActualizadoPor)
  SELECT p_ClienteId, v_WorkspaceId, v_ColeccionId, v_PadreId, p_Titulo, p_Slug, COALESCE(MAX(x.Posicion), -1) + 1, p_UsuarioId, p_UsuarioId
  FROM Pagina x
  WHERE x.ColeccionId = v_ColeccionId AND x.PaginaPadreId IS NOT DISTINCT FROM v_PadreId AND x.FechaEliminacion IS NULL
  RETURNING Pagina.Guid INTO v_Guid;

  RETURN QUERY SELECT 1, v_Guid;
END;
$$;

-- ===== pco_consultar =====
-- Contenido (JSON como texto) y versión de una página (Resultado 0 = fuera de alcance; versión 0 = sin contenido aún).
CREATE OR REPLACE FUNCTION pco_consultar(
  p_ClienteId bigint,
  p_UsuarioId bigint,
  p_VeTodo boolean,
  p_PaginaGuid uuid)
RETURNS TABLE(Resultado integer, ContenidoJson text, VersionContenido integer)
LANGUAGE plpgsql
AS $$
#variable_conflict use_column
DECLARE
  v_Id bigint;
BEGIN
  SELECT p.Id INTO v_Id
  FROM Pagina p JOIN Workspace w ON w.Id = p.WorkspaceId
  WHERE p.Guid = p_PaginaGuid AND p.ClienteId = p_ClienteId AND p.FechaEliminacion IS NULL
    AND w.ClienteId = p_ClienteId AND w.FechaEliminacion IS NULL
    AND (p_VeTodo OR EXISTS (SELECT 1 FROM WorkspaceMiembro m WHERE m.WorkspaceId = w.Id AND m.UsuarioId = p_UsuarioId));
  IF v_Id IS NULL THEN
    RETURN QUERY SELECT 0, NULL::text, 0;
  ELSE
    RETURN QUERY
    SELECT 1, c.ContenidoJson::text, COALESCE(c.VersionContenido, 0)
    FROM (SELECT 1) u LEFT JOIN PaginaContenido c ON c.PaginaId = v_Id;
  END IF;
END;
$$;

-- ===== pco_editar =====
-- Guarda el contenido de una página con control de concurrencia por versión
-- (0 = fuera de alcance, 2 = la versión no coincide: devuelve la actual y no escribe nada).
CREATE OR REPLACE FUNCTION pco_editar(
  p_ClienteId bigint,
  p_UsuarioId bigint,
  p_VeTodo boolean,
  p_PaginaGuid uuid,
  p_ContenidoJson text,
  p_TextoPlano text,
  p_Version integer)
RETURNS TABLE(Resultado integer, VersionContenido integer)
LANGUAGE plpgsql
AS $$
#variable_conflict use_column
DECLARE
  v_Id bigint;
  v_Actual integer;
BEGIN
  -- El bloqueo de la página serializa los guardados concurrentes (también el primero, cuando aún no hay fila de contenido).
  SELECT p.Id INTO v_Id
  FROM Pagina p JOIN Workspace w ON w.Id = p.WorkspaceId
  WHERE p.Guid = p_PaginaGuid AND p.ClienteId = p_ClienteId AND p.FechaEliminacion IS NULL
    AND w.ClienteId = p_ClienteId AND w.FechaEliminacion IS NULL
    AND (p_VeTodo OR EXISTS (SELECT 1 FROM WorkspaceMiembro m WHERE m.WorkspaceId = w.Id AND m.UsuarioId = p_UsuarioId))
  FOR UPDATE OF p;
  IF v_Id IS NULL THEN
    RETURN QUERY SELECT 0, 0;
    RETURN;
  END IF;

  -- Sin fila de contenido la versión es 0 (en MySQL la variable conservaba su DEFAULT 0).
  SELECT c.VersionContenido INTO v_Actual FROM PaginaContenido c WHERE c.PaginaId = v_Id;
  v_Actual := COALESCE(v_Actual, 0);

  IF v_Actual <> p_Version THEN
    RETURN QUERY SELECT 2, v_Actual;
    RETURN;
  END IF;

  IF v_Actual = 0 THEN
    INSERT INTO PaginaContenido (PaginaId, ContenidoJson, TextoPlano, VersionContenido)
    VALUES (v_Id, p_ContenidoJson::jsonb, p_TextoPlano, 1);
  ELSE
    UPDATE PaginaContenido
    SET ContenidoJson = p_ContenidoJson::jsonb, TextoPlano = p_TextoPlano, VersionContenido = p_Version + 1,
        FechaActualizacion = utc_ahora()
    WHERE PaginaId = v_Id AND VersionContenido = p_Version;
  END IF;
  UPDATE Pagina SET ActualizadoPor = p_UsuarioId, FechaActualizacion = utc_ahora() WHERE Id = v_Id;

  RETURN QUERY SELECT 1, p_Version + 1;
END;
$$;

-- ===== usu_consultar =====
-- Lista los usuarios de un cliente ordenados por nombre.
CREATE OR REPLACE FUNCTION usu_consultar(p_ClienteId bigint)
RETURNS TABLE(Guid uuid, Nombre text, Correo text, Perfil text, Estado text, FechaCreacion timestamp)
LANGUAGE plpgsql STABLE
AS $$
#variable_conflict use_column
BEGIN
  RETURN QUERY
  SELECT u.Guid, u.Nombre::text, u.Correo::text, u.Perfil::text, u.Estado::text, u.FechaCreacion
  FROM Usuario u
  WHERE u.ClienteId = p_ClienteId
  ORDER BY u.Nombre, u.Id;
END;
$$;

-- ===== usu_consultarPorCorreo =====
-- Devuelve los datos de autenticación de un usuario buscado por correo (sin distinguir mayúsculas ni tildes), con su cliente y si está bloqueado.
CREATE OR REPLACE FUNCTION usu_consultarPorCorreo(p_Correo text)
RETURNS TABLE(Id bigint, Guid uuid, ClienteId bigint, ClienteGuid uuid, ClienteNombre text, ClienteActivo boolean,
              Correo text, Nombre text, ContrasenaHash text, Perfil text, Estado text, Bloqueado boolean)
LANGUAGE plpgsql STABLE
AS $$
#variable_conflict use_column
BEGIN
  RETURN QUERY
  SELECT u.Id, u.Guid, u.ClienteId, c.Guid, c.Nombre::text,
         COALESCE(c.Activo, true),
         u.Correo::text, u.Nombre::text, u.ContrasenaHash::text, u.Perfil::text, u.Estado::text,
         COALESCE(u.BloqueadoHasta > utc_ahora(), false)
  FROM Usuario u
  LEFT JOIN Cliente c ON c.Id = u.ClienteId
  WHERE u.Correo = p_Correo;
END;
$$;

-- ===== usu_consultarPorGuid =====
-- Devuelve los datos de autenticación de un usuario buscado por Guid, con su cliente y si está bloqueado.
CREATE OR REPLACE FUNCTION usu_consultarPorGuid(p_Guid uuid)
RETURNS TABLE(Id bigint, Guid uuid, ClienteId bigint, ClienteGuid uuid, ClienteNombre text, ClienteActivo boolean,
              Correo text, Nombre text, ContrasenaHash text, Perfil text, Estado text, Bloqueado boolean)
LANGUAGE plpgsql STABLE
AS $$
#variable_conflict use_column
BEGIN
  RETURN QUERY
  SELECT u.Id, u.Guid, u.ClienteId, c.Guid, c.Nombre::text,
         COALESCE(c.Activo, true),
         u.Correo::text, u.Nombre::text, u.ContrasenaHash::text, u.Perfil::text, u.Estado::text,
         COALESCE(u.BloqueadoHasta > utc_ahora(), false)
  FROM Usuario u
  LEFT JOIN Cliente c ON c.Id = u.ClienteId
  WHERE u.Guid = p_Guid;
END;
$$;

-- ===== usu_consultarResponsables =====
-- Lista los usuarios no inactivos de un cliente que pueden ser responsables de una página.
CREATE OR REPLACE FUNCTION usu_consultarResponsables(p_ClienteId bigint)
RETURNS TABLE(Guid uuid, Nombre text)
LANGUAGE plpgsql STABLE
AS $$
#variable_conflict use_column
BEGIN
  RETURN QUERY
  SELECT u.Guid, u.Nombre::text
  FROM Usuario u
  WHERE u.ClienteId = p_ClienteId AND u.Estado <> 'inactivo'
  ORDER BY u.Nombre, u.Id;
END;
$$;

-- ===== usu_editarAceptarInvitacion =====
-- Acepta una invitación vigente: fija nombre y contraseña, activa al usuario y consume el token. 1 = ok, 0 = token no válido.
CREATE OR REPLACE FUNCTION usu_editarAceptarInvitacion(p_TokenHash text, p_Nombre text, p_ContrasenaHash text)
RETURNS integer
LANGUAGE plpgsql
AS $$
DECLARE
  v_TokenId bigint;
  v_UsuarioId bigint;
BEGIN
  SELECT t.Id, t.UsuarioId INTO v_TokenId, v_UsuarioId
  FROM UsuarioToken t
  JOIN Usuario u ON u.Id = t.UsuarioId
  LEFT JOIN Cliente c ON c.Id = u.ClienteId
  WHERE t.TokenHash = p_TokenHash AND t.Tipo = 'invitacion' AND t.FechaUso IS NULL
    AND t.FechaExpiracion > utc_ahora() AND u.Estado = 'invitado'
    AND COALESCE(c.Activo, true)
  FOR UPDATE OF t, u;

  IF v_TokenId IS NULL THEN
    RETURN 0;
  END IF;

  UPDATE Usuario
  SET Nombre = p_Nombre, ContrasenaHash = p_ContrasenaHash, Estado = 'activo', FechaActualizacion = utc_ahora()
  WHERE Id = v_UsuarioId;
  UPDATE UsuarioToken SET FechaUso = utc_ahora() WHERE Id = v_TokenId;
  RETURN 1;
END;
$$;

-- ===== usu_editarContrasena =====
-- Restablece la contraseña con un token de reset vigente, desbloquea al usuario y consume el token. 1 = ok, 0 = token no válido.
CREATE OR REPLACE FUNCTION usu_editarContrasena(p_TokenHash text, p_ContrasenaHash text)
RETURNS integer
LANGUAGE plpgsql
AS $$
DECLARE
  v_TokenId bigint;
  v_UsuarioId bigint;
BEGIN
  SELECT t.Id, t.UsuarioId INTO v_TokenId, v_UsuarioId
  FROM UsuarioToken t
  JOIN Usuario u ON u.Id = t.UsuarioId
  LEFT JOIN Cliente c ON c.Id = u.ClienteId
  WHERE t.TokenHash = p_TokenHash AND t.Tipo = 'reset' AND t.FechaUso IS NULL
    AND t.FechaExpiracion > utc_ahora() AND u.Estado = 'activo'
    AND COALESCE(c.Activo, true)
  FOR UPDATE OF t, u;

  IF v_TokenId IS NULL THEN
    RETURN 0;
  END IF;

  UPDATE Usuario
  SET ContrasenaHash = p_ContrasenaHash, IntentosFallidos = 0, BloqueadoHasta = NULL, FechaActualizacion = utc_ahora()
  WHERE Id = v_UsuarioId;
  UPDATE UsuarioToken SET FechaUso = utc_ahora() WHERE Id = v_TokenId;
  RETURN 1;
END;
$$;

-- ===== usu_editarIntentoFallido =====
-- Suma un intento fallido a un usuario activo; al llegar a 5 lo bloquea 15 minutos y reinicia el contador.
CREATE OR REPLACE FUNCTION usu_editarIntentoFallido(p_UsuarioId bigint)
RETURNS void
LANGUAGE plpgsql
AS $$
BEGIN
  UPDATE Usuario
  SET BloqueadoHasta     = CASE WHEN IntentosFallidos + 1 >= 5 THEN utc_ahora() + make_interval(mins => 15) ELSE BloqueadoHasta END,
      IntentosFallidos   = CASE WHEN IntentosFallidos + 1 >= 5 THEN 0 ELSE IntentosFallidos + 1 END,
      FechaActualizacion = utc_ahora()
  WHERE Id = p_UsuarioId AND Estado = 'activo';
END;
$$;

-- ===== usu_editarLoginExitoso =====
-- Registra un login correcto: reinicia los intentos fallidos y quita el bloqueo.
CREATE OR REPLACE FUNCTION usu_editarLoginExitoso(p_UsuarioId bigint)
RETURNS void
LANGUAGE plpgsql
AS $$
BEGIN
  UPDATE Usuario
  SET IntentosFallidos = 0, BloqueadoHasta = NULL, FechaActualizacion = utc_ahora()
  WHERE Id = p_UsuarioId;
END;
$$;

-- ===== usu_editarPerfilEstado =====
-- Cambia perfil y estado de un usuario del cliente. 1 = ok (con la fila), 0 = no existe, 2 = invitado no se desactiva,
-- 3 = el actor no puede cambiarse a sí mismo, 4 = el cliente se quedaría sin Admin activo.
CREATE OR REPLACE FUNCTION usu_editarPerfilEstado(p_ClienteId bigint, p_ActorId bigint, p_Guid uuid, p_Perfil text, p_Activo boolean)
RETURNS TABLE(Resultado integer, Guid uuid, Nombre text, Correo text, Perfil text, Estado text, FechaCreacion timestamp)
LANGUAGE plpgsql
AS $$
#variable_conflict use_column
DECLARE
  v_Admins integer := 0;
  v_Id bigint;
  v_Perfil text;
  v_Estado text;
  v_NuevoEstado text;
BEGIN
  -- Bloquea los Admin activos del cliente y luego los cuenta (FOR UPDATE no se admite junto con count).
  SELECT count(*)::int INTO v_Admins
  FROM (SELECT 1 FROM Usuario a
        WHERE a.ClienteId = p_ClienteId AND a.Perfil = 'admin' AND a.Estado = 'activo'
        FOR UPDATE) s;

  SELECT u.Id, u.Perfil, u.Estado INTO v_Id, v_Perfil, v_Estado
  FROM Usuario u WHERE u.ClienteId = p_ClienteId AND u.Guid = p_Guid
  FOR UPDATE;

  IF v_Id IS NULL THEN
    RETURN QUERY SELECT 0, NULL::uuid, NULL::text, NULL::text, NULL::text, NULL::text, NULL::timestamp;
    RETURN;
  END IF;

  v_NuevoEstado := CASE WHEN v_Estado = 'invitado' THEN 'invitado'
                        WHEN p_Activo THEN 'activo' ELSE 'inactivo' END;

  IF v_Estado = 'invitado' AND NOT p_Activo THEN
    RETURN QUERY SELECT 2, NULL::uuid, NULL::text, NULL::text, NULL::text, NULL::text, NULL::timestamp;
  ELSIF v_Id = p_ActorId AND (p_Perfil <> v_Perfil OR v_NuevoEstado <> v_Estado) THEN
    RETURN QUERY SELECT 3, NULL::uuid, NULL::text, NULL::text, NULL::text, NULL::text, NULL::timestamp;
  ELSIF v_Perfil = 'admin' AND v_Estado = 'activo' AND (p_Perfil <> 'admin' OR v_NuevoEstado <> 'activo') AND v_Admins <= 1 THEN
    RETURN QUERY SELECT 4, NULL::uuid, NULL::text, NULL::text, NULL::text, NULL::text, NULL::timestamp;
  ELSE
    UPDATE Usuario SET Perfil = p_Perfil, Estado = v_NuevoEstado, FechaActualizacion = utc_ahora()
    WHERE Id = v_Id;
    IF p_Perfil = 'admin' THEN
      DELETE FROM WorkspaceMiembro WHERE UsuarioId = v_Id;
    END IF;
    RETURN QUERY
    SELECT 1, u.Guid, u.Nombre::text, u.Correo::text, u.Perfil::text, u.Estado::text, u.FechaCreacion
    FROM Usuario u WHERE u.Id = v_Id;
  END IF;
END;
$$;

-- ===== usu_editarReenviarInvitacion =====
-- Reenvía la invitación de un usuario invitado del cliente: anula sus tokens pendientes y crea uno nuevo.
-- 1 = ok (con el correo), 0 = no existe, 2 = el usuario no está invitado.
CREATE OR REPLACE FUNCTION usu_editarReenviarInvitacion(p_ClienteId bigint, p_Guid uuid, p_TokenHash text, p_Horas integer)
RETURNS TABLE(Resultado integer, Correo text)
LANGUAGE plpgsql
AS $$
#variable_conflict use_column
DECLARE
  v_UsuarioId bigint;
  v_Estado text;
  v_Correo text;
BEGIN
  SELECT u.Id, u.Estado, u.Correo INTO v_UsuarioId, v_Estado, v_Correo
  FROM Usuario u WHERE u.ClienteId = p_ClienteId AND u.Guid = p_Guid
  FOR UPDATE;

  IF v_UsuarioId IS NULL THEN
    RETURN QUERY SELECT 0, NULL::text;
  ELSIF v_Estado <> 'invitado' THEN
    RETURN QUERY SELECT 2, NULL::text;
  ELSE
    UPDATE UsuarioToken SET FechaUso = utc_ahora()
    WHERE UsuarioId = v_UsuarioId AND Tipo = 'invitacion' AND FechaUso IS NULL;
    INSERT INTO UsuarioToken (UsuarioId, Tipo, TokenHash, FechaExpiracion)
    VALUES (v_UsuarioId, 'invitacion', p_TokenHash, utc_ahora() + make_interval(hours => p_Horas));
    RETURN QUERY SELECT 1, v_Correo;
  END IF;
END;
$$;

-- ===== usu_insertarInvitado =====
-- Invita un usuario a un cliente y crea su token de invitación. 1 = ok (con la fila), 3 = correo duplicado.
CREATE OR REPLACE FUNCTION usu_insertarInvitado(p_ClienteId bigint, p_Correo text, p_Perfil text, p_TokenHash text, p_Horas integer)
RETURNS TABLE(Resultado integer, Guid uuid, Nombre text, Correo text, Perfil text, Estado text, FechaCreacion timestamp)
LANGUAGE plpgsql
AS $$
#variable_conflict use_column
DECLARE
  v_UsuarioId bigint;
  v_Limite timestamp := clock_timestamp() + interval '15 seconds';
BEGIN
  -- Serializa las altas de clientes y usuarios, como GET_LOCK('datahub_altas', 15); se libera al terminar la transacción.
  WHILE NOT pg_try_advisory_xact_lock(hashtextextended('datahub_altas', 0)) LOOP
    IF clock_timestamp() >= v_Limite THEN
      RAISE EXCEPTION 'Alta de usuario ocupada.' USING ERRCODE = '45000';
    END IF;
    PERFORM pg_sleep(0.05);
  END LOOP;

  IF EXISTS (SELECT 1 FROM Usuario x WHERE x.Correo = p_Correo) THEN
    RETURN QUERY SELECT 3, NULL::uuid, NULL::text, NULL::text, NULL::text, NULL::text, NULL::timestamp;
    RETURN;
  END IF;

  BEGIN
    INSERT INTO Usuario (ClienteId, Correo, Nombre, Perfil, Estado)
    VALUES (p_ClienteId, p_Correo, p_Correo, p_Perfil, 'invitado')
    RETURNING Id INTO v_UsuarioId;
    INSERT INTO UsuarioToken (UsuarioId, Tipo, TokenHash, FechaExpiracion)
    VALUES (v_UsuarioId, 'invitacion', p_TokenHash, utc_ahora() + make_interval(hours => p_Horas));
  EXCEPTION WHEN unique_violation THEN
    -- Como el handler 1062 de MySQL: cualquier duplicado se informa como 3.
    RETURN QUERY SELECT 3, NULL::uuid, NULL::text, NULL::text, NULL::text, NULL::text, NULL::timestamp;
    RETURN;
  END;

  RETURN QUERY
  SELECT 1, u.Guid, u.Nombre::text, u.Correo::text, u.Perfil::text, u.Estado::text, u.FechaCreacion
  FROM Usuario u WHERE u.Id = v_UsuarioId;
END;
$$;

-- ===== uto_editarInvalidarPendientes =====
-- Marca como usados los tokens pendientes de un tipo de un usuario.
CREATE OR REPLACE FUNCTION uto_editarInvalidarPendientes(p_UsuarioId bigint, p_Tipo text)
RETURNS void
LANGUAGE plpgsql
AS $$
BEGIN
  UPDATE UsuarioToken SET FechaUso = utc_ahora()
  WHERE UsuarioId = p_UsuarioId AND Tipo = p_Tipo AND FechaUso IS NULL;
END;
$$;

-- ===== uto_insertar =====
-- Crea un token de un solo uso para un usuario que vence en p_Horas horas.
CREATE OR REPLACE FUNCTION uto_insertar(p_UsuarioId bigint, p_Tipo text, p_TokenHash text, p_Horas integer)
RETURNS void
LANGUAGE plpgsql
AS $$
BEGIN
  INSERT INTO UsuarioToken (UsuarioId, Tipo, TokenHash, FechaExpiracion)
  VALUES (p_UsuarioId, p_Tipo, p_TokenHash, utc_ahora() + make_interval(hours => p_Horas));
END;
$$;

-- ===== wkm_consultar =====
-- Miembros posibles de un workspace: cursor 1 Existe (bool), cursor 2 coordinadores/colaboradores del cliente con Asignado.
CREATE OR REPLACE FUNCTION wkm_consultar(
  p_ClienteId bigint,
  p_WorkspaceGuid uuid)
RETURNS SETOF refcursor
LANGUAGE plpgsql
AS $$
DECLARE
  v_Id bigint;
  c1 refcursor;
  c2 refcursor;
BEGIN
  SELECT w.Id INTO v_Id FROM Workspace w
  WHERE w.ClienteId = p_ClienteId AND w.Guid = p_WorkspaceGuid AND w.FechaEliminacion IS NULL;

  OPEN c1 FOR SELECT (v_Id IS NOT NULL) AS Existe;
  RETURN NEXT c1;

  OPEN c2 FOR
  SELECT u.Guid, u.Nombre, u.Correo, u.Perfil,
         EXISTS (SELECT 1 FROM WorkspaceMiembro m WHERE m.WorkspaceId = v_Id AND m.UsuarioId = u.Id) AS Asignado
  FROM Usuario u
  WHERE v_Id IS NOT NULL AND u.ClienteId = p_ClienteId AND u.Perfil IN ('coordinador', 'colaborador') AND u.Estado <> 'inactivo'
  ORDER BY u.Nombre, u.Id;
  RETURN NEXT c2;
END;
$$;

-- ===== wkm_editar =====
-- Reemplaza los miembros de un workspace por la lista JSON de Guid de usuario (p_Usuarios, texto).
-- Resultado 0 workspace no existe, 1 ok, 2 algún usuario no es coordinador/colaborador activo del cliente.
CREATE OR REPLACE FUNCTION wkm_editar(
  p_ClienteId bigint,
  p_WorkspaceGuid uuid,
  p_Usuarios text)
RETURNS integer
LANGUAGE plpgsql
AS $$
DECLARE
  v_Id bigint;
  v_Invalidos integer := 0;
BEGIN
  SELECT w.Id INTO v_Id FROM Workspace w
  WHERE w.ClienteId = p_ClienteId AND w.Guid = p_WorkspaceGuid AND w.FechaEliminacion IS NULL
  FOR UPDATE;
  IF v_Id IS NULL THEN
    RETURN 0;
  END IF;

  -- Se compara como texto: un Guid mal formado no casa con ningún usuario (Resultado 2), igual que en MySQL.
  SELECT count(*)::int INTO v_Invalidos
  FROM jsonb_array_elements_text(p_Usuarios::jsonb) AS j(UsuarioGuid)
  LEFT JOIN Usuario u ON u.Guid::text = lower(j.UsuarioGuid) AND u.ClienteId = p_ClienteId
    AND u.Perfil IN ('coordinador', 'colaborador') AND u.Estado <> 'inactivo'
  WHERE u.Id IS NULL;
  IF v_Invalidos > 0 THEN
    RETURN 2;
  END IF;

  DELETE FROM WorkspaceMiembro WHERE WorkspaceId = v_Id;
  INSERT INTO WorkspaceMiembro (WorkspaceId, UsuarioId)
  SELECT DISTINCT v_Id, u.Id
  FROM jsonb_array_elements_text(p_Usuarios::jsonb) AS j(UsuarioGuid)
  JOIN Usuario u ON u.Guid::text = lower(j.UsuarioGuid) AND u.ClienteId = p_ClienteId;
  RETURN 1;
END;
$$;

-- ===== wks_consultarArbol =====
-- Árbol visible del usuario: 4 cursores en orden (workspaces, espacios, colecciones, páginas); VeTodo = todo el cliente.
CREATE OR REPLACE FUNCTION wks_consultarArbol(
  p_ClienteId bigint,
  p_UsuarioId bigint,
  p_VeTodo boolean)
RETURNS SETOF refcursor
LANGUAGE plpgsql
AS $$
DECLARE
  c1 refcursor;
  c2 refcursor;
  c3 refcursor;
  c4 refcursor;
BEGIN
  OPEN c1 FOR
  SELECT w.Guid, w.Nombre, w.Descripcion
  FROM Workspace w
  WHERE w.ClienteId = p_ClienteId AND w.FechaEliminacion IS NULL
    AND (p_VeTodo OR EXISTS (SELECT 1 FROM WorkspaceMiembro m WHERE m.WorkspaceId = w.Id AND m.UsuarioId = p_UsuarioId))
  ORDER BY w.Posicion, w.Id;
  RETURN NEXT c1;

  OPEN c2 FOR
  SELECT w.Guid AS WorkspaceGuid, e.Guid, e.Nombre, e.Descripcion
  FROM Espacio e JOIN Workspace w ON w.Id = e.WorkspaceId
  WHERE e.ClienteId = p_ClienteId AND e.FechaEliminacion IS NULL
    AND w.ClienteId = p_ClienteId AND w.FechaEliminacion IS NULL
    AND (p_VeTodo OR EXISTS (SELECT 1 FROM WorkspaceMiembro m WHERE m.WorkspaceId = w.Id AND m.UsuarioId = p_UsuarioId))
  ORDER BY e.Posicion, e.Id;
  RETURN NEXT c2;

  OPEN c3 FOR
  SELECT e.Guid AS EspacioGuid, c.Guid, c.Nombre, c.Descripcion
  FROM Coleccion c JOIN Espacio e ON e.Id = c.EspacioId JOIN Workspace w ON w.Id = e.WorkspaceId
  WHERE c.ClienteId = p_ClienteId AND c.FechaEliminacion IS NULL
    AND e.FechaEliminacion IS NULL AND w.ClienteId = p_ClienteId AND w.FechaEliminacion IS NULL
    AND (p_VeTodo OR EXISTS (SELECT 1 FROM WorkspaceMiembro m WHERE m.WorkspaceId = w.Id AND m.UsuarioId = p_UsuarioId))
  ORDER BY c.Posicion, c.Id;
  RETURN NEXT c3;

  OPEN c4 FOR
  SELECT c.Guid AS ColeccionGuid, pp.Guid AS PaginaPadreGuid, p.Guid, p.Titulo
  FROM Pagina p
  JOIN Coleccion c ON c.Id = p.ColeccionId
  JOIN Workspace w ON w.Id = p.WorkspaceId
  LEFT JOIN Pagina pp ON pp.Id = p.PaginaPadreId
  WHERE p.ClienteId = p_ClienteId AND p.FechaEliminacion IS NULL
    AND w.ClienteId = p_ClienteId AND w.FechaEliminacion IS NULL
    AND (p_VeTodo OR EXISTS (SELECT 1 FROM WorkspaceMiembro m WHERE m.WorkspaceId = w.Id AND m.UsuarioId = p_UsuarioId))
  ORDER BY p.Posicion, p.Id;
  RETURN NEXT c4;
END;
$$;

-- ===== wks_editar =====
-- Edita un workspace y opcionalmente lo mueve a p_Posicion (0-based). Resultado 0 no existe o fuera de alcance, 1 ok.
-- Bloquea la fila Cliente (como wks_insertar) y luego el workspace para serializar las posiciones.
CREATE OR REPLACE FUNCTION wks_editar(
  p_ClienteId bigint,
  p_UsuarioId bigint,
  p_VeTodo boolean,
  p_Guid uuid,
  p_Nombre text,
  p_Slug text,
  p_Descripcion text,
  p_Posicion integer)
RETURNS integer
LANGUAGE plpgsql
AS $$
DECLARE
  v_Id bigint;
  v_Otros integer := 0;
  v_Pos integer := 0;
BEGIN
  SELECT w.Id INTO v_Id FROM Workspace w
  WHERE w.ClienteId = p_ClienteId AND w.Guid = p_Guid AND w.FechaEliminacion IS NULL
    AND (p_VeTodo OR EXISTS (SELECT 1 FROM WorkspaceMiembro m WHERE m.WorkspaceId = w.Id AND m.UsuarioId = p_UsuarioId));
  IF v_Id IS NULL THEN
    RETURN 0;
  END IF;

  PERFORM 1 FROM Cliente cl WHERE cl.Id = p_ClienteId FOR UPDATE;
  SELECT w.Id INTO v_Id FROM Workspace w WHERE w.Id = v_Id AND w.FechaEliminacion IS NULL FOR UPDATE;
  IF v_Id IS NULL THEN
    RETURN 0;
  END IF;

  UPDATE Workspace SET Nombre = p_Nombre, Slug = p_Slug, Descripcion = p_Descripcion, FechaActualizacion = utc_ahora()
  WHERE Id = v_Id;
  IF p_Posicion IS NOT NULL THEN
    SELECT count(*)::int INTO v_Otros FROM Workspace w
    WHERE w.ClienteId = p_ClienteId AND w.FechaEliminacion IS NULL AND w.Id <> v_Id;
    v_Pos := LEAST(GREATEST(p_Posicion, 0), v_Otros);
    UPDATE Workspace t
    SET Posicion = o.Rn + CASE WHEN o.Rn >= v_Pos THEN 1 ELSE 0 END
    FROM (SELECT w.Id, (ROW_NUMBER() OVER (ORDER BY w.Posicion, w.Id) - 1)::int AS Rn FROM Workspace w
          WHERE w.ClienteId = p_ClienteId AND w.FechaEliminacion IS NULL AND w.Id <> v_Id) o
    WHERE o.Id = t.Id;
    UPDATE Workspace SET Posicion = v_Pos WHERE Id = v_Id;
  END IF;
  RETURN 1;
END;
$$;

-- ===== wks_eliminar =====
-- Borrado lógico de un workspace y de todo lo que cuelga (espacios, colecciones, páginas). Resultado 0 no existe o fuera de alcance, 1 ok.
CREATE OR REPLACE FUNCTION wks_eliminar(
  p_ClienteId bigint,
  p_UsuarioId bigint,
  p_VeTodo boolean,
  p_Guid uuid)
RETURNS integer
LANGUAGE plpgsql
AS $$
DECLARE
  v_Id bigint;
  v_Ahora timestamp := utc_ahora();
BEGIN
  SELECT w.Id INTO v_Id FROM Workspace w
  WHERE w.ClienteId = p_ClienteId AND w.Guid = p_Guid AND w.FechaEliminacion IS NULL
    AND (p_VeTodo OR EXISTS (SELECT 1 FROM WorkspaceMiembro m WHERE m.WorkspaceId = w.Id AND m.UsuarioId = p_UsuarioId))
  FOR UPDATE OF w;
  IF v_Id IS NULL THEN
    RETURN 0;
  END IF;

  UPDATE Pagina SET FechaEliminacion = v_Ahora WHERE WorkspaceId = v_Id AND FechaEliminacion IS NULL;
  UPDATE Coleccion c SET FechaEliminacion = v_Ahora
  FROM Espacio e
  WHERE e.Id = c.EspacioId AND e.WorkspaceId = v_Id AND c.FechaEliminacion IS NULL;
  UPDATE Espacio SET FechaEliminacion = v_Ahora WHERE WorkspaceId = v_Id AND FechaEliminacion IS NULL;
  UPDATE Workspace SET FechaEliminacion = v_Ahora WHERE Id = v_Id;
  RETURN 1;
END;
$$;

-- ===== wks_insertar =====
-- Crea un workspace al final del cliente. Resultado 1 ok (devuelve Guid). Bloquea la fila Cliente para serializar las posiciones.
CREATE OR REPLACE FUNCTION wks_insertar(
  p_ClienteId bigint,
  p_UsuarioId bigint,
  p_Nombre text,
  p_Slug text,
  p_Descripcion text)
RETURNS TABLE (Resultado integer, Guid uuid)
LANGUAGE plpgsql
AS $$
#variable_conflict use_column
DECLARE
  v_Id bigint;
BEGIN
  PERFORM 1 FROM Cliente cl WHERE cl.Id = p_ClienteId FOR UPDATE;
  INSERT INTO Workspace (ClienteId, Nombre, Slug, Descripcion, Posicion, CreadoPor)
  SELECT p_ClienteId, p_Nombre, p_Slug, p_Descripcion, COALESCE(MAX(w.Posicion), -1) + 1, p_UsuarioId
  FROM Workspace w WHERE w.ClienteId = p_ClienteId AND w.FechaEliminacion IS NULL
  RETURNING Id INTO v_Id;
  RETURN QUERY SELECT 1, w.Guid FROM Workspace w WHERE w.Id = v_Id;
END;
$$;

-- REVERSIÓN (borra las 44 funciones; las tablas quedan):
-- DO $$
-- DECLARE f regprocedure;
-- BEGIN
--   FOR f IN SELECT p.oid::regprocedure FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
--            WHERE n.nspname = current_schema() AND p.proname IN ('adj_consultarporguid', 'adj_consultarporpagina', 'adj_eliminar', 'adj_insertar', 'cli_consultar', 'cli_consultaroperando', 'cli_consultarporguid', 'cli_editar', 'cli_insertarconadmin', 'col_editar', 'col_eliminar', 'col_insertar', 'esp_editar', 'esp_eliminar', 'esp_insertar', 'eti_consultar', 'pag_consultarbusqueda', 'pag_consultarporguid', 'pag_consultarrecientes', 'pag_editar', 'pag_editarmetadata', 'pag_eliminar', 'pag_insertar', 'pco_consultar', 'pco_editar', 'usu_consultar', 'usu_consultarporcorreo', 'usu_consultarporguid', 'usu_consultarresponsables', 'usu_editaraceptarinvitacion', 'usu_editarcontrasena', 'usu_editarintentofallido', 'usu_editarloginexitoso', 'usu_editarperfilestado', 'usu_editarreenviarinvitacion', 'usu_insertarinvitado', 'uto_editarinvalidarpendientes', 'uto_insertar', 'wkm_consultar', 'wkm_editar', 'wks_consultararbol', 'wks_editar', 'wks_eliminar', 'wks_insertar')
--   LOOP
--     EXECUTE 'DROP FUNCTION ' || f;
--   END LOOP;
-- END $$;
