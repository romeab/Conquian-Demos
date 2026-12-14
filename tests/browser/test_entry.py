import sys, json
from playwright.sync_api import sync_playwright

from _setup import URL, OUT, launch
errors = []
def check(cond, msg):
    print(('PASS ' if cond else 'FAIL ') + msg)
    if not cond: errors.append(msg)

with sync_playwright() as p:
    b = launch(p)
    ctx = b.new_context(viewport={'width': 390, 'height': 844}, device_scale_factor=2, is_mobile=True, has_touch=True)
    pg = ctx.new_page()
    console = []
    pg.on('pageerror', lambda e: console.append(str(e)))
    pg.on('console', lambda m: m.type == 'error' and console.append(m.text))
    pg.on('dialog', lambda d: d.accept())
    pg.goto(URL); pg.evaluate("localStorage.clear()"); pg.reload()

    check(pg.locator('.dash-welcome').count() == 1, 'dashboard renders')
    pg.locator('details.attention summary').click()
    att = pg.locator('.dash-pending').all_inner_texts()
    check(any('Carlos Vega won' in t for t in att), 'legacy pending 4-player game still listed')
    check(any('Elena beat you' in t and 'Waiting on Elena' in t for t in att), 'sample pair record listed as waiting')

    # Lobby entry
    pg.evaluate("openLobby('l1')")
    picks = pg.locator('.member-select')
    names = picks.all_inner_texts()
    check(len(names) == 4 and not any('Alex' in n for n in names), 'picker lists the other 4 members, not me')
    check(pg.locator('.pblock').count() == 0, 'no cards before selection')
    picks.nth(0).click()  # Ben
    check(pg.locator('.pblock').count() == 1, '1 player -> 1 card')
    check(pg.locator('.pname').first.inner_text() == 'Ben', 'card shows first name only')
    check(pg.locator('#entrySubmit').is_disabled(), 'submit disabled until result chosen')
    pg.locator('.pblock .plus').first.click()
    check(not pg.locator('#entrySubmit').is_disabled(), 'submit enabled with 1 player + result')
    check(pg.locator('#entrySubmit').inner_text() == 'Submit 1 result', 'submit label for 1')
    pg.locator('.member-select').nth(1).click(); pg.locator('.member-select').nth(2).click()
    check(pg.locator('.pblock').count() == 3, '3 players -> 3 cards')
    pg.locator('.member-select').nth(3).click()
    check(pg.locator('.pblock').count() == 3, '4th selection refused')
    check(not pg.locator('#entrySubmit').is_disabled(), 'players added after a + are auto-filled')
    pg.evaluate("entry.picked.forEach(q=>{entry.rows[q].result=null;entry.rows[q].auto=false});entry.source=null;render()")
    check(pg.locator('#entrySubmit').is_disabled(), 'submit disabled while a card has no result')
    # defaults
    check(pg.locator('.pbase').nth(1).input_value() == '2' and pg.locator('.pvie').nth(1).input_value() == '0', 'defaults $2 / Viejito 0')
    opts = pg.locator('.pbase').first.locator('option').all_inner_texts()
    check(opts[:3] == ['$2', '$4', '$6'] and opts[-1] == '$100', 'amount steps by $2')
    check(pg.locator('.pvie').first.locator('option').all_inner_texts() == ['0', '1', '2', '3'], 'Viejito 0-3')

    def card(name): return pg.locator(f'.pblock[data-player="{name}"]')
    # Ben: lost, $4, 2 viejitos -> I owe 12. LOST keeps only Ben, so submit it on its own first.
    card('Ben Ortiz').locator('.minus').click()
    check(pg.locator('.pblock').count() == 1, 'LOST on Ben removes the other cards')
    card('Ben Ortiz').locator('.pbase').select_option('4')
    card('Ben Ortiz').locator('.pvie').select_option('2')
    check('You owe Ben $12.00' in card('Ben Ortiz').locator('.pout').inner_text(), '$4 x (1+2) = $12, I owe Ben')
    check('lost' in card('Ben Ortiz').get_attribute('class'), 'minus marks card lost')
    pg.locator('#entrySubmit').click(); pg.evaluate("closeModal()")
    pg.locator('.member-select').nth(1).click(); pg.locator('.member-select').nth(2).click()
    # Carlos: won, $2, 0
    card('Carlos Vega').locator('.plus').click()
    check('Carlos owes you $2.00' in card('Carlos Vega').locator('.pout').inner_text(), 'Carlos owes $2')
    # Diego: won $6, 3 viejitos -> 24
    card('Diego Ruiz').locator('.plus').click()
    card('Diego Ruiz').locator('.pbase').select_option('6')
    card('Diego Ruiz').locator('.pvie').select_option('3')
    check('Diego owes you $24.00' in card('Diego Ruiz').locator('.pout').inner_text(), '$6 x 4 = $24')
    # independence: Ben's settings unchanged
    check(card('Carlos Vega').locator('.pbase').input_value() == '2' and card('Carlos Vega').locator('.pvie').input_value() == '0', 'cards keep independent settings')
    # $4 x 1 viejito = 8 and x3 = 16 per user's example
    check(pg.evaluate("[pairAmount(4,0),pairAmount(4,1),pairAmount(4,2),pairAmount(4,3)]") == [4, 8, 12, 16], "user's example: $4 game -> 4/8/12/16")
    # toggle off and on
    card('Carlos Vega').locator('.plus').click()
    check(pg.locator('#entrySubmit').is_disabled(), 'tapping + again clears the result')
    card('Carlos Vega').locator('.plus').click()
    pg.screenshot(path=OUT + '/lobby_entry.png', full_page=True)

    before_debts = pg.evaluate("db.debts.length")
    pg.locator('#entrySubmit').click()
    recs = pg.evaluate("db.games.filter(g=>g.kind==='pair'&&g.recordedBy===db.me&&g.status==='pending'&&g.id!=='g6')")
    check(len(recs) == 3, '3 independent pending records (1 loss + 2 wins)')
    check(len({r['batchId'] for r in recs if 'Ben Ortiz' not in r['players']}) == 1 and len({r['id'] for r in recs}) == 3, 'wins share a batch, distinct ids')
    check(pg.evaluate("db.debts.length") == before_debts, 'no debts created before confirmation')
    check(pg.locator('.pblock').count() == 0, 'form cleared after submit')
    check(pg.locator('.modal .rec').count() == 2, 'confirmation modal lists the 2 wins')
    pg.evaluate("closeModal()"); pg.evaluate("showRecords(db.games.filter(g=>g.kind==='pair'&&g.status==='pending'&&g.recordedBy===db.me&&g.id!=='g6').map(g=>g.id))")
    pg.screenshot(path=OUT + '/confirm_modal.png')

    ben = next(r for r in recs if 'Ben Ortiz' in r['players'])
    carlos = next(r for r in recs if 'Carlos Vega' in r['players'])
    diego = next(r for r in recs if 'Diego Ruiz' in r['players'])
    check(ben['winner'] == 'Ben Ortiz' and ben['loser'] == 'Alex Rivera' and ben['amount'] == 12, 'Ben record: I lost $12')
    pg.locator(f'.rec[data-rec="{ben["id"]}"] .btn.secondary').click()
    pg.locator(f'.rec[data-rec="{carlos["id"]}"] .btn.danger').click()
    st = pg.evaluate(f"['{ben['id']}','{carlos['id']}','{diego['id']}'].map(id=>db.games.find(g=>g.id===id).status)")
    check(st == ['approved', 'disputed', 'pending'], f'independent lifecycle: {st}')
    d = pg.evaluate(f"db.debts.filter(x=>['{ben['id']}','{carlos['id']}','{diego['id']}'].includes(x.gameId))")
    check(len(d) == 1 and d[0]['from'] == 'Alex Rivera' and d[0]['to'] == 'Ben Ortiz' and d[0]['amount'] == 12 and d[0]['status'] == 'confirmed', 'only Ben debt created: Alex -> Ben $12')
    # double confirm guard
    pg.evaluate(f"confirmPair('{ben['id']}')")
    check(pg.evaluate(f"db.debts.filter(x=>x.gameId==='{ben['id']}').length") == 1, 'confirming twice does not double the debt')
    pg.locator(f'.rec[data-rec="{diego["id"]}"] .btn.secondary').click()
    check(pg.evaluate(f"db.debts.some(x=>x.gameId==='{diego['id']}'&&x.from==='Diego Ruiz'&&x.to==='Alex Rivera'&&x.amount===24)"), 'Diego confirm: Diego -> Alex $24')
    pg.locator(f'.rec[data-rec="{carlos["id"]}"] .btn.outline').click()
    check(pg.evaluate(f"db.games.find(g=>g.id==='{carlos['id']}').status") == 'withdrawn', 'disputed result can be withdrawn')
    pg.evaluate("closeModal()")

    # Net Ben: before Ben owed Alex 8 (g1), Alex owed Ben 4 (g3). Now +12 Alex->Ben: net Alex->Ben = 4+12-8 = 8
    check(pg.evaluate("netFor('Alex Rivera','Ben Ortiz')") == 8, 'pair netting includes new debt')
    # stats: approved only; legacy winner gets amount*3
    s = pg.evaluate("gameStats()")
    # legacy: g1 won 8*3=24, g2 lost 2, g3 lost 4 ; pairs: g5 won 4, Ben lost 12, Diego won 24
    check(s['won'] == 24 + 4 + 24 and s['lost'] == 2 + 4 + 12, f'YTD stats {s}')

    # persistence
    pg.reload()
    check(pg.evaluate("db.games.filter(g=>g.kind==='pair').length") == 5, 'records persist after reload')

    # Record game tab removed: results are recorded inside a lobby only
    names_nav = pg.locator('#nav button').all_inner_texts()
    check('Record game' not in names_nav and pg.locator('#nav button[data-page="game"]').count() == 0, 'no Record game tab')
    pg.locator('#nav button[data-page="home"]').click()
    check('Wins' in pg.locator('.ytd-chart:not(.bal-chart)').inner_text() and pg.locator('.ytd-chart:not(.bal-chart) .ytd-bar').count() == 3, 'YTD chart has wins/losses/net bars')
    check('your balance' in pg.locator('.dash-welcome').inner_text().lower(), 'balance shown under the greeting')
    t=pg.locator('.dash-welcome').inner_text(); check('Record in a lobby' not in t and 'Review settlement' not in t, 'no Record / Review settlement buttons on main page')
    pg.evaluate("openLobby('l2')")
    names2 = pg.locator('.member-select').all_inner_texts()
    check(len(names2) == 3 and any('Marco' in n for n in names2), 'lobby l2 lists its members')
    pg.locator('.member-select').nth(0).click(); pg.locator('.member-select').nth(1).click()
    check(pg.locator('.pblock').count() == 2, '2 players -> 2 cards in lobby')
    pg.locator('.pblock .plus').nth(0).click()
    check(pg.locator('#entrySubmit').inner_text() == 'Submit 2 results', 'submit label for 2')
    pg.screenshot(path=OUT + '/record_page.png', full_page=True)
    pg.locator('#entrySubmit').click()
    check(pg.locator('.modal .rec').count() == 2, '2 records submitted from lobby')
    pg.evaluate("closeModal()")

    # Legacy approval still works
    pg.evaluate("showGameApproval('g4')")
    check(pg.locator('.modal').inner_text().count('Approve') >= 1, 'legacy approval modal opens')
    pg.evaluate("closeModal()")

    # Delegation screen preserved
    pg.evaluate("openLobby('l1')")
    pg.get_by_text('Delegated access & audit history').click()
    check('Delegated access' in pg.locator('.pagehead h2').inner_text(), 'delegation page opens')
    pg.get_by_text('＋ Grant delegated access').click()
    check(pg.locator('#delegateMember').count() == 1, 'grant delegate modal opens')
    pg.evaluate("closeModal()")

    # History + dashboard
    pg.locator('#nav button[data-page="history"]').click()
    gh = pg.locator('details.fold', has_text='Game history'); gh.locator('summary').click()
    hist = gh.locator('table').inner_text()
    check('You beat Diego' in hist and 'Ben beat you' in hist and 'Carlos Vega won' in hist, 'history shows new and legacy rows')
    pg.locator('#nav button[data-page="home"]').click()
    pg.screenshot(path=OUT + '/dashboard.png', full_page=True)

    # Reset restores seed
    pg.locator('.pill').click()
    check(pg.evaluate("db.games.length") == 6 and pg.evaluate("seed.games.length") == 6, 'reset restores untouched sample data')

    check(not console, f'no console errors {console}')
    b.close()
print('\nFAILURES:', len(errors))
sys.exit(1 if errors else 0)
