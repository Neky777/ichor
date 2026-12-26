BLOOD ?= $(if $(wildcard .work/toolchain/blood),.work/toolchain/blood,blood)
PYTHON ?= python3
BLOOD_VERSION = 0.0.23
SOURCES := $(wildcard *.blood)

.PHONY: all toolchain check test bench demo
all: build/ichor

toolchain:
	@"$(BLOOD)" --version | grep -F "blood $(BLOOD_VERSION) " >/dev/null || { printf '%s\n' 'Expected Blood $(BLOOD_VERSION). Set BLOOD to its executable path.' >&2; exit 1; }

build/ichor: $(SOURCES) Makefile | toolchain
	mkdir -p build
	"$(BLOOD)" build --release -o $@

check: toolchain
	"$(BLOOD)" check
	"$(BLOOD)" lint

test: build/ichor
	"$(BLOOD)" test --guard
	"$(PYTHON)" tests/pty_smoke.py build/ichor
	"$(PYTHON)" tests/session.py build/ichor

demo: build/ichor
	@./scripts/demo.sh

bench: build/ichor
	"$(PYTHON)" scripts/bench.py build/ichor

REFERENCE := benchmarks/vt100/target/release/ichor-vt100-reference
.PHONY: compare
build/ichor-feed: $(SOURCES) Makefile benchmarks/feed.blood.in scripts/build-feed.sh | toolchain
	mkdir -p build
	sh scripts/build-feed.sh "$(BLOOD)" $@

compare: build/ichor build/ichor-feed
	cargo build --release --locked --target-dir benchmarks/vt100/target --manifest-path benchmarks/vt100/Cargo.toml
	"$(PYTHON)" scripts/bench.py build/ichor --reference $(REFERENCE)
	"$(PYTHON)" scripts/bench.py build/ichor-feed --memory --reference $(REFERENCE)

.PHONY: library load metal metal-check
library: build/libichor.a
build/libichor.a: $(SOURCES) Makefile | toolchain
	mkdir -p build
	"$(BLOOD)" build ichor --emit staticlib --release --emit-header build/ichor.h -o $@

build/load: build/libichor.a benchmarks/load.c
	$(CC) -std=gnu11 -O3 -Wall -Wextra -pthread -Ibuild benchmarks/load.c build/libichor.a -lutil -o $@

load: build/load
	@for n in 1 50 100; do build/load $$n || exit 1; done

METAL_SRC := macos/MetalGrid.mm macos/Capture.mm macos/main.mm
metal: build/ichor-metal
build/ichor-metal: build/libichor.a $(METAL_SRC) macos/MetalGrid.h
	$(CXX) -std=c++17 -O3 -Wall -Wextra -fobjc-arc -Ibuild $(METAL_SRC) build/libichor.a \
		-framework Cocoa -framework CoreText -framework Metal -framework MetalKit -framework QuartzCore -o $@

metal-check: build/ichor-metal
	build/ichor-metal --check

.PHONY: native-test
native-test: build/libichor.a tests/native.c
	$(CC) -O2 -Wall -Wextra -Ibuild tests/native.c build/libichor.a -o build/native-test
	build/native-test

# These adapters are optional. See docs/lab.md for isolated setup.
GHOSTTY ?= .work/ghostty/ichor-ghostty
ALACRITTY ?= .work/alacritty/target/release/ichor-alacritty-reference
KITTY ?= benchmarks/kitty/ichor-kitty-reference
.PHONY: compare-engines
compare-engines: build/ichor-feed
	"$(PYTHON)" scripts/bench.py --memory --engine ghostty="$(GHOSTTY)" --engine alacritty="$(ALACRITTY)" \
		--engine kitty="$(KITTY)" --save build/engines.json

.PHONY: lab
lab: build/ichor-metal
	"$(PYTHON)" scripts/lab.py > build/lab.ansi
	build/ichor-metal --png build/lab.png < build/lab.ansi
