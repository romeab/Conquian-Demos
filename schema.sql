-- CONQUIÁN TABLE LEDGER — Supabase/Postgres foundation
-- Apply in a NEW Supabase project's SQL Editor. Review with a security-minded
-- engineer before handling real financial records.
--
-- Transaction model (one-on-one results):
--   A player records 1–3 results at once, one per opponent. Each result is its own
--   row with its own confirm / dispute lifecycle.
--     "−" (lost)  → the recorder owes the opponent
--     "+" (won)   → the opponent owes the recorder
--   amount_cents = base_cents × (1 + viejito), base $2–$100 in $2 steps, viejito 0–3.
--   Example: $4 game with 2 viejitos → $12.
--   Only the opponent can confirm or dispute. Confirming creates exactly one debt
--   for that pair; nothing waits on any other result.
create extension if not exists pgcrypto;

create type public.lobby_role as enum ('admin','member');
create type public.result_status as enum ('pending','approved','disputed','withdrawn');
create type public.debt_status as enum ('confirmed','void');
create type public.payment_status as enum ('awaiting_confirmation','confirmed','disputed','cancelled');

create table public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  display_name text not null check (length(trim(display_name)) between 1 and 80),
  created_at timestamptz not null default now()
);

create table public.lobbies (
  id uuid primary key default gen_random_uuid(),
  name text not null check (length(trim(name)) between 1 and 80),
  created_by uuid not null references public.profiles(id),
  created_at timestamptz not null default now()
);
create table public.lobby_members (
  lobby_id uuid not null references public.lobbies(id) on delete cascade,
  user_id uuid not null references public.profiles(id),
  role public.lobby_role not null default 'member',
  joined_at timestamptz not null default now(),
  left_at timestamptz,
  primary key (lobby_id,user_id)
);
-- A lobby creator becomes its administrator (moderator) automatically.
create or replace function public.add_lobby_creator_as_admin()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  insert into public.lobby_members(lobby_id,user_id,role) values(new.id,new.created_by,'admin');
  return new;
end; $$;
create trigger lobby_creator_membership after insert on public.lobbies
for each row execute procedure public.add_lobby_creator_as_admin();

create table public.lobby_invites (
  id uuid primary key default gen_random_uuid(),
  lobby_id uuid not null references public.lobbies(id) on delete cascade,
  invite_code_hash text not null unique,
  created_by uuid not null references public.profiles(id),
  expires_at timestamptz not null,
  max_uses integer not null default 1 check(max_uses > 0),
  uses integer not null default 0 check(uses >= 0),
  revoked_at timestamptz,
  created_at timestamptz not null default now()
);

-- One row per recorder–opponent result. batch_id groups the 1–3 results that were
-- submitted together, for display only; it has no effect on approval.
create table public.game_results (
  id uuid primary key default gen_random_uuid(),
  batch_id uuid not null,
  lobby_id uuid not null references public.lobbies(id),
  played_on date not null,
  recorded_by uuid not null references public.profiles(id),
  opponent_id uuid not null references public.profiles(id),
  winner_id uuid not null references public.profiles(id),
  loser_id uuid not null references public.profiles(id),
  base_cents integer not null check(base_cents between 200 and 10000 and base_cents % 200 = 0),
  viejito integer not null default 0 check(viejito between 0 and 3),
  amount_cents integer generated always as (base_cents * (1 + viejito)) stored,
  status public.result_status not null default 'pending',
  dispute_reason text check(length(dispute_reason) <= 500),
  correction_of uuid references public.game_results(id),
  created_at timestamptz not null default now(),
  decided_at timestamptz,
  check(recorded_by <> opponent_id),
  check(winner_id <> loser_id),
  check((winner_id = recorded_by and loser_id = opponent_id) or (winner_id = opponent_id and loser_id = recorded_by))
);

-- A debt exists only once both players have agreed on a result.
create table public.debts (
  id uuid primary key default gen_random_uuid(),
  result_id uuid not null unique references public.game_results(id),
  lobby_id uuid not null references public.lobbies(id),
  debtor_id uuid not null references public.profiles(id),
  creditor_id uuid not null references public.profiles(id),
  original_cents integer not null check(original_cents > 0),
  remaining_cents integer not null check(remaining_cents >= 0 and remaining_cents <= original_cents),
  status public.debt_status not null default 'confirmed',
  confirmed_at timestamptz not null default now(),
  paid_on date,            -- set when a balance reset marks this debt paid
  created_at timestamptz not null default now(),
  check(debtor_id <> creditor_id)
);

-- "All paid · Reset balances": each player resets only their own balances
-- (product owner, Dec 14, 2026). One row per reset, visible to that player.
create table public.balance_resets (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles(id),
  reset_on date not null default current_date,
  debts_cleared integer not null default 0,
  created_at timestamptz not null default now()
);

