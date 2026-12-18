# Analysis checklist (existing databases)

Use in ANALYZE mode. Check IDs match the `CheckId` column of `scripts/sqlserver-audit.sql` and
`scripts/postgres-audit.sql`. Checks marked **code** can only be found by reading code; checks marked
**script** come from the audit query; **both** means use whichever source you have.

Script results tagged `Review` are heuristics: confirm each one in code before reporting it.
Drop false positives silently; report confirmed ones with the right severity.

## Severity

| Severity | Meaning | Examples |
|---|---|---|
| Critical | Wrong data, data loss, a breach or an outage is possible now | Credentials in code, app runs as `sa`, cross-tenant leak, SQL injection, no backups, identity column > 80% full |
| High | Will produce bad data or block growth | Missing FK, float money, non-tenant-scoped unique key, comma-separated IDs, untrusted constraints |
| Medium | Slows the system or makes changes risky | FK without index, duplicate indexes, heaps, `nvarchar(max)` on short values, legacy `datetime` |
| Low | Consistency and hygiene | Naming, missing audit columns, nullable booleans |

- **Adjust defaults to the case.** The severities below are defaults. Raise or lower one when the
  evidence says so, and write it in the finding: `Critical (raised from High: lost stock updates are
  possible today)`. Anything that can corrupt money, stock, marks or other business data *now* is Critical.
- **Evidence for something absent** is the search you ran and its scope: `grep "HasQueryFilter" src/ → 0 matches`.
- **No matching ID?** Use the closest category with `-NEW` (e.g. `TYP-NEW`) and describe it; don't force a wrong ID.

## Checks

### Integrity (INT)

| ID | Check | Source | Default severity | Fix |
|---|---|---|---|---|
| INT-01 | Table without primary key | both | High | Add a PK (`Id`, or composite PK for pure join tables) |
| INT-02 | Column looks like a reference (`XxxId`, `xxx_id`) but has no FK | both | Review → High | Add the FK (clean orphans first), or document it as an external reference |
| INT-03 | FK or CHECK constraint disabled / not trusted / NOT VALID | script | High | Fix bad rows, then re-enable `WITH CHECK` / `VALIDATE CONSTRAINT` |
| INT-04 | Cascade delete on a relationship | both | Review | Keep only where the child cannot exist without the parent |
| INT-05 | Business key (Email, Code, Sku, InvoiceNo, AdmissionNo…) without a unique index | both | Review → High | Tenant-scoped unique index, filtered for soft delete |
| INT-06 | Column nullable in DB but required by the business (or the reverse) | code | Medium | Align nullability; backfill before making NOT NULL |
| INT-07 | Orphan rows (child rows whose parent is missing) | live DB query you write for the specific INT-02 columns | High | Clean up, then add the FK |

### Types (TYP)

| ID | Check | Source | Default severity | Fix |
|---|---|---|---|---|
| TYP-01 | `float`/`real` columns (High when the name looks like money) | both | Medium / High | `decimal(18,2)`; `decimal(19,4)` for rates and unit prices |
| TYP-02 | SQL Server `money`/`smallmoney`, PostgreSQL `money` | both | Medium | `decimal` / `numeric` |
| TYP-03 | Legacy `datetime`/`smalldatetime`; PostgreSQL `timestamp without time zone` for instants | both | Medium | `datetime2(3)` in UTC / `timestamptz` |
| TYP-04 | Unlimited strings (`nvarchar(max)`, unbounded `text`) on short values (name, email, code, status) | both | Medium | Explicit length |
| TYP-05 | Nullable booleans | both | Low | NOT NULL with a default |
| TYP-06 | Phone, PIN code or ID number stored as a number | both | Medium | `varchar(n)` |
| TYP-07 | Dates or times stored as strings | both | Medium | `date` / `datetime2` / `timestamptz` |
| TYP-08 | Deprecated `text`/`ntext`/`image` (SQL Server); `json` instead of `jsonb` (PostgreSQL) | script | Medium | `nvarchar(max)`/`varbinary(max)`; `jsonb` |
| TYP-09 | Decimal without explicit precision in the ORM (EF Core warning) | code | Medium | `HasPrecision` |
| TYP-10 | Status/type/enum column without a CHECK constraint (or stored as free text) | both | Medium | CHECK on allowed values (`standards.md` §6) |
| TYP-11 | Date-only business values (birth date, due date, stay date, business date) stored as datetime/timestamp | both | Medium | `date`; time zone bugs shift them by a day |
| TYP-12 | Precision too low for the value: unit cost or rate at 2 decimals, quantity as int where fractions occur | both | Medium / High | `decimal(19,4)`–`(18,6)` for unit costs and rates; `decimal(18,4)` for quantities |
| TYP-13 | JSON in a plain text column with no validation (`nvarchar(max)` without `ISJSON` CHECK; PostgreSQL `text`/`json` instead of `jsonb`) | both | Low / Medium | `ISJSON` CHECK / `jsonb`; real columns for fields you query |

