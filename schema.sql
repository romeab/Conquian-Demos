-- CONQUIÁN TABLE LEDGER — Supabase/Postgres foundation
-- Apply in a NEW Supabase project's SQL Editor. Review with a security-minded
-- engineer before handling real financial records.
create extension if not exists pgcrypto;

create type public.lobby_role as enum ('admin','member');
create type public.game_status as enum ('pending','disputed','approved','cancelled');
create type public.debt_status as enum ('awaiting_confirmation','confirmed','disputed','void');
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
-- A lobby creator becomes its administrator automatically.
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

create table public.games (
  id uuid primary key default gen_random_uuid(),
  lobby_id uuid not null references public.lobbies(id),
  played_on date not null,
  submitted_by uuid not null references public.profiles(id),
  winner_id uuid not null references public.profiles(id),
  consecutive_ties integer not null check(consecutive_ties between 0 and 100),
  viejito_multiplier integer not null check(viejito_multiplier between 1 and 4),
  base_each_cents integer generated always as ((200 + 200 * consecutive_ties) * viejito_multiplier) stored,
  status public.game_status not null default 'pending',
  dispute_reason text,
  correction_of uuid references public.games(id),
  approved_at timestamptz,
  created_at timestamptz not null default now()
);
create table public.game_participants (
  game_id uuid not null references public.games(id) on delete cascade,
  user_id uuid not null references public.profiles(id),
  primary key(game_id,user_id)
);
create table public.game_approvals (
  game_id uuid not null references public.games(id) on delete cascade,
  user_id uuid not null references public.profiles(id),
  approved boolean not null,
  approved_at timestamptz not null default now(),
  primary key(game_id,user_id)
);

create table public.debts (
  id uuid primary key default gen_random_uuid(),
  game_id uuid not null references public.games(id),
  lobby_id uuid not null references public.lobbies(id),
  debtor_id uuid not null references public.profiles(id),
  creditor_id uuid not null references public.profiles(id),
  original_cents integer not null check(original_cents > 0),
  remaining_cents integer not null check(remaining_cents >= 0 and remaining_cents <= original_cents),
  status public.debt_status not null default 'awaiting_confirmation',
  disputed_by uuid references public.profiles(id),
  dispute_reason text,
  confirmed_at timestamptz,
  created_at timestamptz not null default now(),
  check(debtor_id <> creditor_id),
  unique(game_id,debtor_id)
);
create table public.debt_confirmations (
  debt_id uuid not null references public.debts(id) on delete cascade,
  user_id uuid not null references public.profiles(id),
  confirmed boolean not null,
  confirmed_at timestamptz not null default now(),
  primary key(debt_id,user_id)
);

