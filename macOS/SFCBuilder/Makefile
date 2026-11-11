APP_NAME := SFCBuilder
APP_TITLE := SNES SPC Player Builder
APP_BUNDLE := build/$(APP_TITLE).app
APP_EXECUTABLE := $(APP_BUNDLE)/Contents/MacOS/$(APP_NAME)
# Exomizer and 64tass are copied into the bundle so the app works without a separate install.
EXOMIZER_SRC ?= $(shell command -v exomizer)
TASS_SRC ?= $(shell command -v 64tass)

.PHONY: app run clean

app:
	@test -x "$(EXOMIZER_SRC)" || { echo "error: exomizer not found. Install it with 'brew install exomizer' or run make EXOMIZER_SRC=/path/to/exomizer" >&2; exit 1; }
	@test -x "$(TASS_SRC)" || { echo "error: 64tass not found. Install it with 'brew install tass64' or run make TASS_SRC=/path/to/64tass" >&2; exit 1; }
	swift build --arch arm64 --arch x86_64 -c release
	mkdir -p "$(APP_BUNDLE)/Contents/MacOS" "$(APP_BUNDLE)/Contents/Resources"
	cp ".build/apple/Products/Release/$(APP_NAME)" "$(APP_EXECUTABLE)"
	cp Info.plist "$(APP_BUNDLE)/Contents/Info.plist"
	cp Icon/AppIcon.icns "$(APP_BUNDLE)/Contents/Resources/AppIcon.icns"
	cp "$(EXOMIZER_SRC)" "$(APP_BUNDLE)/Contents/Resources/exomizer"
	chmod 755 "$(APP_BUNDLE)/Contents/Resources/exomizer"
	cp "$(TASS_SRC)" "$(APP_BUNDLE)/Contents/Resources/64tass"
	chmod 755 "$(APP_BUNDLE)/Contents/Resources/64tass"
	mkdir -p "$(APP_BUNDLE)/Contents/Resources/Licenses"
	cp Licenses/EXOMIZER-NOTICE.txt Licenses/TASS64-NOTICE.txt Licenses/TASS64-LICENSE-*.txt Sources/CGme/LICENSE-GME.txt "$(APP_BUNDLE)/Contents/Resources/Licenses/"
	codesign --force --sign - "$(APP_BUNDLE)"
	codesign --verify --deep --strict "$(APP_BUNDLE)"

run: app
	open "$(APP_BUNDLE)"

clean:
	rm -rf build .build
