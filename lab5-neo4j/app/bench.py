import concurrent.futures
import datetime
import json
import os
import pathlib
import statistics
import time
from client import Client
from queries import DETECT, LOOKUP, NEIGHBORS

c = Client()
samples = int(os.environ.get('BENCH_COUNT', 120))
if samples < 20: raise ValueError('BENCH_COUNT must be >=20')
count = int(os.environ.get('GEN_ACCOUNTS', 40000))

def percentile(values, p):
    return sorted(values)[min(len(values)-1, int((len(values)-1)*p))]

def request(index):
    query, parameters = (DETECT, {}) if index % 10 == 0 else ((NEIGHBORS if index % 3 == 0 else LOOKUP), {'id':index % count})
    start = time.perf_counter()
    try:
        c.query(query, parameters)
        return (time.perf_counter()-start)*1000, None
    except Exception as exc:
        return (time.perf_counter()-start)*1000, str(exc)

for i in range(10):
    _, error = request(i)
    if error: raise RuntimeError(error)
results=[]
for workers in [1,4,8]:
    start=time.perf_counter()
    with concurrent.futures.ThreadPoolExecutor(max_workers=workers) as pool:
        rows=list(pool.map(request, range(samples)))
    elapsed=time.perf_counter()-start
    times=[t for t,error in rows if error is None]
    errors=[error for t,error in rows if error is not None]
    if not times: raise RuntimeError('all queries failed')
    results.append(dict(workers=workers, requests=samples, errors=len(errors),error_samples=errors[:3],
                        rps=round(samples/elapsed,2),seconds=round(elapsed,3),
                        avg_ms=round(statistics.mean(times),3),p50_ms=round(percentile(times,.5),3),
                        p95_ms=round(percentile(times,.95),3),p99_ms=round(percentile(times,.99),3)))
    print(json.dumps(results[-1]),flush=True)
report=dict(timestamp=datetime.datetime.now(datetime.timezone.utc).isoformat(),
            workload='10% global detection; remaining queries account lookup or device neighborhood; HTTP wall-clock latency',
            warmup=10, results=results)
evidence=pathlib.Path(os.environ['EVIDENCE_DIR'])
(evidence/'benchmark.json').write_text(json.dumps(report,indent=2)+'\n')
published=pathlib.Path(os.environ.get('BENCH_PROM_DIR','/var/lib/lab5-bench'))
published.mkdir(parents=True,exist_ok=True)
tmp=published/'benchmark.tmp'; tmp.write_text(json.dumps(report)); tmp.replace(published/'benchmark.json')
assert all(r['errors']==0 for r in results), 'query failures under load'
assert all(r['p95_ms']<=2000 for r in results), 'p95 exceeds lab requirement of 2 seconds'
