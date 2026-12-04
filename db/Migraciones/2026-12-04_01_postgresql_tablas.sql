-- PostgreSQL 15+: estructura base de DataHub (equivale a las migraciones MySQL hasta 2026-11-20,
-- que quedan como historial en db/mysql/). Se ejecuta conectado a la base de DataHub.
-- Identificadores sin comillas: PostgreSQL los guarda en minúsculas (Cliente -> cliente) y
-- Dapper los asocia a las propiedades sin distinguir mayúsculas.

-- Comparar sin tildes ni mayúsculas, como utf8mb4_0900_ai_ci ("Café" = "cafe").
-- Nota: una collation no determinista no admite LIKE en PostgreSQL 15; las funciones no usan LIKE.
DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_collation WHERE collname = 'ci_ai') THEN
    CREATE COLLATION ci_ai (provider = icu, locale = 'und-u-ks-level1', deterministic = false);
  END IF;
END $$;

-- Quitar tildes para la búsqueda de texto. unaccent no es IMMUTABLE: el envoltorio permite
-- usarlo en índices (el diccionario no cambia en tiempo de ejecución).
-- Supabase guarda las extensiones en el esquema "extensions"; un PostgreSQL normal, en public.
-- El envoltorio se crea apuntando al esquema donde quedó (o ya estaba) unaccent.
DO $$
DECLARE esquema text;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_extension WHERE extname = 'unaccent') THEN
    IF EXISTS (SELECT 1 FROM pg_namespace WHERE nspname = 'extensions') THEN
      CREATE EXTENSION unaccent WITH SCHEMA extensions;
    ELSE
      CREATE EXTENSION unaccent;
    END IF;
  END IF;
  SELECT n.nspname INTO esquema
  FROM pg_extension e JOIN pg_namespace n ON n.oid = e.extnamespace
  WHERE e.extname = 'unaccent';
  EXECUTE format(
    'CREATE OR REPLACE FUNCTION f_sin_tildes(texto text) RETURNS text '
    'LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT '
    'AS %L', format('SELECT %1$I.unaccent(%2$L::regdictionary, texto)', esquema, quote_ident(esquema) || '.unaccent'));
END $$;

-- Hora UTC sin zona, como UTC_TIMESTAMP() de MySQL (las columnas son timestamp sin zona).
CREATE OR REPLACE FUNCTION utc_ahora() RETURNS timestamp
LANGUAGE sql STABLE PARALLEL SAFE
AS $$ SELECT (now() AT TIME ZONE 'utc')::timestamp(0) $$;

CREATE TABLE IF NOT EXISTS Cliente (
  Id                 bigint       GENERATED ALWAYS AS IDENTITY,
  Guid               uuid         NOT NULL DEFAULT gen_random_uuid(),
  Nombre             varchar(150) COLLATE ci_ai NOT NULL,
  Slug               varchar(100) COLLATE ci_ai NOT NULL,
  Activo             boolean      NOT NULL DEFAULT true,
  FechaCreacion      timestamp    NOT NULL DEFAULT utc_ahora(),
  FechaActualizacion timestamp    NOT NULL DEFAULT utc_ahora(),
  CONSTRAINT PK_Cliente PRIMARY KEY (Id),
  CONSTRAINT UQ_Cliente_Guid UNIQUE (Guid),
  CONSTRAINT UQ_Cliente_Slug UNIQUE (Slug),
  CONSTRAINT UQ_Cliente_Nombre UNIQUE (Nombre)
);

