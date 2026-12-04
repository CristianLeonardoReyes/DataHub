-- SOLO DESARROLLO / PRUEBAS (no es migración). Nunca ejecutar en producción.
-- Datos de prueba para revisar Acceso, Clientes y Usuarios.
-- Todo queda marcado: clientes con slug "prueba-*" y correos "@prueba.test".
-- Es re-ejecutable: no duplica filas que ya existan.
--
-- Contraseña de TODOS los usuarios activos de prueba: Prueba2026!
-- (hash verificado con el PasswordHasher de ASP.NET Core que usa la API)

INSERT INTO Cliente (Nombre, Slug, Activo) VALUES
  ('Cooperativa Cafetera del Sur (prueba)', 'prueba-coopsur', true),
  ('Transportes Ruta 45 (prueba)', 'prueba-ruta45', true),
  ('Clínica Los Andes (prueba, inactivo)', 'prueba-clinica', false)
ON CONFLICT DO NOTHING;

INSERT INTO Usuario (ClienteId, Correo, Nombre, ContrasenaHash, Perfil, Estado)
SELECT c.Id, d.Correo, d.Nombre,
       CASE WHEN d.Estado = 'invitado' THEN NULL
            ELSE 'AQAAAAIAAYagAAAAEOamxfl0C1T1Zv2AsDmKME4K8kuBxaexo/tf0xSvfcyrOY/wbtOxtLDxyRdmE0GDzg==' END,
       d.Perfil, d.Estado
FROM (VALUES
  (NULL,             'superadmin@prueba.test',          'Super admin de prueba', 'super_admin', 'activo'),
  ('prueba-coopsur', 'admin.coopsur@prueba.test',       'Hernán Cifuentes',      'admin',       'activo'),
  ('prueba-coopsur', 'coordinador.coopsur@prueba.test', 'Sofía Herrera',         'coordinador', 'activo'),
  ('prueba-coopsur', 'colaborador.coopsur@prueba.test', 'Paula Ríos',            'colaborador', 'activo'),
  ('prueba-coopsur', 'inactivo.coopsur@prueba.test',    'Mateo Gil',             'colaborador', 'inactivo'),
  ('prueba-coopsur', 'invitado.coopsur@prueba.test',    'Pendiente',             'colaborador', 'invitado'),
  ('prueba-ruta45',  'admin.ruta45@prueba.test',        'Óscar Molina',          'admin',       'activo'),
  ('prueba-ruta45',  'colaborador.ruta45@prueba.test',  'Camila Torres',         'colaborador', 'activo'),
  ('prueba-clinica', 'admin.clinica@prueba.test',       'Lucía Prieto',          'admin',       'activo')
) AS d (Slug, Correo, Nombre, Perfil, Estado)
LEFT JOIN Cliente c ON c.Slug = d.Slug
ON CONFLICT DO NOTHING;

-- Resumen de lo que quedó
SELECT c.Nombre AS Cliente, CASE WHEN c.Activo THEN 'activo' ELSE 'inactivo' END AS EstadoCliente,
       u.Correo, u.Perfil, u.Estado
FROM Usuario u
LEFT JOIN Cliente c ON c.Id = u.ClienteId
WHERE u.Correo LIKE '%@prueba.test' COLLATE "default"
ORDER BY c.Nombre NULLS FIRST, u.Correo;

-- REVERSIÓN (borra solo los datos de prueba):
-- DELETE FROM UsuarioToken WHERE UsuarioId IN (SELECT Id FROM Usuario WHERE Correo::text LIKE '%@prueba.test');
-- DELETE FROM Usuario WHERE Correo::text LIKE '%@prueba.test';
-- DELETE FROM Cliente c WHERE c.Slug::text LIKE 'prueba-%' AND NOT EXISTS (SELECT 1 FROM Usuario u WHERE u.ClienteId = c.Id);
