# TPSK → Finance & Office Outbox Setup

This feature branch adds a transactional source outbox and a signed dispatcher. It is not deployed and the SQL migration has not been applied to the hosted operational database.

## Events

- `trip.operational_snapshot`: trip ID, name, destination, date, armada, minimum selling price, base price, capacity and occupied seats.
- `participant.payment_ledger_snapshot`: source ledger ID, participant ID, Trip ID, amount_paid, payment_status and source created_at.

These are operational snapshots only. They do **not** create an invoice, cash movement, receipt, journal or verified payment in Finance & Office. `harga_jual_min` is not an accepted final commercial amount. `ledgers.amount_paid` has no payment method/reference/evidence in the source model currently inspected.

## Environment variables

Configure only in an isolated UAT environment first:

- `FINANCE_OFFICE_WEBHOOK_URL`: Finance receiver URL.
- `TPSK_FINANCE_HMAC_SECRET`: shared secret used to sign `timestamp.event_id.rawBody`. Set the same secret value as `TPSK_INTEGRATION_HMAC_SECRET` in the Finance & Office receiver.
- `CRON_SECRET`: protects the dispatcher endpoint.
- `SUPABASE_SERVICE_ROLE_KEY` and `NEXT_PUBLIC_SUPABASE_URL`: existing server-only TPSK Supabase configuration; never expose the service key to browser code.
- Existing `SUPABASE_SERVICE_ROLE_KEY`: used only by server-side dispatcher.

## Delivery behavior

- Database triggers write an outbox row in the same transaction as the Trip/ledger change.
- Dispatcher sends at most 50 pending events per request.
- Every retry reuses the persisted `event_id`; Finance receiver must be idempotent.
- Dispatcher checks `next_attempt_at`, applies exponential retry delays capped at one hour, and moves events to `dead_letter` after ten failed attempts.
- Successful HTTP response marks the outbox row delivered. Failures increment attempts and preserve the row for retry.
- Concurrent dispatchers may send the same event; receiver idempotency is mandatory. A lease/claim queue and alerting still need UAT approval.

## Before applying

1. Verify the actual hosted table columns in a disposable Supabase branch. This script is based on source fields observed in the current TPSK repository, not a production catalog dump.
2. Run migration in local Supabase and test insert/update triggers.
3. Configure UAT-only secrets and a Finance UAT receiver.
4. Test retries, duplicate events, HMAC tampering, event ordering and privacy.
5. Do not apply to production until separate approval.

## Audit notes — still not production-ready

- The current trigger uses an MD5 snapshot digest as both payload_hash and source_version. A digest is not a monotonic version number. The Finance receiver currently accepts source_version as an opaque string and does not reject stale/out-of-order snapshots. Replace this with a monotonic aggregate version and make the receiver/list queries version-aware before enabling replay.
- The Finance receiver calculates SHA-256 over the complete signed request body. The source payload_hash is currently MD5 and is not validated by that receiver. Do not treat payload_hash as a cryptographic integrity control; align the hash contract or remove the redundant field.
- The dispatcher has no lease/claim state. Concurrent dispatchers can send the same pending event; receiver idempotency protects duplicate writes but does not guarantee per-aggregate ordering.
- If Finance returns success but the source update marking the event delivered fails, the dispatcher leaves the event pending without incrementing attempts or scheduling a backoff. The event may be sent again immediately. Add a recoverable delivery-state/claim mechanism and alerting.
- The implemented exponential delay is capped at one hour, not six hours. The setup guide now reflects the code behavior.

These items require an isolated source Supabase replay and Finance receiver integration test. This branch and its migration remain unmerged and unapplied.