CREATE TABLE IF NOT EXISTS Usuario (
  Id                 bigint       GENERATED ALWAYS AS IDENTITY,
  Guid               uuid         NOT NULL DEFAULT gen_random_uuid(),
  ClienteId          bigint       NULL,
  Correo             varchar(254) COLLATE ci_ai NOT NULL,
  Nombre             varchar(150) COLLATE ci_ai NOT NULL,
  ContrasenaHash     varchar(255) NULL,
  Perfil             varchar(20)  NOT NULL,
  Estado             varchar(20)  NOT NULL DEFAULT 'invitado',
  IntentosFallidos   smallint     NOT NULL DEFAULT 0,
  BloqueadoHasta     timestamp    NULL,
  FechaCreacion      timestamp    NOT NULL DEFAULT utc_ahora(),
  FechaActualizacion timestamp    NOT NULL DEFAULT utc_ahora(),
  CONSTRAINT PK_Usuario PRIMARY KEY (Id),
  CONSTRAINT UQ_Usuario_Guid UNIQUE (Guid),
  CONSTRAINT UQ_Usuario_Correo UNIQUE (Correo),
  CONSTRAINT FK_Usuario_Cliente FOREIGN KEY (ClienteId) REFERENCES Cliente (Id),
  CONSTRAINT CK_Usuario_Perfil CHECK (Perfil IN ('super_admin', 'admin', 'coordinador', 'colaborador')),
  CONSTRAINT CK_Usuario_Estado CHECK (Estado IN ('invitado', 'activo', 'inactivo')),
  CONSTRAINT CK_Usuario_SuperAdminSinCliente CHECK ((Perfil = 'super_admin') = (ClienteId IS NULL))
);
CREATE INDEX IF NOT EXISTS IX_Usuario_ClienteId ON Usuario (ClienteId);

CREATE TABLE IF NOT EXISTS UsuarioToken (
  Id              bigint      GENERATED ALWAYS AS IDENTITY,
  UsuarioId       bigint      NOT NULL,
  Tipo            varchar(20) NOT NULL,
  TokenHash       char(64)    NOT NULL,
  FechaExpiracion timestamp   NOT NULL,
  FechaUso        timestamp   NULL,
  FechaCreacion   timestamp   NOT NULL DEFAULT utc_ahora(),
  CONSTRAINT PK_UsuarioToken PRIMARY KEY (Id),
  CONSTRAINT UQ_UsuarioToken_TokenHash UNIQUE (TokenHash),
  CONSTRAINT FK_UsuarioToken_Usuario FOREIGN KEY (UsuarioId) REFERENCES Usuario (Id),
  CONSTRAINT CK_UsuarioToken_Tipo CHECK (Tipo IN ('invitacion', 'reset'))
);
CREATE INDEX IF NOT EXISTS IX_UsuarioToken_UsuarioId ON UsuarioToken (UsuarioId);

CREATE TABLE IF NOT EXISTS Workspace (
  Id                 bigint       GENERATED ALWAYS AS IDENTITY,
  Guid               uuid         NOT NULL DEFAULT gen_random_uuid(),
  ClienteId          bigint       NOT NULL,
  Nombre             varchar(150) COLLATE ci_ai NOT NULL,
  Slug               varchar(200) COLLATE ci_ai NOT NULL,
  Descripcion        varchar(500) NULL,
  Posicion           integer      NOT NULL DEFAULT 0,
  CreadoPor          bigint       NOT NULL,
  FechaCreacion      timestamp    NOT NULL DEFAULT utc_ahora(),
  FechaActualizacion timestamp    NOT NULL DEFAULT utc_ahora(),
  FechaEliminacion   timestamp    NULL,
  CONSTRAINT PK_Workspace PRIMARY KEY (Id),
  CONSTRAINT UQ_Workspace_Guid UNIQUE (Guid),
  CONSTRAINT FK_Workspace_Cliente FOREIGN KEY (ClienteId) REFERENCES Cliente (Id),
  CONSTRAINT FK_Workspace_CreadoPor FOREIGN KEY (CreadoPor) REFERENCES Usuario (Id)
);
CREATE INDEX IF NOT EXISTS IX_Workspace_ClienteId_FechaEliminacion ON Workspace (ClienteId, FechaEliminacion);

