"""Run the updater at the scheduled time, with bounded retries (UTC)."""
import argparse
from datetime import datetime, timedelta, timezone
from pathlib import Path
import subprocess
import sys
import time


def target_time(cron, now):
    # Each workflow entry specifies one hour and minute, possibly on several days.
    minute, hour, _, _, _ = cron.split()
    trigger = now.replace(hour=int(hour), minute=int(minute), second=0, microsecond=0)
    if trigger > now:
        trigger -= timedelta(days=1)
    return trigger + timedelta(minutes=28)


def run(cron='', write=False):
    command = [sys.executable, str(Path(__file__).with_name('run_tamsui.py')), '--no-preview']
    if write:
        command.append('--write')
    if cron:
        now = datetime.now(timezone.utc)
        target = target_time(cron, now)
        delay = (target - now).total_seconds()
        print(f'Target UTC: {target.isoformat()}, seconds until target: {delay:.1f}', flush=True)
        if delay > 0:
            time.sleep(delay)

    for attempt, pause in enumerate((0, 30, 90), 1):
        if pause:
            time.sleep(pause)
        print(f'Attempt {attempt}/3 at {datetime.now(timezone.utc).isoformat()}', flush=True)
        try:
            subprocess.run(command, check=True, timeout=180)
            return 0
        except (subprocess.CalledProcessError, subprocess.TimeoutExpired) as error:
            print(f'Attempt {attempt} failed: {error}', file=sys.stderr)
    return 1


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('--cron', default='')
    parser.add_argument('--write', action='store_true')
    args = parser.parse_args()
    sys.exit(run(args.cron, args.write))
