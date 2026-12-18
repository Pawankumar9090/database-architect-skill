# Domain reference: Multi-tenant SaaS core (tenants, users, roles, plans, billing, licensing)

Based on Microsoft's multitenant guidance (Azure Architecture Center, Azure SQL SaaS patterns, RLS
guidance, EF Core multi-tenancy docs), Microsoft **Wingtip Tickets** (DB-per-tenant and shared
multi-tenant samples), **WideWorldImporters**, **ABP Framework**, **Keycloak** (Red Hat) and **Lago**
(usage billing) — research done December 2026. Add this core under any product (school ERP, hotel,
inventory) that is sold to many customers.

Conventions: SQL Server + EF Core, PascalCase plural tables, PK `Id` int (bigint where marked), money
`decimal(18,2)`, unit prices `decimal(19,4)`, UTC `datetime2`, enums `tinyint` + CHECK. Rename
`TenantId` to the project's tenant key (for example `CompanyId` or `StoreId`). Standard audit/soft-delete/row-version
columns implied.

## Questions that change this model

1. **Isolation level customers need:** shared database with a tenant key (default), a dedicated
   database for big or regulated tenants, or both (hybrid)?
2. Data residency: must some tenants' data stay in a given country/region?
3. One login across several tenants (staff working for two schools), or users belong to one tenant?
4. Several products sold from one account (school ERP + transport app)? Editions/plans per product?
5. Pricing: flat per plan, per seat, usage-based, or a mix? Trials? Per-customer deals?
6. Offline/on-premise installs that need license keys and device activation?
7. Who may see across tenants (support staff, platform admins), and how is that audited?

## Tenancy model (decide first)

| Model | When | Cost / risk |
|---|---|---|
| **Shared DB, `TenantId` on every row** (default) | Many small/medium tenants | Cheapest; a missing filter leaks data, so isolate in two layers (below) |
| DB per tenant | Large, regulated, or noisy tenants; per-tenant restore | Higher cost; schema rollout to N databases must be automated |
| Hybrid | Both kinds of customer | Keep `TenantId` in **every** database, so a tenant can move between shared and dedicated without schema changes (Azure hybrid pattern) |
| ~~Schema per tenant / table per tenant~~ | Don't | Azure lists it as an antipattern; EF Core: "not directly supported… not recommended" |

**Two-layer isolation (MUST for shared DB):**
1. EF Core global query filter on `TenantId` for every tenant entity; `TenantId` set once at insert
   and never updated. Every `IgnoreQueryFilters()` call needs a review comment.
2. SQL Server Row-Level Security: a `DbConnectionInterceptor` runs
   `EXEC sp_set_session_context @key=N'TenantId', @value=@id, @read_only=1` on connection open; a
   security policy with FILTER + BLOCK predicates on every tenant table. Unset context = no rows.
   Every new table must be added to the policy (put it in the migration checklist).
   PostgreSQL: `ALTER TABLE … ENABLE ROW LEVEL SECURITY` + policy on `current_setting('app.tenant_id')`.

## Modules

`saas` (tenant catalog — control plane) · `iam` (users, roles, permissions) · `billing` (products,
plans, features, subscriptions, usage, invoices) · `lic` (license keys, activations) · `audit` ·
`ops` (idempotency keys, outbox). With dedicated tenant databases, `saas`/`billing`/`lic` live in a
central catalog database; `iam`, `audit` and product data live with the tenant.

## Tables

