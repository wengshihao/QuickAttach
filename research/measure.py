"""Measure process creation to first full index independently of Swift startup."""
import subprocess, time, sys
start=time.monotonic_ns()
with subprocess.Popen(sys.argv[1:],stdout=subprocess.PIPE,text=True) as proc:
    for line in proc.stdout:
        if line.startswith("index_ms,"):
            print('start_to_index_ms,',(time.monotonic_ns()-start)/1e6,sep='',flush=True)
        print(line,end='',flush=True)
    sys.exit(proc.wait())
