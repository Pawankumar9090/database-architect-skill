# Domain reference: Double-entry ledger, wallets and payments

Based on **Formance Ledger**, **TigerBeetle**, Google's **Bank of Anthos**, **Lago** (wallets),
Stripe's idempotency design (Stripe docs and blog; Brandur Leach's idempotency-keys write-up) and
SQL Server ledger tables (Microsoft) — research done December 2026.
Use for wallets, prepaid credits, fee collection, marketplace payouts, loyalty points, and the money
side of any product.

Conventions: SQL Server + EF Core, PascalCase plural tables, PK bigint on journal tables, amounts
`decimal(18,2)` (use `decimal(19,4)` only if the product needs sub-cent amounts, and decide one scale
per ledger), UTC `datetime2`, enums `tinyint` + CHECK, `TenantId` as in `domain-saas-multitenant.md`.

## Questions that change this model

1. What moves money: top-ups, purchases, refunds, fees, payouts, transfers between users?
2. Can a balance go negative (credit limit) or never?
3. Holds/authorizations (reserve now, capture later)?
4. More than one currency? FX conversion?
5. Back-dated entries (bank statement imported late)? A period close / lock date?
6. Is this the official accounting ledger, or a product ledger that feeds an accounting system (Tally, Zoho, SAP)?
7. Payment gateways (Razorpay, Stripe, PayU) and their webhook model?

## Tables

| Table | Purpose | Key columns | Keys / indexes |
|---|---|---|---|
| `ledger.Ledgers` | One per tenant per currency | TenantId, Code varchar(50), CurrencyCode char(3), AssetScale tinyint (2 for INR) | UQ(TenantId, Code) |
| `ledger.Accounts` (bigint) | Chart of accounts and per-user accounts | TenantId, LedgerId, Code varchar(200) (`wallet:student:123`, `platform:revenue`, `gateway:razorpay:clearing`), AccountType (Asset/Liability/Equity/Income/Expense), BalanceRule (None/DebitsMustNotExceedCredits/CreditsMustNotExceedDebits), OwnerType varchar(50) NULL, OwnerId bigint NULL, Status, ClosedAtUtc | UQ(LedgerId, Code); IX(OwnerType, OwnerId) |
| `ledger.AccountBalances` | **The only mutable ledger table** | AccountId (PK and FK, 1:1), DebitsPosted, CreditsPosted, DebitsPending, CreditsPending (CHECK >= 0), LastEntryId bigint | PK(AccountId) |
| `ledger.Transactions` (bigint) | Journal header, append-only | TenantId, LedgerId, Code smallint (TopUp/Purchase/Refund/Fee/Payout/Reversal…), IdempotencyKey varchar(100) NOT NULL, Reference varchar(100) NULL (invoice no.), Phase (Single/Pending/Post/Void), PendingTransactionId NULL, ReversesTransactionId NULL, EffectiveAtUtc, PostedAtUtc, ExpiresAtUtc NULL, Description nvarchar(300), MetadataJson nvarchar(4000) CHECK(ISJSON) | **UQ(LedgerId, IdempotencyKey)** (permanent); filtered UQ(PendingTransactionId) and UQ(ReversesTransactionId) WHERE NOT NULL (resolve/reverse at most once); IX(LedgerId, Reference) |
| `ledger.Entries` (bigint) | Postings (legs), append-only, ≥ 2 per transaction | TransactionId, AccountId, Direction (1 = Debit, 2 = Credit), Amount CHECK > 0, BalanceAfter, EffectiveAtUtc | IX(AccountId, Id) INCLUDE(Direction, Amount, BalanceAfter); IX(TransactionId); partition by EffectiveAtUtc when large |
| `ledger.Wallets` | Product-facing wrapper over a liability account | TenantId, AccountId (unique), OwnerType, OwnerId, CurrencyCode, Status, ExpiresAtUtc | UQ(TenantId, OwnerType, OwnerId, CurrencyCode). **No balance column** |
| `pay.Payments` | Gateway payment state machine | TenantId, InvoiceId NULL, WalletId NULL, Provider varchar(30), ProviderPaymentId varchar(100) NULL, IdempotencyKey varchar(255), Amount, CurrencyCode, Status (Created/Pending/Succeeded/Failed/Canceled), FailureCode, SucceededAtUtc, LedgerTransactionId NULL | UQ(TenantId, IdempotencyKey); filtered UQ(Provider, ProviderPaymentId); IX(InvoiceId) |
| `pay.Refunds` | Refunds | PaymentId, Amount, Status, ProviderRefundId NULL, Reason, LedgerTransactionId NULL | Filtered UQ(PaymentId, ProviderRefundId) |
| `pay.ProviderWebhookEvents` | Webhook inbox | Provider, ProviderEventId varchar(100), EventType, PayloadJson, ReceivedAtUtc, ProcessedAtUtc NULL, Attempts, LastError nvarchar(1000) | **UQ(Provider, ProviderEventId)** |
| `ops.IdempotencyKeys` | API-level retries (Stripe pattern) | TenantId, IdempotencyKey varchar(255), RequestMethod, RequestPath, RequestHash varbinary(32), RecoveryPoint varchar(50), LockedAtUtc NULL, ResponseCode smallint NULL, ResponseBodyJson NULL, ExpiresAtUtc | UQ(TenantId, IdempotencyKey); IX(ExpiresAtUtc) for the cleanup job |
| `ops.OutboxMessages` (bigint) | Events written in the same transaction | TenantId, MessageType varchar(200), PayloadJson, OccurredAtUtc, ProcessedAtUtc NULL, Attempts | Filtered IX(OccurredAtUtc) WHERE ProcessedAtUtc IS NULL |