| Table | Purpose | Key columns | Keys / indexes |
|---|---|---|---|
| `saas.Tenants` | Tenant registry | Code varchar(63) (immutable slug), Name nvarchar(200), Status (Provisioning/Trial/Active/Suspended/Offboarded), IsolationMode (Shared/Dedicated), DataRegion varchar(32), TimeZoneId varchar(64) | UQ(Code). Row Id 1 = "Platform" tenant — use it instead of a NULL TenantId |
| `saas.TenantDatabases` | Where a tenant's data lives | TenantId, ServerName, DatabaseName, ElasticPoolName NULL, SchemaVersion varchar(50), State (Online/Moving/Offline), ConnectionSecretRef nvarchar(256) (Key Vault reference, **never** the connection string) | UQ(TenantId) |
| `iam.Users` | Tenant-scoped identity | TenantId, UserName, NormalizedUserName, Email, NormalizedEmail NULL (nvarchar(256)), EmailConfirmed, PasswordHash, SecurityStamp, LockoutEndUtc, AccessFailedCount, IsActive, LastLoginAtUtc | **UQ(TenantId, NormalizedUserName)**; filtered UQ(TenantId, NormalizedEmail) WHERE NormalizedEmail IS NOT NULL AND IsDeleted = 0 |
| `iam.Roles` | Roles per tenant | TenantId, Name, NormalizedName nvarchar(100), IsSystem | UQ(TenantId, NormalizedName) |
| `iam.UserRoles` | User ↔ role | TenantId, UserId, RoleId | PK(UserId, RoleId); IX(RoleId, UserId); composite FKs (TenantId, UserId) and (TenantId, RoleId) block cross-tenant links |
| `iam.Permissions` | Global catalog seeded from code | Code varchar(128) (`Fees.Collect`), GroupCode, ProductId NULL, DisplayName | UQ(Code) |
| `iam.RolePermissions` | Grants | TenantId, RoleId, PermissionId | UQ(RoleId, PermissionId) — real FKs, not string keys |
| `billing.Products` | What you sell | Code varchar(50), Name | UQ(Code) |
| `billing.Plans` | Editions, **versioned, immutable** (temporal table) | ProductId, Code, Version, Name, BillingInterval, IntervalCount, CurrencyCode, BasePrice, TrialDays, IsPublic, ParentPlanId NULL (per-customer override), RetiredAtUtc | Filtered UQ(ProductId, Code, Version) WHERE ParentPlanId IS NULL |
| `billing.Features` | Entitlements | Code varchar(100) (`max_students`, `transport_module`), ValueType (Bool/Int/Text), DefaultValue | UQ(Code) |
| `billing.PlanFeatures` | Plan → feature value | PlanId, FeatureId, Value nvarchar(100) | UQ(PlanId, FeatureId) |
| `billing.TenantFeatureOverrides` | Per-tenant exceptions | TenantId, FeatureId, Value, ExpiresAtUtc NULL | UQ(TenantId, FeatureId) |
| `billing.BillableMetrics` | Usage you charge for | ProductId, Code, AggregationType (Count/Sum/Max/UniqueCount), FieldName NULL | UQ(ProductId, Code) |
| `billing.PlanCharges` | How usage is priced | PlanId, BillableMetricId, ChargeModel (Standard/Graduated/Volume/Package), PricingJson nvarchar(4000) CHECK(ISJSON), PayInAdvance, MinAmount | UQ(PlanId, BillableMetricId) |
| `billing.Subscriptions` (bigint) | Tenant on a plan | TenantId, PlanId, ProductId (denormalized for the index), Status (Trialing/Active/PastDue/Canceled/Ended), StartedAtUtc, CurrentPeriodStartUtc, CurrentPeriodEndUtc, TrialEndsAtUtc, CancelAtPeriodEnd, CanceledAtUtc, EndedAtUtc, PreviousSubscriptionId NULL, ExternalRef | Filtered UQ(TenantId, ProductId) WHERE Status IN (Trialing, Active, PastDue); IX(Status, CurrentPeriodEndUtc) for the renewal job |
| `billing.UsageEvents` (bigint) | Metered usage, high volume, **no FKs** | TenantId, SubscriptionId, MetricCode, TransactionId varchar(100) (client dedupe key), Quantity decimal(19,4), PropertiesJson, OccurredAtUtc, ReceivedAtUtc | UQ(TenantId, SubscriptionId, TransactionId) (+ OccurredAtUtc once partitioned); IX(SubscriptionId, MetricCode, OccurredAtUtc) |
| `billing.Invoices` (bigint) | Frozen once finalized | TenantId, SubscriptionId NULL, Number varchar(30), SequenceNo, Status (Draft/Finalized/Paid/Voided/Uncollectible), CurrencyCode, PeriodStartUtc, PeriodEndUtc, IssueDate, DueDate, Subtotal, DiscountAmount, TaxAmount, CreditNoteAmount, Total, AmountPaid, FinalizedAtUtc, VoidedAtUtc | UQ(Number); IX(TenantId, Status, DueDate) |
| `billing.InvoiceLines` | Lines | InvoiceId, LineType (Plan/Usage/AddOn/Proration/Adjustment), PlanChargeId NULL, Description, Quantity decimal(19,4), UnitPrice decimal(19,4), Amount, TaxRate decimal(9,4), TaxAmount, PeriodStartUtc, PeriodEndUtc | IX(InvoiceId) |
| `billing.CreditNotes` / `CreditNoteLines` | Corrections — never edit a finalized invoice | TenantId, InvoiceId, Number, Reason, Status, CreditAmount, RefundAmount, Total, IssuedAtUtc / CreditNoteId, InvoiceLineId, Amount | UQ(Number); IX(InvoiceId) |
| `lic.Licenses` | License keys | TenantId, SubscriptionId, ProductId, KeyHash varbinary(32) (SHA-256; key shown once), KeyPrefix varchar(8), Seats, MaxActivations, ValidFromUtc, ValidToUtc, Status | UQ(KeyHash); IX(TenantId, ProductId) |
| `lic.LicenseActivations` | Devices | LicenseId, DeviceFingerprintHash varbinary(32), DeviceName, ActivatedAtUtc, LastSeenAtUtc, DeactivatedAtUtc NULL | Filtered UQ(LicenseId, DeviceFingerprintHash) WHERE DeactivatedAtUtc IS NULL |
| `audit.AuditLogs` (bigint) | Request log, append-only, no FKs | TenantId, UserId NULL, CorrelationId, HttpMethod, Url nvarchar(512), ClientIp varchar(45), HttpStatusCode, ExecutionTimeUtc, DurationMs | IX(TenantId, ExecutionTimeUtc); IX(TenantId, UserId, ExecutionTimeUtc); partition monthly |
| `audit.EntityChanges` (bigint) | Who changed which row | AuditLogId, TenantId, EntityType varchar(128), EntityId varchar(64), ChangeType, ChangeTimeUtc, ChangesJson CHECK(ISJSON), app-capped at 64 KB | IX(TenantId, EntityType, EntityId) |
| `ops.IdempotencyKeys`, `ops.OutboxMessages` | Safe retries, reliable events | See `domain-ledger-payments.md` | |

