import assert from "node:assert/strict";
import { readFileSync } from "node:fs";

const migration = readFileSync(new URL("../supabase/migrations/20261219000000_finance_office_outbox.sql", import.meta.url), "utf8");
const participantStart = migration.indexOf("table_name='trip_participants'");
const ledgerStart = migration.indexOf("table_name='ledgers'", participantStart);
assert.ok(participantStart >= 0 && ledgerStart > participantStart, "participant and ledger schema guards must exist");
const participantGuardEnd = migration.indexOf("column_name='trip_id')", participantStart) + "column_name='trip_id')".length;
const participantGuard = migration.slice(participantStart, participantGuardEnd);

assert.ok(participantGuard.length > 0, "participant schema guard must exist");
assert.match(participantGuard, /column_name='id'/, "participant primary key must be checked");
assert.match(participantGuard, /column_name='trip_id'/, "participant Trip foreign key must be checked");
assert.equal((participantGuard.match(/or not exists\s*\(/g) ?? []).length, 1, "participant guard must contain exactly the id and trip_id checks");
assert.equal((participantGuard.match(/column_name='id'/g) ?? []).length, 1, "participant id guard must not be duplicated");
assert.match(migration, /select p\.trip_id::text into v_trip_id from public\.trip_participants p where p\.id=new\.participant_id/, "ledger trigger requires participant.trip_id");
console.log("Finance outbox source-contract checks passed.");
