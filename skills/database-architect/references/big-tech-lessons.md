# How large companies run their databases — rules to adopt

Collected from published engineering guidance by Microsoft (Azure Architecture Center, Azure SQL,
EF Core, SQL Server samples), GitLab (public database development guides), Stripe, Shopify, Notion,
Figma, GitHub and Vitess/PlanetScale, plus TigerBeetle and Formance for money — research done
December 2026. Each rule has its source so you can read the original.

The SQL Server / EF Core translation is ours where the source uses PostgreSQL, MySQL or Rails.

## 1. Tenancy and scale-out

1. **Every tenant-owned table has a non-null, immutable tenant key that leads the clustered index and
   every unique index.** This keeps the door open to sharding later.
   ([Azure SaaS patterns](https://learn.microsoft.com/en-us/azure/azure-sql/database/saas-tenancy-app-design-patterns))
2. **No table, schema or column per tenant.** Per-tenant customization goes in a custom-field table or
   one bounded JSON column.
   ([Azure storage/data antipatterns](https://learn.microsoft.com/en-us/azure/architecture/guide/multitenant/approaches/storage-data))
3. **Keep a tenant catalog** (tenant → server, database, pool, state, schema version) and automate provisioning.
   (Same, plus [Wingtip Tickets](https://github.com/Microsoft/WingtipTicketsSaaS-DbPerTenant))
4. **Isolate tenants in two layers:** EF global query filter + Row-Level Security via `SESSION_CONTEXT`
   with FILTER and BLOCK predicates; add every new table to the policy.
   ([Azure RLS for multi-tenant](https://learn.microsoft.com/en-us/azure/azure-sql/database/saas-tenancy-elastic-tools-multi-tenant-row-level-security))
5. **Choose the shard key from the data model; keep tables that share it together; no transaction or
   query crosses tenants.** Figma calls these groups "colos"; Shopify's pods don't "allow any actions
   to reach across pods".
   ([Figma](https://www.figma.com/blog/how-figmas-databases-team-lived-to-tell-the-scale/),
   [Shopify pods](https://shopify.engineering/a-pods-architecture-to-allow-shopify-to-scale))
6. **Partition vertically first** (split modules into their own databases), shard only after that.
   (Figma)
7. **If you shard, use many logical shards on fewer physical servers**, with a count that divides
   evenly (Notion: 480 logical shards on 32 databases). Their lesson: "shard earlier".
   ([Notion](https://www.notion.com/blog/sharding-postgres-at-notion))
8. **The shard key never changes after insert;** queries that don't filter by it need a lookup table.
   ([Vitess vindexes](https://vitess.io/docs/reference/features/vindexes/))

## 2. Schema changes without downtime

9. **Schema changes only through the pipeline.** The application must work with schema version N and
   N−1, so deploys and rollbacks are safe. (Azure antipatterns)
10. **Expand → migrate → contract.** To drop a column: stop using it in release M (EF: remove it from the
    model, keep it in the database), drop it in M+1, clean up in M+2. Never rename or drop in one step.
    ([GitLab: avoiding downtime](https://docs.gitlab.com/development/database/avoiding_downtime_in_migrations/))
11. **Pre-deploy migrations are additive and fast (GitLab target ≤ 3 minutes); slower ones run after
    deploy (≤ 10 minutes); data backfills run as idempotent, batched background jobs — never inside a
    schema migration.**
    ([GitLab migration style guide](https://docs.gitlab.com/development/migration_style_guide/),
    [batched background migrations](https://docs.gitlab.com/development/database/batched_background_migrations/))
12. **NOT NULL is added after the code that fills the column has shipped** and the backfill is done. (GitLab)
13. **Every migration has a Down (or a documented no-op); production rolls forward.** (GitLab)
14. **Indexes on large tables are built online:** `CREATE INDEX … WITH (ONLINE = ON)` on SQL Server
    (Enterprise/Azure SQL), `CREATE INDEX CONCURRENTLY` on PostgreSQL (outside a transaction).
    ([GitLab indexes](https://docs.gitlab.com/development/database/adding_database_indexes/))
15. **Foreign keys on big existing tables:** add `WITH NOCHECK` (PostgreSQL `NOT VALID`), clean the data,
    then validate in a separate migration (`ALTER TABLE … WITH CHECK CHECK CONSTRAINT`).
    ([GitLab foreign keys](https://docs.gitlab.com/development/database/foreign_keys/))
16. **Reshape a hot table by dual writing:** write both shapes → backfill → verify with shadow reads →
    switch reads → switch writes → remove the old shape. Small steps.
    ([Stripe online migrations](https://stripe.com/blog/online-migrations))
17. **Avoid trigger-heavy online migration tools on hot tables;** prefer throttleable, pausable tools
    tested on a replica. ([GitHub gh-ost](https://github.blog/news-insights/company-news/gh-ost-github-s-online-migration-tool-for-mysql/))

## 3. Constraints, indexes and types

18. **Every FK column is indexed (FK column first) and states its ON DELETE behaviour.** (GitLab foreign keys)
19. **Across databases or for huge cascades, use "loose" foreign keys:** record deletions, clean up
    asynchronously in batches.
    ([GitLab loose FKs](https://docs.gitlab.com/development/database/loose_foreign_keys/))
20. **Bound every variable-length column;** JSON ≤ 64 KB with an `ISJSON` CHECK. (GitLab style guide;
    WideWorldImporters uses `CHECK (ISJSON(...) <> 0)`)
21. **Every index is justified by a query plan;** GitLab's soft limit is 15 indexes per table; drop an
    unused index only after watching usage for a long period. (GitLab indexes)
22. **bigint for high-volume tables;** IDs created outside the database are time-ordered, never random.
    ([TigerBeetle data modeling](https://docs.tigerbeetle.com/coding/data-modeling/))
23. **Business duplicate keys are unique constraints in their scope,** e.g. `(TenantId, SubscriptionId,
    TransactionId)` or `(LedgerId, IdempotencyKey)`.
    ([Lago](https://github.com/getlago/lago-api), [Formance](https://github.com/formancehq/ledger))
24. **System-versioned temporal tables for master/config data, not for high-volume transactions.**
    ([WideWorldImporters](https://github.com/microsoft/sql-server-samples))

## 4. Volume and retention

25. **Partition append-heavy tables by time** (audit, usage events, ledger entries, messages). The
    partition key is part of the primary key, every unique index, and the common queries.
    ([GitLab partitioning](https://docs.gitlab.com/development/database/partitioning/); WideWorldImporters
    `PS_TransactionDate`; Canvas LMS partitions `messages` weekly)
26. **Every new table's design states expected rows at 3/6/12 months and reads/writes per hour;**
    every migration review includes the generated SQL and query plans on worst-case data.
    ([GitLab database review](https://docs.gitlab.com/development/database_review/))
27. **Keep history only where it is needed;** Open edX stores module history only for graded problems
    "so that the table doesn't explode in size".

## 5. Money, retries and events

28. **Every create or money-moving API call takes an Idempotency-Key:** unique per tenant, store a hash
    of the request and the response, return 409 while in progress, reject a different payload with the
    same key, keep keys ≥ 24 hours.
    ([Stripe](https://docs.stripe.com/api/idempotent_requests), [Brandur](https://brandur.org/idempotency-keys))
29. **Financial and audit rows are immutable; corrections are compensating entries.**
    ([TigerBeetle transfers](https://docs.tigerbeetle.com/reference/transfer/), Formance)
30. **Events are written to an outbox table in the same transaction** as the data change.
    (Brandur `staged_jobs`; Microsoft eShop `IntegrationEventLog`)

## How to apply these in a review

- Rules 1–4, 10–15, 18, 20 and 28–30 apply to every project from day one.
- Rules 5–8 matter only when one database can't hold the load; design so they stay possible
  (tenant-leading keys, no cross-tenant joins) but don't shard early unless the numbers say so.
- When a design breaks one of these rules, name the rule number and the reason in `docs/db/design.md`.
