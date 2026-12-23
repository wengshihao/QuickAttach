import sys, csv, statistics, math, pathlib, collections
samples=collections.defaultdict(list)
for k,v in csv.reader(open(sys.argv[1])): samples[k].append(float(v))
for k,values in samples.items():
    print(k,len(values),statistics.median(values),sorted(values)[math.ceil(.95*len(values))-1])
print('app bytes',sum(f.stat().st_size for f in pathlib.Path('dist/QuickAttach.app').rglob('*') if f.is_file()))
