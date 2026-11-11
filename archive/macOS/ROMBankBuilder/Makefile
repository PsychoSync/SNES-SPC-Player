APP_NAME := ROMBankBuilder
APP_TITLE := SPC Player ROMbuilder
APP_BUNDLE := build/$(APP_TITLE).app
APP_EXECUTABLE := $(APP_BUNDLE)/Contents/MacOS/$(APP_NAME)

.PHONY: app run clean

app:
	swift build --arch arm64 --arch x86_64 -c release
	mkdir -p "$(APP_BUNDLE)/Contents/MacOS"
	cp ".build/apple/Products/Release/$(APP_NAME)" "$(APP_EXECUTABLE)"
	cp Info.plist "$(APP_BUNDLE)/Contents/Info.plist"

run: app
	open "$(APP_BUNDLE)"

clean:
	rm -rf build .build
