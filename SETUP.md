# Supabase backend setup — Conquián Table Ledger

## What this adds
- Auth-linked player profiles.
- Unlimited independent lobbies and member roles (the creator becomes moderator).
- **One-on-one game results**: a player records 1–3 results at once, one per opponent, each with its own confirm / dispute / withdraw lifecycle.
- Integer-cent amounts: `amount = base × (1 + Viejito)`, base $2–$100 in $2 steps, Viejito 0–3.
- A debt is created only when the other player confirms, and only for that pair.
- Result and debt details are private to the two players. The lobby moderator can also see *disputed* results in their lobby.
- Payment records and balance resets (each player resets only their own balances), with original debts retained across lobbies/years.

## Create the project
1. Create a Supabase project at https://supabase.com/.
2. Open **SQL Editor** in that project.
3. Run `schema.sql` (it is written for a new, empty project).
4. In **Authentication → URL Configuration**, set the production site URL and allowed redirect URLs before enabling sign-in links.
5. In **Authentication → Providers**, enable the sign-in method selected for the app (email OTP/magic link is a good initial choice).
6. In **Project Settings → API**, copy the Project URL and publishable/anon key for the browser client. Never put the service-role key in browser code or send it in chat.

## Recording a result (client calls)
```js
// −  = "lost" (I owe them), + = "won" (they owe me). Amounts in cents.
const { data: ids } = await supabase.rpc('record_results', {
  p_lobby: lobbyId,
  p_played_on: '2026-12-13',
  p_results: [
    { opponent: carlosId, result: 'won', base_cents: 200, viejito: 0 }, // Carlos owes me $2
    { opponent: diegoId,  result: 'won', base_cents: 400, viejito: 1 }, // Diego owes me $8
  ],
});
// A loss is recorded on its own: only the player who beat you.
await supabase.rpc('record_results', { p_lobby: lobbyId, p_played_on: '2026-12-13',
  p_results: [{ opponent: benId, result: 'lost', base_cents: 400, viejito: 2 }] }); // I owe Ben $12
await supabase.rpc('confirm_result',  { p_result: id });            // opponent only → creates the debt
await supabase.rpc('dispute_result',  { p_result: id, p_reason }); // opponent only → no debt
await supabase.rpc('withdraw_result', { p_result: id });            // recorder only, pending or disputed
```

| RPC | Who may call | Effect |
|---|---|---|
| `record_results(lobby, date, results)` | Active lobby member | Creates 1–3 pending results; every opponent must be an active member, no duplicates, not yourself. A `lost` result must be the only one in the call |
| `confirm_result(result)` | The opponent | `pending → approved`; inserts one debt loser → winner |
| `dispute_result(result, reason)` | The opponent | `pending → disputed`; no debt |
| `withdraw_result(result)` | The recorder | `pending/disputed → withdrawn` |
| `reset_my_balances()` | Any signed-in player | "All paid · Reset balances": sets the caller's own open debts to $0, marks them paid today, logs the reset. Other players' debts and game results are untouched |
| `weekly_leaderboard(lobby, week_start?)` | Active lobby member | Rank and player for the week (Mon–Sun, default: this week, Texas time), by net money won; no amounts returned |
| `lobby_scorekeeper(lobby)` | Signed-in player | The lobby's one scorekeeper: the chosen member, else the creator, else the first admin |
| `set_scorekeeper(lobby, user)` | Scorekeeper or lobby admin | Hands scorekeeping to another active member |
| `record_table_win(lobby, players[], winner, base_cents, viejito)` | Scorekeeper only | Tap the winner: 2–4 seated members; each other seated player owes the winner base × (1 + viejito) right away, no confirmation step. Dated today, Texas time |
| `undo_table_win(game)` | The scorekeeper who recorded it | Removes the game's debts while none has been paid, reset or allocated |

Direct inserts/updates on `game_results` and `debts` are blocked; these RPCs are the only write path.

## Important implementation notes
- The current `index.html` is still a localStorage demo until its data layer and screens are moved to Supabase Auth and these RPCs.
- **Joining a lobby** must go through a trusted invite-redemption RPC (not written yet). The old schema let any signed-in user add themselves to any lobby; that policy has been removed.
- Invitation codes must be generated randomly in a trusted server function; store only a cryptographic hash.
- Payment allocation policy remains unresolved. Before enabling payments, decide whether partial payments are allocated oldest-first, chosen by the payer, or proportionally, then implement one atomic RPC that waits for both parties to confirm before reducing `remaining_cents`.
- Still to build: invite redemption, leave/remove member, moderator transfer, delegated access + audit tables, dispute corrections (`correction_of`), payment RPCs, weekly snapshots, leaderboard functions that return ranks without amounts, notifications, rate limits, and backups.

## Testing the SQL locally
`tests/sql/` has a small stand-in for Supabase's `auth` schema and roles plus 101 checks (math, validation, who can confirm, who can record, privacy). With a local PostgreSQL 15+:
```sh
createdb cq_test
psql -d cq_test -f tests/sql/00_mock_supabase.sql
psql -d cq_test -f schema.sql
psql -d cq_test -f tests/sql/10_tests.sql   # stops at the first FAIL; ends with "ALL TESTS PASSED"
```

## Testing the app in a browser
`tests/browser/` has 110 checks that drive the demo app (`index.html`) in headless Chromium at iPhone size (390×844): the lobby's tap-the-winner flow with one scorekeeper (seating, stakes, confirm step, undo, hand over, watch-only view), the Overview balance and YTD chart, My debts, the balance reset, the lobby's weekly leaderboard, the Overview balances chart, and the History stats and week comparison. With Python 3:
```sh
pip install playwright && playwright install chromium
tests/browser/run_all.sh            # ends with "ALL BROWSER TESTS PASSED"
python3 tests/browser/test_reset.py # or run one file
```
Screenshots go to `tests/browser/screenshots/` (not committed). Set `CHROMIUM_PATH` to use a Chrome/Chromium you already have.

## Test checklist before launch
- 1, 2 and 3 opponents can be recorded at once; 0 or 4 are rejected.
- A loss is recorded alone: `lost` together with any other result is rejected.
- `$4` game with Viejito 0/1/2/3 → $4 / $8 / $12 / $16.
- Only the opponent can confirm or dispute; only the recorder can withdraw.
- Confirming one result never changes another result in the same batch.
- Confirming twice cannot create a second debt.
- Resetting balances clears only the caller's own debts; history and game results stay.
- The weekly leaderboard shows ranks only, to lobby members only, and never reveals amounts or individual results.
- A player cannot read another pair's results, debts or payments; signed-out users read nothing.
- The moderator sees disputed results only, and cannot act on them yet.
- A December debt remains open in January and keeps its original result/lobby.
- Run the automated RLS tests against the real Supabase project before real financial use.