### Modeling (MOD)

| ID | Check | Source | Default severity | Fix |
|---|---|---|---|---|
| MOD-01 | Comma-separated lists in a string column (`XxxIds`, `XxxList`) | both | High | Child or join table |
| MOD-02 | Repeated column groups (`Phone1`, `Phone2`, `Subject1`…); `AddressLine1/2` is fine | both | Review → Medium | Child table |
| MOD-03 | Very wide table mixing several concerns | both | Review | Split by concern (1-1 tables or new entities) |
| MOD-04 | Key/value (EAV) table holding business data | both | Review | Real columns, or a JSON column for truly custom fields |
| MOD-05 | Polymorphic reference (`XxxType` + `XxxId`, no FK) | both | Review → Medium | One FK column per parent type, or one table per parent type |
| MOD-06 | Transaction lines that join live master data instead of a snapshot (invoice line without price/name/tax copied) | code | High | Snapshot columns, filled at creation |
| MOD-07 | Important workflow status overwritten with no history | code | Medium | Status history table |
| MOD-08 | Several booleans describing one state (`IsApproved`, `IsRejected`, `IsPending`) | code | Medium | One `Status` column + CHECK |
| MOD-09 | Same data stored in two places with no rule keeping them in sync | code | High | Single source of truth, or a documented sync rule |

### Tenancy and security (TEN, SEC)

| ID | Check | Source | Default severity | Fix |
|---|---|---|---|---|
| TEN-01 | Tenant-owned table without the tenant key. Includes child/line tables (`SaleItems`, `InvoiceLines`): Critical when the table is queried or updated directly; Medium when it is only ever reached through a tenant-filtered parent | both | Review → Medium / Critical | Add tenant key, backfill from the parent, add filter and indexes |
| TEN-02 | Unique index on a tenant table that does not include the tenant key | both | High | Make it `(TenantId, …)` |
| TEN-03 | Composite index on a tenant table not starting with the tenant key | script | Review | Reorder when queries always filter by tenant |
| TEN-04 | Tenant query filter missing for a tenant entity, or bypassed with `IgnoreQueryFilters` without a reason | code | Critical | Add `HasQueryFilter`; justify each bypass |
| TEN-05 | Tenant key column without a FK to the tenant table | both | Review → Medium | Add FKs so rows cannot point to a missing tenant |
| SEC-01 | Connected as `sa`/sysadmin/superuser, or the app login owns the database | both | Critical | Least-privilege app login; separate deployment login |
| SEC-02 | Credentials or connection strings with passwords in code or committed config | code | Critical | Move to secrets store; rotate the password |
| SEC-03 | Secrets or sensitive values stored as plain text (passwords, API keys, gateway secrets, tokens, ID numbers, card or bank numbers) | both | Review → Critical | Hash (passwords, tokens) or encrypt; never store card numbers |
| SEC-04 | SQL built from strings (`FromSqlRaw`/`ExecuteSqlRaw`/ADO with concatenation) | code | Critical | Parameters / `FromSql` |
| SEC-05 | No Row-Level Security on high-risk tenant data | script | Info | Consider RLS as a second lock |

### Performance (PERF)

