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
    pg.goto(URL); pg.evaluate("localStorage.clear()"); pg.reload(); pg.wait_for_timeout(400)
    # add an approved $8 win this week so both lines have data
    pg.evaluate("""db.games.push({id:'tw1',kind:'pair',batchId:'b',lobbyId:'l1',lobbyName:'Friday Night',date:texasToday(),recordedBy:db.me,players:[db.me,'Ben Ortiz'],winner:db.me,loser:'Ben Ortiz',base:4,viejito:1,amount:8,status:'approved',approvals:[db.me],createdAt:new Date().toISOString()});save()""")
    pg.locator('#nav button[data-page="history"]').click(); pg.wait_for_timeout(200)
    # collapsible game history
    gh=pg.locator('details.fold', has_text='Game history')
    check(gh.count()==1 and gh.get_attribute('open') is None, 'Game history starts collapsed')
    check(not gh.locator('table').is_visible(), 'table hidden while collapsed')
    gh.locator('summary').click()
    check(gh.locator('table').is_visible() and 'You beat Diego' in gh.locator('table').inner_text(), 'tapping opens Game history')
    # stats
    st=pg.evaluate("historyStats()")
    tiles=pg.locator('.stat-tile').all_inner_texts()
    check(any('WIN RATE' in t.upper() and f"{st['winPct']}%" in t for t in tiles), f"win rate shown ({st['winPct']}%)")
    check(st['winPct']==round(st['wins']/st['games']*100), 'win % = wins / approved games')
    labels=[t.split('\n')[0].lower() for t in tiles]
    for want in ['win rate','record','biggest win','biggest loss','average per game','current streak','best lobby','all games']:
        check(want in labels, f'stat tile: {want}')
    check(st['streak']>=1 and st['streakWin'] is True, f"streak counts today's win {st['streak']}")
    # week comparison
    wk=pg.locator('.wk-card')
    check(wk.count()==1 and 'This week vs last week' in wk.inner_text(), 'week comparison chart shown')
    t=pg.evaluate("weekStats('this')"); l=pg.evaluate("weekStats('last')")
    check(t['net']==8 and t['wins']==1, f'this week: +$8, 1 win {t["net"]},{t["wins"]}')
    check(len(l['days'])==7 and l['days'][-1]==l['net'], 'last week: 7 running totals ending at net')
    check(wk.locator('path').count()==2 and wk.locator('circle').count()>=8, 'two lines with points')
    rows=wk.locator('.wk-table tbody tr').all_inner_texts()
    check(len(rows)==3 and '+$8.00' in rows[2], f'comparison table {rows}')
    cls=[wk.locator('.wk-table tbody tr').nth(i).locator('td').last.get_attribute('class') for i in range(3)]
    check(cls==['down','up','down'], f'fewer wins bad, fewer losses good, lower net bad {cls}')
    wk.locator('.wk-col').first.hover(); pg.wait_for_timeout(150)
    tip=wk.locator('.wk-col').first.locator('.ytd-tip').inner_text()
    check('Last week' in tip and 'This week +$8.00' in tip, f'hover shows both weeks {tip!r}')
    pg.screenshot(path=OUT+'/history.png',full_page=True)
    check(not console, f'no console errors {console}')
    b.close()
print('\nFAILURES:',len(errors)); sys.exit(1 if errors else 0)