create table public.weekly_settlements (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles(id),
  week_start date not null,
  week_end date not null,
  status text not null default 'reviewed' check(status in ('reviewed','closed')),
  initiated_at timestamptz not null default now(),
  closed_at timestamptz,
  check(week_end = week_start + 6),
  unique(user_id,week_start)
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

create index games_lobby_date_idx on public.games(lobby_id,played_on desc);
create index debts_pair_idx on public.debts(debtor_id,creditor_id,status);
create index debts_game_idx on public.debts(game_id);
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
create or replace function public.is_game_participant(p_game uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists(select 1 from public.game_participants p where p.game_id=p_game and p.user_id=auth.uid());
$$;
create or replace function public.is_debt_party(p_debt uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists(select 1 from public.debts d where d.id=p_debt and auth.uid() in (d.debtor_id,d.creditor_id));
$$;
create or replace function public.is_payment_party(p_payment uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists(select 1 from public.payments p where p.id=p_payment and auth.uid() in (p.payer_id,p.payee_id));
$$;

-- Create a game and its four participants atomically. This prevents a half-created
-- game or a participant list that changes between validation and insertion.
create or replace function public.create_game(
  p_lobby uuid, p_played_on date, p_winner uuid,
  p_consecutive_ties integer, p_viejito_multiplier integer, p_players uuid[]
) returns uuid language plpgsql security definer set search_path = '' as $$
declare v_game uuid; v_unique_count integer;
begin
  if not public.is_lobby_member(p_lobby) then raise exception 'Not an active member of this lobby'; end if;
  if coalesce(array_length(p_players,1),0) <> 4 then raise exception 'Exactly four participants are required'; end if;
  select count(distinct x) into v_unique_count from unnest(p_players) x;
  if v_unique_count <> 4 then raise exception 'Participants must be four distinct accounts'; end if;
  if not (p_winner = any(p_players)) then raise exception 'Winner must be one of the four participants'; end if;
  if p_consecutive_ties < 0 or p_consecutive_ties > 100 then raise exception 'Invalid tie count'; end if;
  if p_viejito_multiplier not between 1 and 4 then raise exception 'Invalid Viejito multiplier'; end if;
  if exists(select 1 from unnest(p_players) x where not exists(select 1 from public.lobby_members m where m.lobby_id=p_lobby and m.user_id=x and m.left_at is null)) then
    raise exception 'Every participant must be an active lobby member';
  end if;
  insert into public.games(lobby_id,played_on,submitted_by,winner_id,consecutive_ties,viejito_multiplier)
  values(p_lobby,p_played_on,auth.uid(),p_winner,p_consecutive_ties,p_viejito_multiplier) returning id into v_game;
  insert into public.game_participants(game_id,user_id) select v_game,x from unnest(p_players) x;
  return v_game;
end; $$;

-- Atomic game approval: only one of the four named participants may approve
-- their own submission. Debts are inserted only after all four approve.
create or replace function public.approve_game(p_game uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare v_game public.games%rowtype; v_count integer; v_participants integer;
begin
  select * into v_game from public.games where id=p_game for update;
  if not found or not public.is_game_participant(p_game) then raise exception 'Not an eligible game participant'; end if;
  if v_game.status <> 'pending' then raise exception 'Game is not awaiting approval'; end if;
  insert into public.game_approvals(game_id,user_id,approved)
  values(p_game,auth.uid(),true)
  on conflict(game_id,user_id) do update set approved=true,approved_at=now();
  select count(*) into v_participants from public.game_participants where game_id=p_game;
  select count(*) into v_count from public.game_approvals where game_id=p_game and approved=true;
  if v_participants <> 4 then raise exception 'A game must have exactly four participants'; end if;
  if not exists(select 1 from public.game_participants where game_id=p_game and user_id=v_game.winner_id) then raise exception 'Winner must be a participant'; end if;
  if v_count=4 then
    update public.games set status='approved',approved_at=now() where id=p_game;
    insert into public.debts(game_id,lobby_id,debtor_id,creditor_id,original_cents,remaining_cents)
    select p_game,v_game.lobby_id,p.user_id,v_game.winner_id,v_game.base_each_cents,v_game.base_each_cents
    from public.game_participants p where p.game_id=p_game and p.user_id<>v_game.winner_id
    on conflict(game_id,debtor_id) do nothing;
  end if;
end; $$;

-- Debt parties must both confirm. A negative response flags the debt disputed.
create or replace function public.confirm_debt(p_debt uuid,p_confirm boolean,p_reason text default null)
returns void language plpgsql security definer set search_path = '' as $$
declare v public.debts%rowtype; v_count integer;
begin
  select * into v from public.debts where id=p_debt for update;
  if not found or auth.uid() not in (v.debtor_id,v.creditor_id) then raise exception 'Not a party to this debt'; end if;
  if v.status not in ('awaiting_confirmation','disputed') then raise exception 'Debt cannot be confirmed in its current state'; end if;
  insert into public.debt_confirmations(debt_id,user_id,confirmed) values(p_debt,auth.uid(),p_confirm)
  on conflict(debt_id,user_id) do update set confirmed=excluded.confirmed,confirmed_at=now();
  if not p_confirm then
    update public.debts set status='disputed',disputed_by=auth.uid(),dispute_reason=left(p_reason,500) where id=p_debt;
  else
    select count(*) into v_count from public.debt_confirmations where debt_id=p_debt and confirmed=true;
    if v_count=2 then update public.debts set status='confirmed',confirmed_at=now() where id=p_debt; end if;
  end if;
end; $$;

-- RLS: enable on every user-facing table.
do $$ declare t text; begin
  foreach t in array array['profiles','lobbies','lobby_members','lobby_invites','games','game_participants','game_approvals','debts','debt_confirmations','weekly_settlements','payments','payment_confirmations','payment_allocations'] loop
    execute format('alter table public.%I enable row level security',t);
  end loop;
end $$;

create policy profile_read_self on public.profiles for select using(id=auth.uid() or exists (select 1 from public.lobby_members mine join public.lobby_members theirs on theirs.lobby_id=mine.lobby_id where mine.user_id=auth.uid() and mine.left_at is null and theirs.user_id=profiles.id and theirs.left_at is null) or exists (select 1 from public.game_participants mine join public.game_participants theirs on theirs.game_id=mine.game_id where mine.user_id=auth.uid() and theirs.user_id=profiles.id));
create policy profile_update_self on public.profiles for update using(id=auth.uid()) with check(id=auth.uid());
create policy lobby_read_members on public.lobbies for select using(public.is_lobby_member(id));
create policy lobby_create_auth on public.lobbies for insert with check(created_by=auth.uid());
create policy lobby_update_admin on public.lobbies for update using(public.is_lobby_admin(id)) with check(public.is_lobby_admin(id));
create policy member_read_lobby on public.lobby_members for select using(public.is_lobby_member(lobby_id));
create policy member_admin_manage on public.lobby_members for all using(public.is_lobby_admin(lobby_id)) with check(public.is_lobby_admin(lobby_id));
create policy member_join_self on public.lobby_members for insert with check(user_id=auth.uid() and role='member');
create policy invite_admin_manage on public.lobby_invites for all using(public.is_lobby_admin(lobby_id)) with check(public.is_lobby_admin(lobby_id));
create policy game_read_participant_or_admin on public.games for select using(public.is_game_participant(id) or public.is_lobby_admin(lobby_id));
create policy game_insert_member on public.games for insert with check(public.is_lobby_member(lobby_id) and submitted_by=auth.uid());
create policy game_update_admin_only on public.games for update using(public.is_lobby_admin(lobby_id)) with check(public.is_lobby_admin(lobby_id));
create policy game_participant_read on public.game_participants for select using(public.is_game_participant(game_id) or exists(select 1 from public.games g where g.id=game_id and public.is_lobby_admin(g.lobby_id)));
create policy game_participant_insert_submitter on public.game_participants for insert with check(exists(select 1 from public.games g where g.id=game_id and g.submitted_by=auth.uid() and public.is_lobby_member(g.lobby_id)));
create policy game_approval_read_participants on public.game_approvals for select using(public.is_game_participant(game_id));
create policy debt_read_parties_only on public.debts for select using(auth.uid() in (debtor_id,creditor_id));
create policy debt_confirmation_read_parties on public.debt_confirmations for select using(public.is_debt_party(debt_id));
create policy weekly_settlement_self on public.weekly_settlements for all using(user_id=auth.uid()) with check(user_id=auth.uid());
create policy payment_read_parties on public.payments for select using(auth.uid() in (payer_id,payee_id));
create policy payment_create_payer on public.payments for insert with check(payer_id=auth.uid());
create policy payment_confirmation_read_parties on public.payment_confirmations for select using(public.is_payment_party(payment_id));
create policy payment_allocation_read_debt_parties on public.payment_allocations for select using(public.is_debt_party(debt_id) and public.is_payment_party(payment_id));

-- Writes to approvals, debt confirmations, payment confirmations, allocations,
-- and payment/debt balances should be exposed through validated RPCs only.
revoke insert, update, delete on public.games from anon, authenticated;
revoke insert, update, delete on public.game_participants from anon, authenticated;
revoke insert, update, delete on public.game_approvals from anon, authenticated;
revoke insert, update, delete on public.debt_confirmations from anon, authenticated;
revoke insert, update, delete on public.payment_confirmations from anon, authenticated;
revoke insert, update, delete on public.payment_allocations from anon, authenticated;
revoke update, delete on public.debts from anon, authenticated;
revoke update, delete on public.payments from anon, authenticated;
grant execute on function public.create_game(uuid,date,uuid,integer,integer,uuid[]) to authenticated;
grant execute on function public.approve_game(uuid) to authenticated;
grant execute on function public.confirm_debt(uuid,boolean,text) to authenticated;
