/* ============================================================================
   database-architect — PostgreSQL schema audit (read-only)

   Run on a LOCAL / DEV / STAGING copy only. Never on production.
   Reads catalog views and statistics only; writes nothing to your database.
   Creates temp tables (dropped at the end of the session).

   Requires PostgreSQL 12+.
   Run:  psql "<connection>" -f postgres-audit.sql
   Output: 1) summary  2) findings (check_id matches references/analysis-checklist.md)
           3) table inventory
   ============================================================================ */
\set ON_ERROR_STOP on
SET client_min_messages = warning;

/* ---- Parameters: adjust per project -------------------------------------- */
DROP TABLE IF EXISTS pg_temp.audit_params;
CREATE TEMP TABLE audit_params AS
SELECT 'tenant_id'::text  AS tenant_column,      -- tenant key ('' skips tenant checks); EF without snake_case: 'TenantId'
       'is_deleted'::text AS soft_delete_column, -- EF without snake_case: 'IsDeleted'
       40                 AS wide_table_columns,
       1000000::bigint    AS large_table_rows,
       ARRAY['public']::text[] AS schemas;       -- schemas to audit
/* -------------------------------------------------------------------------- */

DROP TABLE IF EXISTS pg_temp.findings;
CREATE TEMP TABLE findings (
    check_id    text NOT NULL,
    severity    text NOT NULL,   -- Critical, High, Medium, Low, Review, Info
    object_name text NOT NULL,
    detail      text NOT NULL
);

DROP TABLE IF EXISTS pg_temp.t;
CREATE TEMP TABLE t AS
SELECT c.oid AS relid, n.nspname AS schema_name, c.relname AS table_name,
       format('%I.%I', n.nspname, c.relname) AS full_name,
       GREATEST(c.reltuples, 0)::bigint AS est_rows,
       (SELECT count(*) FROM pg_attribute a WHERE a.attrelid = c.oid AND a.attnum > 0 AND NOT a.attisdropped) AS col_cnt
FROM pg_class c
JOIN pg_namespace n ON n.oid = c.relnamespace
WHERE c.relkind IN ('r', 'p')
  AND NOT c.relispartition
  AND n.nspname::text = ANY ((SELECT schemas FROM audit_params)::text[])
  AND c.relname NOT IN ('__EFMigrationsHistory', '__efmigrationshistory', 'schema_migrations',
                        'ar_internal_metadata', 'django_migrations', 'flyway_schema_history', '_prisma_migrations');

DROP TABLE IF EXISTS pg_temp.col;
CREATE TEMP TABLE col AS
SELECT t.relid, t.full_name, a.attnum, a.attname::text AS col_name,
       format_type(a.atttypid, a.atttypmod) AS type_full,
       ty.typname::text AS type_name, NOT a.attnotnull AS is_nullable
FROM t
JOIN pg_attribute a ON a.attrelid = t.relid AND a.attnum > 0 AND NOT a.attisdropped
JOIN pg_type ty ON ty.oid = a.atttypid;

/* ===== Integrity =========================================================== */

-- INT-01 table without primary key
INSERT INTO findings
SELECT 'INT-01', 'High', t.full_name, 'Table has no primary key.'
FROM t WHERE NOT EXISTS (SELECT 1 FROM pg_constraint k WHERE k.conrelid = t.relid AND k.contype = 'p');

-- INT-02 reference-looking column without a foreign key (tenant column handled by TEN-05)
INSERT INTO findings
SELECT 'INT-02', 'Review', col.full_name || '.' || quote_ident(col.col_name),
       'Name suggests a reference but no FOREIGN KEY exists. Add the FK, or document it as an external-system id.'
FROM col
WHERE (col.col_name ~ '[a-z0-9]Id$' OR col.col_name ~ '_id$')
  AND col.col_name NOT IN ('Id', 'id', (SELECT tenant_column FROM audit_params))
  AND col.type_name IN ('int2', 'int4', 'int8', 'uuid')
  AND NOT EXISTS (SELECT 1 FROM pg_constraint k
                  WHERE k.conrelid = col.relid AND k.contype = 'f' AND col.attnum = ANY (k.conkey));