| ID | Check | Source | Default severity | Fix |
|---|---|---|---|---|
| PERF-01 | FK column not the leading column of any index | both | Medium | Index it (tenant-first if composite) |
| PERF-02 | Heap table (no clustered index), SQL Server | script | Medium | Clustered PK |
| PERF-03 | Duplicate or left-prefix-redundant indexes | script | Medium / Low | Drop the redundant one |
| PERF-04 | Index never read since the last restart, but maintained on every write | script | Review | Drop after confirming over a full business cycle |
| PERF-05 | Engine-suggested missing indexes / large tables read by sequential scans | script | Review | Evaluate against real queries; don't add blindly |
| PERF-06 | Log, audit, history, OTP or notification tables with no retention rule; very large tables | both | Review → Medium | Retention job in batches; partition by date |
| PERF-07 | Random GUID (v4) primary key on a large or insert-heavy table (SQL Server: clustered key; PostgreSQL: B-tree index bloat) | both | Medium | SQL Server: sequential GUID or int/bigint key; PostgreSQL: UUIDv7 or bigint |
| PERF-08 | Queries in loops (N+1), missing `AsNoTracking`, unpaginated lists, `LIKE '%x%'` on big tables | code | Medium / High | Projections, paging, full-text |

### Stability and operations (STB)

| ID | Check | Source | Default severity | Fix |
|---|---|---|---|---|
| STB-01 | Identity or sequence over 50% of its type's range (80% = Critical) | script | High / Critical | Move to bigint with an expand/contract plan |
| STB-02 | Soft-delete table with an unfiltered unique index | both | Medium | Filtered unique index |
| STB-03 | Rows updated concurrently (stock, balance, seats, availability) without a concurrency token or atomic update | both | Review → High; Critical when money or stock can be lost today | `rowversion` / `xmin`, or atomic `UPDATE … WHERE Qty >= @n` |
| STB-04 | Migrations edited after being applied; `Database.Migrate()` at startup in production; pending model changes | code | High | Follow migration rules in `standards.md` §9 |
| STB-05 | Database settings. SQL Server: auto-shrink/auto-close on, page verify not CHECKSUM, SIMPLE recovery where point-in-time restore is needed, Query Store off. PostgreSQL: `archive_mode` off (no point-in-time restore), `pg_stat_statements` missing. Both: no recent backup | script | Review → High | Fix settings; set up backups |
| STB-06 | Tables without audit columns | both | Low | Add standard columns via the interceptor |
| STB-07 | Check-then-act outside a transaction (status or stock read, then written later); retries that reuse stale tracked entities; multi-step writes without a transaction | code | High / Critical | One transaction with the guard in the `UPDATE … WHERE`; reload or use a fresh context on retry (`ExecutionStrategy`) |
| STB-08 | Document numbers made with `COUNT(*)+1` / `MAX()+1` in code | code | High | `SEQUENCE`, or a per-tenant counter row updated with a lock in the same transaction; keep the unique index |

### Naming and documentation (NAM, DOC)

| ID | Check | Source | Default severity | Fix |
|---|---|---|---|---|
| NAM-01 | Mixed naming conventions in one database | both | Low | Pick one; rename new objects only, old ones during planned refactors |
| NAM-02 | Misspelled table or column names (e.g. `Reprt`, `Attechment`) | code | Low | Rename with a real rename migration and code update |
| NAM-03 | Vague or leftover names (`Data`, `Info`, `Temp`, `Test`, `*_old`, `*_bak`, `*Copy`) | both | Low | Rename or drop after confirming unused |
| DOC-01 | No ERD, design doc or data dictionary | code | Low | Generate `docs/db/erd.md` and `design.md` |

## Scorecard

Rate each area in the report:

- **At risk:** any Critical.
- **Needs work:** any High, or a Medium that is systemic (the same problem across most of the
  codebase, e.g. no `AsNoTracking` anywhere, no CHECK constraints anywhere).
- **Good:** none of the above.

Areas: Integrity · Types · Modeling · Tenancy & security · Performance · Stability & operations ·
Naming & documentation.

## Fix plan rules

- Wave 1: Critical items (security, tenant leaks, backups, keys near their limit, lost updates on money/stock).
- Wave 2: High items, plus Medium items that cause wrong data (FKs, unique keys, money types,
  snapshots, CHECK constraints, date types).
- Wave 3: Performance items. With a database: measure before and after. Code-only: name the query
  (file:line) and the index or code change, and mark "measure before merging".
- Wave 4: Hygiene (naming, audit columns, docs), done when those tables change anyway.
- Every schema fix is written as expand/contract steps (`standards.md` §9), with the data cleanup
  query or backfill it needs, and how to verify it.
