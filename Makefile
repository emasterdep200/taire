# terminal-ex — Flutter UI + Go daemon (termexd)
EXE := $(if $(filter Windows_NT,$(OS)),.exe,)
UNAME := $(if $(filter Windows_NT,$(OS)),Windows,$(shell uname -s))

ifeq ($(UNAME),Darwin)
  DEVICE := macos
  APP := app/build/macos/Build/Products/Release/Taire.app
  BUNDLE := $(APP)/Contents/MacOS
else
  DEVICE := linux
  BUNDLE := app/build/linux/x64/release/bundle
endif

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
	@if [ "$(UNAME)" = Linux ] && ! command -v clang++ >/dev/null 2>&1; then \
	  mkdir -p $(CCSHIM); \
	  printf '#!/bin/sh\nexec gcc "$$@"\n' > $(CCSHIM)/clang; \
	  printf '#!/bin/sh\nexec g++ "$$@"\n' > $(CCSHIM)/clang++; \
	  chmod +x $(CCSHIM)/clang $(CCSHIM)/clang++; \
	  echo "clang not found: building with gcc shims"; \
	fi

run: backend ccshim ## run the desktop app
	cd app && $(FLUTTER_ENV) flutter run -d $(DEVICE)

release: backend ccshim ## release bundle with termexd beside the executable
	cd app && $(FLUTTER_ENV) flutter build $(DEVICE) --release
ifeq ($(UNAME),Darwin)
	# The Flutter app is universal (arm64 + x86_64): ship a universal termexd too.
	cd backend && CGO_ENABLED=1 GOARCH=arm64 CC="clang -arch arm64" go build -o bin/termexd-arm64 ./cmd/termexd
	cd backend && CGO_ENABLED=1 GOARCH=amd64 CC="clang -arch x86_64" go build -o bin/termexd-amd64 ./cmd/termexd
	lipo -create -output $(BUNDLE)/termexd backend/bin/termexd-arm64 backend/bin/termexd-amd64
	# termexd lives in Contents/MacOS: re-seal the bundle (ad-hoc signature).
	codesign --force --sign - $(BUNDLE)/termexd
	codesign --force --sign - --preserve-metadata=entitlements,flags $(APP)
else
	cp backend/bin/termexd $(BUNDLE)/
endif
	@test -x $(BUNDLE)/termexd || { echo "termexd missing from bundle" >&2; exit 1; }

desktop: release    ## add Taire to the app menu / ~/Applications (scripts/install-desktop.sh --uninstall to remove)
	./scripts/install-desktop.sh

clean:
	rm -rf backend/bin
	cd app && flutter clean
