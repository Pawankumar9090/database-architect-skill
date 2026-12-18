# Where the schema lives, by stack

Detect the stack first (search for the markers), then read the "current model" source.
Never infer the schema from API DTOs alone.

| Stack | Markers to search for | Current model (read this) | Migrations | See the SQL without a database |
|---|---|---|---|---|
| EF Core (.NET) | `DbContext`, `UseSqlServer`, `UseNpgsql`, `Microsoft.EntityFrameworkCore` in `.csproj` | `Migrations/*ModelSnapshot.cs` (whole model), `OnModelCreating`, `IEntityTypeConfiguration<T>` classes, entity classes and data annotations | `Migrations/<timestamp>_<Name>.cs` | `dotnet ef dbcontext script` (CREATE script for the whole model); `dotnet ef migrations script <from> <to> --idempotent` |
| Dapper / ADO.NET / stored procedures | `Dapper`, `SqlConnection`, `.sqlproj` | `.sql` scripts, SSDT project, DbUp/Flyway/Liquibase folders | The script folder | The scripts themselves |
| Prisma | `schema.prisma` | `prisma/schema.prisma` | `prisma/migrations/*/migration.sql` | `npx prisma migrate diff` from empty to the schema with `--script` (flag names differ between Prisma versions; check `--help`) |
| TypeORM | `@Entity(`, `DataSource` | Entity classes | `migrations/*.ts` | The generated migration files |
| Sequelize | `sequelize.define`, `Model.init` | `models/` | `migrations/` | The migration files |
| Drizzle | `pgTable(`, `mssqlTable(`, `drizzle.config` | `schema.ts` | `drizzle/` | `npx drizzle-kit generate` output |
| Django | `models.Model` | `*/models.py` | `*/migrations/*.py` | `python manage.py sqlmigrate <app> <migration>` |
| Rails | `ActiveRecord::Migration` | `db/schema.rb` or `db/structure.sql` | `db/migrate/` | `db/structure.sql` |
| Laravel | `Schema::create` | `database/migrations/` (the migrations are the model) | same | `php artisan migrate --pretend` |
| Spring / JPA / Hibernate | `@Entity`, `spring.jpa` | Entity classes | Flyway `db/migration/V*.sql` or Liquibase changelogs | The Flyway/Liquibase files |
| Android Room (Kotlin) | `@Database(`, `@Entity` | Entity classes; exported schema JSON in `schemas/` | `Migration(from, to)` objects | Exported schema JSON |
| Flutter Drift / sqflite | `extends Table`, `openDatabase(` | Drift table classes; sqflite `CREATE TABLE` strings in `onCreate` | `onUpgrade` / `schemaVersion` | The SQL strings |
| MongoDB / Firestore | `mongoose.Schema`, `firestore()` | Schemas or the shapes written by code | n/a | n/a — document stores: check indexes, document size, duplication and security rules instead of relational rules |

## EF Core specifics

- The **model snapshot** is the most reliable single file: it shows every table, column type,
  max length, nullability, index, FK and delete behaviour as EF sees them. Read it first.
- Several `DbContext` classes → one snapshot each; check which tables each owns and whether
  they share a database (separate `MigrationsHistoryTable` names).
- Conventions to check that the snapshot shows indirectly:
  - Strings without `HasMaxLength` appear as `nvarchar(max)`.
  - Decimals without precision show a default `decimal(18,2)` and produce an EF warning.
  - FKs without `OnDelete` default to `Cascade` for required relationships.
  - Global query filters are **not** in the snapshot: read `OnModelCreating` for `HasQueryFilter`.
- `dotnet ef migrations has-pending-model-changes` (EF Core 8+) tells you whether the code model and
  the migrations disagree. Building needs the startup project; never run `database update`.
- Can't build (code-only analysis)? Approximate it:
  1. The newest migration's `.Designer.cs` model and `*ModelSnapshot.cs` should match. A difference
     means the snapshot was edited by hand, or a migration was removed.
  2. Run `git log -1 --format=%cI -- <Migrations folder>` to get the last migration date. Then
     `git log --since=<that date> --name-only -- <entities> <configurations> <DbContext>` lists model
     files changed after it: likely pending changes.
  3. Report it as "possible pending model changes (code-only check)", not as a confirmed finding.

## Live database (dev/staging only)

When the user provides a **non-production** connection and the client tool is available:

- SQL Server: `sqlcmd -S <server> -d <database> -E -i scripts/sqlserver-audit.sql -W -s "|"`
  (or `-U <user>` with the password supplied through the `SQLCMDPASSWORD` environment variable).
- PostgreSQL: `psql "<connection>" -f scripts/postgres-audit.sql`
  (password through `PGPASSWORD` or `.pgpass`).

Ask the user to run it themselves if you have no client tool or the connection needs credentials
you should not handle, then read the output they paste or save.
