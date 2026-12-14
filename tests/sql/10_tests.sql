\set ON_ERROR_STOP on
\set QUIET on
set client_min_messages = notice;

-- ---------- test helpers ----------
create schema t;
grant usage on schema t to authenticated, anon;
create function t.ok(c boolean, msg text) returns void language plpgsql as $$
begin if c is true then raise notice 'PASS %', msg; else raise exception 'FAIL %', msg; end if; end $$;
create function t.err(q text, pat text, msg text) returns void language plpgsql as $$
begin
  begin execute q; exception when others then
    if sqlerrm ilike '%'||pat||'%' then raise notice 'PASS % (%)', msg, sqlerrm; return;
    else raise exception 'FAIL % — wrong error: %', msg, sqlerrm; end if;
  end;
  raise exception 'FAIL % — no error raised', msg;
end $$;
create table t.ids(k text primary key, v uuid);
grant all on t.ids to authenticated;
grant execute on all functions in schema t to authenticated, anon;

-- ---------- users & lobbies (as service/owner) ----------
insert into auth.users(id,email,raw_user_meta_data) values
 ('00000000-0000-0000-0000-00000000000a','alex@x.test','{"display_name":"Alex Rivera"}'),
 ('00000000-0000-0000-0000-00000000000b','ben@x.test','{"display_name":"Ben Ortiz"}'),
 ('00000000-0000-0000-0000-00000000000c','carlos@x.test','{"display_name":"Carlos Vega"}'),
 ('00000000-0000-0000-0000-00000000000d','diego@x.test','{}'),
 ('00000000-0000-0000-0000-00000000000e','eve@x.test','{"display_name":"Eve Outsider"}');
select t.ok((select count(*) from public.profiles)=5, 'profiles auto-created');
select t.ok((select display_name from public.profiles where id='00000000-0000-0000-0000-00000000000d')='diego', 'display name falls back to email');

-- Alex creates the lobby as himself (RLS insert policy)
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000a',false);
insert into public.lobbies(id,name,created_by) values('10000000-0000-0000-0000-000000000001','Friday Night','00000000-0000-0000-0000-00000000000a');
select t.ok(public.is_lobby_admin('10000000-0000-0000-0000-000000000001'), 'creator becomes moderator');
-- moderator adds members
insert into public.lobby_members(lobby_id,user_id) values
 ('10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-00000000000b'),
 ('10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-00000000000c'),
 ('10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-00000000000d');
reset role;

-- Eve cannot add herself to the lobby (old self-join policy removed)
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000e',false);
select t.err($q$insert into public.lobby_members(lobby_id,user_id) values('10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-00000000000e')$q$, 'row-level security', 'outsider cannot self-join a lobby');
select t.ok((select count(*) from public.lobbies)=0, 'outsider cannot see the lobby');
reset role;

-- ---------- recording results as Alex ----------
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000a',false);
-- Ben: Alex lost, $4, 2 viejitos → Alex owes Ben $12 (a loss is recorded on its own)
insert into t.ids select 'batch1', id from unnest(public.record_results('10000000-0000-0000-0000-000000000001', current_date,
 '[{"opponent":"00000000-0000-0000-0000-00000000000b","result":"lost","base_cents":400,"viejito":2}]'::jsonb)) as u(id);
