# Ground-truth labels are deliberately absent from the detector.
DETECT = '''MATCH (a:Account)-[:USES_DEVICE]->(d:Device), (a)-[:FROM_IP]->(ip:IP)
WITH d.id AS device, ip.id AS ip, collect(a.id) AS accounts
WHERE size(accounts) >= 3
RETURN device, ip, accounts, size(accounts) AS members ORDER BY device'''
LOOKUP = 'MATCH (a:Account {id: $id}) RETURN a.id AS id, a.country AS country'
NEIGHBORS = '''MATCH (a:Account {id: $id})-[:USES_DEVICE]->(d:Device)<-[:USES_DEVICE]-(b:Account)
WHERE b <> a RETURN b.id AS id ORDER BY id'''
COUNTS = '''CALL () { MATCH (a:Account) RETURN count(a) AS accounts }
CALL () { MATCH (d:Device) RETURN count(d) AS devices }
CALL () { MATCH (i:IP) RETURN count(i) AS ips }
CALL () { MATCH ()-[t:TRANSFER_TO]->() RETURN count(t) AS transfers }
RETURN accounts, devices, ips, transfers'''
