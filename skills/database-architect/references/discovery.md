# Discovery questions

Ask these before designing any table. Ask one area at a time, offer likely answers as options,
and record every answer in `docs/db/requirements.md`. "Don't know yet" is a valid answer: record
it as an open question with an owner and a date. Skip questions the repo already answers.

## The five questions that change a model the most

Ask these first. A wrong answer here causes a rebuild, not a migration.

1. **Tenancy.** Will one deployment serve many customers (schools, hotels, shops)? Can data ever be
   shared between them? → tenant key on every table, or a database per tenant.
2. **History.** When a value changes (price, fee, address, status), must we still know the old value
   and who changed it? → snapshots, history tables, temporal tables, effective dating.
3. **Volume.** Rows per year in the biggest tables, and growth over 3 years? → bigint keys,
   partitioning, archiving, read replicas.
4. **Money and quantities.** Do we store money, stock, balances or seats that must never go wrong?
   → decimal types, ledgers, concurrency tokens, idempotency keys.
5. **Deletion and retention.** Can records be deleted? For how long must we keep them by law?
   → soft delete, archive tables, purge jobs.

## All areas

| Area | Question | Drives |
|---|---|---|
| Domain | What are the core things (nouns) and what happens to them (verbs)? | Tables and relationships |
| Domain | Which data is master/reference and which is transactional? | Lookup tables, seeding, caching |
| Tenancy | One customer or many? Any data shared across tenants? Will a large tenant ever need its own database? | Tenant key, database-per-tenant |
| Volume | Rows/year for the 5 biggest tables; 3-year growth | Key types, partitioning, archiving |
| Access patterns | Top 10 screens/APIs: what they filter, sort and search on | Indexes |
| Reporting | Which reports, dashboards, exports? Real-time or day-old OK? | Reporting tables, replica, warehouse |
| History | Who changed what, and old values needed? Which entities? | Audit columns, history/temporal tables |
| Deletion | Can rows be deleted? Legal retention? | Soft delete, archive, purge |
| Concurrency | Can two users edit the same record? Can two buyers take the last item/seat/room? | Row version, locking strategy |
| Time and money | Time zones? Currencies? Academic or fiscal years? Tax rules? | UTC, decimal precision, period tables |
| Language | Content in several languages? | nvarchar, translation tables |
| Files | Documents, images, PDFs? Size? | Blob storage + metadata table |
| Sensitive data | Personal or financial fields? Which law (India DPDP Act 2023, GDPR)? | Encryption, masking, retention |
| Integrations | Payment gateways, SMS/email, ERP, OTAs, other systems? | External reference columns, idempotency keys, outbox |
| Configuration | Settings or features that differ per customer or plan? | Settings tables, JSON columns, feature flags |
| Search | Free-text or fuzzy search needed? | Full-text index or search engine |
| Offline / mobile | Do apps create data offline and sync later? | GUID keys, sync columns, conflict rules |
| Availability | Data loss allowed (RPO)? Downtime allowed (RTO)? | Backup and restore plan |

## How to record answers (`docs/db/requirements.md`)

```markdown
# <Project> — database requirements
Date: · Answered by:

| Area | Answer | Design consequence |
|---|---|---|

## Open questions
| Question | Owner | Due |
|---|---|---|
```
