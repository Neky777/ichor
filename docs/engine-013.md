# ICHOR 0.13 on Blood 0.0.25

On one Apple M1 Pro (macOS 27.0.1 arm64), 100,000 synthetic agent updates took **28.39 ms**. A previous build took 31.83 ms. Across all 13 inputs the geometric mean speedup was **1.083×**. The ten-locale stream was 1.7% slower in this run.

Both builds used stock Blood release settings. This comparison changes both ICHOR and Blood. It cannot attribute the gain to either in isolation. The [TALOS benchmark](https://github.com/Neky777/talos/tree/main/bench) compares compilers on a fixed source tree.

## In-memory replay

Each time is the median in milliseconds over 12 runs after one warmup per variant. The order alternates. The same C host feeds input to the library and checks the retained grid outside the timer. There is no model inference, PTY, rendering or process startup in the measurement. [Samples, library hashes and grid checksums](engine-013.json)

| Input | 0.12 + Blood 0.0.23 | 0.13 + Blood 0.0.25 | Before / after |
| --- | ---: | ---: | ---: |
| scroll | 7.17 | 5.75 | 1.248× |
| russian | 18.00 | 16.60 | 1.084× |
| mixed | 22.96 | 22.46 | 1.022× |
| progress | 9.75 | 7.43 | 1.312× |
| repaint | 31.16 | 29.50 | 1.056× |
| agent | 31.83 | 28.39 | 1.121× |
| delete | 24.28 | 22.51 | 1.079× |
| insert | 27.63 | 25.63 | 1.078× |
| erase | 11.75 | 10.70 | 1.099× |
| cldr-10 | 89.83 | 91.41 | 0.983× |
| cldr-en | 31.09 | 30.52 | 1.019× |
| cldr-ru | 22.50 | 22.05 | 1.021× |
| cldr-hi | 123.53 | 123.41 | 1.001× |

The previous source is [8f26520](https://github.com/Neky777/ichor/tree/8f26520066630fd2fa95549cdbf3ee59235583c8). Build each checkout with its matching Blood toolchain using `make build/libichor.a`. Compile [feed.c](https://github.com/Neky777/talos/blob/348d47a7694b47aae5612aa913ea6cbcb1577308/bench/feed.c) with `clang -O3 -Ibuild feed.c build/libichor.a -o feed` in each checkout. Use the [library runner](https://github.com/Neky777/talos/blob/348d47a7694b47aae5612aa913ea6cbcb1577308/bench/library.py) and its public fixtures. From the TALOS checkout after `make fixtures`, run the following with both absolute paths set.

```sh
PYTHONPATH=bench python3 - "$OLD" "$NEW" <<'END'
import runpy, sys
from pathlib import Path
from library import cases, measure
a, b = map(Path, sys.argv[1:])
generate = runpy.run_path(str(b / 'scripts/bench.py'))['workloads']
for name, data in cases('ichor', generate):
    print(name, measure({'release': a / 'feed', 'talos': b / 'feed'}, data, 12))
END
```

The runner uses fixed keys for the two sides of the ratio. Here both executables link stock release libraries.

## Resizing with the primary screen hidden

The [resize host](../benchmarks/resize.c) fills a 120 × 32 grid with 1,350 lines and a 1,200-row history, then opens an alternate screen. It records elapsed time only inside resize calls. The first two and final sizes are checked on both screens, then the primary is checked again after restoration.

| Batch | Before | After |
| --- | ---: | ---: |
| 200 changes between 24 and 32 rows at constant width | 2.723 ms | 0.166 ms |
| 12 changes between 72 × 24 and 120 × 32 | 3.973 ms | 3.955 ms |

Each median covers 14 runs after one warmup. A contiguous grid can grow or trim its tail in place when the cursor fits. The first shrink can still move rows into history. Changing width still requires reflow. This microbenchmark excludes application layout and display work.

```sh
python3 scripts/resize.py "$OLD/build" "$NEW/build"
```
