"""Tap-the-winner lobby: one scorekeeper seats the table, sets the stake and taps the winner."""
from playwright.sync_api import sync_playwright
from _setup import URL, OUT, launch
errors = []


def check(c, m):
    print(('PASS ' if c else 'FAIL ') + m)
    if not c:
        errors.append(m)


NET = "(a,b)=>netFor(a,b)"
with sync_playwright() as p:
    b = launch(p)
    pg = b.new_context(viewport={'width': 390, 'height': 844}, device_scale_factor=2, is_mobile=True, has_touch=True).new_page()
    console = []
    pg.on('pageerror', lambda e: console.append(str(e)))
    pg.on('console', lambda m: m.type == 'error' and console.append(m.text))
    pg.goto(URL); pg.evaluate("localStorage.clear()"); pg.reload(); pg.evaluate("openLobby('l1')")

    # Friday Night: I'm the admin, so I'm the scorekeeper by default
    check(pg.locator('#keeperName').inner_text() == 'You', 'admin is the scorekeeper by default')
    check(pg.locator('.pblock').count() == 0 and pg.locator('#entrySubmit').count() == 0, 'old won/lost entry cards are gone')
    check(pg.locator('.win-btn').count() == 0 and 'Seat at least 2' in pg.inner_text('body'), 'no winner buttons until 2 are seated')
    seats = pg.locator('.seat')
    check(seats.count() == 5, 'every lobby member can be seated')
    for i in range(4):
        seats.nth(i).click()
    check(pg.locator('#seatCount').inner_text() == '4/4 seated', 'four players seated')
    pg.locator('.seat').nth(4).click()
    check(pg.locator('.seat.on').count() == 4 and 'up to 4' in pg.locator('.toast').last.inner_text(), 'a fifth player is refused')
    check(pg.locator('.win-btn').count() == 4, 'one winner button per seated player')
    check(pg.locator('.win-btn').first.locator('small').inner_text() == '+$6.00', 'winner button shows the pot ($2 x 3 losers)')

    # stake: $4 game, viejito 1 -> each loser pays $8
    pg.select_option('#tBase', '4'); pg.select_option('#tVie', '1')
    check('$8.00' in pg.locator('.stake-note').inner_text(), 'each loser pays base x (1 + viejito)')
    seated = pg.evaluate("tableOf(db.lobbies[0]).seated")
    ben, carlos, diego = seated[1], seated[2], seated[3]
    before = {x: pg.evaluate(f"netFor('{x}','{ben}')") for x in (seated[0], carlos, diego)}
    debts_before = pg.evaluate("db.debts.length")
    pg.screenshot(path=OUT + '/tap_ready.png', full_page=True)
    pg.get_by_role('button', name=f'{ben} won').click()
    check(pg.evaluate("db.debts.length") == debts_before and pg.locator('#confirmBar').count() == 1, 'tapping a winner records nothing until confirmed')
    bar = pg.locator('#confirmBar').inner_text()
    check('Ben wins' in bar and 'You, Carlos, Diego pay $8.00 each' in bar, f'confirm bar names winner, losers and amount: {bar!r}')
    check(pg.locator('.win-btn.picked').count() == 1 and pg.locator('.win-btn.loses').count() == 3, 'winner highlighted, losers marked')
    check(pg.locator('.win-btn.loses small').first.inner_text() == '−$8.00', 'losers show what they pay')
    pg.screenshot(path=OUT + '/tap_confirm.png', full_page=True)
    pg.locator('#confirmBar').get_by_role('button', name='Cancel').click()
    check(pg.locator('#confirmBar').count() == 0 and pg.evaluate("db.debts.length") == debts_before, 'cancel clears the choice, nothing recorded')
    pg.get_by_role('button', name=f'{ben} won').click(); pg.get_by_role('button', name=f'{ben} won').click()
    check(pg.locator('#confirmBar').count() == 0, 'tapping the same player again unselects')
    pg.get_by_role('button', name='You won').click(); pg.get_by_role('button', name=f'{ben} won').click()
    check('Ben wins' in pg.locator('#confirmBar').inner_text(), 'tapping another player switches the winner')
    pg.locator('#confirmWin').click()
    g = pg.evaluate("db.games[db.games.length-1]")
    check(g['kind'] == 'table' and g['winner'] == ben and g['status'] == 'approved' and g['amount'] == 8, f'one tap records the game {g["winner"]} ${g["amount"]}')
    check(g['date'] == pg.evaluate('localToday()'), 'game dated today')
    check(pg.evaluate("db.debts.length") == debts_before + 3, 'three losers, three debts')
    after = {x: pg.evaluate(f"netFor('{x}','{ben}')") for x in before}
    check(all(after[x] == before[x] + 8 for x in before), 'each loser now owes the winner $8')
    check(pg.evaluate(f"netFor('{ben}','{ben}')") == 0, 'winner owes nothing')
    check(pg.locator('#lastGame').count() == 1 and 'Ben won' in pg.locator('#lastGame').inner_text(), 'last game card shows the result')
    check(pg.locator('#tVie').input_value() == '0' and pg.locator('#tBase').input_value() == '4', 'viejito resets, game stake stays')
    check(pg.locator('.seat.on').count() == 4, 'players stay seated for the next game')
    pg.screenshot(path=OUT + '/tap_after.png', full_page=True)

    # undo
    pg.locator('#lastGame').get_by_role('button', name='Undo').click()
    restored = {x: pg.evaluate(f"netFor('{x}','{ben}')") for x in before}
    check(restored == before and pg.evaluate("db.debts.length") == debts_before, 'undo removes the debts')
    check(pg.evaluate(f"db.games.find(x=>x.id==='{g['id']}').status") == 'withdrawn' and pg.locator('#lastGame').count() == 0, 'undone game marked withdrawn')

    # I win: shows in my balance and history
    pg.select_option('#tVie', '0')
    me_before = pg.evaluate("gameStats().won")
    pg.get_by_role('button', name='You won').click(); pg.locator('#confirmWin').click()
    check(pg.evaluate("gameStats().won") == me_before + 12, 'my win adds $4 x 3 losers to my YTD won')
    act = pg.locator('details.fold:not(.board)')
    act.locator('summary').click()
    first = act.locator('.dash-item').first.inner_text()
    check('You won' in first and '$4.00 from each' in first, f'lobby activity shows the table game: {first!r}')

    # a 2-player table works
    for i in range(2, 4):
        pg.locator('.seat').nth(i).click()
    check(pg.locator('.win-btn').count() == 2, 'two-player table')
    # hand over to Ben -> I become a watcher
    pg.get_by_role('button', name='Hand over').click()
    pg.locator('.modal .member-select', has_text='Ben Ortiz').click()
    check(pg.locator('#keeperName').inner_text() == 'Ben Ortiz', 'scorekeeper handed over to Ben')
    check(pg.locator('.seat').count() == 0 and pg.locator('.win-btn').count() == 0, 'non-scorekeeper sees no record controls')
    check('Only Ben can record' in pg.inner_text('body'), 'watcher is told who records')
    n = pg.evaluate("db.games.length")
    pg.evaluate(f"tapWinner('l1',0)")
    check(pg.evaluate("db.games.length") == n and 'Only the scorekeeper' in pg.locator('.toast').last.inner_text(), 'record calls refused for non-scorekeeper')
    check(pg.get_by_role('button', name='Hand over').count() == 1, 'admin can still hand the role back')

    # Family Games: Marco is admin and scorekeeper, I only watch
    pg.evaluate("openLobby('l2')")
    check(pg.locator('#keeperName').inner_text() == 'Marco Soto' and pg.get_by_role('button', name='Hand over').count() == 0, 'other lobby: watch-only, no hand over')
    pg.screenshot(path=OUT + '/tap_watch.png', full_page=True)
    pg.reload(); pg.evaluate("openLobby('l1')")
    check(pg.locator('#keeperName').inner_text() == 'Ben Ortiz', 'scorekeeper choice survives reload')
    check(not console, f'no console errors {console}')
    b.close()
print('ALL PASSED' if not errors else f'{len(errors)} FAILED')
raise SystemExit(1 if errors else 0)