CREATE TABLE IF NOT EXISTS WorkspaceMiembro (
  WorkspaceId   bigint    NOT NULL,
  UsuarioId     bigint    NOT NULL,
  FechaCreacion timestamp NOT NULL DEFAULT utc_ahora(),
  CONSTRAINT PK_WorkspaceMiembro PRIMARY KEY (WorkspaceId, UsuarioId),
  CONSTRAINT FK_WorkspaceMiembro_Workspace FOREIGN KEY (WorkspaceId) REFERENCES Workspace (Id),
  CONSTRAINT FK_WorkspaceMiembro_Usuario FOREIGN KEY (UsuarioId) REFERENCES Usuario (Id)
);
CREATE INDEX IF NOT EXISTS IX_WorkspaceMiembro_UsuarioId ON WorkspaceMiembro (UsuarioId);

CREATE TABLE IF NOT EXISTS Espacio (
  Id                 bigint       GENERATED ALWAYS AS IDENTITY,
  Guid               uuid         NOT NULL DEFAULT gen_random_uuid(),
  ClienteId          bigint       NOT NULL,
  WorkspaceId        bigint       NOT NULL,
  Nombre             varchar(150) COLLATE ci_ai NOT NULL,
  Slug               varchar(200) COLLATE ci_ai NOT NULL,
  Descripcion        varchar(500) NULL,
  Posicion           integer      NOT NULL DEFAULT 0,
  CreadoPor          bigint       NOT NULL,
  FechaCreacion      timestamp    NOT NULL DEFAULT utc_ahora(),
  FechaActualizacion timestamp    NOT NULL DEFAULT utc_ahora(),
  FechaEliminacion   timestamp    NULL,
  CONSTRAINT PK_Espacio PRIMARY KEY (Id),
  CONSTRAINT UQ_Espacio_Guid UNIQUE (Guid),
  CONSTRAINT FK_Espacio_Cliente FOREIGN KEY (ClienteId) REFERENCES Cliente (Id),
  CONSTRAINT FK_Espacio_Workspace FOREIGN KEY (WorkspaceId) REFERENCES Workspace (Id),
  CONSTRAINT FK_Espacio_CreadoPor FOREIGN KEY (CreadoPor) REFERENCES Usuario (Id)
);
CREATE INDEX IF NOT EXISTS IX_Espacio_ClienteId_FechaEliminacion ON Espacio (ClienteId, FechaEliminacion);
CREATE INDEX IF NOT EXISTS IX_Espacio_WorkspaceId ON Espacio (WorkspaceId);

CREATE TABLE IF NOT EXISTS Coleccion (
  Id                 bigint       GENERATED ALWAYS AS IDENTITY,
  Guid               uuid         NOT NULL DEFAULT gen_random_uuid(),
  ClienteId          bigint       NOT NULL,
  EspacioId          bigint       NOT NULL,
  Nombre             varchar(150) COLLATE ci_ai NOT NULL,
  Slug               varchar(200) COLLATE ci_ai NOT NULL,
  Descripcion        varchar(500) NULL,
  Posicion           integer      NOT NULL DEFAULT 0,
  CreadoPor          bigint       NOT NULL,
  FechaCreacion      timestamp    NOT NULL DEFAULT utc_ahora(),
  FechaActualizacion timestamp    NOT NULL DEFAULT utc_ahora(),
  FechaEliminacion   timestamp    NULL,
  CONSTRAINT PK_Coleccion PRIMARY KEY (Id),
  CONSTRAINT UQ_Coleccion_Guid UNIQUE (Guid),
  CONSTRAINT FK_Coleccion_Cliente FOREIGN KEY (ClienteId) REFERENCES Cliente (Id),
  CONSTRAINT FK_Coleccion_Espacio FOREIGN KEY (EspacioId) REFERENCES Espacio (Id),
  CONSTRAINT FK_Coleccion_CreadoPor FOREIGN KEY (CreadoPor) REFERENCES Usuario (Id)
);
CREATE INDEX IF NOT EXISTS IX_Coleccion_ClienteId_FechaEliminacion ON Coleccion (ClienteId, FechaEliminacion);
CREATE INDEX IF NOT EXISTS IX_Coleccion_EspacioId ON Coleccion (EspacioId);

