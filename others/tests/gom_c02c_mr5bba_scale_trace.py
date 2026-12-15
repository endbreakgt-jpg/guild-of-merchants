"""Offline only. Day d events are stored in the frame completed on d+1."""
import csv
import json
import math
import sys
from collections import Counter, defaultdict
from pathlib import Path
from statistics import mean

EMPTY = (None, 0, None, None)


def departure_book(frame, following):
    book = frame['book'].copy()
    for event in following.get('events', []):
        for key, change in event.get('changes', {}).items():
            old, _, _, rest, _ = change
            assert book[key][1] == old
            if rest:
                ident, _, bid, issued = book[key]
                book[key] = [ident, rest, bid, issued]
            else:
                del book[key]
    return book


def snapshot(row, label, book, funds, quantity):
    target, dst, pid = row['target'], row['dest'], row['pid']
    ident, qty, price, _ = book.get(target, EMPTY)
    row.update({label+'_id':ident, label+'_qty':qty, label+'_bid':price})
    bids = [(k, v) for k,v in book.items() if k.startswith(dst+'/') and k.endswith('/'+pid+'/buy')]
    row[label+'_others'] = '|'.join(f'{k}:{v[0]}:{v[1]}:{v[2]}' for k,v in bids if k != target)
    row[label+'_any'] = min(quantity, sum(v[1] for k,v in bids))
    if funds is None:
        return
    cash = {p:funds[p][dst] for p in ('public','private')}
    left = quantity
    for key, (_, count, bid, _) in sorted(bids, key=lambda x:-x[1][2]):
        pocket = 'public' if key.split('/')[1]=='public' else 'private'
        take = min(count, left, math.floor(cash[pocket]/bid))
        cash[pocket] -= take*bid
        left -= take
    row[label+'_funded'] = quantity-left
    pocket = 'public' if target.split('/')[1]=='public' else 'private'
    row[label+'_target'] = min(quantity, qty, math.floor(funds[pocket][dst]/price)) if qty else 0


def direct_fills(frames, start, eta, key, ident):
    counts = Counter()
    for day in range(start+1, eta+1):
        f = frames[day]
        for j in f.get('background',[{'jobs':[]}])[0]['jobs']:
            if j['buy']==key and j['buy_id']==ident:
                counts['background'] += j['quantity']
        for e in f['npc']:
            for j in e.get('trip',{}).get('jobs',[]):
                if j['buy']==key and j['buy_id']==ident:
                    counts['carrier'] += j['quantity']
            if e.get('key')==key and e.get('id')==ident:
                counts['trade'] += e['quantity']
    return {'fill_'+k:counts[k] for k in ('background','carrier','trade')}


def opening_cash(frame):
    # Reverse the NPC phase only. Costs credited at departure include tolls.
    cash = {k:frame['funds'][k].copy() for k in ('private','public')}
    for event in reversed(frame['npc']):
        if 'side' in event:
            c = event['city']
            if event['side']=='sell':
                cash['private'][c] -= event['gross']
            else:
                cash['public'][c] -= event['tax']
                account = 'public' if event['purpose']=='public' else 'private'
                cash[account][c] += event['gross']
            continue
        trip = event.get('trip',event)
        fare = trip.get('fare',trip)
        d = trip['dest']
        cash['private'][d] -= fare['travel']
        cash['public'][d] -= fare['tax'] + fare['toll']
        for j in trip.get('jobs',[]):
            for payer, amount in [('payer','goods'),('reward_payer','reward')]:
                kind,c,_ = j[payer]
                cash[kind.removeprefix('city_')][c] += j[amount]
    return cash


