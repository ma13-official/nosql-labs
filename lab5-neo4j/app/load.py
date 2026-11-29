import datetime
import json
import os
import pathlib
import time
from client import Client
from dataset import accounts
from queries import DETECT, COUNTS, LOOKUP, NEIGHBORS

c = Client()
count = int(os.environ.get('GEN_ACCOUNTS', 40000))
rings = int(os.environ.get('GEN_RINGS', 150))
seed = int(os.environ.get('GEN_SEED', 2026))
rows = accounts(count, rings, seed)
t0 = time.perf_counter()
# Delete only the dedicated lab dataset. Never clear arbitrary graph contents.
c.query('MATCH (a:Account {lab: "lab5"}) DETACH DELETE a')
c.query('MATCH (n) WHERE n.lab = "lab5" AND (n:Device OR n:IP) DETACH DELETE n')
for label in ['Account', 'Device', 'IP']:
    c.query(f'CREATE CONSTRAINT lab5_{label.lower()} IF NOT EXISTS FOR (n:{label}) REQUIRE n.id IS UNIQUE')
for start in range(0, count, 1000):
    c.query('''UNWIND $rows AS row
CREATE (a:Account {id: row.id, lab: 'lab5', truth: row.truth, country: row.country})
MERGE (d:Device {id: row.device}) SET d.lab = 'lab5'
MERGE (ip:IP {id: row.ip}) SET ip.lab = 'lab5'
CREATE (a)-[:USES_DEVICE]->(d) CREATE (a)-[:FROM_IP]->(ip)''', {'rows': rows[start:start+1000]})
for start in range(0, count, 1000):
    c.query('''UNWIND $rows AS row MATCH (a:Account {id:row.id}), (b:Account {id:row.target})
CREATE (a)-[:TRANSFER_TO {amount:row.amount, day:row.day}]->(b)''', {'rows': rows[start:start+1000]})
found = c.query(DETECT)
expected = {frozenset(range(i*5, i*5+5)) for i in range(rings)}
actual = {frozenset(row['accounts']) for row in found}
assert actual == expected, 'detector misses planted groups or produces false positives'
assert c.query(LOOKUP, {'id':count}) == [], 'missing account must return no rows'
assert len(c.query(NEIGHBORS, {'id':0})) == 4
stats = c.query(COUNTS)[0]
assert stats['accounts'] == count and stats['transfers'] == count
report = dict(timestamp=datetime.datetime.now(datetime.timezone.utc).isoformat(),seed=seed,
              **stats, detected_groups=len(found), true_groups=rings, precision=1.0, recall=1.0,
              load_seconds=round(time.perf_counter()-t0,3), sample_groups=found[:5],
              control_cases='households of two, shared NAT, public device with different IPs, missing account')
evidence = pathlib.Path(os.environ['EVIDENCE_DIR']); evidence.mkdir(parents=True, exist_ok=True)
(evidence/'dataset.json').write_text(json.dumps(report, ensure_ascii=False, indent=2)+'\n')
(evidence/'detection.json').write_text(json.dumps(found, ensure_ascii=False, indent=2)+'\n')
(evidence/'schema.json').write_text(json.dumps(c.query('SHOW CONSTRAINTS'), ensure_ascii=False, indent=2)+'\n')
print(json.dumps(report, ensure_ascii=False, indent=2))