CREATE TABLE IF NOT EXISTS Pagina (
  Id                 bigint       GENERATED ALWAYS AS IDENTITY,
  Guid               uuid         NOT NULL DEFAULT gen_random_uuid(),
  ClienteId          bigint       NOT NULL,
  WorkspaceId        bigint       NOT NULL,
  ColeccionId        bigint       NOT NULL,
  PaginaPadreId      bigint       NULL,
  Titulo             varchar(200) COLLATE ci_ai NOT NULL,
  Slug               varchar(200) COLLATE ci_ai NOT NULL,
  TipoDocumento      varchar(20)  NOT NULL DEFAULT 'general',
  Estado             varchar(20)  NOT NULL DEFAULT 'borrador',
  ResponsableId      bigint       NULL,
  FechaRevision      date         NULL,
  Posicion           integer      NOT NULL DEFAULT 0,
  CreadoPor          bigint       NOT NULL,
  ActualizadoPor     bigint       NOT NULL,
  FechaCreacion      timestamp    NOT NULL DEFAULT utc_ahora(),
  FechaActualizacion timestamp    NOT NULL DEFAULT utc_ahora(),
  FechaEliminacion   timestamp    NULL,
  CONSTRAINT PK_Pagina PRIMARY KEY (Id),
  CONSTRAINT UQ_Pagina_Guid UNIQUE (Guid),
  CONSTRAINT FK_Pagina_Cliente FOREIGN KEY (ClienteId) REFERENCES Cliente (Id),
  CONSTRAINT FK_Pagina_Workspace FOREIGN KEY (WorkspaceId) REFERENCES Workspace (Id),
  CONSTRAINT FK_Pagina_Coleccion FOREIGN KEY (ColeccionId) REFERENCES Coleccion (Id),
  CONSTRAINT FK_Pagina_PaginaPadre FOREIGN KEY (PaginaPadreId) REFERENCES Pagina (Id),
  CONSTRAINT FK_Pagina_Responsable FOREIGN KEY (ResponsableId) REFERENCES Usuario (Id),
  CONSTRAINT FK_Pagina_CreadoPor FOREIGN KEY (CreadoPor) REFERENCES Usuario (Id),
  CONSTRAINT FK_Pagina_ActualizadoPor FOREIGN KEY (ActualizadoPor) REFERENCES Usuario (Id),
  CONSTRAINT CK_Pagina_TipoDocumento CHECK (TipoDocumento IN
    ('general', 'adr', 'api', 'runbook', 'arquitectura', 'onboarding', 'guia', 'procedimiento', 'manual', 'acta')),
  CONSTRAINT CK_Pagina_Estado CHECK (Estado IN ('borrador', 'en_revision', 'aprobado', 'archivado'))
);
CREATE INDEX IF NOT EXISTS IX_Pagina_ClienteId_FechaEliminacion ON Pagina (ClienteId, FechaEliminacion);
CREATE INDEX IF NOT EXISTS IX_Pagina_WorkspaceId ON Pagina (WorkspaceId);
CREATE INDEX IF NOT EXISTS IX_Pagina_ColeccionId_PaginaPadreId ON Pagina (ColeccionId, PaginaPadreId);
CREATE INDEX IF NOT EXISTS IX_Pagina_PaginaPadreId ON Pagina (PaginaPadreId);
-- Búsqueda (equivale a FULLTEXT de InnoDB): sin tildes, sin raíces, por prefijo.
CREATE INDEX IF NOT EXISTS FT_Pagina_Titulo ON Pagina
  USING gin (to_tsvector('simple'::regconfig, f_sin_tildes(Titulo::text)));

CREATE TABLE IF NOT EXISTS PaginaContenido (
  PaginaId           bigint    NOT NULL,
  ContenidoJson      jsonb     NOT NULL,
  TextoPlano         text      NOT NULL,
  VersionContenido   integer   NOT NULL,
  FechaActualizacion timestamp NOT NULL DEFAULT utc_ahora(),
  CONSTRAINT PK_PaginaContenido PRIMARY KEY (PaginaId),
  CONSTRAINT FK_PaginaContenido_Pagina FOREIGN KEY (PaginaId) REFERENCES Pagina (Id),
  CONSTRAINT CK_PaginaContenido_Version CHECK (VersionContenido >= 0)
);
CREATE INDEX IF NOT EXISTS FT_PaginaContenido_TextoPlano ON PaginaContenido
  USING gin (to_tsvector('simple'::regconfig, f_sin_tildes(TextoPlano)));

