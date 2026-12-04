-- Cierra la base a la API REST de Supabase (PostgREST). Supabase publica el esquema public con
-- los roles anon y authenticated (su llave "anon" es pública): sin esto, cualquiera con la URL
-- del proyecto podría leer tablas o llamar funciones como usu_consultarPorCorreo.
-- DataHub no usa esa API: la única entrada es la API .NET, que se conecta como dueño de las tablas.
-- En un PostgreSQL normal (local, pruebas) los roles de Supabase no existen y solo aplica RLS,
-- que no afecta al dueño de las tablas.
-- Re-ejecutable.

-- 1. RLS activo y sin políticas: ningún rol que no sea el dueño ve filas.
ALTER TABLE Cliente          ENABLE ROW LEVEL SECURITY;
ALTER TABLE Usuario          ENABLE ROW LEVEL SECURITY;
ALTER TABLE UsuarioToken     ENABLE ROW LEVEL SECURITY;
ALTER TABLE Workspace        ENABLE ROW LEVEL SECURITY;
ALTER TABLE WorkspaceMiembro ENABLE ROW LEVEL SECURITY;
ALTER TABLE Espacio          ENABLE ROW LEVEL SECURITY;
ALTER TABLE Coleccion        ENABLE ROW LEVEL SECURITY;
ALTER TABLE Pagina           ENABLE ROW LEVEL SECURITY;
ALTER TABLE PaginaContenido  ENABLE ROW LEVEL SECURITY;
ALTER TABLE Etiqueta         ENABLE ROW LEVEL SECURITY;
ALTER TABLE PaginaEtiqueta   ENABLE ROW LEVEL SECURITY;
ALTER TABLE Adjunto          ENABLE ROW LEVEL SECURITY;

-- 2. Las funciones solo las ejecuta su dueño (por defecto PostgreSQL da EXECUTE a PUBLIC).
REVOKE EXECUTE ON ALL FUNCTIONS IN SCHEMA public FROM PUBLIC;
ALTER DEFAULT PRIVILEGES IN SCHEMA public REVOKE EXECUTE ON FUNCTIONS FROM PUBLIC;

-- 3. En Supabase: quitar a anon y authenticated todo permiso sobre lo de DataHub, también para
--    lo que se cree después.
DO $$
DECLARE r text;
BEGIN
  FOREACH r IN ARRAY ARRAY['anon', 'authenticated'] LOOP
    IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = r) THEN
      EXECUTE format('REVOKE ALL ON ALL TABLES IN SCHEMA public FROM %I', r);
      EXECUTE format('REVOKE ALL ON ALL SEQUENCES IN SCHEMA public FROM %I', r);
      EXECUTE format('REVOKE ALL ON ALL FUNCTIONS IN SCHEMA public FROM %I', r);
      EXECUTE format('ALTER DEFAULT PRIVILEGES IN SCHEMA public REVOKE ALL ON TABLES FROM %I', r);
      EXECUTE format('ALTER DEFAULT PRIVILEGES IN SCHEMA public REVOKE ALL ON SEQUENCES FROM %I', r);
      EXECUTE format('ALTER DEFAULT PRIVILEGES IN SCHEMA public REVOKE ALL ON FUNCTIONS FROM %I', r);
    END IF;
  END LOOP;
END $$;

-- REVERSIÓN (vuelve a los permisos por defecto; en Supabase deja otra vez expuesto public):
-- ALTER TABLE Cliente DISABLE ROW LEVEL SECURITY;  -- y así con las otras 11 tablas
-- GRANT EXECUTE ON ALL FUNCTIONS IN SCHEMA public TO PUBLIC;
-- ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT EXECUTE ON FUNCTIONS TO PUBLIC;
-- (Supabase) GRANT ALL ON ALL TABLES, SEQUENCES, FUNCTIONS IN SCHEMA public TO anon, authenticated;