-- INT-03 constraints not validated
INSERT INTO findings
SELECT 'INT-03', 'High', t.full_name || ' / ' || quote_ident(k.conname),
       'Constraint is NOT VALID: existing rows were never checked. Fix bad rows, then VALIDATE CONSTRAINT.'
FROM pg_constraint k JOIN t ON t.relid = k.conrelid
WHERE k.contype IN ('f', 'c') AND NOT k.convalidated;

-- INT-04 cascade deletes
INSERT INTO findings
SELECT 'INT-04', 'Review', t.full_name || ' / ' || quote_ident(k.conname),
       'ON DELETE CASCADE from ' || k.confrelid::regclass::text || '. Keep only if the child cannot exist without the parent.'
FROM pg_constraint k JOIN t ON t.relid = k.conrelid
WHERE k.contype = 'f' AND k.confdeltype = 'c';

-- INT-05 business-key-looking column without a unique index
INSERT INTO findings
SELECT 'INT-05', 'Review', col.full_name || '.' || quote_ident(col.col_name),
       'Looks like a business key but is not part of any unique index. Add a tenant-scoped unique index if values must be unique.'
FROM col
WHERE col.type_name IN ('varchar', 'text', 'bpchar', 'citext')
  AND (lower(col.col_name) IN ('email', 'code', 'slug', 'sku', 'username', 'user_name')
       OR col.col_name ~* '(code|invoice_?no|invoice_?number|receipt_?no|order_?no|order_?number|admission_?no|registration_?no)$')
  AND NOT EXISTS (SELECT 1 FROM pg_index i
                  WHERE i.indrelid = col.relid AND i.indisunique AND col.attnum = ANY (i.indkey::int2[]));

/* ===== Types =============================================================== */

-- TYP-01 float / real
INSERT INTO findings
SELECT 'TYP-01',
       CASE WHEN col.col_name ~* '(amount|price|total|fee|balance|cost|tax|discount|salary|fine|paid|due)' THEN 'High' ELSE 'Medium' END,
       col.full_name || '.' || quote_ident(col.col_name),
       'Type ' || col.type_full || ' is approximate; money and quantities need numeric.'
FROM col WHERE col.type_name IN ('float4', 'float8');

-- TYP-02 money
INSERT INTO findings
SELECT 'TYP-02', 'Medium', col.full_name || '.' || quote_ident(col.col_name),
       'Type money depends on lc_monetary: use numeric(18,2) (or numeric(19,4) for rates).'
FROM col WHERE col.type_name = 'money';

-- TYP-03 timestamp without time zone
INSERT INTO findings
SELECT 'TYP-03', 'Medium', col.full_name || '.' || quote_ident(col.col_name),
       'timestamp without time zone: use timestamptz for points in time (date for date-only values).'
FROM col WHERE col.type_name = 'timestamp';

-- TYP-04 unbounded text on values that are normally short
INSERT INTO findings
SELECT 'TYP-04', 'Low', col.full_name || '.' || quote_ident(col.col_name),
       col.type_full || ' with no length limit on a value that is normally short: add varchar(n) or a CHECK on length.'
FROM col
WHERE (col.type_name = 'text' OR col.type_full = 'character varying')
  AND col.col_name ~* '(name|email|code|phone|mobile|title|status|type|number|_no|slug|sku|city|state|country|pincode|zip|gender)$';

-- TYP-05 nullable boolean
INSERT INTO findings
SELECT 'TYP-05', 'Low', col.full_name || '.' || quote_ident(col.col_name),
       'Nullable boolean: make it NOT NULL with a default.'
FROM col WHERE col.type_name = 'bool' AND col.is_nullable;

-- TYP-06 phone / pin / id numbers stored as numbers
INSERT INTO findings
SELECT 'TYP-06', 'Medium', col.full_name || '.' || quote_ident(col.col_name),
       'Stored as ' || col.type_full || ': leading zeros and "+" are lost. Use varchar(n).'
