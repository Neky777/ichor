BLOOD ?= $(if $(wildcard .work/toolchain/blood),.work/toolchain/blood,blood)
PYTHON ?= python3
BLOOD_VERSION = 0.0.25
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

# Build a target-specific archive without touching the macOS view or its ABI.
.PHONY: linux-library
linux-library: build/$(TARGET)/libichor.a
build/$(TARGET)/libichor.a: $(SOURCES) Makefile | toolchain
	@case "$(TARGET)" in x86_64-unknown-linux-musl|aarch64-unknown-linux-musl) ;; *) echo 'Set TARGET to a Linux musl triple' >&2; exit 1;; esac
	mkdir -p $(@D)
	"$(BLOOD)" build ichor --target "$(TARGET)" --emit staticlib --release -o $@

build/load: build/libichor.a benchmarks/load.c
	$(CC) -std=gnu11 -O3 -Wall -Wextra -pthread -Ibuild benchmarks/load.c build/libichor.a -lutil -o $@

load: build/load
	@for n in 1 50 100; do build/load $$n || exit 1; done

METAL_SRC := macos/Capture.mm macos/main.mm
METAL_FLAGS := -mmacosx-version-min=26.0 -std=c++17 -O3 -Wall -Wextra -fobjc-arc -Ibuild
METAL_LINK := -framework Cocoa -framework CoreText -framework Metal -framework MetalKit -framework QuartzCore
.PHONY: metal-library
metal-library: build/libIchorMetal.a
build/libIchorMetal.a: build/libichor.a macos/MetalGrid.mm macos/MetalGrid.h macos/IchorView.mm macos/IchorView.h macos/Viewport.hpp macos/KeyEncoding.hpp macos/Find.hpp macos/FindPanel.h macos/Handoff.hpp macos/module.modulemap
	$(CXX) $(METAL_FLAGS) -c macos/MetalGrid.mm -o build/MetalGrid.o
	$(CXX) $(METAL_FLAGS) -c macos/IchorView.mm -o build/IchorView.o
	libtool -static -o $@ build/MetalGrid.o build/IchorView.o
	mkdir -p build/IchorMetal
	cp macos/IchorView.h macos/module.modulemap build/IchorMetal/
metal: build/ichor-metal
build/ichor-metal: build/libIchorMetal.a macos/InputQueue.hpp $(METAL_SRC)
	$(CXX) $(METAL_FLAGS) $(METAL_SRC) build/libIchorMetal.a build/libichor.a $(METAL_LINK) -o $@

.PHONY: bench-metal
bench-metal: metal-library benchmarks/metal_grid.mm
	$(CXX) $(METAL_FLAGS) -Imacos benchmarks/metal_grid.mm build/libIchorMetal.a build/libichor.a $(METAL_LINK) -o build/metal-grid-bench
	build/metal-grid-bench

metal-check: build/ichor-metal tests/input.mm tests/key_encoding.mm tests/find.mm tests/find_panel.mm tests/color.mm tests/dormancy.mm tests/scroll_pixels.mm
	$(CXX) $(METAL_FLAGS) -Imacos tests/find.mm build/libichor.a -framework Foundation -o build/find-test
	build/find-test
	$(CXX) $(METAL_FLAGS) -Imacos tests/find_panel.mm $(METAL_LINK) -o build/find-panel-test
	build/find-panel-test
	$(CXX) $(METAL_FLAGS) -Imacos tests/key_encoding.mm $(METAL_LINK) -o build/key-encoding-test
	build/key-encoding-test
	build/ichor-metal --check
	$(CXX) $(METAL_FLAGS) -Imacos tests/input.mm build/libIchorMetal.a build/libichor.a $(METAL_LINK) -o build/input-test
	build/input-test
	$(CXX) $(METAL_FLAGS) -Imacos tests/dormancy.mm build/libIchorMetal.a build/libichor.a $(METAL_LINK) -o build/dormancy-test
	build/dormancy-test
	$(CXX) $(METAL_FLAGS) -Imacos tests/color.mm build/libIchorMetal.a build/libichor.a $(METAL_LINK) -o build/color-test
	build/color-test
	$(CXX) $(METAL_FLAGS) -Imacos tests/scroll_pixels.mm build/libIchorMetal.a build/libichor.a $(METAL_LINK) -o build/scroll-pixels-test
	build/scroll-pixels-test