create table public.payments (
  id uuid primary key default gen_random_uuid(),
  payer_id uuid not null references public.profiles(id),
  payee_id uuid not null references public.profiles(id),
  amount_cents integer not null check(amount_cents > 0),
  status public.payment_status not null default 'awaiting_confirmation',
  note text,
  paid_on date not null default current_date,
  created_at timestamptz not null default now(),
  check(payer_id <> payee_id)
);
create table public.payment_confirmations (
  payment_id uuid not null references public.payments(id) on delete cascade,
  user_id uuid not null references public.profiles(id),
  confirmed boolean not null,
  confirmed_at timestamptz not null default now(),
  primary key(payment_id,user_id)
);
-- A payment can be allocated across original debts, including debts from
-- different lobbies. No allocation strategy is silently assumed.
create table public.payment_allocations (
  payment_id uuid not null references public.payments(id) on delete cascade,
  debt_id uuid not null references public.debts(id),
  amount_cents integer not null check(amount_cents > 0),
  primary key(payment_id,debt_id)
);

create index results_lobby_date_idx on public.game_results(lobby_id,played_on desc);
create index results_recorder_idx on public.game_results(recorded_by,status);
create index results_opponent_idx on public.game_results(opponent_id,status);
create index results_batch_idx on public.game_results(batch_id);
create index debts_pair_idx on public.debts(debtor_id,creditor_id,status);
create index payments_pair_idx on public.payments(payer_id,payee_id,status);

-- Create a profile automatically for each newly registered Auth user.
create or replace function public.handle_new_user()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  insert into public.profiles(id,display_name)
  values(new.id, coalesce(nullif(trim(new.raw_user_meta_data ->> 'display_name'),''), split_part(new.email,'@',1)));
  return new;
end; $$;
create trigger on_auth_user_created after insert on auth.users
for each row execute procedure public.handle_new_user();

