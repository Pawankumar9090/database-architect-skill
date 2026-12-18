# Database Standards (team defaults)

These rules apply to every schema change: new tables, columns, indexes, constraints,
ORM entities/configurations and migrations. They are written for people and AI assistants.
A project may override any rule in `docs/db/PROJECT_DB_RULES.md`; the override wins.

- **MUST** = required. Breaking it needs a written reason in the design doc (`docs/db/design.md`).
- **SHOULD** = default. Deviate when you have a reason, and say what it is.
- When an AI assistant proposes something that breaks a rule, it MUST name the rule and the reason.

Primary stack: ASP.NET Core Web API, EF Core code-first, SQL Server (default) or PostgreSQL.
Other stacks: apply the same rules in the ORM's own syntax (see `schema-sources.md`). Examples
use EF Core. Mobile local databases (SQLite via Room/Drift/sqflite) follow sections 3, 4 and 6 only.

---

## 1. Before designing anything

- MUST: every discovery area in `discovery.md` has a written answer (or "open question + owner")
  in `docs/db/requirements.md` before tables are designed.

## 2. Architecture

- MUST: one relational database per application. Another app reads our data through our API, never our tables.
- SHOULD: one SQL schema per business module (`school`, `fee`, `transport`); shared core in `dbo` / `public`.
- MUST: multi-tenant apps use a shared DB with `TenantId` (e.g. `CompanyId`, `StoreId`) on every tenant-owned table,
  unless the design doc chooses database-per-tenant.
- MUST: tenant key exists from day one, even with one tenant at launch.
- MUST: files go to blob storage; the DB stores key, name, size, content type, owner only.
- SHOULD: flexible/custom fields use a JSON column (SQL Server `nvarchar(max)` + `ISJSON` check, or native `json`
  on SQL Server 2025; PostgreSQL `jsonb`). MUST NOT use EAV tables.
- SHOULD: heavy reports run on a read replica or reporting tables, not OLTP tables.
- SHOULD: events to other services use an outbox table written in the same transaction.

## 3. Modeling

- MUST: normalize to 3NF. Each denormalization or snapshot is listed in the design doc with its reason.
- MUST NOT: comma-separated IDs, JSON arrays used as child tables, repeated column groups (`Phone1`, `Phone2`).
- MUST NOT: polymorphic FKs (`ParentType` + `ParentId`). Use one FK column per parent type, or separate tables.
- SHOULD: one `Status` column instead of several booleans describing one state.
- SHOULD: status changes that matter are kept in a status-history table (who, when, from, to).
- SHOULD: period-based values (prices, fee structures, plans) use `ValidFrom` / `ValidTo`.
- MUST: transactions (invoice, receipt, certificate) snapshot the values of their moment (price, name, tax rate).
- SHOULD: fixed value sets that change only with a release = C# enum with explicit numbers stored as int + CHECK.
  Admin-editable sets = lookup table with tenant key.
- SHOULD: trees use `ParentId`; deep subtree queries use `hierarchyid` / `ltree` / closure table.
- MUST: ERD kept as Mermaid `erDiagram` in `docs/db/erd.md` and updated in the same PR as the schema change.

## 4. Naming (SQL Server; PostgreSQL uses snake_case via `UseSnakeCaseNamingConvention()`)

| Object | Rule | Example |
|---|---|---|
| Schema | lowercase module name | `fee` |
| Table | PascalCase, plural, matches DbSet | `FeeInvoices` |
| Column | PascalCase, singular, full English words, no type prefixes | `AdmissionDate` |
| Primary key | `Id` | `Id` |
| Foreign key | `<Entity>Id`; role name if two FKs hit one table | `StudentId`, `ApprovedByUserId` |
| Boolean | `Is` / `Has` / `Can` prefix | `IsActive` |
| Date-time | `At` suffix | `CreatedAt` |
| Date only | `Date` suffix | `BirthDate` |
| Money | `Amount` suffix | `DiscountAmount` |
| Index / FK / PK | EF Core defaults | `IX_Invoices_TenantId_DueDate` |
| Check constraint | `CK_<Table>_<Rule>` | `CK_FeeInvoices_AmountPositive` |