def period_stats(frames, first, end):
    # Events on day d are attached to the next morning. Exclude purchases
    # made before the window from purchase totals but include sales within it.
    stats = Counter()
    for day in range(first,end+1):
        f = frames[day]
        moved = any('edge' in e for e in frames[day+1]['events'])
        if not moved and not f['player']['enroute'] and frames[day+1]['player']['cargo']:
            stats['idle_cargo_days'] += 1
        for e in frames[day+1]['events']:
            if 'edge' in e:
                stats.update(moves=1,empty_moves=int(not e['cargo']),travel=e['travel'],
                             road_tax=e['tax'],toll=e['toll'])
            elif e['side']=='sell':
                stats.update(purchases=e['quantity'],paid=e['gross'])
            else:
                cost=sum(x['cost']*x['quantity'] for x in e['fifo'])
                stats.update(sales=e['quantity'],gross=e['gross'],sale_tax=e['tax'],sold_cost=cost)
    stats['realized']=stats['gross']-sum(stats[k] for k in ('sold_cost','sale_tax','travel','road_tax','toll'))
    stats['closing_cash']=frames[end+1]['player']['cash']
    stats['closing_cost']=sum(x['cost']*x['quantity'] for lots in frames[end+1]['lots'].values() for x in lots)
    return {k:round(v,7) for k,v in stats.items()}


def trace(path, accounts=None, settle_fare=False):
    with path.open() as stream:
        header = json.loads(next(stream))
        frames = {119:header['initial']}
        for line in stream:
            f = json.loads(line)
            if f.get('complete'):
                break
            frames[f['day']] = f
    assert f['complete'] and f['day']==max(frames)
    end = f['day']
    if accounts is not None:
        for first,last,tag in [(120,min(149,end-1),'120-149'),(119,end-1,'all')]:
            accounts.append(dict(mode=path.stem,period=tag,**period_stats(frames,first,last)))
    departures = {d:departure_book(frames[d],frames[d+1]) for d in range(119,end)}
    rows = []
    sales = defaultdict(list)
    for d in range(119,end):
        after = frames[d+1]
        for event in after['events']:
            for lot in event.get('fifo',[]):
                sales[lot['day'],lot['city'],event['pid']].append((event,lot['quantity']))
    for day in range(119,end):
        f = frames[day+1]
        plan = f['plan']
        move = next((e for e in f['events'] if 'edge' in e),None)
        cart = plan.get('cart',[])
        assert len({x['target'].split('/')[2] for x in cart}) == len(cart)
        for i,item in enumerate(cart):
            target = item['target']
            dst, purpose, pid, _ = target.split('/')
            src = item['key'].split('/')[0]
            source, observed, received = plan['source']
            record = frames[observed]['morning']['book'] if source=='weekly' else departures[observed]
            oid, oq, bid, _ = record.get(target,EMPTY)
            assert oid and abs(bid-item['bid'])<1e-7
            if 'observed_targets' in f:
                saved = f['observed_targets'][target]
                assert (saved['id'],saved['qty'],saved['price'])==(oid,oq,bid)
            buy = next((e for e in f['events'] if e.get('key')==item['key']),{})
            n = buy.get('quantity',0)
            row = dict(mode=path.stem, day=day, src=src,dest=dst,pid=pid,target=target,
                source=source,observed=observed,received=received,age=day-observed,
                observed_id=oid,observed_qty=oq,observed_bid=bid,planned=item['count'],
                bought=n,cost=buy.get('gross',0),fare=move['total'] if move and i==0 else 0,
                eta=plan['arrival'],status='unbought')
            rows.append(row)
            if not n:
                continue
            if not move:
                row['status']='failed'
                continue
            assert move['dest']==dst and move['days']+day==plan['arrival']
            row['loaded']=min(n,move['cargo'].get(pid,0))
            if not row['loaded']:
                row['status']='left'
                continue
            funds = frames[day]['funds']
            if settle_fare:
                # Only the destination budgets enter this snapshot. Purchases settled at src.
                funds = {k:funds[k].copy() for k in ('public','private')}
                funds['private'][dst] += move['travel']
                funds['public'][dst] += move['tax'] + move['toll']
            snapshot(row,'depart',departures[day],funds,n)
            same = oid==row['depart_id']
            row['stale'] = n-(row['depart_target'] if same else 0)
            eta = plan['arrival']
            if eta>end:
                row['status']='transit'
                continue
            arrival = frames[eta]
            snapshot(row,'pre',arrival['morning']['book'],opening_cash(arrival),n)
            snapshot(row,'post',arrival['book'],arrival['funds'],n)
            base = row['depart_target']
            row['base']=base
            row['pre_same']=min(base,row['pre_target']) if row['pre_id']==row['depart_id'] else 0
            row['post_same']=min(base,row['post_target']) if row['post_id']==row['depart_id'] else 0
            row['observed_same']=min(n,row['post_qty']) if oid==row['post_id'] else 0
            row['other_id']=int(row['post_id'] is not None and oid!=row['post_id'])
            row['loss_before']=base-row['pre_same']
            row['loss_npc']=max(0,row['pre_same']-row['post_same'])
            row['same_any']=min(base,row['post_funded'])
            row['price_delta']=row['post_bid']-bid if row['post_bid'] else None
            row['lower']=int(bool(row['post_bid']) and row['post_bid']<bid)
            row.update(direct_fills(frames,day,eta,target,row['depart_id']))
            row['status']='censored' if eta==end else 'arrived'
            sold = sales[day,src,pid]
            first = [(e,q) for e,q in sold if e['day']==eta and e['city']==dst]
            row['sold']=sum(q for e,q in first)
            row['other_use']=sum(q for e,q in first if e['key']!=target)
            row['sale_details']='|'.join(f"{e['key']}:{e['id']}:{q}:{e['price']}" for e,q in first)
            row['tax']=sum(e['tax']*q/e['quantity'] for e,q in first)
            row['first_sale']=sold[0][0]['day'] if sold else None
            row['later']=sum(q for e,q in sold if e['day']>eta)
            row['unsold']=n-row['sold']-row['later']
            assert row['unsold']>=0
    return rows