## ERD

```mermaid
erDiagram
  Tenants ||--o| TenantDatabases : stored_in
  Tenants ||--o{ Users : has
  Tenants ||--o{ Roles : has
  Users ||--o{ UserRoles : member
  Roles ||--o{ UserRoles : grants
  Roles ||--o{ RolePermissions : holds
  Permissions ||--o{ RolePermissions : granted
  Products ||--o{ Plans : offers
  Products ||--o{ BillableMetrics : meters
  Plans ||--o{ PlanFeatures : entitles
  Features ||--o{ PlanFeatures : defines
  Features ||--o{ TenantFeatureOverrides : overridden
  Tenants ||--o{ TenantFeatureOverrides : has
  Plans ||--o{ PlanCharges : prices
  BillableMetrics ||--o{ PlanCharges : charged
  Tenants ||--o{ Subscriptions : holds
  Plans ||--o{ Subscriptions : on
  Subscriptions ||--o{ Invoices : bills
  Invoices ||--|{ InvoiceLines : contains
  Invoices ||--o{ CreditNotes : corrected
  Subscriptions ||--o{ Licenses : issues
  Licenses ||--o{ LicenseActivations : activated
```

## Key design decisions

| Decision | Why | Source |
|---|---|---|
| `TenantId` NOT NULL and immutable on every tenant table, even in dedicated databases; assigned by the catalog | Tenants can move between tiers; a key derived from the name breaks on rename | Azure hybrid pattern; Wingtip catalog (its md5-of-name ID is the counter-example); ABP "do not change it" |
| Tenant column leads unique indexes; composite FKs `(TenantId, ParentId)` on critical relations | Index seeks per tenant; the database rejects a row pointing at another tenant's parent; ready for sharding | Wingtip shared DB `PRIMARY KEY (VenueId, TicketId)`; Azure sharding guidance |
| Two-layer isolation: EF filter + RLS (FILTER + BLOCK) | Covers application bugs **and** ad-hoc SQL / reports | EF Core docs; Azure RLS guidance; WideWorldImporters RLS policy |
| No nullable `TenantId`; a "Platform" tenant row for platform-owned data | Unique indexes and RLS predicates stay simple | ABP's nullable "host" TenantId is the counter-example |
| Uniqueness enforced by the database (filtered unique indexes) | App-only uniqueness fails under concurrency | ABP's non-unique `NormalizedUserName` index and Keycloak's `EMAIL_CONSTRAINT` workaround are counter-examples |
| Permission catalog in code; grants as FK rows | Integrity; ABP's string `ProviderName/ProviderKey` has none | ABP PermissionGrants (adapted) |
| Entitlements = plan features + tenant overrides with expiry | Sell editions and still make per-customer exceptions | ABP SaaS editions/features |
| Plans versioned and immutable; per-customer override via `ParentPlanId`; temporal tables on plans/roles | Old invoices stay reproducible; "what did tenant X have on date D?" | Lago `plans.parent_id`; WideWorldImporters temporal tables |
| Usage events: no FKs, client dedupe key, time partitioned | High-volume, retry-safe ingestion | Lago `events` + partitioned `enriched_events` |
| Finalized invoices frozen; corrections via credit notes in their own table | Legal numbering and audit | Lago `credit_notes` (WideWorldImporters' `IsCreditNote` flag is the counter-example) |
| License keys stored as hashes; activations with a filtered unique index | A database leak doesn't leak working keys | Same rule as passwords |
| Connection strings as secret references, not values | ABP docs warn tenant connection strings are stored unencrypted | ABP SaaS docs |

## Volume hot spots

- `audit.AuditLogs` / `EntityChanges`, `billing.UsageEvents`: bigint, partition monthly, retention policy, tenant-leading indexes.
- `iam.Users` lookups by normalized name/email: always via the unique index.
- Renewal / dunning jobs: `IX(Status, CurrentPeriodEndUtc)` and `IX(TenantId, Status, DueDate)`.

## Pitfalls seen in real projects

- Uniqueness only in application code (ABP user and tenant name indexes are non-unique).
- EAV for core user fields (Keycloak `USER_ATTRIBUTE` needs a hash column just to index long values) or a column added for one tenant (Azure antipattern). Use typed columns plus one bounded `CustomFieldsJson`.
- RLS gaps: session context not set on every connection; new tables not added to the policy.
- DbContext factory with per-tenant connection strings registered with the wrong lifetime (EF Core docs: Scoped, or Transient if a user can switch tenants).
- Plaintext admin passwords, `MONEY`, `DATETIME` (Wingtip sample); integer enums with no CHECK (Lago).
- Wallet/balance columns cached in several places with "refresh" flags (Lago wallets) — see `domain-ledger-payments.md`.

## Sources

- https://learn.microsoft.com/en-us/azure/architecture/guide/multitenant/approaches/storage-data
- https://learn.microsoft.com/en-us/azure/azure-sql/database/saas-tenancy-app-design-patterns
- https://learn.microsoft.com/en-us/azure/azure-sql/database/saas-tenancy-elastic-tools-multi-tenant-row-level-security
- https://learn.microsoft.com/en-us/ef/core/miscellaneous/multitenancy
- https://github.com/Microsoft/WingtipTicketsSaaS-DbPerTenant and https://github.com/Microsoft/WingtipTicketsSaaS-MultiTenantDb
- https://github.com/microsoft/sql-server-samples (wide-world-importers/wwi-ssdt)
- https://github.com/abpframework/abp and https://abp.io/docs/latest/modules/saas
- https://github.com/keycloak/keycloak (model/jpa entities)
- https://github.com/getlago/lago-api (`db/structure.sql`)
