import unittest
from collections import defaultdict
import sys
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "app"))
from dataset import accounts

class DatasetTests(unittest.TestCase):
    def test_deterministic_groups_and_negative_controls(self):
        rows=accounts(100, 3, 42)
        self.assertEqual(rows, accounts(100,3,42))
        grouped=defaultdict(list)
        for row in rows: grouped[(row['device'],row['ip'])].append(row['id'])
        detected={frozenset(ids) for ids in grouped.values() if len(ids)>=3}
        self.assertEqual(detected, {frozenset(range(i*5,i*5+5)) for i in range(3)})
        self.assertTrue(all(0 <= r['target'] < 100 for r in rows))
    def test_invalid_dataset_rejected(self):
        with self.assertRaises(ValueError): accounts(10,3)
