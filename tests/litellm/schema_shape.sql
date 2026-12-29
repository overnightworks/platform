-- The shape of LiteLLM's database: a digest over table, column, type and nullability of every table of schema public,
-- how many migrations are applied and the newest one. It reads the catalog and counts migrations, no row of an app, so
-- it also reads the live database: `mise run db:read litellm < tests/litellm/schema_shape.sql`.
SELECT (SELECT md5(string_agg(format('%s %s %s %s', c.relname, a.attname, format_type(a.atttypid, a.atttypmod), a.attnotnull),
    E'\n' ORDER BY c.relname COLLATE "C", a.attname COLLATE "C"))
  FROM pg_attribute a JOIN pg_class c ON c.oid = a.attrelid
  WHERE c.relnamespace = 'public'::regnamespace AND c.relkind = 'r' AND a.attnum > 0 AND NOT a.attisdropped) AS shape,
  count(*) AS applied_migrations, max(migration_name COLLATE "C") AS newest_migration
FROM "_prisma_migrations" WHERE finished_at IS NOT NULL AND rolled_back_at IS NULL;