## ERD

```mermaid
erDiagram
  Ledgers ||--o{ Accounts : contains
  Accounts ||--|| AccountBalances : balance
  Accounts ||--o| Wallets : exposes
  Ledgers ||--o{ Transactions : records
  Transactions ||--|{ Entries : legs
  Accounts ||--o{ Entries : posted
  Transactions |o--o| Transactions : reverses
  Wallets ||--o{ Payments : topped_up_by
  Payments ||--o{ Refunds : has
  Payments |o--o| Transactions : booked_as
  Refunds |o--o| Transactions : booked_as
  ProviderWebhookEvents }o--o| Payments : updates
```

## How posting works (one database transaction)

1. Insert `ledger.Transactions` — a duplicate `IdempotencyKey` hits the unique index: return the
   original result instead of posting twice.
2. For each leg, in ascending `AccountId` order (avoids deadlocks), update the balance with a guard:
   `UPDATE ledger.AccountBalances SET DebitsPosted = DebitsPosted + @amt
   WHERE AccountId = @wallet AND CreditsPosted - DebitsPosted >= @amt` — 0 rows = insufficient funds, roll back.
3. Insert `ledger.Entries` with `BalanceAfter`.
4. Check Σdebits = Σcredits for the transaction (in the posting procedure/service), insert the outbox
   row, commit.
5. Nightly reconciliation: per account, SUM(entries) = AccountBalances; per transaction, debits = credits.

## Key design decisions

| Decision | Why | Source |
|---|---|---|
| Header + legs (Transactions/Entries), balanced per transaction | Fees, tax and splits are just extra legs | Formance `transactions` + `moves`; TigerBeetle (Bank of Anthos's single from/to row is the counter-example) |
| Append-only: DENY UPDATE/DELETE to the app role + INSTEAD OF trigger that THROWs, or SQL Server 2022+ `LEDGER = ON (APPEND_ONLY = ON)` | Tamper resistance; failures are loud | Bank of Anthos uses a rule that silently does nothing (counter-example); SQL Server ledger tables |
| Balances as cumulative debits/credits, updated with a conditional UPDATE in the same transaction | Atomic overdraft guard, no check-then-insert race | TigerBeetle balance flags; Formance `accounts_volumes` |
| Ledger idempotency key unique forever; API idempotency rows may expire after ≥ 24 h | Retries never double-post | TigerBeetle `id`; Formance `UNIQUE(ledger, idempotency_key)` + hash; Stripe |
| Reusing an idempotency key with a different request body is an error | Catches client bugs | Stripe; Formance `idempotency_hash` |
| Corrections only by reversal transactions; holds as Pending → Post/Void | History is never erased | TigerBeetle two-phase transfers; Formance "compensating transaction" |
| `EffectiveAtUtc` (business time) separate from `PostedAtUtc` (insert time) | Back-dated entries and correct statements | Formance `effective_date` vs `insertion_date` |
| One currency per ledger; FX = two linked transactions | No mixed-currency sums | TigerBeetle "only accounts on the same ledger can transact" |
| Wallet = liability account; the balance lives only in `AccountBalances` | One source of truth | Lago's ~8 cached wallet balance columns are the counter-example |
| Payment state machine separate from the ledger; book the ledger only on `Succeeded`; webhook inbox deduplicated | Gateways send duplicates and out-of-order events | Lago inbound webhooks; Stripe |
| Outbox row in the same transaction | Events never lost or sent for rolled-back work | Brandur's `staged_jobs`; eShop IntegrationEventLog |
| Optional hash chain on transactions | Tamper evidence | Formance log hash chain |

## Pitfalls seen in real projects

- float/real for amounts or rates (Lago `taxes_rate double precision`). Rounding to the ledger's scale must be deterministic, with a defined account for remainders.
- Duplicate detection in memory, or a balance check made by HTTP call before the insert (Bank of Anthos) — race conditions.
- UPDATE/DELETE on entries to "fix" data; an append-only rule that silently no-ops.
- Several cached balances with "needs refresh" flags (Lago wallets).
- Plaintext government IDs (Bank of Anthos `users.ssn`).

## Sources

- https://github.com/formancehq/ledger (v2 migrations; docs data model)
- https://docs.tigerbeetle.com/coding/data-modeling/ and https://docs.tigerbeetle.com/reference/transfer/
- https://github.com/GoogleCloudPlatform/bank-of-anthos (ledger-db `0_init_tables.sql`, `LedgerWriterController.java`)
- https://github.com/getlago/lago-api (`db/structure.sql`: wallets, wallet_transactions, idempotency_records)
- https://stripe.com/blog/idempotency and https://docs.stripe.com/api/idempotent_requests
- https://brandur.org/idempotency-keys
- https://learn.microsoft.com/en-us/sql/relational-databases/security/ledger/ledger-append-only-ledger-tables