FROM col
WHERE col.type_name IN ('int2', 'int4', 'int8', 'numeric', 'float8')
  AND col.col_name ~* '(phone|mobile|pin_?code|zip|postal|aadhaa?r|account_?number)';

-- TYP-07 dates stored as strings
INSERT INTO findings
SELECT 'TYP-07', 'Medium', col.full_name || '.' || quote_ident(col.col_name),
       'Date/time value stored as ' || col.type_full || ': use date, timestamptz or time.'
FROM col
WHERE col.type_name IN ('varchar', 'text', 'bpchar')
  AND (col.col_name ~ '(Date|At|Time)$' OR col.col_name ~ '_(date|at|time)$' OR col.col_name ~* 'dob');

-- TYP-08 json instead of jsonb
INSERT INTO findings
SELECT 'TYP-08', 'Medium', col.full_name || '.' || quote_ident(col.col_name),
       'json: use jsonb (indexable, faster to query).'
FROM col WHERE col.type_name = 'json';

/* ===== Modeling ============================================================ */

-- MOD-01 comma-separated lists (arrays of ids are flagged too: no FK possible)
INSERT INTO findings
SELECT 'MOD-01', 'High', col.full_name || '.' || quote_ident(col.col_name),
       'List of ids in one column (' || col.type_full || '): no FKs or indexes possible. Use a child/join table.'
FROM col
WHERE (col.type_name IN ('varchar', 'text', 'bpchar') AND (col.col_name ~ '(Ids|IdList|List)$' OR col.col_name ~ '_(ids|list)$'))
   OR (col.type_name IN ('_int4', '_int8', '_uuid') AND col.col_name ~* 'ids$');

-- MOD-02 repeated column groups (address_line1/2 excluded)
INSERT INTO findings
SELECT 'MOD-02', 'Review', min(col.full_name) || ' (' || left(col.col_name, length(col.col_name) - 1) || '1..n)',
       count(*) || ' numbered columns with the same prefix: usually a missing child table.'
FROM col
WHERE col.col_name ~ '[^0-9][0-9]$'
  AND lower(left(col.col_name, length(col.col_name) - 1)) NOT IN ('addressline', 'address_line', 'address', 'line')
GROUP BY col.relid, left(col.col_name, length(col.col_name) - 1)
HAVING count(*) >= 2;

-- MOD-03 very wide tables
INSERT INTO findings
SELECT 'MOD-03', 'Review', t.full_name, t.col_cnt || ' columns: check whether it mixes several concerns.'
FROM t WHERE t.col_cnt > (SELECT wide_table_columns FROM audit_params);

-- MOD-04 key/value (EAV) shape
INSERT INTO findings
SELECT 'MOD-04', 'Review', t.full_name,
       'Key/value shape. Fine for settings; risky for business data (no types, no constraints, slow queries).'
FROM t
WHERE EXISTS (SELECT 1 FROM col WHERE col.relid = t.relid AND lower(col.col_name) IN ('value', 'attribute_value', 'attributevalue', 'property_value', 'field_value'))
  AND EXISTS (SELECT 1 FROM col WHERE col.relid = t.relid AND lower(col.col_name) IN ('key', 'name', 'attribute_name', 'attributename', 'attribute_id', 'attributeid', 'property_name', 'field_name'));

-- MOD-05 polymorphic references (xxx_type + xxx_id, XxxType + XxxId) without FK
INSERT INTO findings
SELECT 'MOD-05', 'Review', c1.full_name || '.' || quote_ident(c1.col_name) || ' + ' || quote_ident(c2.col_name),
       'Type + Id pair without FK: the database cannot enforce this reference.'
FROM col c1
JOIN col c2 ON c2.relid = c1.relid
          AND (   (c1.col_name ~ '.Type$'  AND c2.col_name = left(c1.col_name, length(c1.col_name) - 4) || 'Id')
               OR (c1.col_name ~ '._type$' AND c2.col_name = left(c1.col_name, length(c1.col_name) - 5) || '_id'))
