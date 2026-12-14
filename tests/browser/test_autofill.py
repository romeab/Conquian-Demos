import sys
from playwright.sync_api import sync_playwright
from _setup import URL, OUT, launch
errors = []
def check(c, m):
    print(('PASS ' if c else 'FAIL ') + m)
    if not c: errors.append(m)
with sync_playwright() as p:
    b = launch(p)
    pg = b.new_page(viewport={'width': 390, 'height': 844}, device_scale_factor=2)
    console = []
    pg.on('pageerror', lambda e: console.append(str(e)))
    pg.goto(URL); pg.evaluate("localStorage.clear()"); pg.reload()
    pg.evaluate("openLobby('l1')")
    card = lambda n: pg.locator(f'.pblock[data-player="{n}"]')
    row = lambda n: pg.evaluate(f"entry.rows['{n}']")
    for i in range(3): pg.locator('.member-select').nth(i).click()  # Ben, Carlos, Diego
    # set Ben's game + viejito first, then tap +
    card('Ben Ortiz').locator('.pbase').select_option('6')
    card('Ben Ortiz').locator('.pvie').select_option('2')
    card('Ben Ortiz').locator('.plus').click()
    for n in ['Carlos Vega', 'Diego Ruiz']:
        r = row(n)
        check(r['result'] == 'won' and r['base'] == 6 and r['viejito'] == 2, f'{n} auto-filled WON $6 / Viejito 2')
        check('Copied from Ben' in card(n).locator('.pout').inner_text(), f'{n} shows "Copied from Ben"')
    check(not pg.locator('#entrySubmit').is_disabled(), 'submit ready after one tap')
    pg.screenshot(path=OUT + '/autofill.png', full_page=True)
    # changing Ben's settings updates the copies
    card('Ben Ortiz').locator('.pbase').select_option('4')
    card('Ben Ortiz').locator('.pvie').select_option('1')
    check(row('Carlos Vega')['base'] == 4 and row('Diego Ruiz')['viejito'] == 1, 'changing Ben updates the copies')
    # editing a copy makes it independent
    card('Diego Ruiz').locator('.pvie').select_option('3')
    card('Ben Ortiz').locator('.pbase').select_option('8')
    check(row('Diego Ruiz')['base'] == 4 and row('Diego Ruiz')['viejito'] == 3, 'edited copy no longer follows Ben')
    check(row('Carlos Vega')['base'] == 8, 'untouched copy still follows Ben')
    check('Copied from' not in card('Diego Ruiz').locator('.pout').inner_text(), 'edited copy loses the "Copied" label')
    # undoing Ben's + clears remaining copies only
    pg.evaluate("resetEntry('l1');render()")
    for i in range(3): pg.locator('.member-select').nth(i).click()
    card('Diego Ruiz').locator('.plus').click(); card('Diego Ruiz').locator('.pvie').select_option('3')  # Diego set first
    card('Ben Ortiz').locator('.plus').click()
    check(row('Diego Ruiz')['viejito'] == 3 and row('Diego Ruiz')['auto'] is False, 'manually set card is not overwritten')
    card('Ben Ortiz').locator('.plus').click()            # un-tap
    check(row('Ben Ortiz')['result'] is None, 'un-tapping + clears Ben')
    check(row('Diego Ruiz')['result'] == 'won', 'manual card untouched by undo')
    # LOST does not copy (and keeps only that player)
    card('Ben Ortiz').locator('.minus').click()
    check(pg.evaluate("entry.picked") == ['Ben Ortiz'], 'tapping − keeps only Ben, nothing copied')
    # player picked after the win gets the copy too
    pg.evaluate("resetEntry('l1');render()")
    pg.locator('.member-select').nth(0).click()
    card('Ben Ortiz').locator('.pbase').select_option('10')
    card('Ben Ortiz').locator('.plus').click()
    pg.locator('.member-select').nth(3).click()  # Elena
    r = row('Elena Cruz')
    check(r['result'] == 'won' and r['base'] == 10, 'player added after the win is auto-filled')
    # submit stores correct amounts
    pg.locator('#entrySubmit').click()
    amts = pg.evaluate("db.games.filter(g=>g.kind==='pair'&&g.status==='pending'&&g.id!=='g6').map(g=>[g.loser,g.amount]).sort()")
    check(amts == [['Ben Ortiz', 10], ['Elena Cruz', 10]], f'submitted amounts {amts}')
    check(not console, f'no console errors {console}')
    b.close()
print('\nFAILURES:', len(errors)); sys.exit(1 if errors else 0)
