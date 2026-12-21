from gom_c02c_mr5b2e1b1_tool_supply_supply import *


def routes(state,out):
    table=[]
    for lo,hi in windows:
        for p in PRODUCTS:
            c='RE0016'
            x=Counter()
            by_source=Counter()
            address=c+'/industry:'+c+':IRON/'+p+'/buy'
            for day in range(lo,hi+1):
                r=state[day]
                book=r['morning']['book']
                if address in book:
                    x['buy_days']+=1
                    x['paired']+=any(k!=c and k+'/free/'+p+'/sell' in book for k in city)
                for kind,j in moves(r):
                    if j['dest']==c and j['pid']==p:
                        x[kind]+=j['quantity']
                        by_source[j['src']]+=j['quantity']
                        if j['purpose']=='industry:RE0016:IRON':
                            x['iron_delivery']+=j['quantity']
                for e in r['npc']:
                    if e.get('pid')==p and e.get('city')==c and e.get('side')=='buy':
                        x['merchant']+=e['quantity']
                        if e['purpose']=='industry:RE0016:IRON':
                            x['iron_delivery']+=e['quantity']
                for site,v in r['detail']['industry']['recipes'].items():
                    if site.startswith(c+':') and p in v['inputs']:
                        x['iron' if site.split(':')[1]=='IRON' else 'other_recipe']+=v['inputs'][p]['used']
                f=r['flows'][c].get(p,Counter())
                x['made']+=f['processing_output']+f['base_output']
                x['other']+=sum(f[k+'_used'] for k in ('maintenance','supplement','public','business','current_normal','current_substitute','deferred_normal','deferred_substitute'))
            def stock(d):
                return state[d]['stock'][c].get(p,[0])[-1]
            start=stock(lo-1)
            end=stock(hi)
            incoming=sum(x[k] for k in ('direct','relay','background','merchant'))
            eq(start+incoming+x['made']-x['iron']-x['other_recipe']-x['other'],end)
            table.append(dict(lo=lo,hi=hi,pid=p,start=start,end=end,made=x['made'],inbound=incoming,
                **{k:x[k] for k in 'direct relay background merchant iron_delivery iron other_recipe other'.split()},
                iron_buy_days=x['buy_days'] if p in (ORE,COAL) else None,
                paired=x['paired'] if p in (ORE,COAL) else None,
                sources=' '.join(f'{k}={v}' for k,v in by_source.items())))
    write(out,'routes',table)


if __name__=='__main__':
    routes(load(Path(sys.argv[1])),sys.argv[2])
