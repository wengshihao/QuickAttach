#!/usr/bin/env python3
"""Offline fixtures only. The scorer keeps labels separate from the process under test."""
import json, random, statistics, subprocess, collections, time
from pathlib import Path

root=Path(__file__).resolve().parents[1]
out=root/'.local'
out.mkdir(exist_ok=True)
seed=721
rng=random.Random(seed)
now=1_000_000

def file(i,age=0,gen=False,observed=False,group=None):
    return dict(eventId=i,id=i,revision=1,kind='changed' if observed else 'snapshot',
                at=now-age*1000,mtime=now-age*1000,sourceId='src'+i,
                generatedIn='s' if gen else None,group=group)
def request(events,**options):
    q=dict(sessionId='s',revision=1,now=now,policy='context-v1',trigger='auto',
           verified=True,adaptive=True,limit=5,switchAt=now)
    q.update(options)
    return dict(version=1,events=events,query=q)
def run(cases):
    inputs=''.join(json.dumps(c,separators=(',',':'))+'\n' for c in cases)
    data=subprocess.check_output([root/'target/release/replay'],input=inputs,text=True)
    return [json.loads(line) for line in data.splitlines()]
def ids(d):return [i['id'] for i in d['items']]
def export(name,obj):
    (out/name).write_text(json.dumps(obj,ensure_ascii=False,sort_keys=True,indent=2)+'\n')
ab=[file('A'),file('B',600,True,True)]
inputs=[request(ab,policy='recent-v1',adaptive=False),request(ab,switchAt=450000),
        request(ab,switchAt=None,sessionId='cold')]
answers=run(inputs)
assert [ids(r)[0] for r in answers]==['A','B','A']
assert [x['score'] for x in answers[1]['items']]==[.625,.55]
assert answers[1]['mode']=='list'
print('context-v1',[(ids(r)[0],r['items'][0]['reasons']) for r in answers])
export('ablation.json',list(zip(inputs,answers)))

scenarios=[
 ('high',[file('A',0,True,True),file('B',130),file('C',420)],{},'single'),
 ('low',[file('A',2000)],{},'quiet'),
 ('tie',[file('B'),file('A'),file('C',300),file('D',600)],{},'list'),
 ('pair',[file('A',0,True,True,'family'),file('B',100,False,False,'family')],{},'pair'),
 ('revoked',[file('A',0,True,True)],dict(verified=False),'manual'),
 ('manual-low',[file('A',2000)],dict(trigger='manual'),'fixed'),
 ('empty',[],{},'quiet')]
adaptive=[request(e,**opts) for _,e,opts,_ in scenarios]
fixed=[request(e,adaptive=False,**opts) for _,e,opts,_ in scenarios]
ad,fx=run(adaptive),run(fixed)
assert [a['mode'] for a in ad]==[s[3] for s in scenarios]
assert [ids(a) for a in ad]==[ids(f) for f in fx]
assert fx[4]['mode']=='manual'
print('adaptive-v1',dict(collections.Counter(a['mode'] for a in ad)))
export('adaptive.json',[dict(case=s[0],input=r,expected=s[3],adaptive=a,fixed=f) for s,r,a,f in zip(scenarios,adaptive,ad,fx)])

# Construct a time-ordered prefix with a distractor, simple cases, a cold start and misses.
sessions=[]
for i in range(40):
    category=['newest','interrupted','no-context','missing'][i%4]
    events=[file('A'),file('B',rng.randint(5,95),True,True),file('C',240),file('D',340)]
    events[1]['mtime']=10
    target={'newest':'A','interrupted':'B','no-context':'B','missing':'Z'}[category]
    if category=='newest':events[1]['generatedIn']=None
    opts=dict(sessionId='cold',switchAt=None) if category=='no-context' else {}
    sessions.append((category,events,target,opts))
export('sessions.json',dict(seed=seed,inputs=[dict(case=n,events=events,flags=opts) for n,events,_,opts in sessions],answers=[t for _,_,t,_ in sessions]))
report={}
for policy in ['mtime','recent-v1','context-v1','no-PT']:
    cases=[]
    for _,events,_,opts in sessions:
        if policy=='mtime':events=[dict(e,kind='snapshot') for e in events]
        if policy=='no-PT':opts=dict(sessionId='cold',switchAt=None)
        cases.append(request(events,policy='recent-v1' if policy in ['recent-v1','mtime'] else 'context-v1',adaptive=False,**opts))
    before=time.perf_counter()
    results=run(cases)
    elapsed=(time.perf_counter()-before)*1000
    ranks=[]
    for result,(_,_,target,_) in zip(results,sessions):
        order=ids(result)
        ranks.append(order.index(target)+1 if target in order else 0)
    def metrics(xs):
        return dict(n=len(xs),recall=sum(x>0 for x in xs)/len(xs),top1=xs.count(1)/len(xs),
                    top3=sum(0<x<=3 for x in xs)/len(xs),mrr=statistics.mean(1/x if x else 0 for x in xs))
    report[policy]=dict(all=metrics(ranks),in_pool=metrics([r for r in ranks if r]),
                        by_task={k:metrics(ranks[i::4]) for i,k in enumerate(['newest','interrupted','no-context','missing'])},
                        batch_ms=elapsed,ranks=ranks)
    print(policy,report[policy]['all'])
export('ranking.json',dict(seed=seed,metrics=report))

pairs=json.loads(subprocess.check_output([root/'target/release/quick-lab',root/'tests/fixtures/generated'],text=True))
rows={r['case']:r for r in pairs}
assert rows['copy']['identical'] and rows['price']['area']==13 and rows['scan']['area']==4
assert [rows[k]['fallback'] for k in ['insert','layout','limit','corrupt']]==['count','layout','budget','invalid']
tasks=[('price',13),('scan',4),('footer',13),('mixed',1),('mixed',8)]
hits={key:sum(rows[case][key]==target for case,target in tasks) for key in ['area','interior']}
assert hits=={'area':3,'interior':4}
print('PDF targets',hits,'/ 5; completed 5 / 9 pairs')
export('pdf.json',dict(tasks=tasks,rows=pairs,hits=hits))
