## What changed

<!-- One or two sentences. -->

## Database checklist (delete this section if the PR has no schema change)

Standards: `{{SKILL_PATH}}/references/standards.md` + `docs/db/PROJECT_DB_RULES.md`

- [ ] `docs/db/design.md` and `docs/db/erd.md` updated
- [ ] Names follow the standards and are spelled correctly
- [ ] Standard columns, tenant key and soft-delete filters present where required
- [ ] Every string has a max length; money is decimal; timestamps are UTC
- [ ] Every FK has an explicit delete behaviour; business uniqueness is a tenant-scoped unique index
- [ ] New queries have supporting indexes; list APIs are paginated
- [ ] Migration SQL generated and read; no unintended data loss
- [ ] Breaking changes split into expand / contract releases
- [ ] No credentials or connection strings in committed files
- [ ] Sensitive columns encrypted / listed with a retention period
- [ ] AI review run (database-architect REVIEW mode) and findings addressed