WHERE NOT EXISTS (SELECT 1 FROM pg_constraint k
                  WHERE k.conrelid = c2.relid AND k.contype = 'f' AND c2.attnum = ANY (k.conkey));

/* ===== Tenancy and security ================================================ */

-- TEN-01 tables without the tenant key (review: lookup/global tables are fine)
INSERT INTO findings
SELECT 'TEN-01', 'Review', t.full_name,
       'No ' || p.tenant_column || ' column. Fine for global/lookup tables; Critical if rows belong to one tenant.'
FROM t CROSS JOIN audit_params p
WHERE p.tenant_column <> ''
  AND NOT EXISTS (SELECT 1 FROM col WHERE col.relid = t.relid AND col.col_name = p.tenant_column);

-- TEN-05 tenant key without FK (one summary line)
INSERT INTO findings
SELECT 'TEN-05', 'Review', '(' || count(*) || ' tables)',
       p.tenant_column || ' has no FOREIGN KEY on: ' || string_agg(col.full_name, ', ')
       || '. Add FKs to the tenant table so rows cannot point to a tenant that does not exist.'
FROM col CROSS JOIN audit_params p
WHERE p.tenant_column <> '' AND col.col_name = p.tenant_column
  AND NOT EXISTS (SELECT 1 FROM pg_constraint k
                  WHERE k.conrelid = col.relid AND k.contype = 'f' AND col.attnum = ANY (k.conkey))
GROUP BY p.tenant_column
HAVING count(*) > 0;

-- TEN-02 unique indexes on tenant tables without the tenant key
INSERT INTO findings
SELECT 'TEN-02', 'High', t.full_name || ' / ' || quote_ident(ic.relname),
       'Unique index without ' || p.tenant_column || ': uniqueness is enforced across all tenants.'
FROM pg_index i
JOIN t ON t.relid = i.indrelid
JOIN pg_class ic ON ic.oid = i.indexrelid
CROSS JOIN audit_params p
JOIN col tc ON tc.relid = t.relid AND tc.col_name = p.tenant_column
WHERE p.tenant_column <> '' AND i.indisunique AND NOT i.indisprimary
  AND NOT (tc.attnum = ANY (i.indkey::int2[]));

-- TEN-03 composite indexes on tenant tables not starting with the tenant key
INSERT INTO findings
SELECT 'TEN-03', 'Review', t.full_name || ' / ' || quote_ident(ic.relname),
       'Composite index does not start with ' || p.tenant_column || '.'
FROM pg_index i
JOIN t ON t.relid = i.indrelid
JOIN pg_class ic ON ic.oid = i.indexrelid
CROSS JOIN audit_params p
JOIN col tc ON tc.relid = t.relid AND tc.col_name = p.tenant_column
WHERE p.tenant_column <> '' AND NOT i.indisprimary AND i.indnkeyatts >= 2
  AND i.indkey[0] <> tc.attnum;

-- SEC-01 current role privileges
INSERT INTO findings
SELECT 'SEC-01', CASE WHEN r.rolname = 'postgres' THEN 'Critical' ELSE 'Review' END, 'role ' || r.rolname,
       'This audit runs as a superuser. Critical if the application uses this role: create a least-privilege app role.'
FROM pg_roles r WHERE r.rolname = current_user AND r.rolsuper;

-- SEC-03 sensitive-looking columns stored as text
INSERT INTO findings
SELECT 'SEC-03', 'Review', col.full_name || '.' || quote_ident(col.col_name),
       'Looks sensitive and is stored as ' || col.type_full || ': confirm it is hashed or encrypted (never store card numbers).'
FROM col
WHERE col.type_name IN ('varchar', 'text', 'bpchar')
  AND col.col_name !~* '(hash|hashed|encrypted)'
  AND (col.col_name ~* '(password|secret|api_?key|private_?key|aadhaa?r|card_?number|cvv|account_?number|iban|pan_?number)'
       OR col.col_name ~* 'token$' OR col.col_name ~ '(Pan|_pan)$');

