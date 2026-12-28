"""Compare two ICHOR library directories, each containing libichor.a and ichor.h."""
import argparse
import hashlib
import json
from pathlib import Path
import statistics
import subprocess
import tempfile


def measure(hosts, mode):
    samples = {key: [] for key in hosts}
    order = list(hosts)
    expected = None
    for index in range(15):
        for key in order:
            result = subprocess.run([hosts[key], mode], capture_output=True, check=True, timeout=30)
            digest = hashlib.sha256(result.stdout).hexdigest()
            if not result.stdout or (expected and digest != expected):
                raise RuntimeError(f'{mode} screen mismatch at run {index} for {key}')
            expected = digest
            if index:
                samples[key].append(int(result.stderr) / 1e6)
        order.reverse()
    return dict(grid_sha256=expected, samples_ms=samples,
                median_ms={k: statistics.median(v) for k, v in samples.items()})


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('before', type=Path)
    parser.add_argument('after', type=Path)
    args = parser.parse_args()
    source = Path(__file__).resolve().parents[1] / 'benchmarks/resize.c'
    with tempfile.TemporaryDirectory() as temporary:
        hosts = {}
        for key, directory in vars(args).items():
            hosts[key] = Path(temporary) / key
            subprocess.run(['clang', '-O3', '-Wall', '-Wextra', '-Werror', '-I', directory,
                            source, directory / 'libichor.a', '-o', hosts[key]], check=True)
        print(json.dumps({mode: measure(hosts, mode) for mode in ('height', 'width')}, indent=2))


if __name__ == '__main__':
    main()