- Other stacks (Django, Rails, Laravel, Prisma with `@@map`): keep the framework's default
  convention (usually snake_case) and apply the same meaning rules (FK `<entity>_id`, `is_` booleans, `_at` timestamps).
- MUST: one convention per database. Never mix PascalCase and snake_case tables in one database.
- MUST: names spelled correctly (spell-check every new table and column name).
- MUST NOT: vague names: `Data`, `Info`, `Details`, `Master`, `Table1`, `Misc`.

## 5. Standard columns

| Column | SQL Server | PostgreSQL | Required on |
|---|---|---|---|
| `Id` | int / bigint IDENTITY | integer / bigint identity | every table |
| `TenantId` (e.g. `CompanyId`, `StoreId`) | int NOT NULL | integer NOT NULL | every tenant-owned table |
| `CreatedAt` | datetime2(3) NOT NULL default `SYSUTCDATETIME()` | timestamptz NOT NULL default `now()` | every table |
| `CreatedBy` | int NULL | integer NULL | every table |
| `UpdatedAt`, `UpdatedBy` | datetime2(3) NULL, int NULL | timestamptz NULL, integer NULL | editable tables |
| `IsDeleted` | bit NOT NULL default 0 | boolean NOT NULL default false | soft-delete tables |
| `DeletedAt`, `DeletedBy` | datetime2(3) NULL, int NULL | timestamptz NULL, integer NULL | soft-delete tables |
| `RowVersion` | rowversion | `xmin` (`uint` + `IsRowVersion()`) | tables edited by several users |

- MUST: audit columns are set only by the `AuditInterceptor` (SaveChangesInterceptor), never by hand.
- MUST: tenant and soft-delete filters applied with `HasQueryFilter`.
- MUST: unique indexes on soft-delete tables are filtered: `HasFilter("[IsDeleted] = 0")`.

## 6. Keys, types, constraints

Keys
- SHOULD: `int` IDENTITY by default; MUST use `bigint` for high-volume tables (attendance, logs, audit, payments, messages).
- GUID keys only when IDs are generated outside the DB, and MUST be sequential: on SQL Server use EF Core's default
  sequential GUID generator (UUIDv7 does not sort in order in SQL Server); on PostgreSQL use `Guid.CreateVersion7()`.
- MUST NOT: natural keys (email, admission no.) as PK; make them unique constraints.
- MUST: every load-by-ID checks tenant ownership. SHOULD add a `PublicId` GUID when IDs appear in public URLs.

Types
| Data | SQL Server | PostgreSQL | Rule |
|---|---|---|---|
| Names, free text | nvarchar(n) | varchar(n) | MUST set `HasMaxLength` (EF default is nvarchar(max)) |
| Codes, ASCII ids | varchar(n) (`IsUnicode(false)`) | varchar(n) | |
| Long text | nvarchar(max) | text | only when truly unbounded |
| Money | decimal(18,2) | numeric(18,2) | MUST NOT use float/real/money; decimal(19,4) for rates/unit prices |
| Date only | date | date | `DateOnly` |
| Timestamp | datetime2(3), UTC | timestamptz | MUST NOT use legacy `datetime`; MUST store UTC |
| Boolean | bit NOT NULL + default | boolean NOT NULL + default | no nullable booleans |
| Enum | int / tinyint + CHECK | smallint + CHECK | explicit numbers; never renumber |
| Phone, PIN, ID numbers | varchar(n) | varchar(n) | MUST NOT be numeric |
| JSON | nvarchar(max) + ISJSON | jsonb | |
| Files | not in DB | not in DB | |

