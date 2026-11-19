APP_NAME := SFCBuilder
APP_TITLE := SNES SPC Player Builder
APP_BUNDLE := build/$(APP_TITLE).app
APP_EXECUTABLE := $(APP_BUNDLE)/Contents/MacOS/$(APP_NAME)
VERSION := $(shell /usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" Info.plist)
RELEASE_BASE := build/SNES-SPC-Player-Builder-$(VERSION)-universal
# Exomizer and 64tass are copied into the bundle so the app works without a separate install.
# Both must be universal (arm64 and x86_64). Homebrew on Intel installs x86_64-only copies, which are rejected.
EXOMIZER_SRC ?= $(shell command -v exomizer)
TASS_SRC ?= $(shell command -v 64tass)
# The OpenCubicPlayer font and its GPL-2.0 notice.
OCP_FONT_SRC ?= ../../assets/fonts/font8x8.inc.c
OCP_FONT_NOTICE ?= ../../assets/fonts/OpenCubicPlayer-NOTICE.txt
OCP_FONT_LICENSE ?= ../../assets/fonts/OpenCubicPlayer-GPL-2.0.txt

.PHONY: app run release clean

app:
	@test -x "$(EXOMIZER_SRC)" || { echo "error: exomizer not found. Build a universal copy or run make EXOMIZER_SRC=/path/to/exomizer" >&2; exit 1; }
	@test -x "$(TASS_SRC)" || { echo "error: 64tass not found. Build a universal copy or run make TASS_SRC=/path/to/64tass" >&2; exit 1; }
	@for tool in "$(EXOMIZER_SRC)" "$(TASS_SRC)"; do for arch in arm64 x86_64; do lipo "$$tool" -verify_arch $$arch >/dev/null 2>&1 || { echo "error: $$tool has no $$arch slice. Pass a universal build with make EXOMIZER_SRC=... TASS_SRC=..." >&2; exit 1; }; done; done
	swift build --arch arm64 --arch x86_64 -c release
	mkdir -p "$(APP_BUNDLE)/Contents/MacOS" "$(APP_BUNDLE)/Contents/Resources"
	cp ".build/apple/Products/Release/$(APP_NAME)" "$(APP_EXECUTABLE)"
	lipo "$(APP_EXECUTABLE)" -verify_arch arm64 x86_64
	cp Info.plist "$(APP_BUNDLE)/Contents/Info.plist"
	cp Icon/AppIcon.icns "$(APP_BUNDLE)/Contents/Resources/AppIcon.icns"
	cp "$(EXOMIZER_SRC)" "$(APP_BUNDLE)/Contents/Resources/exomizer"
	chmod 755 "$(APP_BUNDLE)/Contents/Resources/exomizer"
	cp "$(TASS_SRC)" "$(APP_BUNDLE)/Contents/Resources/64tass"
	chmod 755 "$(APP_BUNDLE)/Contents/Resources/64tass"
	$(CC) -arch arm64 -arch x86_64 -mmacosx-version-min=13.0 -std=c99 -O2 \
		../../tools/spc_probe.c -o "$(APP_BUNDLE)/Contents/Resources/spc_probe"
	lipo "$(APP_BUNDLE)/Contents/Resources/spc_probe" -verify_arch arm64 x86_64
	mkdir -p "$(APP_BUNDLE)/Contents/Resources/Licenses"
	cp Licenses/EXOMIZER-NOTICE.txt Licenses/TASS64-NOTICE.txt Licenses/TASS64-LICENSE-*.txt Sources/CGme/LICENSE-GME.txt "$(APP_BUNDLE)/Contents/Resources/Licenses/"
	@test -f "$(OCP_FONT_SRC)" || { echo "error: $(OCP_FONT_SRC) not found" >&2; exit 1; }
	cp "$(OCP_FONT_SRC)" "$(APP_BUNDLE)/Contents/Resources/font8x8.inc.c"
	cp "$(OCP_FONT_NOTICE)" "$(APP_BUNDLE)/Contents/Resources/Licenses/OpenCubicPlayer-NOTICE.txt"
	cp "$(OCP_FONT_LICENSE)" "$(APP_BUNDLE)/Contents/Resources/Licenses/OpenCubicPlayer-GPL-2.0.txt"
	codesign --force --sign - "$(APP_BUNDLE)"
	codesign --verify --deep --strict "$(APP_BUNDLE)"

run: app
	open "$(APP_BUNDLE)"

release: app
	rm -f "$(RELEASE_BASE).zip" "$(RELEASE_BASE).zip.sha256"
	ditto -c -k --sequesterRsrc --keepParent "$(APP_BUNDLE)" "$(RELEASE_BASE).zip"
	cd build && shasum -a 256 "$(notdir $(RELEASE_BASE)).zip" > "$(notdir $(RELEASE_BASE)).zip.sha256"
	@echo "Release: $(RELEASE_BASE).zip"

clean:
	rm -rf build .build
