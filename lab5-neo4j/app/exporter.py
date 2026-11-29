"""Dependency-free Prometheus exporter; failed Cypher means neo4j_up=0."""
import json
import os
import pathlib
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from client import Client
from queries import COUNTS, DETECT

class Handler(BaseHTTPRequestHandler):
    def log_message(self,*args): pass
    def do_GET(self):
        if self.path != '/metrics':
            self.send_error(404); return
        start=time.perf_counter()
        metrics=['# TYPE neo4j_up gauge']
        try:
            c=Client(); stats=c.query(COUNTS)[0]; groups=len(c.query(DETECT))
            metrics.append('neo4j_up 1')
            for key,value in stats.items(): metrics.append(f'neo4j_graph_{key} {value}')
            metrics.append(f'neo4j_suspicious_groups {groups}')
        except Exception:
            metrics.append('neo4j_up 0')
        metrics.append(f'neo4j_scrape_duration_seconds {time.perf_counter()-start}')
        path=pathlib.Path(os.environ.get('BENCH_PROM_DIR','/var/lib/lab5-bench'))/'benchmark.json'
        if path.exists():
            report=json.loads(path.read_text())
            for result in report['results']:
                for key in ['rps','avg_ms','p50_ms','p95_ms','p99_ms','errors','requests']:
                    metrics.append(f'neo4j_bench_{key}{{workers="{result["workers"]}"}} {result[key]}')
        body=('\n'.join(metrics)+'\n').encode()
        self.send_response(200);self.send_header('Content-Type','text/plain; version=0.0.4')
        self.end_headers();self.wfile.write(body)

if __name__=='__main__': ThreadingHTTPServer(('127.0.0.1',9104),Handler).serve_forever()
