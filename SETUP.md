# Supabase backend setup — Conquián Table Ledger

## What this adds
- Auth-linked player profiles.
- Unlimited independent lobbies and member roles.
- Exactly-four-player game structure, Viejito/tie calculation in integer cents.
- Four authenticated approvals before the three debts are generated.
- Private debt visibility limited to debtor and creditor; lobby admins do not receive debt access.
- Two-party debt confirmation and dispute status.
- Weekly settlement and payment records, with original debts retained across lobbies/years.

## Create the project
1. Create a Supabase project at https://supabase.com/.
2. Open **SQL Editor** in that project.
3. Run `schema.sql`.
4. In **Authentication → URL Configuration**, set the production site URL and allowed redirect URLs before enabling sign-in links.
5. In **Authentication → Providers**, enable the sign-in method selected for the app (email OTP/magic link is a good initial choice).
6. In **Project Settings → API**, copy the Project URL and publishable/anon key for the browser client. Never put the service-role key in browser code or send it in chat.

## Important implementation notes
- The SQL is a backend foundation, not a complete deployed app. The current `index.html` remains a localStorage demo until its data layer and screens are migrated to Supabase Auth and RPC calls.
- Game creation must insert a `games` row and exactly four `game_participants` rows in one server transaction. Validate lobby membership and ensure the winner is one of the four. A production `create_game` RPC should replace direct client inserts before launch.
- Game admins can read game submissions for their own lobby, but cannot read `debts`, `payments`, or `weekly_settlements` for other users.
- `approve_game()` is the only exposed approval path. It creates debts after all four participants approve.
- `confirm_debt()` is the only exposed debt-confirmation path.
- Payment allocation policy remains intentionally unresolved. Before enabling payments, decide whether partial payments are allocated oldest-first, manually selected by the payer, or proportionally. Then implement a single atomic RPC that validates allocations, waits for both parties to confirm, and only then reduces `remaining_cents`.
- Invitation codes must be generated randomly in a trusted server function; store only a cryptographic hash. Do not store raw invite codes.
- Add production RPCs for creating games, submitting disputes/corrections, creating/confirming payments, applying allocations, leaving/removing members, and generating weekly settlement snapshots.
- Add audit logs, rate limits, email verification, backup/restore testing, and automated RLS tests before real financial use.

## Core calculation
`each_loser_cents = (200 + 200 * consecutive_ties) * viejito_multiplier`
The winner is owed three times that amount. All amounts are integer cents to avoid floating-point currency errors.

## Test checklist before launch
- Four distinct participants required; winner must be one of them.
- One, two, and three approvals create no debt; fourth approval creates exactly three debts.
- A non-participant cannot approve a game.
- An admin who is not a debt party cannot read the debt amount.
- A player cannot read another pair's debt or payment.
- Debt is invisible to unrelated lobby members.
- Either debt party can dispute; no payment can settle a disputed debt.
- A game approved after Sunday remains in the following accounting week, without reopening the prior week.
- December debt remains open in January and retains its original game/lobby attribution.

The schema also creates the lobby creator's admin membership automatically and provides `create_game(...)` as an atomic RPC. Use that RPC rather than direct table inserts. Participant profile names are readable only when the viewer shares an active lobby or a game with that player (or is reading their own profile).