-- SEC-05 row-level security (information)
INSERT INTO findings
SELECT 'SEC-05', 'Info', '(database)',
       (SELECT count(*) FROM t JOIN pg_class c ON c.oid = t.relid WHERE c.relrowsecurity) || ' tables with row-level security enabled.';

/* ===== Performance ========================================================= */

-- PERF-01 FK without an index starting with the FK's first column
INSERT INTO findings
SELECT 'PERF-01', 'Medium', t.full_name || ' / ' || quote_ident(k.conname),
       'FK column ' || quote_ident(a.attname) || ' does not lead any index: joins and parent deletes scan the table.'
FROM pg_constraint k
JOIN t ON t.relid = k.conrelid
JOIN pg_attribute a ON a.attrelid = k.conrelid AND a.attnum = k.conkey[1]
WHERE k.contype = 'f'
  AND NOT EXISTS (SELECT 1 FROM pg_index i WHERE i.indrelid = k.conrelid AND i.indkey[0] = k.conkey[1]);

-- PERF-03 duplicate and left-prefix-redundant indexes
DROP TABLE IF EXISTS pg_temp.ik;
CREATE TEMP TABLE ik AS
SELECT i.indrelid, i.indexrelid, ic.relname AS index_name, i.indisunique, i.indisprimary,
       i.indpred IS NOT NULL AS has_filter,
       array_to_string((i.indkey::int2[])[0:i.indnkeyatts - 1], ',') AS key_cols,
       i.indexprs IS NOT NULL AS has_expr
FROM pg_index i JOIN t ON t.relid = i.indrelid JOIN pg_class ic ON ic.oid = i.indexrelid;

INSERT INTO findings
SELECT 'PERF-03', 'Medium', t.full_name || ' / ' || quote_ident(a.index_name),
       'Same key columns as ' || quote_ident(b.index_name) || ': one of them is redundant.'
FROM ik a JOIN ik b ON b.indrelid = a.indrelid AND b.key_cols = a.key_cols AND b.indexrelid < a.indexrelid
JOIN t ON t.relid = a.indrelid
WHERE NOT a.has_filter AND NOT b.has_filter AND NOT a.has_expr AND NOT b.has_expr;

INSERT INTO findings
SELECT 'PERF-03', 'Low', t.full_name || ' / ' || quote_ident(a.index_name),
       'Key columns are a left prefix of ' || quote_ident(b.index_name) || ': probably redundant.'
FROM ik a JOIN ik b ON b.indrelid = a.indrelid AND b.indexrelid <> a.indexrelid
     AND b.key_cols LIKE a.key_cols || ',%'
JOIN t ON t.relid = a.indrelid
WHERE NOT a.indisunique AND NOT a.indisprimary AND NOT a.has_filter AND NOT b.has_filter
  AND NOT a.has_expr AND NOT b.has_expr;

-- PERF-04 indexes never scanned since statistics reset
INSERT INTO findings
SELECT 'PERF-04', 'Review', t.full_name || ' / ' || quote_ident(s.indexrelname),
       'idx_scan = 0 since stats reset (' || coalesce((SELECT stats_reset::text FROM pg_stat_database WHERE datname = current_database()), 'unknown')
       || '). Confirm over a full business cycle before dropping.'
FROM pg_stat_user_indexes s
JOIN t ON t.relid = s.relid
JOIN pg_index i ON i.indexrelid = s.indexrelid
WHERE s.idx_scan = 0 AND NOT i.indisunique AND NOT i.indisprimary;

-- PERF-05 large tables read mostly by sequential scans
INSERT INTO findings
SELECT 'PERF-05', 'Review', t.full_name,
       'seq_scan ' || s.seq_scan || ' vs idx_scan ' || coalesce(s.idx_scan, 0) || ' on ~' || t.est_rows
       || ' rows: look for a missing index (check pg_stat_statements for the queries).'
