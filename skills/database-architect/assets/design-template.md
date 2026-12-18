# <Project> — Database Design

Owner: · Reviewers: · Status: Draft / Approved · Date:

## 1. Summary

What the system stores, in three sentences. DB engine and version. Tenancy pattern.

## 2. Discovery answers

Copy the table from `DB_STANDARDS.md` section 1 and answer every row.
Unknown answers become open questions:

| Open question | Owner | Due |
|---|---|---|

## 3. Modules and schemas

| Schema | Owns | Main tables |
|---|---|---|

## 4. ERD

See `docs/db/erd.md` (Mermaid `erDiagram`).

## 5. Table specs

### <schema>.<Table>

Purpose:

| Column | Type | Null | Default | Key / Index | Notes |
|---|---|---|---|---|---|

Expected rows per year: · Retention: · Sensitive columns:

## 6. Key queries and indexes

| Screen / API | Filter and sort | Index that serves it |
|---|---|---|

## 7. Deviations from the standards

| Rule | Deviation | Reason |
|---|---|---|

## 8. Denormalizations and snapshots

| Table.Column | Copied from | Why | How it stays correct |
|---|---|---|---|

## 9. Security and retention

Sensitive columns, how each is protected, retention period, purge job.

## 10. Migration and rollout plan

Order of migrations, expand/contract steps, backfills, seed data.

## 11. Review sign-off

Checklist from `.github/pull_request_template.md`, with reviewer names and date.
