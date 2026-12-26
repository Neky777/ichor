BLOOD ?= $(if $(wildcard .work/toolchain/blood),.work/toolchain/blood,blood)
PYTHON ?= python3
BLOOD_VERSION = 0.0.19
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
