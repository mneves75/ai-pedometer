"""Run all shell fixtures under the system Bash, with one log per failure."""

from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import subprocess
import sys


def run(script):
    return subprocess.run(
        ["/bin/bash", script], stdout=subprocess.PIPE, stderr=subprocess.STDOUT
    )


# Start the larger integration fixtures first so the short checks fill idle slots.
tests = Path(__file__).resolve().parent / "tests"
scripts = sorted(tests.glob("*.sh"), key=lambda path: -path.stat().st_size)
if not scripts:
    sys.exit("No Scripts/tests/*.sh fixtures found")

failed = False
with ThreadPoolExecutor(max_workers=4) as pool:
    for script, result in zip(scripts, pool.map(run, scripts)):
        if result.returncode:
            print(f"==> FAIL {script.name}", flush=True)
            sys.stdout.buffer.write(result.stdout)
            failed = True
        else:
            print(f"==> PASS {script.name}")

sys.exit(int(failed))