FROM pg_stat_user_tables s JOIN t ON t.relid = s.relid
WHERE t.est_rows >= 100000 AND s.seq_scan > coalesce(s.idx_scan, 0);

-- PERF-06 large tables and log-like tables (need retention)
INSERT INTO findings
SELECT 'PERF-06', 'Review', t.full_name,
       '~' || t.est_rows || ' rows. '
       || CASE WHEN t.table_name ~* '(log|audit|history|otp|notification|event)'
               THEN 'Log/history-type table: needs a retention or archiving rule.'
               ELSE 'Large table: check indexes, archiving and partitioning plan.' END
FROM t
WHERE t.est_rows >= (SELECT large_table_rows FROM audit_params)
   OR t.table_name ~* '(log|audit|otp|notification)';

-- PERF-07 uuid primary keys (random v4 defaults hurt index locality)
INSERT INTO findings
SELECT 'PERF-07', CASE WHEN pg_get_expr(d.adbin, d.adrelid) ~* 'gen_random_uuid|uuid_generate_v4' THEN 'Medium' ELSE 'Review' END,
       t.full_name || '.' || quote_ident(a.attname),
       CASE WHEN pg_get_expr(d.adbin, d.adrelid) ~* 'gen_random_uuid|uuid_generate_v4'
            THEN 'Primary key defaults to a random UUID (v4): inserts scatter across the index. Prefer UUIDv7 or bigint identity.'
            ELSE 'Primary key is a UUID: confirm values are time-ordered (UUIDv7), not random.' END
FROM pg_constraint k
JOIN t ON t.relid = k.conrelid
JOIN pg_attribute a ON a.attrelid = k.conrelid AND a.attnum = k.conkey[1]
LEFT JOIN pg_attrdef d ON d.adrelid = a.attrelid AND d.adnum = a.attnum
WHERE k.contype = 'p' AND a.atttypid = 'uuid'::regtype;

/* ===== Stability and operations =========================================== */

-- STB-01 sequences filling up
INSERT INTO findings
SELECT 'STB-01', CASE WHEN pct >= 80 THEN 'Critical' ELSE 'High' END,
       format('%I.%I', schemaname, sequencename),
       round(pct::numeric, 1) || '% of the ' || data_type || ' range used.'
FROM (
    SELECT s.schemaname, s.sequencename, s.data_type::text,
           coalesce(s.last_value, 0)::float8 * 100.0 / NULLIF(s.max_value::float8, 0) AS pct
    FROM pg_sequences s
    WHERE s.schemaname::text = ANY ((SELECT schemas FROM audit_params)::text[])
) x
WHERE pct >= 50;

-- STB-02 soft-delete tables with unique indexes that have no WHERE filter
INSERT INTO findings
SELECT 'STB-02', 'Medium', t.full_name || ' / ' || quote_ident(ic.relname),
       'Unique index on a soft-delete table has no WHERE clause: a deleted row blocks re-creating the same value.'
FROM pg_index i
JOIN t ON t.relid = i.indrelid
JOIN pg_class ic ON ic.oid = i.indexrelid
CROSS JOIN audit_params p
WHERE i.indisunique AND NOT i.indisprimary AND i.indpred IS NULL
  AND EXISTS (SELECT 1 FROM col WHERE col.relid = t.relid AND col.col_name = p.soft_delete_column);

-- STB-03 contested quantities (PostgreSQL has xmin; flag for confirmation only)
INSERT INTO findings
SELECT 'STB-03', 'Review', t.full_name,
       'Has stock/balance/availability-type columns: confirm concurrent updates use xmin concurrency tokens or atomic UPDATE ... WHERE.'
FROM t
WHERE EXISTS (SELECT 1 FROM col WHERE col.relid = t.relid
              AND col.type_name IN ('int2', 'int4', 'int8', 'numeric', 'float8')
              AND col.col_name ~* '(quantity|qty|stock|balance|available|seats|capacity|remaining)');