-- Carlos: Alex won, $2, 0 → Carlos owes $2
-- Diego: Alex won, $6, 3 → Diego owes $24
insert into t.ids select 'batch'||(ord+1), id from unnest(public.record_results('10000000-0000-0000-0000-000000000001', current_date,
 '[{"opponent":"00000000-0000-0000-0000-00000000000c","result":"won","base_cents":200,"viejito":0},
   {"opponent":"00000000-0000-0000-0000-00000000000d","result":"won","base_cents":600,"viejito":3}]'::jsonb)) with ordinality as u(id,ord);
select t.ok((select count(*) from t.ids)=3, '1 loss + 2 wins recorded');
select t.ok((select count(distinct batch_id) from public.game_results where id in (select v from t.ids where k in ('batch2','batch3')))=1, 'wins recorded together share one batch');
select t.ok((select amount_cents from public.game_results where id=(select v from t.ids where k='batch1'))=1200, '$4 × (1+2) = $12');
select t.ok((select winner_id from public.game_results where id=(select v from t.ids where k='batch1'))='00000000-0000-0000-0000-00000000000b', 'lost → opponent is winner');
select t.ok((select loser_id from public.game_results where id=(select v from t.ids where k='batch2'))='00000000-0000-0000-0000-00000000000c', 'won → opponent is loser');
select t.ok((select amount_cents from public.game_results where id=(select v from t.ids where k='batch3'))=2400, '$6 × 4 = $24');
select t.ok((select count(*) from public.debts)=0, 'no debts before confirmation');
-- user's own examples: $4 game, 1/2/3 viejitos → 8/12/16
select t.ok((select array_agg(400*(1+v) order by v) from generate_series(0,3) v)=array[400,800,1200,1600], 'formula matches $4 → 4/8/12/16');

-- validation
select t.err($q$select public.record_results('10000000-0000-0000-0000-000000000001',current_date,'[]')$q$,'between 1 and 3','0 results rejected');
select t.err($q$select public.record_results('10000000-0000-0000-0000-000000000001',current_date,'[{"opponent":"00000000-0000-0000-0000-00000000000b","result":"won","base_cents":200,"viejito":0},{"opponent":"00000000-0000-0000-0000-00000000000c","result":"won","base_cents":200,"viejito":0},{"opponent":"00000000-0000-0000-0000-00000000000d","result":"won","base_cents":200,"viejito":0},{"opponent":"00000000-0000-0000-0000-00000000000e","result":"won","base_cents":200,"viejito":0}]')$q$,'between 1 and 3','4 results rejected');
select t.err($q$select public.record_results('10000000-0000-0000-0000-000000000001',current_date,'[{"opponent":"00000000-0000-0000-0000-00000000000b","result":"won","base_cents":200,"viejito":0},{"opponent":"00000000-0000-0000-0000-00000000000b","result":"lost","base_cents":200,"viejito":0}]')$q$,'only once','same opponent twice rejected');
select t.err($q$select public.record_results('10000000-0000-0000-0000-000000000001',current_date,'[{"opponent":"00000000-0000-0000-0000-00000000000b","result":"lost","base_cents":200,"viejito":0},{"opponent":"00000000-0000-0000-0000-00000000000c","result":"won","base_cents":200,"viejito":0}]')$q$,'only the player who beat you','lost mixed with won rejected');
select t.err($q$select public.record_results('10000000-0000-0000-0000-000000000001',current_date,'[{"opponent":"00000000-0000-0000-0000-00000000000b","result":"lost","base_cents":200,"viejito":0},{"opponent":"00000000-0000-0000-0000-00000000000c","result":"lost","base_cents":200,"viejito":0}]')$q$,'only the player who beat you','two losses in one call rejected');
select t.err($q$select public.record_results('10000000-0000-0000-0000-000000000001',current_date,'[{"opponent":"00000000-0000-0000-0000-00000000000a","result":"won","base_cents":200,"viejito":0}]')$q$,'another player','self as opponent rejected');
select t.err($q$select public.record_results('10000000-0000-0000-0000-000000000001',current_date,'[{"opponent":"00000000-0000-0000-0000-00000000000e","result":"won","base_cents":200,"viejito":0}]')$q$,'active member','non-member opponent rejected');
select t.err($q$select public.record_results('10000000-0000-0000-0000-000000000001',current_date,'[{"opponent":"00000000-0000-0000-0000-00000000000b","result":"won","base_cents":300,"viejito":0}]')$q$,'$2 steps','odd amount rejected');
select t.err($q$select public.record_results('10000000-0000-0000-0000-000000000001',current_date,'[{"opponent":"00000000-0000-0000-0000-00000000000b","result":"won","base_cents":200,"viejito":4}]')$q$,'0–3','Viejito 4 rejected');
select t.err($q$select public.record_results('10000000-0000-0000-0000-000000000001',current_date,'[{"opponent":"00000000-0000-0000-0000-00000000000b","result":"tie","base_cents":200,"viejito":0}]')$q$,'won or lost','bad result word rejected');
select t.err($q$select public.record_results('10000000-0000-0000-0000-000000000001',current_date+30,'[{"opponent":"00000000-0000-0000-0000-00000000000b","result":"won","base_cents":200,"viejito":0}]')$q$,'date','future date rejected');
select t.ok((select count(*) from public.game_results)=3, 'failed calls left no partial rows');
-- direct writes blocked
select t.err($q$insert into public.game_results(batch_id,lobby_id,played_on,recorded_by,opponent_id,winner_id,loser_id,base_cents) values(gen_random_uuid(),'10000000-0000-0000-0000-000000000001',current_date,'00000000-0000-0000-0000-00000000000a','00000000-0000-0000-0000-00000000000b','00000000-0000-0000-0000-00000000000a','00000000-0000-0000-0000-00000000000b',200)$q$,'permission denied','direct insert into results blocked');
select t.err($q$update public.game_results set status='approved'$q$,'permission denied','direct status update blocked');
select t.err($q$insert into public.debts(result_id,lobby_id,debtor_id,creditor_id,original_cents,remaining_cents) values((select v from t.ids where k='batch2'),'10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-00000000000c','00000000-0000-0000-0000-00000000000a',99900,99900)$q$,'permission denied','direct debt insert blocked');
-- recorder cannot confirm own result
select t.err($q$select public.confirm_result((select v from t.ids where k='batch2'))$q$,'Only the other player','recorder cannot confirm own result');
reset role;

-- ---------- Ben confirms ----------
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000b',false);
select t.ok((select count(*) from public.game_results)=1, 'Ben sees only his own result');
select public.confirm_result((select v from t.ids where k='batch1'));
select t.ok((select status from public.game_results where id=(select v from t.ids where k='batch1'))='approved', 'Ben confirmed → approved');
select t.ok((select debtor_id='00000000-0000-0000-0000-00000000000a' and creditor_id='00000000-0000-0000-0000-00000000000b' and original_cents=1200 from public.debts), 'debt Alex → Ben $12');
select t.err($q$select public.confirm_result((select v from t.ids where k='batch1'))$q$,'not awaiting','cannot confirm twice');
select t.err($q$select public.confirm_result((select v from t.ids where k='batch3'))$q$,'Only the other player','Ben cannot confirm Diego''s result');
reset role;

-- ---------- Carlos disputes; Diego untouched ----------
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000c',false);
select public.dispute_result((select v from t.ids where k='batch2'), 'I won that one');
select t.ok((select count(*) from public.debts)=0, 'Carlos sees no debts (none of his)');
reset role;
select t.ok((select array_agg(status::text order by k) from public.game_results r join t.ids on t.ids.v=r.id)=array['approved','disputed','pending'], 'each result has its own status');
select t.ok((select count(*) from public.debts)=1, 'only one debt overall');

-- ---------- privacy ----------
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000d',false);
select t.ok((select count(*) from public.game_results)=1 and (select count(*) from public.debts)=0, 'Diego sees only his result, not Ben''s debt');
reset role;
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000e',false);
select t.ok((select count(*) from public.game_results)=0 and (select count(*) from public.debts)=0, 'outsider sees nothing');
select t.ok((select count(*) from public.profiles)=1, 'outsider sees only own profile');
reset role;
-- moderator sees disputes in their lobby, not others' private results: make Ben moderator view test
-- Alex is moderator AND a party; use a second lobby where Diego is moderator but not party
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000d',false);
insert into public.lobbies(id,name,created_by) values('10000000-0000-0000-0000-000000000002','Family','00000000-0000-0000-0000-00000000000d');
insert into public.lobby_members(lobby_id,user_id) values('10000000-0000-0000-0000-000000000002','00000000-0000-0000-0000-00000000000b'),('10000000-0000-0000-0000-000000000002','00000000-0000-0000-0000-00000000000c');
reset role;
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000b',false);
insert into t.ids select 'fam'||ord, id from unnest(public.record_results('10000000-0000-0000-0000-000000000002',current_date,
 '[{"opponent":"00000000-0000-0000-0000-00000000000c","result":"won","base_cents":200,"viejito":1}]'::jsonb)) with ordinality as u(id,ord);
reset role;
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000d',false);
select t.ok((select count(*) from public.game_results where lobby_id='10000000-0000-0000-0000-000000000002')=0, 'moderator cannot see pending Ben–Carlos result');
reset role;
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000c',false);
select public.dispute_result((select v from t.ids where k='fam1'));
reset role;
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000d',false);
select t.ok((select count(*) from public.game_results where lobby_id='10000000-0000-0000-0000-000000000002')=1, 'moderator can see the disputed result');
select t.err($q$select public.withdraw_result((select v from t.ids where k='fam1'))$q$,'Only the player who recorded','moderator cannot withdraw it');
reset role;

-- ---------- withdraw ----------
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000a',false);
select public.withdraw_result((select v from t.ids where k='batch2'));
select t.err($q$select public.withdraw_result((select v from t.ids where k='batch1'))$q$,'Only pending or disputed','approved result cannot be withdrawn');
reset role;
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000d',false);
select public.confirm_result((select v from t.ids where k='batch3'));
reset role;
select t.ok((select count(*) from public.debts)=2 and exists(select 1 from public.debts where debtor_id='00000000-0000-0000-0000-00000000000d' and creditor_id='00000000-0000-0000-0000-00000000000a' and original_cents=2400), 'Diego confirms later → Diego → Alex $24');

-- ---------- reset my balances (each player resets only their own) ----------
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000b',false);
insert into t.ids select 'fam2', id from unnest(public.record_results('10000000-0000-0000-0000-000000000002',current_date,
 '[{"opponent":"00000000-0000-0000-0000-00000000000c","result":"won","base_cents":400,"viejito":0}]'::jsonb)) as u(id);
reset role;
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000c',false);
select public.confirm_result((select v from t.ids where k='fam2'));   -- Carlos → Ben $4, Alex not involved
reset role;
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000a',false);
select t.ok(public.reset_my_balances()=2, 'Alex resets: his 2 open debts cleared');
select t.ok((select bool_and(remaining_cents=0 and paid_on=current_date) from public.debts), 'Alex''s debts now $0, marked paid today');
select t.ok((select count(*) from public.debts)=2, 'debt records kept after reset');
select t.ok((select count(*) from public.balance_resets)=1, 'reset logged for Alex');
select t.err($q$update public.debts set remaining_cents=0$q$,'permission denied','direct debt update still blocked');
reset role;
select t.ok((select remaining_cents from public.debts where debtor_id='00000000-0000-0000-0000-00000000000c' and creditor_id='00000000-0000-0000-0000-00000000000b')>0, 'Carlos → Ben debt untouched by Alex''s reset');
select t.ok((select count(*) from public.game_results where status='approved')=3, 'game results unchanged by reset');
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000b',false);
select t.ok((select count(*) from public.balance_resets)=0, 'Ben cannot see Alex''s reset log');
reset role;

-- ---------- weekly leaderboard (rank + name only, members only) ----------
-- Lobby 1 this week: Ben beat Alex $12 (approved), Alex beat Diego $24 (approved), Carlos result withdrawn.
-- Net: Alex +12 (won 24), Ben +12 (won 12), Diego −24  → Alex 1, Ben 2, Diego 3.
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000a',false);
select t.ok((select array_agg(player_id order by rank) from public.weekly_leaderboard('10000000-0000-0000-0000-000000000001', date_trunc('week',current_date)::date))
  = array['00000000-0000-0000-0000-00000000000a','00000000-0000-0000-0000-00000000000b','00000000-0000-0000-0000-00000000000d']::uuid[], 'ranked by net money won, ties by money won');
select t.ok((select array_agg(rank order by rank) from public.weekly_leaderboard('10000000-0000-0000-0000-000000000001', date_trunc('week',current_date)::date))=array[1,2,3], 'ranks 1-2-3');
select t.ok((select count(*) from information_schema.routines r join information_schema.parameters p using(specific_name)
  where r.routine_name='weekly_leaderboard' and p.parameter_mode='OUT' and p.parameter_name ilike '%cent%')=0, 'leaderboard returns no amounts');
select t.ok((select count(*) from public.weekly_leaderboard('10000000-0000-0000-0000-000000000001', date_trunc('week',current_date)::date - 7))=0, 'last week empty: only that week counts');
select t.err($q$select * from public.weekly_leaderboard('10000000-0000-0000-0000-000000000002')$q$,'Not an active member','non-member cannot read a lobby leaderboard');
select t.err($q$select * from public.weekly_leaderboard('10000000-0000-0000-0000-000000000001', date_trunc('week',current_date)::date + 1)$q$,'Monday','week must start on Monday');
reset role;
-- Diego (lobby 2 moderator) sees Ben ahead of Carlos without being able to read their result
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000d',false);
select t.ok((select array_agg(display_name order by rank) from public.weekly_leaderboard('10000000-0000-0000-0000-000000000002', date_trunc('week',current_date)::date))=array['Ben Ortiz','Carlos Vega'], 'member sees ranks for results they cannot read');
select t.ok((select count(*) from public.game_results where id=(select v from t.ids where k='fam2'))=0, 'but still cannot read the Ben–Carlos result itself');
reset role;

-- ---------- tap the winner: one scorekeeper per lobby ----------
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000b',false);
select t.ok(public.lobby_scorekeeper('10000000-0000-0000-0000-000000000001')='00000000-0000-0000-0000-00000000000a', 'lobby creator is the default scorekeeper');
select t.err($q$select public.record_table_win('10000000-0000-0000-0000-000000000001',array['00000000-0000-0000-0000-00000000000a','00000000-0000-0000-0000-00000000000b']::uuid[],'00000000-0000-0000-0000-00000000000b',200,0)$q$,'Only the scorekeeper','a member who is not the scorekeeper cannot record');
select t.err($q$select public.set_scorekeeper('10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-00000000000b')$q$,'Only the scorekeeper or a lobby admin','a plain member cannot take over scorekeeping');
reset role;
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000a',false);
-- $4 game, 1 viejito, Alex + Ben + Carlos seated, Ben wins → Alex and Carlos each owe Ben $8
insert into t.ids values('tg1', public.record_table_win('10000000-0000-0000-0000-000000000001',array['00000000-0000-0000-0000-00000000000a','00000000-0000-0000-0000-00000000000b','00000000-0000-0000-0000-00000000000c']::uuid[],'00000000-0000-0000-0000-00000000000b',400,1));
select t.ok((select status='approved' and amount_cents=800 and winner_id='00000000-0000-0000-0000-00000000000b' from public.table_games where id=(select v from t.ids where k='tg1')), 'one tap records an approved $8 game');
select t.ok((select played_on from public.table_games where id=(select v from t.ids where k='tg1'))=(now() at time zone 'America/Chicago')::date, 'game dated today in Texas time');
select t.ok((select count(*) from public.table_game_players where game_id=(select v from t.ids where k='tg1'))=3, 'three players seated');
reset role;
select t.ok((select array_agg(debtor_id order by debtor_id) from public.debts where table_game_id=(select v from t.ids where k='tg1'))=array['00000000-0000-0000-0000-00000000000a','00000000-0000-0000-0000-00000000000c']::uuid[]
  and (select bool_and(creditor_id='00000000-0000-0000-0000-00000000000b' and original_cents=800 and remaining_cents=800 and status='confirmed') from public.debts where table_game_id=(select v from t.ids where k='tg1')), 'each loser owes the winner $8 at once, no confirmation step');
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000a',false);
select t.err($q$select public.record_table_win('10000000-0000-0000-0000-000000000001',array['00000000-0000-0000-0000-00000000000a']::uuid[],'00000000-0000-0000-0000-00000000000a',200,0)$q$,'Seat 2 to 4','one player is not a table');
select t.err($q$select public.record_table_win('10000000-0000-0000-0000-000000000001',array['00000000-0000-0000-0000-00000000000a','00000000-0000-0000-0000-00000000000b','00000000-0000-0000-0000-00000000000c','00000000-0000-0000-0000-00000000000d','00000000-0000-0000-0000-00000000000e']::uuid[],'00000000-0000-0000-0000-00000000000a',200,0)$q$,'Seat 2 to 4','five players are too many');
select t.err($q$select public.record_table_win('10000000-0000-0000-0000-000000000001',array['00000000-0000-0000-0000-00000000000a','00000000-0000-0000-0000-00000000000a']::uuid[],'00000000-0000-0000-0000-00000000000a',200,0)$q$,'only once','a player cannot be seated twice');
select t.err($q$select public.record_table_win('10000000-0000-0000-0000-000000000001',array['00000000-0000-0000-0000-00000000000a','00000000-0000-0000-0000-00000000000b']::uuid[],'00000000-0000-0000-0000-00000000000c',200,0)$q$,'winner must be seated','the winner must be at the table');
select t.err($q$select public.record_table_win('10000000-0000-0000-0000-000000000001',array['00000000-0000-0000-0000-00000000000a','00000000-0000-0000-0000-00000000000e']::uuid[],'00000000-0000-0000-0000-00000000000a',200,0)$q$,'active member','outsiders cannot be seated');
select t.err($q$select public.record_table_win('10000000-0000-0000-0000-000000000001',array['00000000-0000-0000-0000-00000000000a','00000000-0000-0000-0000-00000000000b']::uuid[],'00000000-0000-0000-0000-00000000000a',300,0)$q$,'Game amount','game amount in $2 steps');
select t.err($q$select public.record_table_win('10000000-0000-0000-0000-000000000001',array['00000000-0000-0000-0000-00000000000a','00000000-0000-0000-0000-00000000000b']::uuid[],'00000000-0000-0000-0000-00000000000a',200,4)$q$,'Viejito','viejito 0–3');
select t.err($q$insert into public.table_games(lobby_id,played_on,recorded_by,winner_id,base_cents) values('10000000-0000-0000-0000-000000000001',current_date,'00000000-0000-0000-0000-00000000000a','00000000-0000-0000-0000-00000000000a',200)$q$,'permission denied','games cannot be written directly');
select t.err($q$update public.lobbies set scorekeeper_id='00000000-0000-0000-0000-00000000000b' where id='10000000-0000-0000-0000-000000000001'$q$,'permission denied','scorekeeper cannot be changed by a direct update');
update public.lobbies set name='Friday Nights' where id='10000000-0000-0000-0000-000000000001';
select t.ok((select name from public.lobbies where id='10000000-0000-0000-0000-000000000001')='Friday Nights', 'admin can still rename the lobby');
-- Leaderboard now: Ben +28 (won 28), Alex +4, Carlos −8, Diego −24
select t.ok((select array_agg(player_id order by rank) from public.weekly_leaderboard('10000000-0000-0000-0000-000000000001',date_trunc('week',current_date)::date))=array['00000000-0000-0000-0000-00000000000b','00000000-0000-0000-0000-00000000000a','00000000-0000-0000-0000-00000000000c','00000000-0000-0000-0000-00000000000d']::uuid[], 'leaderboard counts tap-the-winner games');
reset role;
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000d',false);
select t.ok((select count(*) from public.table_games where id=(select v from t.ids where k='tg1'))=1 and (select count(*) from public.table_game_players where game_id=(select v from t.ids where k='tg1'))=3, 'every lobby member can see the table game');
select t.ok((select count(*) from public.debts where table_game_id=(select v from t.ids where k='tg1'))=0, 'but not other players'' debts from it');
reset role;
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000e',false);
select t.ok((select count(*) from public.table_games)=0, 'outsiders see no table games');
reset role;
-- undo
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000b',false);
select t.err($q$select public.undo_table_win((select v from t.ids where k='tg1'))$q$,'Only the scorekeeper who recorded','only the scorekeeper can undo');
reset role;
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000a',false);
select public.undo_table_win((select v from t.ids where k='tg1'));
select t.ok((select status from public.table_games where id=(select v from t.ids where k='tg1'))='withdrawn', 'undo marks the game withdrawn');
select t.err($q$select public.undo_table_win((select v from t.ids where k='tg1'))$q$,'already undone','a game is undone only once');
select t.ok((select array_agg(player_id order by rank) from public.weekly_leaderboard('10000000-0000-0000-0000-000000000001',date_trunc('week',current_date)::date))=array['00000000-0000-0000-0000-00000000000a','00000000-0000-0000-0000-00000000000b','00000000-0000-0000-0000-00000000000d']::uuid[], 'undone game leaves the leaderboard');
reset role;
select t.ok((select count(*) from public.debts where table_game_id=(select v from t.ids where k='tg1'))=0, 'undo removes its debts');
-- a reset blocks undo
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000a',false);
insert into t.ids values('tg2', public.record_table_win('10000000-0000-0000-0000-000000000001',array['00000000-0000-0000-0000-00000000000a','00000000-0000-0000-0000-00000000000b']::uuid[],'00000000-0000-0000-0000-00000000000a',200,0));
reset role;
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000b',false);
select public.reset_my_balances();
reset role;
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000a',false);
select t.err($q$select public.undo_table_win((select v from t.ids where k='tg2'))$q$,'cannot be undone','a game whose debt was reset cannot be undone');
-- hand over
select t.err($q$select public.set_scorekeeper('10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-00000000000e')$q$,'active member','the scorekeeper must be a lobby member');
select public.set_scorekeeper('10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-00000000000c');
select t.ok(public.lobby_scorekeeper('10000000-0000-0000-0000-000000000001')='00000000-0000-0000-0000-00000000000c', 'scorekeeping handed over to Carlos');
select t.err($q$select public.record_table_win('10000000-0000-0000-0000-000000000001',array['00000000-0000-0000-0000-00000000000a','00000000-0000-0000-0000-00000000000b']::uuid[],'00000000-0000-0000-0000-00000000000a',200,0)$q$,'Only the scorekeeper','the old scorekeeper can no longer record');
reset role;
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000c',false);
insert into t.ids values('tg3', public.record_table_win('10000000-0000-0000-0000-000000000001',array['00000000-0000-0000-0000-00000000000c','00000000-0000-0000-0000-00000000000d']::uuid[],'00000000-0000-0000-0000-00000000000c',200,0));
select t.ok((select recorded_by from public.table_games where id=(select v from t.ids where k='tg3'))='00000000-0000-0000-0000-00000000000c', 'the new scorekeeper records');
reset role;
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000a',false);
select public.set_scorekeeper('10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-00000000000a');
select t.ok(public.lobby_scorekeeper('10000000-0000-0000-0000-000000000001')='00000000-0000-0000-0000-00000000000a', 'an admin can take scorekeeping back');
reset role;
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000c',false);
select t.err($q$select public.undo_table_win((select v from t.ids where k='tg3'))$q$,'Only the scorekeeper who recorded','a former scorekeeper cannot undo');
reset role;

-- anon can do nothing
set role anon; select set_config('request.jwt.claim.sub','',false);
select t.err($q$select public.record_results('10000000-0000-0000-0000-000000000001',current_date,'[{"opponent":"00000000-0000-0000-0000-00000000000b","result":"won","base_cents":200,"viejito":0}]')$q$,'permission denied','signed-out users cannot record');
select t.ok((select count(*) from public.game_results)=0, 'signed-out users see no results');
select t.err($q$select public.reset_my_balances()$q$,'permission denied','signed-out users cannot reset balances');
select t.err($q$select * from public.weekly_leaderboard('10000000-0000-0000-0000-000000000001')$q$,'permission denied','signed-out users cannot read leaderboards');
select t.err($q$select public.record_table_win('10000000-0000-0000-0000-000000000001',array['00000000-0000-0000-0000-00000000000a','00000000-0000-0000-0000-00000000000b']::uuid[],'00000000-0000-0000-0000-00000000000a',200,0)$q$,'permission denied','signed-out users cannot record table games');
select t.ok((select count(*) from public.table_games)=0, 'signed-out users see no table games');
reset role;
\echo ALL TESTS PASSED
