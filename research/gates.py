"""Summarize observations for a fixed browser picker engineering run, never human timings."""
import csv
import itertools
import sys

def runs(path):
    with open(path,encoding="utf-8") as f:
        events=list(csv.DictReader(f))
    front = "chrome_front" if events and "chrome_front" in events[0] else "safari_front"
    attempts=[]
    for visible, group in itertools.groupby(events, lambda x:x["sheet"]=="1"):
        rows=list(group)
        if not visible:
            continue
        opened=int(rows[0]["elapsed_ms"])
        attached=next((int(row["elapsed_ms"]) for row in rows
            if row["beside"]=="1" and row[front]=="1"),None)
        attempts.append(dict(opened=opened, beside=None if attached is None else attached-opened,
            foreground=all(row[front]=="1" for row in rows)))
    return attempts

if __name__=="__main__":
    for i,trial in enumerate(runs(sys.argv[1]),1):
        print(i,trial)