-- STB-05 settings worth checking
INSERT INTO findings
SELECT 'STB-05', 'Review', '(database ' || current_database() || ')',
       'pg_stat_statements is not installed: install it to find slow queries.'
WHERE NOT EXISTS (SELECT 1 FROM pg_extension WHERE extname = 'pg_stat_statements');

INSERT INTO findings
SELECT 'STB-05', 'Review', '(server)', 'wal_level=' || current_setting('wal_level')
       || ', archive_mode=' || current_setting('archive_mode')
       || ': production needs WAL archiving or a backup tool (e.g. pgBackRest) for point-in-time restore.'
WHERE current_setting('archive_mode') = 'off';

-- STB-06 tables without audit columns
INSERT INTO findings
SELECT 'STB-06', 'Low', t.full_name, 'No created_at-style audit column.'
FROM t
WHERE NOT EXISTS (SELECT 1 FROM col WHERE col.relid = t.relid
                  AND lower(col.col_name) IN ('created_at', 'createdat', 'created_on', 'createdon', 'created_date',
                                              'createddate', 'created_utc', 'createdutc', 'date_created', 'inserted_at'));

/* ===== Naming ============================================================== */

-- NAM-01 mixed naming (quoted PascalCase vs snake_case)
INSERT INTO findings
SELECT 'NAM-01', 'Low', t.full_name,
       'Naming differs from the majority (' || x.pascal || ' with capitals, ' || x.snake || ' lower-case).'
FROM t
CROSS JOIN (SELECT count(*) FILTER (WHERE table_name <> lower(table_name)) AS pascal,
                   count(*) FILTER (WHERE table_name = lower(table_name)) AS snake FROM t) x
WHERE x.pascal > 0 AND x.snake > 0
  AND ((x.pascal < x.snake AND t.table_name <> lower(t.table_name))
    OR (x.pascal >= x.snake AND t.table_name = lower(t.table_name)));

-- NAM-03 vague or leftover names
INSERT INTO findings
SELECT 'NAM-03', 'Low', t.full_name, 'Vague or leftover table name: rename, or drop if unused.'
FROM t
WHERE lower(t.table_name) IN ('data', 'info', 'details', 'master', 'misc', 'temp', 'test', 'table1', 'tbl')
   OR t.table_name ~* '(_old|_bak|backup|_copy|copy$|_tmp|^tmp_|_test)$';

/* ===== Output ============================================================== */

-- 1) Summary
SELECT current_database() AS database_name,
       split_part(version(), ',', 1) AS engine_version,
       (SELECT count(*) FROM t) AS tables,
       (SELECT sum(est_rows) FROM t) AS est_total_rows,
       count(*) FILTER (WHERE severity = 'Critical') AS critical,
       count(*) FILTER (WHERE severity = 'High') AS high,
       count(*) FILTER (WHERE severity = 'Medium') AS medium,
       count(*) FILTER (WHERE severity = 'Low') AS low,
       count(*) FILTER (WHERE severity = 'Review') AS review
FROM findings;

-- 2) Findings
SELECT check_id, severity, object_name, detail
FROM findings
ORDER BY CASE severity WHEN 'Critical' THEN 1 WHEN 'High' THEN 2 WHEN 'Medium' THEN 3
                       WHEN 'Low' THEN 4 WHEN 'Review' THEN 5 ELSE 6 END,
         check_id, object_name;

-- 3) Inventory
SELECT t.schema_name, t.table_name, t.est_rows, t.col_cnt AS columns,
       (SELECT count(*) FROM pg_index i WHERE i.indrelid = t.relid) AS indexes,
       (SELECT count(*) FROM pg_constraint k WHERE k.conrelid = t.relid AND k.contype = 'f') AS fks_out,
       (SELECT count(*) FROM pg_constraint k WHERE k.confrelid = t.relid AND k.contype = 'f') AS fks_in
FROM t
ORDER BY t.schema_name, t.table_name;
