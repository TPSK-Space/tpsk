-- Finance & Office integration outbox.
-- Apply only after the source schema is verified in a disposable Supabase branch.
begin;

create table if not exists public.finance_outbox (
  event_id uuid primary key default gen_random_uuid(),
  event_type text not null check (event_type in ('trip.operational_snapshot','participant.payment_ledger_snapshot')),
  aggregate_type text not null check (aggregate_type in ('trip','participant_payment_ledger')),
  aggregate_id text not null,
  payload jsonb not null,
  payload_hash text not null,
  status text not null default 'pending' check (status in ('pending','delivered','dead_letter')),
  attempts integer not null default 0 check (attempts >= 0),
  created_at timestamptz not null default now(),
  next_attempt_at timestamptz not null default now(),
  delivered_at timestamptz,
  last_error text
);

create index if not exists finance_outbox_pending_idx
  on public.finance_outbox(status,next_attempt_at,created_at) where status='pending';
alter table public.finance_outbox enable row level security;
revoke all on public.finance_outbox from public,anon,authenticated,service_role;
grant select,update on public.finance_outbox to service_role;

do $schema_check$
begin
 if not exists(select 1 from information_schema.columns where table_schema='public' and table_name='trips' and column_name='id')
  or not exists(select 1 from information_schema.columns where table_schema='public' and table_name='trips' and column_name='name')
  or not exists(select 1 from information_schema.columns where table_schema='public' and table_name='trips' and column_name='destination')
  or not exists(select 1 from information_schema.columns where table_schema='public' and table_name='trips' and column_name='trip_date')
  or not exists(select 1 from information_schema.columns where table_schema='public' and table_name='trips' and column_name='armada')
  or not exists(select 1 from information_schema.columns where table_schema='public' and table_name='trips' and column_name='harga_jual_min')
  or not exists(select 1 from information_schema.columns where table_schema='public' and table_name='trips' and column_name='base_price')
  or not exists(select 1 from information_schema.columns where table_schema='public' and table_name='trips' and column_name='kapasitas_max')
  or not exists(select 1 from information_schema.columns where table_schema='public' and table_name='trips' and column_name='kapasitas_terisi') then
  raise exception 'TPSK trips schema does not match Finance outbox contract';
 end if;
 if not exists(select 1 from information_schema.columns where table_schema='public' and table_name='trip_participants' and column_name='id')
  or not exists(select 1 from information_schema.columns where table_schema='public' and table_name='trip_participants' and column_name='trip_id')
  or not exists(select 1 from information_schema.columns where table_schema='public' and table_name='trip_participants' and column_name='id')
  or not exists(select 1 from information_schema.columns where table_schema='public' and table_name='ledgers' and column_name='id')
  or not exists(select 1 from information_schema.columns where table_schema='public' and table_name='ledgers' and column_name='participant_id')
  or not exists(select 1 from information_schema.columns where table_schema='public' and table_name='ledgers' and column_name='amount_paid')
  or not exists(select 1 from information_schema.columns where table_schema='public' and table_name='ledgers' and column_name='payment_status')
  or not exists(select 1 from information_schema.columns where table_schema='public' and table_name='ledgers' and column_name='created_at') then
  raise exception 'TPSK participant/ledger schema does not match Finance outbox contract';
 end if;
end;
$schema_check$;

create or replace function public.enqueue_finance_trip_snapshot()
returns trigger language plpgsql security definer set search_path=''
as $function$
declare v_snapshot jsonb;v_hash text;
begin
 v_snapshot:=jsonb_build_object(
  'trip_id',new.id::text,
  'name',new.name,
  'destination',new.destination,
  'trip_date',new.trip_date,
  'armada',new.armada,
  'harga_jual_min',new.harga_jual_min,
  'base_price',new.base_price,
  'kapasitas_max',new.kapasitas_max,
  'kapasitas_terisi',new.kapasitas_terisi
 );
 v_hash:=md5(v_snapshot::text);
 insert into public.finance_outbox(event_type,aggregate_type,aggregate_id,payload,payload_hash)
 values('trip.operational_snapshot','trip',new.id::text,
  jsonb_build_object('trip_id',new.id::text,'source_version',v_hash,'snapshot',v_snapshot),v_hash);
 return new;
end;
$function$;

drop trigger if exists trips_finance_outbox_insert on public.trips;
create trigger trips_finance_outbox_insert
after insert on public.trips
for each row execute function public.enqueue_finance_trip_snapshot();

drop trigger if exists trips_finance_outbox_update on public.trips;
create trigger trips_finance_outbox_update
after update of name,destination,trip_date,armada,harga_jual_min,base_price,kapasitas_max,kapasitas_terisi
on public.trips
for each row
when (old.name is distinct from new.name or old.destination is distinct from new.destination
 or old.trip_date is distinct from new.trip_date or old.armada is distinct from new.armada
 or old.harga_jual_min is distinct from new.harga_jual_min or old.base_price is distinct from new.base_price
 or old.kapasitas_max is distinct from new.kapasitas_max or old.kapasitas_terisi is distinct from new.kapasitas_terisi)
execute function public.enqueue_finance_trip_snapshot();

create or replace function public.enqueue_finance_payment_ledger_snapshot()
returns trigger language plpgsql security definer set search_path=''
as $function$
declare v_trip_id text;v_snapshot jsonb;v_hash text;
begin
 select p.trip_id::text into v_trip_id from public.trip_participants p where p.id=new.participant_id;
 if v_trip_id is null then return new; end if;
 v_snapshot:=jsonb_build_object(
  'ledger_id',new.id::text,'participant_id',new.participant_id::text,'trip_id',v_trip_id,
  'amount_paid',new.amount_paid,'payment_status',new.payment_status,'created_at',new.created_at
 );
 v_hash:=md5(v_snapshot::text);
 insert into public.finance_outbox(event_type,aggregate_type,aggregate_id,payload,payload_hash)
 values('participant.payment_ledger_snapshot','participant_payment_ledger',new.id::text,
  jsonb_build_object('trip_id',v_trip_id,'participant_id',new.participant_id::text,
   'ledger_id',new.id::text,'source_version',v_hash,'snapshot',v_snapshot),v_hash);
 return new;
end;
$function$;

drop trigger if exists ledgers_finance_outbox_insert on public.ledgers;
create trigger ledgers_finance_outbox_insert
after insert on public.ledgers
for each row execute function public.enqueue_finance_payment_ledger_snapshot();

drop trigger if exists ledgers_finance_outbox_update on public.ledgers;
create trigger ledgers_finance_outbox_update
after update of amount_paid,payment_status on public.ledgers
for each row
when (old.amount_paid is distinct from new.amount_paid or old.payment_status is distinct from new.payment_status)
execute function public.enqueue_finance_payment_ledger_snapshot();

revoke all on function public.enqueue_finance_trip_snapshot() from public,anon,authenticated,service_role;
revoke all on function public.enqueue_finance_payment_ledger_snapshot() from public,anon,authenticated,service_role;

commit;

revoke all on function public.enqueue_finance_trip_snapshot() from public,anon,authenticated,service_role;
revoke all on function public.enqueue_finance_payment_ledger_snapshot() from public,anon,authenticated,service_role;
