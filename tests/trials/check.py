"""Verify synthetic fixtures, UI observations and statistics without a graphical session."""
from pathlib import Path
import csv, hashlib, shutil, subprocess, tempfile
import contextlib, io, json, statistics
from gates import runs
from trials import analyze, parse, schedule
root=Path(__file__).resolve().parents[2]
results=root/'.local/archive/research/results'
if not results.exists():
    results=root/'research/results'  # Existing pre-refactor checkouts

if results.is_dir():
    batches = [('g1','pilot',('open','save')), ('daily','daily',('open','save')),
               ('v07-chrome','daily',('open','dir')), ('v07-safari','daily',('dir',))]
    for series,panel,cases in batches:
      for name in cases:
        filename=results/f'{series}-{name}.csv'
        trials=runs(filename)
        with filename.open() as f:
            states=list(csv.DictReader(f))
        assert len(trials)==20 and all(t['foreground'] for t in trials)
        assert ('chrome_front' if series=='v07-chrome' else 'safari_front') in states[0]
        assert states[-1]['sheet']==states[-1][panel]=='0'
        # A trace can start while the first dialog is already on screen.
        # Require a fully hidden state between each pair and after the last one.
        starts = [i for i,s in enumerate(states) if s['sheet']=='1'
                  and (not i or states[i-1]['sheet']=='0')]
        for start, end in zip(starts, starts[1:] + [len(states)]):
            assert any(s['sheet']==s[panel]=='0' for s in states[start:end])
        if name=='open':
            assert all(t['beside'] is not None for t in trials)
            delays=sorted(t['beside'] for t in trials)
            print(series,'upload placement 20/20, first observed ms p50/p95',statistics.median(delays),delays[18])
        else:
            assert all(s[panel]=='0' for s in states)
            print(series,name,'false positives 0/20')

    # Keep interrupted and adverse observations separate from fixed foreground runs.
    for name,count,active,beside in [('rapid',20,13,12), ('background',20,1,1),
                                     ('background-held',8,0,0), ('dir-before',12,11,11), ('held',20,15,16)]:
        trials=runs(results/f'v07-safari-{name}.csv')
        assert len(trials)==count and sum(t['foreground'] for t in trials)==active
        assert sum(t['beside'] is not None for t in trials)==beside
        if name=='held':
            assert all(t['beside'] is not None for t in trials if t['foreground'])
        print('Safari',name,'visible at least once / foreground throughout / total',beside,active,count)

else:
    print("SKIP historical window and receipt checks (local archive absent)")

