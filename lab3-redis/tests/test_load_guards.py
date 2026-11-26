import subprocess
import unittest
from pathlib import Path
CHECKS=Path(__file__).resolve().parents[1]/'scripts'/'checks.sh'

class LoadGuardTests(unittest.TestCase):
    def run_check(self, command):
        return subprocess.run(['bash','-c','source "$1"; '+command,'test',str(CHECKS)],capture_output=True,text=True)
    def test_errors_in_any_phase_reject_run(self):
        for args in ['1 0','0 2']:
            result=self.run_check('check_requests '+args)
            self.assertNotEqual(result.returncode,0)
    def test_error_before_last_snapshot_rejects_run(self):
        # Final counters may equal the last phase snapshot, but differ from test start.
        for args in ['0 0 0 1 0 0','0 0 0 0 2 0','0 0 0 0 0 3']:
            self.assertNotEqual(self.run_check('check_totals '+args).returncode,0)
    def test_historical_errors_before_test_do_not_fail_new_run(self):
        result=self.run_check('check_requests 0 0; check_totals 7 8 9 7 8 9')
        self.assertEqual(result.returncode,0,result.stderr)
    def test_counter_reset_is_not_reported_as_zero_errors(self):
        self.assertNotEqual(self.run_check('check_totals 5 0 0 0 0 0').returncode,0)

if __name__=='__main__': unittest.main()