.PHONY: native-test
native-test: build/libichor.a tests/native.c tests/agent_cli.c tests/viewport_ring.c tests/row_edits.c tests/viewport.cpp macos/Viewport.hpp macos/InputQueue.hpp
	$(CC) -O2 -Wall -Wextra -Ibuild tests/native.c build/libichor.a -o build/native-test
	build/native-test
	$(CC) -std=c11 -O2 -Wall -Wextra -Ibuild tests/viewport_ring.c build/libichor.a -o build/viewport-ring-test
	build/viewport-ring-test
	$(CC) -std=c11 -O2 -Wall -Wextra -Ibuild tests/row_edits.c build/libichor.a -o build/row-edits-test
	build/row-edits-test
	$(CC) -O2 -Wall -Wextra -Ibuild tests/agent_cli.c build/libichor.a -o build/agent_cli-test
	build/agent_cli-test
	$(CXX) -std=c++17 -O2 -Wall -Wextra -Ibuild -Imacos tests/viewport.cpp build/libichor.a -o build/viewport-test
	build/viewport-test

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

.PHONY: presentation
presentation: build/presentation
	build/presentation

build/presentation: benchmarks/presentation.mm build/libIchorMetal.a
	$(CXX) $(METAL_FLAGS) -Imacos $< build/libIchorMetal.a build/libichor.a $(METAL_LINK) -o $@

.PHONY: cadence
cadence: build/cadence
	build/cadence

build/cadence: benchmarks/cadence.mm build/libIchorMetal.a
	$(CXX) $(METAL_FLAGS) -Imacos $< build/libIchorMetal.a build/libichor.a $(METAL_LINK) -o $@

.PHONY: ownership
ownership: build/ownership build/ownership_ipc
	build/ownership
	build/ownership_ipc

build/ownership build/ownership_ipc: build/%: benchmarks/%.c build/libichor.a
	$(CC) -std=gnu11 -O3 -Wall -Wextra -Ibuild $< build/libichor.a -o $@

# Standalone macOS preview. The headless core and NEKYIA library do not
# depend on the application, its window lifecycle or its artwork.
APP_SRC := macos/AppPTY.mm macos/TerminalWindow.mm macos/Standalone.mm
APP_HEADERS := macos/AppPTY.h macos/Standalone.h macos/InputQueue.hpp macos/IchorView.h
APP_FLAGS := $(METAL_FLAGS) -Imacos -Werror
APP_LINK := build/libIchorMetal.a build/libichor.a $(METAL_LINK)

.PHONY: app app-check
app: build/ICHOR.app/Contents/MacOS/ICHOR

APP_NOTICES := LICENSE NOTICE brand/aion/ARTWORK.txt notices/blood/LICENSE \
               notices/blood/THIRD-PARTY-NOTICES.md notices/blood/UNICODE-LICENSE.txt
build/ICHOR.app/Contents/MacOS/ICHOR: build/ichor-terminal macos/App-Info.plist brand/aion/ICHOR-Aion.icns scripts/terminal-app.sh $(APP_NOTICES)
	bash scripts/terminal-app.sh

build/ichor-terminal: macos/AppMain.mm $(APP_SRC) $(APP_HEADERS) build/libIchorMetal.a
	$(CXX) $(APP_FLAGS) macos/AppMain.mm $(APP_SRC) $(APP_LINK) -o $@

build/app-pty-test: tests/app_pty.mm macos/AppPTY.mm macos/AppPTY.h macos/InputQueue.hpp
	mkdir -p build
	$(CXX) $(APP_FLAGS) tests/app_pty.mm macos/AppPTY.mm -framework Foundation -o $@

build/app-window-test: tests/app_window.mm $(APP_SRC) $(APP_HEADERS) build/libIchorMetal.a
	$(CXX) $(APP_FLAGS) tests/app_window.mm $(APP_SRC) $(APP_LINK) -o $@

app-check: build/app-pty-test build/app-window-test
	build/app-pty-test
	build/app-window-test

.PHONY: dmg
dmg: app
	PYTHON="$(PYTHON)" bash scripts/dmg/build.sh
