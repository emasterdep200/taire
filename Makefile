# terminal-ex — Flutter UI + Go daemon (termexd)
EXE := $(if $(filter Windows_NT,$(OS)),.exe,)
BUNDLE := app/build/linux/x64/release/bundle

# Flutter hardcodes CC=clang/CXX=clang++ on Linux. If clang is missing, fall back
# to GCC through tiny shims (install clang to avoid this: sudo dnf install clang).
CCSHIM := $(CURDIR)/app/build/.ccshim
FLUTTER_ENV := $(if $(shell command -v clang++ 2>/dev/null),,PATH=$(CCSHIM):$$PATH)

.PHONY: backend test run release clean ccshim stt tts desktop

backend:            ## build the daemon into backend/bin (found automatically by the app in dev)
	cd backend && go build -o bin/termexd$(EXE) ./cmd/termexd

stt:                ## build whisper-server + download the model (MODEL=base-q5_1 for slower PCs)
	./scripts/setup-stt.sh

tts:                ## download Piper + voices (VOICES="es_MX-ald-medium ..." to choose)
	./scripts/setup-tts.sh

test:               ## run Go and Flutter tests
	cd backend && go test ./...
	cd app && flutter analyze && flutter test

ccshim:
	@if ! command -v clang++ >/dev/null 2>&1; then \
	  mkdir -p $(CCSHIM); \
	  printf '#!/bin/sh\nexec gcc "$$@"\n' > $(CCSHIM)/clang; \
	  printf '#!/bin/sh\nexec g++ "$$@"\n' > $(CCSHIM)/clang++; \
	  chmod +x $(CCSHIM)/clang $(CCSHIM)/clang++; \
	  echo "clang not found: building with gcc shims"; \
	fi

run: backend ccshim ## run the desktop app
	cd app && $(FLUTTER_ENV) flutter run -d linux

release: backend ccshim ## release bundle with termexd beside the executable
	cd app && $(FLUTTER_ENV) flutter build linux --release
	cp backend/bin/termexd $(BUNDLE)/

desktop: release    ## add Taire to the application menu (scripts/install-desktop.sh --uninstall to remove)
	./scripts/install-desktop.sh

clean:
	rm -rf backend/bin
	cd app && flutter clean
