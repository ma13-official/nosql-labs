import json
import sys
import threading
import unittest
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'app'))
from client import Client, QueryError

class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args): pass
    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
        self.server.observed = (self.path, body)
        result = {'errors': [{'message': 'bad query'}]} if body['statement'] == 'BAD' else {'data': {'fields': ['value'], 'values': [[body.get('parameters', {}).get('value')]]}}
        self.send_response(202); self.end_headers(); self.wfile.write(json.dumps(result).encode())

class ClientTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.server = HTTPServer(('127.0.0.1', 0), Handler)
        cls.thread = threading.Thread(target=cls.server.serve_forever, daemon=True); cls.thread.start()
        cls.client = Client(url='http://127.0.0.1:%s' % cls.server.server_port, user='different-user', password='test')
    @classmethod
    def tearDownClass(cls): cls.server.shutdown(); cls.server.server_close(); cls.thread.join()
    def test_database_path_does_not_depend_on_username(self):
        value = "O'Reilly\n$var"
        self.assertEqual(self.client.query('RETURN $value', {'value': value}), [{'value': value}])
        self.assertEqual(self.server.observed[0], '/db/neo4j/query/v2')
        self.assertEqual(self.server.observed[1]['parameters']['value'], value)
    def test_cypher_error_with_http_202_is_failure(self):
        with self.assertRaises(QueryError): self.client.query('BAD')

if __name__ == '__main__': unittest.main()