Constraints
- MUST: NOT NULL by default; nullable only when "unknown / not applicable" is a real state.
- MUST: every relationship has a real FK.
- MUST: delete behaviour set explicitly on every FK. Default `Restrict`/`NoAction`; `Cascade` only for children that cannot exist alone.
- MUST: business uniqueness as tenant-scoped unique indexes, e.g. `(TenantId, InvoiceNo)`.
- SHOULD: CHECK constraints for ranges and enum values (`Amount >= 0`, `EndDate >= StartDate`).
- SHOULD: DB defaults for `CreatedAt`, `IsActive`, `IsDeleted`.

## 7. Indexes and queries

- MUST: every index serves a named query; every top-10 query has an index.
- MUST: composite indexes on tenant tables start with the tenant key.
- SHOULD: column order = equality filters, then range filters, then ORDER BY; `INCLUDE` for covering.
- SHOULD: keep indexes few on write-heavy tables.
- MUST: read-only EF queries use `AsNoTracking()` and project with `Select` to DTOs.
- MUST NOT: N+1 queries (DB calls inside loops).
- SHOULD: `AsSplitQuery()` when including several collections.
- SHOULD: bulk changes via `ExecuteUpdate` / `ExecuteDelete`.
- MUST: raw SQL only via parameterized `FromSql` / `FromSqlInterpolated`; MUST NOT concatenate strings into SQL.
- MUST: every list API is paginated with a max page size; keyset pagination for large lists.
- MUST NOT: `LIKE '%x%'` on large tables; use full-text search.

## 8. Security

- MUST NOT: app connects as `sa` / `postgres`. One least-privilege login per app per environment; separate deployment login for DDL.
- MUST NOT: passwords or connection strings with credentials in any committed file (including `appsettings*.json`
  and `*DbContextFactory.cs`). Use User Secrets locally, environment variables / vault on servers.
- MUST: any credential ever committed is rotated.
- MUST: DB port not open to the internet; `Encrypt=True`; `TrustServerCertificate=True` only for local dev.
- MUST: sensitive columns listed in the design doc. Government IDs, bank details, gateway keys and API secrets encrypted
  (Data Protection API, vault key, or Always Encrypted). Card numbers never stored.
- MUST: automated test proving tenant A cannot read tenant B.
- MUST: retention period for personal-data and log tables, with a purge/anonymise job.
- MUST NOT: production data copied to dev/test without masking.

## 9. Migrations

- MUST: schema changes only through EF Core migrations in git. No manual changes on shared databases.
- MUST: migration name says what it does (`AddFeeConcessionTable`, never `Update5`).
- MUST: generated SQL reviewed before merge: `dotnet ef migrations script <from> <to> --idempotent`.
- MUST: CI runs `dotnet ef migrations has-pending-model-changes` (EF Core 8+).
- MUST NOT: edit or delete a migration already applied to any shared environment.
- MUST: production applies the idempotent script or a migration bundle from CI/CD, not `Database.Migrate()` at startup.
- MUST: breaking changes use expand/contract across two releases:
  - rename column: add new + backfill + dual-write -> next release: read new, drop old
  - add NOT NULL column: add with default or nullable + backfill -> make NOT NULL
  - drop column: stop using in code -> next release: drop
  - change type: new column + backfill -> switch reads -> drop old
- MUST: large backfills run in batches (e.g. 5,000 rows per statement).
- SHOULD: large-table indexes built `ONLINE = ON` (where supported) / `CONCURRENTLY` (PostgreSQL), or off-hours.
- MUST: reference data seeded with `HasData` or idempotent scripts; test data never in migrations.

## 10. Operations (checked before go-live)

- Backups automated: SQL Server full daily + log every 15 min, 30-day retention, off-server copy;
  PostgreSQL base backup + WAL archiving.
- One restore actually tested before go-live, then monthly.
- Monitoring: CPU, memory, disk, file growth, long queries, blocking/deadlocks, failed logins, failed backups.
- Retention jobs for logs, audit, OTP and notification tables.
