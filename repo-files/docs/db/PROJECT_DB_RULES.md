# Project database rules — <Project name>

These rules override the team defaults in `{{SKILL_PATH}}/references/standards.md` for this
project only. AI assistants read this file before any database work. Keep it short: only what
differs from the defaults, plus the facts an assistant cannot guess.

## Facts

| | |
|---|---|
| Engine and version | <SQL Server 2022 / Azure SQL / PostgreSQL 16> |
| ORM | <EF Core 9, code-first> |
| DbContext(s) and location | <src/MyApp.DataAccess/AppDbContext.cs> |
| Entity configurations | <src/MyApp.DataAccess/Configurations/> |
| Migrations project / folder | <src/MyApp.DataAccess/Migrations/> |
| Startup project for `dotnet ef` | <src/MyApp.Api/MyApp.Api.csproj> |
| Tenancy | <single tenant / shared DB with tenant key / DB per tenant> |
| Tenant key column | <TenantId / CompanyId / StoreId / none> |
| SQL schemas (modules) | <dbo, fee, transport, …> |
| Key type | <int identity (default) / bigint for: … / GUID for: …> |
| Soft delete column | <IsDeleted / none> |
| Naming | <PascalCase plural (default) / snake_case> |
| How migrations reach production | <pipeline step / DBA runs idempotent script / …> |
| Local dev database | <(localdb)\MSSQLLocalDB / docker postgres on port 5432> — never a shared server |

## Overrides

| Standard rule | This project does instead | Why | Approved by |
|---|---|---|---|
| <e.g. §6 "Money decimal(18,2)"> | <decimal(19,4) for all amounts> | <usage billing needs sub-cent prices> | <name, date> |

## Known exceptions in the existing schema

Legacy tables or columns that break the standards and must stay as they are for now
(so reviews don't keep flagging them).

| Table / column | Rule broken | Reason / plan |
|---|---|---|
| | | |

## Domain reference used

<e.g. `references/domain-school-erp-lms.md` + `references/domain-saas-multitenant.md`>
