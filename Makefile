APP := .build/Saezuri.app
ICON := .build/Bluebird.icns
CONFIG ?= release
DEVELOPER := $(shell xcode-select -p)
# Standalone Command Line Tools ship Swift Testing separately from the XCTest bundle.
ifneq ($(wildcard $(DEVELOPER)/usr/lib/swift/host/plugins/testing/libTestingMacros.dylib),)
TEST_FLAGS := --disable-xctest -Xswiftc -external-plugin-path -Xswiftc $(DEVELOPER)/usr/lib/swift/host/plugins/testing\#$(DEVELOPER)/usr/bin/swift-plugin-server -Xlinker -rpath -Xlinker $(DEVELOPER)/Library/Developer/Frameworks
endif

.PHONY: app run test acceptance
app: $(ICON)
	swift build -c $(CONFIG) --arch arm64 --product Saezuri
	mkdir -p "$(APP)/Contents/MacOS" "$(APP)/Contents/Resources"
	cp ".build/$(CONFIG)/Saezuri" "$(APP)/Contents/MacOS/Saezuri"
	cp App/Info.plist "$(APP)/Contents/Info.plist"
	cp "$(ICON)" "$(APP)/Contents/Resources/"
	ditto ".build/$(CONFIG)/Saezuri_SaezuriApp.bundle" "$(APP)/Contents/Resources/Saezuri_SaezuriApp.bundle"
	ditto ".build/$(CONFIG)/Saezuri_SaezuriCore.bundle" "$(APP)/Contents/Resources/Saezuri_SaezuriCore.bundle"
	ditto App/zh-Hans.lproj "$(APP)/Contents/Resources/zh-Hans.lproj"
	/usr/bin/codesign --force --sign - "$(APP)"

$(ICON): App/Artwork/Bluebird.svg Scripts/BuildAppIcon.swift
	swift Scripts/BuildAppIcon.swift "$<" .build/Bluebird.iconset
	/usr/bin/iconutil -c icns .build/Bluebird.iconset -o "$@"

run: app
	open "$(APP)"

test:
	swift test $(TEST_FLAGS)

acceptance: export SAEZURI_BOOK_TESTS = 1
acceptance: test