-- Helper predicates used by row-level security. SECURITY DEFINER avoids
-- recursive RLS evaluation; search_path is pinned deliberately.
create or replace function public.is_lobby_member(p_lobby uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists(select 1 from public.lobby_members m where m.lobby_id=p_lobby and m.user_id=auth.uid() and m.left_at is null);
$$;
create or replace function public.is_lobby_admin(p_lobby uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists(select 1 from public.lobby_members m where m.lobby_id=p_lobby and m.user_id=auth.uid() and m.role='admin' and m.left_at is null);
$$;
create or replace function public.is_debt_party(p_debt uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists(select 1 from public.debts d where d.id=p_debt and auth.uid() in (d.debtor_id,d.creditor_id));
$$;
create or replace function public.is_payment_party(p_payment uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists(select 1 from public.payments p where p.id=p_payment and auth.uid() in (p.payer_id,p.payee_id));
$$;
create or replace function public.shares_result_with(p_user uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists(select 1 from public.game_results r where (r.recorded_by=auth.uid() and r.opponent_id=p_user) or (r.opponent_id=auth.uid() and r.recorded_by=p_user));
$$;

-- Record 1–3 results in one transaction. p_results is a JSON array of
--   {"opponent": "<uuid>", "result": "won" | "lost", "base_cents": 400, "viejito": 2}
-- "result" is from the caller's point of view. Returns the new result ids in order.
create or replace function public.record_results(p_lobby uuid, p_played_on date, p_results jsonb)
returns uuid[] language plpgsql security definer set search_path = '' as $$
declare
  v_me uuid := auth.uid();
  v_batch uuid := gen_random_uuid();
  v_ids uuid[] := '{}';
  v_id uuid;
  v_count integer;
  r record;
begin
  if v_me is null then raise exception 'Sign in required'; end if;
  if not public.is_lobby_member(p_lobby) then raise exception 'Not an active member of this lobby'; end if;
  if p_played_on is null or p_played_on > current_date + 1 or p_played_on < current_date - 366 then raise exception 'Invalid game date'; end if;
  if jsonb_typeof(p_results) <> 'array' then raise exception 'Results must be a JSON array'; end if;
  v_count := jsonb_array_length(p_results);
  if v_count < 1 or v_count > 3 then raise exception 'Record between 1 and 3 results at a time'; end if;
  if (select count(distinct x ->> 'opponent') from jsonb_array_elements(p_results) x) <> v_count then
    raise exception 'Each opponent may appear only once';
  end if;
  -- A loss means one player beat you: a "lost" result must be recorded on its own.
  if v_count > 1 and exists(select 1 from jsonb_array_elements(p_results) x where x ->> 'result' = 'lost') then
    raise exception 'When you lose, record only the player who beat you';
  end if;
  for r in select * from jsonb_to_recordset(p_results) as x(opponent uuid, result text, base_cents integer, viejito integer) loop
    if r.opponent is null or r.opponent = v_me then raise exception 'Choose another player as the opponent'; end if;
    if r.result not in ('won','lost') then raise exception 'Result must be won or lost'; end if;
    if r.base_cents is null or r.base_cents < 200 or r.base_cents > 10000 or r.base_cents % 200 <> 0 then raise exception 'Game amount must be $2–$100 in $2 steps'; end if;
    if r.viejito is null or r.viejito not between 0 and 3 then raise exception 'Viejito must be 0–3'; end if;
    if not exists(select 1 from public.lobby_members m where m.lobby_id=p_lobby and m.user_id=r.opponent and m.left_at is null) then
      raise exception 'Every opponent must be an active member of this lobby';
    end if;
    insert into public.game_results(batch_id,lobby_id,played_on,recorded_by,opponent_id,winner_id,loser_id,base_cents,viejito)
    values(v_batch,p_lobby,p_played_on,v_me,r.opponent,
           case when r.result='won' then v_me else r.opponent end,
           case when r.result='won' then r.opponent else v_me end,
           r.base_cents,r.viejito)
    returning id into v_id;
    v_ids := v_ids || v_id;
  end loop;
  return v_ids;
end; $$;

-- The opponent confirms. Creates exactly one debt (loser → winner) for this result.
create or replace function public.confirm_result(p_result uuid)
returns uuid language plpgsql security definer set search_path = '' as $$
declare v public.game_results%rowtype; v_debt uuid;
begin
  select * into v from public.game_results where id=p_result for update;
  if not found or v.opponent_id is distinct from auth.uid() then raise exception 'Only the other player can confirm this result'; end if;
  if v.status <> 'pending' then raise exception 'Result is not awaiting confirmation'; end if;
  update public.game_results set status='approved',decided_at=now() where id=p_result;
  insert into public.debts(result_id,lobby_id,debtor_id,creditor_id,original_cents,remaining_cents)
  values(p_result,v.lobby_id,v.loser_id,v.winner_id,v.amount_cents,v.amount_cents)
  returning id into v_debt;
  return v_debt;
end; $$;

-- The opponent disputes. No debt is created.
create or replace function public.dispute_result(p_result uuid, p_reason text default null)
returns void language plpgsql security definer set search_path = '' as $$
declare v public.game_results%rowtype;
begin
  select * into v from public.game_results where id=p_result for update;
  if not found or v.opponent_id is distinct from auth.uid() then raise exception 'Only the other player can dispute this result'; end if;
  if v.status <> 'pending' then raise exception 'Result is not awaiting confirmation'; end if;
  update public.game_results set status='disputed',dispute_reason=left(p_reason,500),decided_at=now() where id=p_result;
end; $$;

-- The recorder withdraws a pending or disputed result. Approved results cannot be withdrawn.
create or replace function public.withdraw_result(p_result uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare v public.game_results%rowtype;
begin
  select * into v from public.game_results where id=p_result for update;
  if not found or v.recorded_by is distinct from auth.uid() then raise exception 'Only the player who recorded this result can withdraw it'; end if;
  if v.status not in ('pending','disputed') then raise exception 'Only pending or disputed results can be withdrawn'; end if;
  update public.game_results set status='withdrawn',decided_at=now() where id=p_result;
end; $$;

-- Everyone has paid outside the app: the caller's open balances go to $0.
-- Only debts where the caller is debtor or creditor are touched; records are kept, marked paid today.
-- Game results (and so YTD stats) are not changed. Returns the number of debts cleared.
create or replace function public.reset_my_balances()
returns integer language plpgsql security definer set search_path = '' as $$
declare v_me uuid := auth.uid(); v_count integer;
begin
  if v_me is null then raise exception 'Sign in required'; end if;
  update public.debts set remaining_cents=0, paid_on=current_date
   where status='confirmed' and remaining_cents>0 and v_me in (debtor_id,creditor_id);
  get diagnostics v_count = row_count;
  insert into public.balance_resets(user_id,debts_cleared) values(v_me,v_count);
  return v_count;
end; $$;

-- Weekly leaderboard for one lobby: ranked by net money won (won − lost) in approved results,
-- ties broken by more money won; equal on both = same rank. Returns rank and player only:
-- amounts never leave the database, and members cannot read each other's results through it.
-- Weeks run Monday–Sunday; the default week starts Monday 12:00 AM Texas time.
create or replace function public.weekly_leaderboard(p_lobby uuid, p_week_start date default null)
returns table(rank integer, player_id uuid, display_name text)
language plpgsql stable security definer set search_path = '' as $$
declare v_from date := coalesce(p_week_start, date_trunc('week', now() at time zone 'America/Chicago')::date);
begin
  if auth.uid() is null then raise exception 'Sign in required'; end if;
  if not public.is_lobby_member(p_lobby) then raise exception 'Not an active member of this lobby'; end if;
  if extract(isodow from v_from) <> 1 then raise exception 'Week must start on a Monday'; end if;
  return query
  with moves as (
    select r.winner_id as uid, r.amount_cents as won, 0 as lost from public.game_results r
     where r.lobby_id=p_lobby and r.status='approved' and r.played_on between v_from and v_from+6
    union all
    select r.loser_id, 0, r.amount_cents from public.game_results r
     where r.lobby_id=p_lobby and r.status='approved' and r.played_on between v_from and v_from+6
  ), totals as (
    select uid, sum(won)-sum(lost) as net, sum(won) as won from moves group by uid
  )
  select (rank() over (order by t.net desc, t.won desc))::integer, t.uid, p.display_name
    from totals t join public.profiles p on p.id=t.uid
   order by 1, 3;
end; $$;

-- RLS: enable on every user-facing table.
do $$ declare t text; begin
  foreach t in array array['profiles','lobbies','lobby_members','lobby_invites','game_results','debts','balance_resets','payments','payment_confirmations','payment_allocations'] loop
    execute format('alter table public.%I enable row level security',t);
  end loop;
end $$;

create policy profile_read_self on public.profiles for select using(
  id=auth.uid()
  or exists (select 1 from public.lobby_members mine join public.lobby_members theirs on theirs.lobby_id=mine.lobby_id
             where mine.user_id=auth.uid() and mine.left_at is null and theirs.user_id=profiles.id and theirs.left_at is null)
  or public.shares_result_with(profiles.id));
create policy profile_update_self on public.profiles for update using(id=auth.uid()) with check(id=auth.uid());
create policy lobby_read_members on public.lobbies for select using(public.is_lobby_member(id));
create policy lobby_create_auth on public.lobbies for insert with check(created_by=auth.uid());
create policy lobby_update_admin on public.lobbies for update using(public.is_lobby_admin(id)) with check(public.is_lobby_admin(id));
create policy member_read_lobby on public.lobby_members for select using(public.is_lobby_member(lobby_id));
create policy member_admin_manage on public.lobby_members for all using(public.is_lobby_admin(lobby_id)) with check(public.is_lobby_admin(lobby_id));
-- Joining must go through a trusted invite-redemption RPC (still to be written),
-- so there is deliberately no self-insert policy on lobby_members.
create policy invite_admin_manage on public.lobby_invites for all using(public.is_lobby_admin(lobby_id)) with check(public.is_lobby_admin(lobby_id));
-- Results (and their amounts) are private to the two players. The lobby moderator
-- can also see disputed results in their lobby, so disputes can be resolved.
create policy result_read_parties on public.game_results for select using(auth.uid() in (recorded_by,opponent_id));
create policy result_read_admin_disputes on public.game_results for select using(status='disputed' and public.is_lobby_admin(lobby_id));
create policy debt_read_parties_only on public.debts for select using(auth.uid() in (debtor_id,creditor_id));
create policy balance_reset_read_self on public.balance_resets for select using(user_id=auth.uid());
create policy payment_read_parties on public.payments for select using(auth.uid() in (payer_id,payee_id));
create policy payment_create_payer on public.payments for insert with check(payer_id=auth.uid() and status='awaiting_confirmation');
create policy payment_confirmation_read_parties on public.payment_confirmations for select using(public.is_payment_party(payment_id));
create policy payment_allocation_read_debt_parties on public.payment_allocations for select using(public.is_debt_party(debt_id) and public.is_payment_party(payment_id));

-- Results, debts, confirmations and allocations are written only through the
-- validated RPCs above (and payment RPCs still to be written).
revoke insert, update, delete on public.game_results from anon, authenticated;
revoke insert, update, delete on public.debts from anon, authenticated;
revoke insert, update, delete on public.balance_resets from anon, authenticated;
revoke insert, update, delete on public.payment_confirmations from anon, authenticated;
revoke insert, update, delete on public.payment_allocations from anon, authenticated;
revoke update, delete on public.payments from anon, authenticated;
revoke execute on function public.record_results(uuid,date,jsonb) from public, anon;
revoke execute on function public.confirm_result(uuid) from public, anon;
revoke execute on function public.dispute_result(uuid,text) from public, anon;
revoke execute on function public.withdraw_result(uuid) from public, anon;
grant execute on function public.record_results(uuid,date,jsonb) to authenticated;
grant execute on function public.confirm_result(uuid) to authenticated;
grant execute on function public.dispute_result(uuid,text) to authenticated;
grant execute on function public.withdraw_result(uuid) to authenticated;
revoke execute on function public.reset_my_balances() from public, anon;
grant execute on function public.reset_my_balances() to authenticated;
revoke execute on function public.weekly_leaderboard(uuid,date) from public, anon;
grant execute on function public.weekly_leaderboard(uuid,date) to authenticated;
