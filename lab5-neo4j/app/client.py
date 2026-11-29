"""Neo4j Query API v2. HTTP 202 alone never proves Cypher success."""
import base64
import json
import os
import sys
import urllib.request

class QueryError(RuntimeError):
    pass

class Client:
    def __init__(self, url=None, user=None, password=None):
        self.url = (url or os.environ.get('NEO4J_URL', 'http://127.0.0.1:7474')).rstrip('/')
        self.user = user or os.environ.get('NEO4J_USER', 'neo4j')
        self.password = password or os.environ['NEO4J_ADMIN_PASSWORD']

    def query(self, statement, parameters=None):
        token = base64.b64encode(f'{self.user}:{self.password}'.encode()).decode()
        request = urllib.request.Request(self.url + '/db/neo4j/query/v2',
            data=json.dumps({'statement': statement, 'parameters': parameters or {}}).encode(),
            headers={'Authorization': 'Basic ' + token, 'Content-Type': 'application/json', 'Accept': 'application/json'})
        with urllib.request.urlopen(request, timeout=120) as response:
            body = json.load(response)
        if body.get('errors'):
            raise QueryError(json.dumps(body['errors'], ensure_ascii=False))
        data = body['data']
        return [dict(zip(data['fields'], row)) for row in data['values']]

if __name__ == '__main__':
    try:
        print(json.dumps(Client().query(sys.argv[1], json.loads(sys.argv[2]) if len(sys.argv) > 2 else {}), ensure_ascii=False))
    except Exception as exc:
        print(str(exc), file=sys.stderr)
        sys.exit(1)
