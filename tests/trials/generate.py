#!/usr/bin/env python3
"""Build only synthetic, matched engineering materials. No server, real data or UI automation."""
import hashlib, json, runpy
from pathlib import Path
root=Path(__file__).resolve().parents[2]
gen=runpy.run_path(str(root/'scripts/fixtures'))
pdf=gen['pdf']
base=gen['root']
picker=base/'Picker'
samples={}
def sample(path, data, mtime):
    dest=picker/path
    if dest.parent.is_symlink() or picker.is_symlink() or dest.is_symlink():
        raise SystemExit('Refusing a linked fixture location')
    if dest.exists() and dest.read_bytes()!=data:
        raise SystemExit('Existing trial fixture differs, refusing to replace it')
    gen['put'](dest.parent,dest.name,data,mtime)
    return [path,hashlib.sha256(data).hexdigest()]
for i,(arm,label) in enumerate([('A','报价'),('B','预算')]):
    d='下载'+label+'.pdf'
    e='导出'+label+'.pdf'
    samples[arm]={
        'download':sample(d,pdf(0 if not i else 7),1600000000-i*10),
        'export':sample(e,pdf(13 if not i else 9),1599999400-i*10),
        'same-name':sample('归档/'+d,pdf(3+i),1599998900-i*10),
        'missing':sample('归档/附件'+label+'.pdf',pdf(16+i),1599998800-i*10),
    }
    samples[arm]['not-latest']=samples[arm]['export']
    samples[arm]['default-dir']=samples[arm]['download']
sample('图片.png',gen['png'](),1599998800)
# Always generate a fresh blank schedule. Never read a local participant CSV.
schedule=list(runpy.run_path(str(root/'tests/trials/trials.py'))['schedule']())
for item in schedule:
    item['target'],item['digest']=samples[item['set']][item['task']]
page=(root/'tests/trials/trial-template.html').read_text().replace('/*SCHEDULE*/',json.dumps(schedule,ensure_ascii=False))
gen['put'](base, 'Trials.html', page.encode())
print('Generated 120 planned trials. Open tests/fixtures/generated/Trials.html in Safari.')
