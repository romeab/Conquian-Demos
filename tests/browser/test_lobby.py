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
    # date option removed; results are dated today
    check(pg.locator('#entryDate').count()==0 and pg.locator('input[type=date]').count()==0, 'no date field in the lobby')
    # activity is collapsible, closed by default
    act=pg.locator('details.fold')
    check(act.count()==1 and act.get_attribute('open') is None, 'lobby activity starts collapsed')
    check(not act.locator('.dash-item').first.is_visible(), 'activity items hidden while collapsed')
    act.locator('summary').click()
    check(act.locator('.dash-item').first.is_visible(), 'tapping opens lobby activity')
    act.locator('summary').click()
    check(not act.locator('.dash-item').first.is_visible(), 'tapping again closes it')
    # leaderboard
    board=pg.locator('.board')
    check(board.count()==1 and 'Weekly leaderboard' in board.inner_text(), 'weekly leaderboard shown in lobby')
    rng=pg.evaluate("weekRange('this')")
    check(pg.evaluate(f"new Date('{rng[0]}T12:00:00Z').getUTCDay()")==1 and pg.evaluate(f"new Date('{rng[1]}T12:00:00Z').getUTCDay()")==0, f'week runs Monday–Sunday {rng}')
    board.get_by_role('button',name='Last week').click()
    rows=pg.locator('.board-list li').all_inner_texts()
    check(len(rows)>0 and pg.locator('.board-list li.top').count()>=1, f'last week standings {rows}')
    check('$' not in pg.locator('.board').inner_text(), 'leaderboard shows no money amounts')
    st=pg.evaluate("weeklyStandings(db.lobbies.find(l=>l.id==='l1'),'last').rows.filter(r=>r.w+r.l)")
    check(all(st[i]['w']>st[i+1]['w'] or (st[i]['w']==st[i+1]['w'] and st[i]['l']<=st[i+1]['l']) for i in range(len(st)-1)), 'sorted by wins, then fewer losses')
    pg.screenshot(path=OUT+'/lobby_board_last.png',full_page=True)
    # this week: record + approve a game, board updates
    board=pg.locator('.board'); board.get_by_role('button',name='This week').click()
    before=pg.evaluate("weeklyStandings(db.lobbies.find(l=>l.id==='l1'),'this').rows.find(r=>r.player===db.me)?.w||0")
    pg.locator('.member-select').nth(0).click(); pg.locator('.pblock .plus').first.click(); pg.locator('#entrySubmit').click()
    g=pg.evaluate("db.games.filter(x=>x.kind==='pair'&&x.status==='pending'&&x.recordedBy===db.me&&x.id!=='g6').pop()")
    check(g['date']==pg.evaluate('localToday()'), 'new result dated today automatically')
    check(pg.evaluate("weeklyStandings(db.lobbies.find(l=>l.id==='l1'),'this').rows.find(r=>r.player===db.me)?.w||0")==before, 'pending result not counted')
    pg.locator(f'.rec[data-rec="{g["id"]}"] .btn.secondary').click(); pg.evaluate("closeModal()")
    me=pg.evaluate("weeklyStandings(db.lobbies.find(l=>l.id==='l1'),'this').rows.find(r=>r.player===db.me)")
    check(me['w']==before+1 and me['rank']==1, f'approved win counts this week {me}')
    check('(you)' in pg.locator('.board-list li.top').inner_text(), 'board marks you')
    ranks=[int(t.split('\n')[0]) for t in pg.locator('.board-list li').all_inner_texts()]
    check(ranks==sorted(ranks) and ranks[0]==1 and all(r<=i+1 for i,r in enumerate(ranks)), f'ranks count only players who played {ranks}')
    pg.screenshot(path=OUT+'/lobby_board_this.png',full_page=True)
    check(not console, f'no console errors {console}')
    b.close()
print('\nFAILURES:',len(errors)); sys.exit(1 if errors else 0)