CREATE TABLE IF NOT EXISTS Etiqueta (
  Id            bigint      GENERATED ALWAYS AS IDENTITY,
  Guid          uuid        NOT NULL DEFAULT gen_random_uuid(),
  ClienteId     bigint      NOT NULL,
  Nombre        varchar(50) COLLATE ci_ai NOT NULL,
  FechaCreacion timestamp   NOT NULL DEFAULT utc_ahora(),
  CONSTRAINT PK_Etiqueta PRIMARY KEY (Id),
  CONSTRAINT UQ_Etiqueta_Guid UNIQUE (Guid),
  CONSTRAINT UQ_Etiqueta_ClienteId_Nombre UNIQUE (ClienteId, Nombre),
  CONSTRAINT FK_Etiqueta_Cliente FOREIGN KEY (ClienteId) REFERENCES Cliente (Id)
);

CREATE TABLE IF NOT EXISTS PaginaEtiqueta (
  PaginaId   bigint NOT NULL,
  EtiquetaId bigint NOT NULL,
  CONSTRAINT PK_PaginaEtiqueta PRIMARY KEY (PaginaId, EtiquetaId),
  CONSTRAINT FK_PaginaEtiqueta_Pagina FOREIGN KEY (PaginaId) REFERENCES Pagina (Id),
  CONSTRAINT FK_PaginaEtiqueta_Etiqueta FOREIGN KEY (EtiquetaId) REFERENCES Etiqueta (Id)
);
CREATE INDEX IF NOT EXISTS IX_PaginaEtiqueta_EtiquetaId ON PaginaEtiqueta (EtiquetaId);

CREATE TABLE IF NOT EXISTS Adjunto (
  Id               bigint       GENERATED ALWAYS AS IDENTITY,
  Guid             uuid         NOT NULL DEFAULT gen_random_uuid(),
  ClienteId        bigint       NOT NULL,
  PaginaId         bigint       NOT NULL,
  NombreOriginal   varchar(255) NOT NULL,
  RutaBlob         varchar(400) NOT NULL,
  TipoMime         varchar(150) NOT NULL,
  TamanoBytes      bigint       NOT NULL,
  SubidoPor        bigint       NOT NULL,
  FechaCreacion    timestamp    NOT NULL DEFAULT utc_ahora(),
  FechaEliminacion timestamp    NULL,
  CONSTRAINT PK_Adjunto PRIMARY KEY (Id),
  CONSTRAINT UQ_Adjunto_Guid UNIQUE (Guid),
  CONSTRAINT FK_Adjunto_Cliente FOREIGN KEY (ClienteId) REFERENCES Cliente (Id),
  CONSTRAINT FK_Adjunto_Pagina FOREIGN KEY (PaginaId) REFERENCES Pagina (Id),
  CONSTRAINT FK_Adjunto_SubidoPor FOREIGN KEY (SubidoPor) REFERENCES Usuario (Id),
  CONSTRAINT CK_Adjunto_TamanoBytes CHECK (TamanoBytes >= 0)
);
CREATE INDEX IF NOT EXISTS IX_Adjunto_ClienteId_FechaEliminacion ON Adjunto (ClienteId, FechaEliminacion);
CREATE INDEX IF NOT EXISTS IX_Adjunto_PaginaId ON Adjunto (PaginaId);

-- REVERSIÓN (borra toda la estructura de DataHub; solo en una base sin datos que conservar):
-- DROP TABLE IF EXISTS Adjunto, PaginaEtiqueta, Etiqueta, PaginaContenido, Pagina, Coleccion,
--   Espacio, WorkspaceMiembro, Workspace, UsuarioToken, Usuario, Cliente;
-- DROP FUNCTION IF EXISTS utc_ahora(), f_sin_tildes(text);
-- DROP EXTENSION IF EXISTS unaccent;
-- DROP COLLATION IF EXISTS ci_ai;