def summarize(rows, tag):
    arrived = [r for r in rows if r['status'] in ('arrived','censored')]
    eligible = [r for r in arrived if r['status']=='arrived']
    base = [r for r in arrived if r['base']]
    stats = Counter(r['status'] for r in rows)
    data = dict(mode=rows[0]['mode'],period=tag,plans=len(rows),**stats)
    data.update(mean_age=round(mean(r['age'] for r in rows),3),
        cross149=sum(r['day']<=149<r['eta'] for r in arrived),
        base_lines=len(base),same_lines=sum(r['post_same']>0 for r in base),
        funded_lines=sum(r['post_funded']>0 for r in arrived),
        sold_lines=sum(r['sold']>0 for r in eligible),
        sale_lines=len(eligible),sale_units=sum(r['loaded'] for r in eligible))
    for key in ('planned bought loaded stale base pre_same post_same observed_same other_id loss_before loss_npc post_any post_funded lower sold other_use later unsold fill_background fill_carrier fill_trade').split():
        data[key]=sum(r.get(key,0) for r in rows)
    data['any_base_units']=sum(r['same_any'] for r in arrived)
    changes=[r['price_delta'] for r in arrived if r['price_delta'] is not None]
    data['repriced_lines']=len(changes)
    data['mean_bid_change']=round(mean(changes),5) if changes else None
    data['same_rate']=round(data['post_same']/data['base'],5) if data['base'] else None
    data['sold_rate']=round(data['sold']/data['sale_units'],5) if data['sale_units'] else None
    return data


def save(file, rows):
    with file.open('w') as f:
        writer=csv.DictWriter(f,fieldnames=list(dict.fromkeys(k for r in rows for k in r)),restval=0,lineterminator='\n')
        writer.writeheader()
        writer.writerows(rows)


if __name__=='__main__':
    folder=Path(sys.argv[1])
    folder.mkdir(exist_ok=True)
    details, totals, accounts=[],[],[]
    for path in map(Path,sys.argv[2:]):
        sample=trace(path,accounts)
        details.extend(sample)
        totals.extend([summarize([r for r in sample if 120<=r['day']<=149],'120-149'),summarize(sample,'all')])
    save(folder/'opportunities.csv',totals)
    save(folder/'lines.csv',details)
    save(folder/'player.csv',accounts)
