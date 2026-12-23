#!/usr/bin/env python3
"""Blank, counterbalanced schedule or offline analysis of a human engineering run."""
import collections
import csv
import math
import statistics
import sys

tasks = ['download','export','same-name','not-latest','default-dir','missing']
fields = 'task pair set order route outcome seconds actions first_wrong corrections fallback'.split()
routes = ['native', 'qa']

def schedule():
    for task in tasks:
        for i in range(10):
            for order in range(2):
                yield dict(task=task, pair=str(i+1), set='AB'[(order+i//2)%2],
                           order=str(order+1), route=routes[(order+i)%2])

def parse(rows):
    data = collections.defaultdict(lambda: collections.defaultdict(dict))
    seen = set()
    plan = {(x['task'],x['pair'],x['route']):x for x in schedule()}
    for i, r in enumerate(rows,2):
        key = (r['task'],r['pair'],r['route'])
        if key in seen or key not in plan or any(r[k]!=v for k,v in plan[key].items()):
            raise ValueError(f'row {i} does not match a unique planned condition')
        seen.add(key)
        if not any(r[k] for k in fields[5:]):
            continue
        seconds = float(r['seconds'])
        if (r['outcome'] not in ['ok','cancel','timeout','failed']
                or not 0 <= seconds <= 60 or not math.isfinite(seconds)
                or (r['outcome']=='timeout' and seconds!=60)
                or (r['outcome']=='ok' and (seconds<=0 or seconds>=60))
                or int(r['actions'])<1 or int(r['corrections'])<0
                or any(r[k] not in ['0','1'] for k in ('first_wrong','fallback'))):
            raise ValueError(f'invalid outcome on row {i}')
        data[key[0]][key[1]][key[2]]=r
    return data

def analyze(data):
    complete, eligible = True, []
    for task in tasks:
        pairs = data[task]
        good = [(p['native'],p['qa']) for p in pairs.values()
                if len(p)==2 and all(r['outcome']=='ok' for r in p.values())]
        print(task,'valid pairs',len(good))
        stats = {}
        for route in routes:
            group = [p[route] for p in pairs.values() if route in p]
            n = len(group)
            if n != 10:
                complete=False
            if n:
                stats[route] = (sum(int(x['first_wrong']) for x in group),
                                sum(x['outcome']!='ok' for x in group))
                print(route,n,'first_wrong / incomplete',*(f'{v}/{n}' for v in stats[route]),
                      'fallback',sum(int(x['fallback']) for x in group),
                      'corrections',sum(int(x['corrections']) for x in group),
                      dict(collections.Counter(x['outcome'] for x in group)))
        if good:
            deltas = []
            for k in ['seconds','actions']:
                diff = [round(float(a[k])-float(b[k]),6) for a,b in good]
                deltas.append(statistics.median(diff))
                print(k,'native - qa',deltas[-1], 'paired',diff)
            if min(deltas)>0 and all(a>=b for a,b in zip(stats['native'],stats['qa'])):
                eligible.append(task)
    print('INCOMPLETE — G3 unverified' if not complete else
          'Review task realism, human provenance and failed attempts before deciding G3', 
          eligible if complete else '')
    return complete,eligible

if __name__=='__main__':
    if len(sys.argv)==1:
        writer = csv.DictWriter(sys.stdout,fieldnames=fields)
        writer.writeheader()
        writer.writerows(schedule())
    else:
        with open(sys.argv[1], encoding='utf-8-sig', newline='') as f:
            analyze(parse(csv.DictReader(f)))
