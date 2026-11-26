"""Run on the lab VM with app.env and app virtualenv; uses temporary product keys."""
import asyncio
import sys
import unittest
import uuid
from pathlib import Path
sys.path.insert(0,str(Path(__file__).resolve().parents[1]/'app'))
try:
    import main as app_module
except (ModuleNotFoundError, KeyError):
    app_module=None

@unittest.skipIf(app_module is None, 'requires deployed app dependencies and app.env on VM')
class AsyncCacheTests(unittest.TestCase):
    def test_async_hit_miss_ttl_and_concurrent_reads(self):
        async def scenario():
            key='product:verification:'+uuid.uuid4().hex
            try:
                await app_module.cache_set(key, b'{"id":42}', 30)
                value,result=await app_module.cache_get(key)
                self.assertEqual((value,result),(b'{"id":42}','hit'))
                values=await asyncio.gather(*(app_module.cache_get(key) for _ in range(8)))
                self.assertTrue(all(item==(b'{"id":42}','hit') for item in values))
                client=app_module.async_redis_client()
                self.assertGreater(await client.ttl(key),0)
                self.assertEqual(await app_module.cache_get(key+':missing'),(None,'miss'))
            finally:
                if hasattr(app_module,'async_redis_client'):
                    client=app_module.async_redis_client()
                    await client.delete(key)
                    await client.aclose()
        asyncio.run(scenario())

if __name__=='__main__': unittest.main()