with tempfile.TemporaryDirectory() as tmp:
    base=Path(tmp)
    for rel in ['scripts/fixtures','tests/trials/generate.py','tests/trials/trials.py','tests/trials/trial-template.html']:
        out=base/rel
        out.parent.mkdir(parents=True,exist_ok=True)
        shutil.copy(root/rel,out)
    subprocess.run([base/'tests/trials/generate.py'],check=True,capture_output=True)
    material=base/'tests/fixtures/generated'
    page=(material/'Trials.html').read_text()
    js=page.split('<script>')[1].split('</script>')[0]
    if shutil.which('node'):
        subprocess.run(['node','--check','-'],input=js,text=True,check=True)
    tasks=json.loads(js.split('const plan=')[1].split(', el=id')[0])
    assert len(tasks)==120
    for task, planned in zip(tasks, schedule()):
        assert set(task) == set(planned) | {'target', 'digest'}
        assert all(task[k] == v for k,v in planned.items())
        assert hashlib.sha256((material/'Picker'/task['target']).read_bytes()).hexdigest()==task['digest']
    if results.is_dir():
        with (results/'receipts.csv').open() as f:
            receipts=list(csv.DictReader(f))
        assert [r['sample'] for r in receipts]==['D01','E13']
        for r, name in zip(receipts,['下载报价.pdf','导出报价.pdf']):
            data=(material/'Picker'/name).read_bytes()
            assert len(data)==int(r['bytes']) and hashlib.sha256(data).hexdigest()==r['sha256']
        print('PASS matched fixture content, download and export receipts')
    # Pages never receive a full path. The tester records the native picker
    # destination separately, then compares the browser's independent digest.
    subprocess.run([base/"scripts/fixtures","--cross"],check=True,capture_output=True)
    sources = {
        'Downloads': ('D01', 'Downloads/报价 单.pdf'),
        'Desktop': ('FOOT', 'Cases/页脚.pdf'),
        'ExportCheck': ('E13', 'Exports/报价 单.pdf'),
    }
    if results.is_dir():
        with (results/'daily-receipts.csv').open() as f:
            daily = list(csv.DictReader(f))
        assert {r['to'] for r in daily} == set(sources)
        for r in daily:
            tag, filename = sources[r['to']]
            data = (material/filename).read_bytes()
            assert data == (material/'Cross'/r['to']/'QuickAttach 验收 721.pdf').read_bytes()
            assert r['from'] != r['to'] and r['route'] == 'any' and r['sample'] == tag
            assert len(data) == int(r['bytes']) and hashlib.sha256(data).hexdigest() == r['sha256']
        print('PASS verified archived cross-directory receipts', len(daily))

    # Use a fresh temporary project. Never alter a user's recent folders or
    # re-create test files in an active index during offline verification.
    subprocess.run([base/"scripts/fixtures","--unlisted"],check=True,capture_output=True)
    samples={}
    for leaf,(tag,filename) in zip('甲乙丙',[sources[k] for k in ['Downloads','ExportCheck','Desktop']]):
        data=(material/'Unlisted'/f'海报 {leaf} 721'/'跨目录 721.pdf').read_bytes()
        assert data==(material/filename).read_bytes()
        samples[tag]=(len(data),hashlib.sha256(data).hexdigest())
    assert len({digest for size,digest in samples.values()})==3
    assert samples["D01"][0]==samples["E13"][0]
    print('PASS deep same-name fixture identities')
    subprocess.run([base/"scripts/fixtures","--repeat"],check=True,capture_output=True)
    for leaf,tag in zip('丁戊己',['D01','E13','FOOT']):
        data=(material/'Repeat'/f'海报 {leaf} 721'/'跨目录 721.pdf').read_bytes()
        assert (len(data),hashlib.sha256(data).hexdigest())==samples[tag]
    if results.is_dir():
        with (results/'v07-receipts.csv').open() as records:
            actual=list(csv.DictReader(records))
        sessions=(results/'v07-navigation.txt').read_text().split('QuickAttach attached')[1:]
        assert len(sessions)==7 and sessions[3].count('QuickAttach unsupported')==1
        assert 'QuickAttach verified' not in sessions[3]
        successes=[s for s in sessions if 'QuickAttach verified' in s]
        assert len(actual)==len(successes)==6
        tags=dict(zip('甲乙丙丁戊己',['D01','E13','FOOT']*2))
        assert {r['to'] for r in actual if r['in_menu']=='0'}==set('甲乙丙丁戊')
        assert {r['host'].split()[0] for r in actual if r['in_menu']=='0'}=={'Safari','Chrome'}
        assert {r['host'].split()[0] for r in actual if r['build']=='2c66b04b2138' and r['in_menu']=='0'}=={'Safari','Chrome'}
        for row,session in zip(actual,successes):
            assert row['from']!=row['to'] and row['route']=='any'
            assert tags[row['to']]==row['sample']
            assert samples[row['sample']]==(int(row['bytes']),row['sha256'])
            assert session.count('AX folder-step')==int(row['steps'])
            assert ('AX chrome-file-sheet' in session)==row['host'].startswith('Chrome')
            assert 'AX waiting-for-go-to' not in session
            if row['in_menu']=='0':
                assert 'AX no-recent-directory' in session and 'AX folder-chain' in session
                assert int(row['steps'])==5
            else:
                assert row['in_menu']=='1' and 'AX recent-directory' in session
        print('PASS matched 6 browser digests, 5 unlisted targets and a blocked PDF')
    # Regeneration cannot replace a modified same-name file.
    modified=material/'Unlisted'/'海报 甲 721'/'跨目录 721.pdf'
    modified.write_bytes(b"changed")
    attempt=subprocess.run([base/"scripts/fixtures","--unlisted"],capture_output=True)
    assert attempt.returncode and modified.read_bytes()==b"changed"

# These fabricated values exist only in this isolated unit test and are never exported.
mock=[dict(x,outcome='ok',seconds='4' if x['route']=='native' else '2',actions='4' if x['route']=='native' else '3',
           first_wrong='0',corrections='0',fallback='0') for x in schedule()]
mock[1].update(outcome='timeout',seconds='60')
mock[21].update(first_wrong='1')
with contextlib.redirect_stdout(io.StringIO()):
    complete,candidates=analyze(parse(mock))
    assert complete and 'download' not in candidates and 'export' not in candidates
    assert not analyze(parse(mock[:-1]))[0]
for bad in [mock+[mock[-1]],[dict(mock[0],seconds='nan')],[dict(mock[0],order='2')],[dict(mock[0],actions='-1')]]:
    try: parse(bad)
    except ValueError: continue
    raise AssertionError('Invalid run accepted')
print('PASS schedule, errors, timeouts, missing runs and duplicates')
