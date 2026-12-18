# Database analysis — <Project name>

| | |
|---|---|
| Date | <yyyy-mm-dd> |
| Analyzed by | <AI tool + person who ran it> |
| Sources | <code only / code + dev database `<server/db>` (never production)> |
| Engine / ORM | <SQL Server 2022 / EF Core 9> |
| Size | <N tables, N SQL schemas, N migrations, largest tables and row counts if known> |
| Tenancy | <single tenant / shared DB with `TenantId` / DB per tenant> |
| Closest domain reference(s) | <references/domain-….md (+ another if the project spans two)> |

## 1. Summary

<3–6 sentences a manager can read: overall state, the biggest risks in plain words, what to do first.>

| Severity | Count |
|---|---|
| Critical | |
| High | |
| Medium | |
| Low | |

## 2. Scorecard

| Area | Rating | Main reason |
|---|---|---|
| Integrity | Good / Needs work / At risk | |
| Types | | |
| Modeling | | |
| Tenancy & security | | |
| Performance | | |
| Stability & operations | | |
| Naming & documentation | | |

Rating: **At risk** = any Critical · **Needs work** = any High, or a systemic Medium · **Good** = neither.

## 3. Findings

Most severe first. Evidence is a `file:line`, an audit-script row, or for something absent the search
and its scope (`grep "HasQueryFilter" src/ → 0 matches`). Secrets, logins and server hosts are masked
(`Password=****`). When a severity differs from the checklist default, say why:
`Critical (raised from High: …)`.

| # | Severity | CheckId | Table / area | Evidence | Problem and impact | Fix |
|---|---|---|---|---|---|---|
| 1 | Critical | SEC-01 | | `src/…/AppDbContextFactory.cs:14` | | |
| 2 | High | INT-02 | | | | |

## 4. Compared with the domain reference

Concepts the reference has that this database lacks, and the bug each absence causes.

| Missing concept | What goes wrong without it | Reference section |
|---|---|---|
| <e.g. status history on orders> | <no audit trail for disputes> | <domain-ecommerce.md → sales> |

## 5. How the code uses the database

<Reads: queries in loops, missing paging, missing AsNoTracking, string-built SQL, tenant filters
bypassed with IgnoreQueryFilters. Writes: check-then-act outside transactions, lost updates on
stock/balances, unsafe retries, COUNT+1 numbering. Each with file:line; serious ones are also findings above.>

## 5a. Other findings (not database)

<Problems seen on the way that are outside the database: committed JWT/API keys, missing auth on an
endpoint. One line each with file:line, masked. No fix plan here; hand them to the owner.>

## 6. Fix plan

Each schema fix is written as expand/contract steps (see `standards.md`). One wave = one or more
releases; don't mix waves in a single migration.

### Wave 1 — Critical (security, tenant leaks, backups, keys near their limit)

| Finding # | Step | Release | Migration / action | Data cleanup or backfill | How to verify |
|---|---|---|---|---|---|
| 1 | 1. Expand | R1 | | | |
| 1 | 2. Migrate data | R1 (background job) | | | |
| 1 | 3. Switch code | R2 | | | |
| 1 | 4. Contract | R3 | | | |

### Wave 2 — High, plus Medium items that cause wrong data (FKs, unique keys, money and date types, snapshots, CHECKs)

| Finding # | Step | Release | Migration / action | Data cleanup or backfill | How to verify |
|---|---|---|---|---|---|

### Wave 3 — Performance

With a database, measure before and after. Code-only: leave Before/After as "measure before merging".

| Finding # | Change | Query it helps (file:line) | Before (ms / reads) | After | Notes |
|---|---|---|---|---|---|

### Wave 4 — Hygiene (do when those tables change anyway)

- <naming, audit columns, documentation>

## 7. Open questions

| Question | Who decides | Blocks finding # |
|---|---|---|

## 8. Not checked

<What this analysis could not see: e.g. no live DB access so row counts, fragmentation, backups and
index usage were not checked; modules skipped.>
