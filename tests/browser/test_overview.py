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
    pg.goto(URL); pg.evaluate("localStorage.clear()"); pg.reload(); pg.wait_for_timeout(500)
    # My lobbies box removed
    check(pg.locator('.dash-lobbies').count()==0 and 'Manage lobbies' not in pg.locator('#main').inner_text(), 'My lobbies box removed from Overview')
    # Needs your attention is collapsible
    att=pg.locator('details.attention')
    check(att.count()==1 and att.get_attribute('open') is None, 'Needs your attention starts collapsed')
    check(att.locator('summary .tag').inner_text().strip()=='3', 'collapsed row shows the count (3)')
    check(not att.locator('.dash-pending').first.is_visible(), 'items hidden while collapsed')
    att.locator('summary').click()
    check(att.locator('.dash-pending').first.is_visible(), 'tapping opens it')
    # Balances chart
    ch=pg.locator('.bal-chart')
    check(ch.count()==1 and 'Balances by player' in ch.inner_text(), 'balances chart shown')
    tiles=ch.locator('.bal-tile').all_inner_texts()
    check('Diego Ruiz' in tiles[0] and '$12.00' in tiles[0] and 'owes you' in tiles[0], f'Biggest contributor = Diego $12 {tiles[0]!r}')
    check('Marco Soto' in tiles[1] and '$2.00' in tiles[1] and 'you owe' in tiles[1], f'Biggest loss = Marco $2 {tiles[1]!r}')
    check('contributor' in tiles[0].lower() and 'loss' in tiles[1].lower(), 'tile labels')
    pos=ch.locator('.ytd-bar.pos').count(); neg=ch.locator('.ytd-bar.neg').count()
    check(pos==3 and neg==1, f'3 owe-you bars, 1 you-owe bar ({pos},{neg})')
    vals=ch.locator('.ytd-val').all_inner_texts()
    check(vals==['+$12.00','+$8.00','+$4.00','−$2.00'], f'sorted biggest first {vals}')
    check(ch.locator('.ytd-row.hl').count()==2, 'the two highlighted bars')
    pg.screenshot(path=OUT+'/overview.png',full_page=True)
    ch.locator('.ytd-row').first.hover(); pg.wait_for_timeout(150)
    check('Owes you $12.00' in ch.locator('.ytd-row').first.locator('.ytd-tip').inner_text(), 'hover shows name and amount')
    # after reset: empty states
    pg.evaluate("resetBalances()")
    t=pg.locator('.bal-chart').inner_text()
    check('No one owes you' in t and "You don't owe anyone" in t and 'All square with everyone' in t, 'empty states after reset')
    check(not console, f'no console errors {console}')
    b.close()
print('\nFAILURES:',len(errors)); sys.exit(1 if errors else 0)
