import subprocess
import unittest
from datetime import datetime, timezone
from unittest.mock import call, patch

import scheduled_update as updater


class ScheduledUpdateTests(unittest.TestCase):
    def test_midnight_and_late(self):
        for hour in (0, 6):
            now = datetime(2026, 12, 28, hour, tzinfo=timezone.utc)
            target = updater.target_time('47 23 * * 0', now)
            self.assertEqual(target, now.replace(hour=0, minute=15))

    @patch('scheduled_update.time.sleep')
    @patch('scheduled_update.subprocess.run')
    def test_dry_run(self, execute, sleep):
        self.assertEqual(updater.run(), 0)
        self.assertNotIn('--write', execute.call_args.args[0])
        sleep.assert_not_called()

    @patch('scheduled_update.time.sleep')
    @patch('scheduled_update.subprocess.run')
    def test_retry(self, execute, sleep):
        execute.side_effect = [subprocess.TimeoutExpired('test', 180), None]
        self.assertEqual(updater.run(write=True), 0)
        self.assertEqual(execute.call_count, 2)
        self.assertIn('--write', execute.call_args.args[0])
        sleep.assert_called_once_with(30)

    @patch('scheduled_update.time.sleep')
    @patch('scheduled_update.subprocess.run')
    def test_exhausted(self, execute, sleep):
        execute.side_effect = subprocess.CalledProcessError(1, 'test')
        self.assertEqual(updater.run(), 1)
        self.assertEqual(execute.call_count, 3)
        self.assertEqual(sleep.call_args_list, [call(30), call(90)])
