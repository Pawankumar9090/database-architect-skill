# database-architect — an AI skill for designing and auditing databases

One skill that makes any AI coding tool (Claude Code, GitHub Copilot, Cursor, Codex, Gemini CLI)
design, analyze and review databases by one set of rules (`references/standards.md`) and reference
schemas built from real open-source projects. It follows the open
[Agent Skills](https://agentskills.io/specification) format, so the same folder works in every tool that
supports skills, and a pointer in `AGENTS.md` covers tools that don't.

## Quick start

### Claude Code plugin (easiest)

Inside Claude Code:

```
/plugin marketplace add Pawankumar9090/database-architect-skill
/plugin install database-architect@database-architect-skill
```

Run `/reload-plugins` (or start a new session), then ask in plain words (*"analyze our database"*) or type
`/database-architect:database-architect` followed by the request. To get the latest version later, run
`/plugin marketplace update database-architect-skill`, then `/plugin` → **Installed** → update.

### Any AI tool (installer)

```powershell
git clone https://github.com/Pawankumar9090/database-architect-skill.git
cd database-architect-skill
powershell -ExecutionPolicy Bypass -File .\install.ps1 -User     # macOS/Linux: ./install.sh --user
```

This installs the skill for your user account (`~/.claude/skills/` and `~/.agents/skills/`), so it works in
every project on that PC. No installer? Copy `skills/database-architect` into `~/.claude/skills/` by hand
(Windows: `C:\Users\<name>\.claude\skills\`). To add it to one project for the whole team instead, see
[Install into a project](#install-into-a-project).

**In Claude Code:** open a project, run `claude`, then ask in plain words (*"analyze our database"*) or type
`/database-architect` followed by the request. To check it is installed, type `/` and look for
`database-architect`; if it is missing, run `/reload-skills`.

**In the claude.ai app:** zip the `skills/database-architect` folder and upload it as a skill in the app's
settings (code execution must be on).

## What the skill does

| Ask your AI tool | Mode | Output |
|---|---|---|
| "Design the database for our new hotel project" / "add tables for transport fees" | **DESIGN** | Discovery questions → `docs/db/requirements.md`, `erd.md` (Mermaid), `design.md`, entity + configuration code, self-review |
| "Analyze our database and tell me how to make it more correct and stable" | **ANALYZE** | `docs/db/analysis-<date>.md`: scorecard, findings with `file:line` evidence, fix plan in waves with expand/contract migration steps |
| "Review my migration before I commit" | **REVIEW** | Verdict (Ready / Ready after fixes / Blocked) + findings table |
| "What database structure should an e-commerce site use?" | **REFERENCE** | Modules, ERD, tables, key decisions and which big project does it that way |

## What's inside

```
skills/database-architect/
  SKILL.md                          the instructions every AI tool loads
  references/
    standards.md                    team rules (MUST/SHOULD) — the single source of truth
    discovery.md                    questions to ask before designing
    schema-sources.md               where the schema lives in EF Core, Prisma, Django, Rails, Laravel, JPA, …
    review-checklist.md             migration / PR review checklist
    analysis-checklist.md           ~60 checks with IDs (INT, TYP, MOD, TEN, SEC, PERF, STB, NAM, DOC)
    domain-ecommerce.md             reference schemas built from real open-source projects:
    domain-school-erp-lms.md          eShop, nopCommerce, Saleor, Medusa, Magento, Online Boutique;
    domain-hotel-booking.md           Canvas, Moodle, Open edX, Gibbon, OpenEMIS, Fedena;
    domain-inventory-warehouse.md     QloApps, OCA PMS, OFBiz; WideWorldImporters, Odoo, ERPNext;
    domain-saas-multitenant.md        Azure SaaS guidance, Wingtip, ABP, Keycloak, Lago;
    domain-ledger-payments.md         Formance, TigerBeetle, Bank of Anthos, Stripe
    big-tech-lessons.md             30 rules from Microsoft, GitLab, Stripe, Shopify, Notion, Figma, GitHub
  scripts/
    sqlserver-audit.sql             read-only catalog audit (SQL Server 2017+)
    postgres-audit.sql              read-only catalog audit (PostgreSQL 12+)
  assets/
    design-template.md              template for docs/db/design.md
    analysis-report-template.md     template for the analysis report
repo-files/                         copied into each project by the installer
  pointer-section.md                section added to AGENTS.md, CLAUDE.md, copilot-instructions.md
  .cursor/rules/database.mdc        Cursor rule for DB files
  docs/db/PROJECT_DB_RULES.md       per-project facts and overrides
  .github/pull_request_template.md  DB checklist (with -WithCI)
  .github/workflows/db-review.yml   build + model/migration sync + credential scan + AI review (with -WithCI)
install.ps1 / install.sh            installers
```

## Install into a project

Windows:

```powershell
.\install.ps1 -Target C:\src\MyShop            # skill + pointers + PROJECT_DB_RULES.md
.\install.ps1 -Target C:\src\MyHotel -WithCI    # also PR template + GitHub Actions review
```

macOS / Linux / Git Bash:

```bash
./install.sh ~/src/MyShop
./install.sh ~/src/MyHotel --with-ci
```

What it does:

| Step | Result |
|---|---|
| Copies the skill to `.agents/skills/` and `.claude/skills/` (default) | Claude Code reads `.claude/skills`; Copilot reads `.github/skills`, `.claude/skills` or `.agents/skills`; Cursor reads `.agents/skills`, `.cursor/skills` and `.claude/skills`; Codex reads `.agents/skills` |
| Adds a marked section to `AGENTS.md`, `CLAUDE.md`, `.github/copilot-instructions.md` | Tools load the skill even when they don't pick it automatically. Existing content is kept; re-running replaces only our section |
| Adds `.cursor/rules/database.mdc` | Cursor attaches the rule when DB files are open |
| Creates `docs/db/PROJECT_DB_RULES.md` (never overwritten) | Project facts and overrides: engine, tenant key, projects, exceptions |

Options: `-Tools claude,agents,github,cursor,gemini` (Gemini also gets `GEMINI.md`), `-WithCI`,
`-Force` (replace an existing Cursor rule/workflow/PR template), `-User` (install for your user account
in `~/.claude/skills` and `~/.agents/skills` — handy for trying it before adding it to a repo).
Bash uses `--tools`, `--with-ci`, `--force`, `--user`.

Alternative: the community `npx skills add https://github.com/Pawankumar9090/database-architect-skill` CLI
can also install the skill folder for many agents; the installer above additionally adds the pointers and
`PROJECT_DB_RULES.md`.

If Windows says running scripts is disabled, start the installer with
`powershell -ExecutionPolicy Bypass -File .\install.ps1 …`.

After installing:

1. Fill in `docs/db/PROJECT_DB_RULES.md`.
2. With `-WithCI`: set `DATA_PROJECT`, `STARTUP_PROJECT`, the .NET version and the `ANTHROPIC_API_KEY`
   secret in `.github/workflows/db-review.yml` (or delete the `ai-review` job).
3. Commit. Then ask: *"Analyze our database"*, *"Design the tables for the library module"*,
   *"Review this migration"*, *"What DB structure for a hotel booking app?"*

## Running the audit scripts (optional, for ANALYZE)

Only against a **local, dev or staging copy** — never production. Both scripts are read-only.

```powershell
# SQL Server (set @TenantColumn etc. at the top of the script first)
sqlcmd -S "(localdb)\MSSQLLocalDB" -d MyDb -E -i .agents\skills\database-architect\scripts\sqlserver-audit.sql -o audit.txt -W -s "|"
```

```bash
# PostgreSQL (set tenant_column etc. in audit_params at the top first)
psql -h localhost -d mydb -f .agents/skills/database-architect/scripts/postgres-audit.sql > audit.txt
```

Give `audit.txt` to the AI tool in ANALYZE mode. Both scripts were tested against databases with
planted design flaws (SQL Server 2025 LocalDB, PostgreSQL 18) and found every one.

## Keep it current

- Change rules in this kit first (`skills/database-architect/references/standards.md`), then re-run the
  installer in each repo. The copied skill folder is replaced on each run, so project-specific rules go
  in `docs/db/PROJECT_DB_RULES.md`, never in the copy.
- Add a domain: write `references/domain-<name>.md` with the same sections as the others (questions,
  modules, tables, ERD, decisions with sources, volume, pitfalls, sources) and add it to the table in `SKILL.md`.

## License

MIT. See [LICENSE](LICENSE).
