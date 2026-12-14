import sys
from playwright.sync_api import sync_playwright
from _setup import URL, OUT, launch
errors=[]
def check(c,m):
    print(('PASS ' if c else 'FAIL ')+m)
    if not c: errors.append(m)
with sync_playwright() as p:
    b=launch(p)
    pg=b.new_context(viewport={'width':390,'height':844},device_scale_factor=2,is_mobile=True,has_touch=True).new_page()
    console=[]; pg.on('pageerror',lambda e:console.append(str(e))); pg.on('console',lambda m:m.type=='error' and console.append(m.text))
    pg.goto(URL); pg.evaluate("localStorage.clear()"); pg.reload(); pg.evaluate("openLobby('l1')")
    sel=pg.locator('.member-select'); card=lambda n:pg.locator(f'.pblock[data-player="{n}"]')
    picked=lambda:pg.evaluate("entry.picked")
    toast=lambda:pg.evaluate("[...document.querySelectorAll('.toast')].map(n=>n.textContent).pop()||''")
    # 1. LOST with 3 selected keeps only that player
    for i in range(3): sel.nth(i).click()
    card('Carlos Vega').locator('.minus').click()
    check(picked()==['Carlos Vega'] and pg.locator('.pblock').count()==1, 'LOST on Carlos keeps only Carlos')
    check('other players were removed' in toast(), f'toast explains removal: {toast()!r}')
    check(pg.locator('#entryCount').inner_text()=='1/1 selected', 'counter shows 1/1')
    check('only one player can be selected' in pg.locator('#entryHint').inner_text(), 'hint explains the rule')
    check(pg.locator('.member-select.locked').count()==3, 'other players are locked')
    pg.screenshot(path=OUT+'/lost_one_player.png',full_page=True)
    # 2. picking another player while LOST is refused
    sel.nth(0).dispatch_event('click')
    check(picked()==['Carlos Vega'], 'cannot add Ben while LOST')
    check('Only one player can be selected' in toast(), f'toast on refused pick: {toast()!r}')
    # 3. undo LOST unlocks
    card('Carlos Vega').locator('.minus').click()
    check(pg.locator('.member-select.locked').count()==0, 'un-tapping − unlocks the picker')
    sel.nth(0).click()
    check(len(picked())==2, 'can add players again after undo')
    # 4. switching a WON (with copies) to LOST keeps only that card
    card('Ben Ortiz').locator('.plus').click()
    check(pg.evaluate("entry.rows['Carlos Vega'].result")=='won', 'copy-on-win still works')
    card('Ben Ortiz').locator('.minus').click()
    check(picked()==['Ben Ortiz'] and pg.evaluate("entry.source") is None, 'WON→LOST keeps only Ben and clears copy source')
    # 5. LOST on a copied card
    pg.evaluate("resetEntry('l1');render()")
    for i in range(3): sel.nth(i).click()
    card('Ben Ortiz').locator('.plus').click(); card('Diego Ruiz').locator('.minus').click()
    check(picked()==['Diego Ruiz'], 'LOST on a copied card keeps only that player')
    # 6. single LOST submits one debt record
    card('Diego Ruiz').locator('.pbase').select_option('4'); card('Diego Ruiz').locator('.pvie').select_option('1')
    pg.locator('#entrySubmit').click()
    r=pg.evaluate("db.games.filter(g=>g.kind==='pair'&&g.status==='pending'&&g.id!=='g6').map(g=>[g.winner,g.loser,g.amount])")
    check(r==[['Diego Ruiz','Alex Rivera',8]], f'one record: Alex owes Diego $8 {r}')
    pg.evaluate("closeModal()")
    # 7. guard in submit against a forced mixed state
    for i in range(2): sel.nth(i).click()
    pg.evaluate("entry.rows['Ben Ortiz'].result='lost';entry.rows['Carlos Vega'].result='won';submitEntry()")
    check(pg.evaluate("db.games.filter(g=>g.kind==='pair'&&g.status==='pending'&&g.id!=='g6').length")==1, 'submit refuses mixed lost + others')
    # 8. wins only: still up to 3
    pg.evaluate("resetEntry('l1');render()")
    for i in range(3): sel.nth(i).click()
    card('Ben Ortiz').locator('.plus').click()
    check(pg.locator('#entrySubmit').inner_text()=='Submit 3 results', '3 wins still allowed')
    check(not console, f'no console errors {console}')
    b.close()
print('\nFAILURES:',len(errors)); sys.exit(1 if errors else 0)
