import os, subprocess, sys, tempfile
from pathlib import Path
for n in (1000, 12000):
    with tempfile.TemporaryDirectory(prefix="quickattach-perf-", dir=".local") as temporary:
        root = Path(temporary).resolve()
        for i in range(n):
            folder = root / f"S{i%3}" / f"Project-{i//3%10}" / "Exports"
            folder.mkdir(exist_ok=True, parents=True)
            file = folder / f"Item-{i:05}.{'pdf' if i%4==0 else 'xlsx'}"
            file.write_bytes(b'x')
            os.utime(file, (1700000000+i,)*2)
        for binary in sys.argv[1:]:
            print(Path(binary).name, n, "samples median_ms p95_ms", flush=True)
            subprocess.run([str(Path(binary).resolve()), root, str(n)], check=True, timeout=115)
            for f in root.glob("S*/*/Exports/Item-*"):
                if f.stat().st_size != 1:
                    f.write_bytes(b'x')
                    os.utime(f, (1700000000+int(f.stem[5:]),)*2)
