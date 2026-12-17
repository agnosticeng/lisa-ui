# make: build/Lisa.app. make run: build and open it. make test: the tests without a model.
# make test-model: also a conversation and drawings with the real models (they must be in the Hugging Face cache).
# make test-ios: the web tools' tests on the iOS Simulator (IOS_SIMULATOR names it).
# make ios: the app for iOS, built for the Simulator; App/Lisa.xcodeproj builds it for a device.
# make dmg: build/Lisa.dmg, the app beside a link to Applications.
# VERSION=1.2.3 sets the app's version. SIGN="Developer ID Application: ..." signs for distribution, with the hardened
# runtime that notarization needs; without it the signature is ad hoc, for this Mac.
APP = build/Lisa.app
DMG = build/Lisa.dmg
SIGN = -

app:
	swift build -c release
	rm -rf $(APP)
	mkdir -p $(APP)/Contents/MacOS $(APP)/Contents/Resources
	cp "$$(swift build -c release --show-bin-path)/Lisa" $(APP)/Contents/MacOS/Lisa
	strip -rSTx $(APP)/Contents/MacOS/Lisa # the copy in .build keeps its symbols, to read crash reports
	cp App/Info.plist $(APP)/Contents/
	cp App/Lisa.icns $(APP)/Contents/Resources/
	$(if $(VERSION),plutil -replace CFBundleShortVersionString -string "$(VERSION)" $(APP)/Contents/Info.plist)
	$(if $(VERSION),plutil -replace CFBundleVersion -string "$(VERSION)" $(APP)/Contents/Info.plist)
	codesign --force --sign "$(SIGN)" $(if $(filter-out -,$(SIGN)),--options runtime --timestamp --entitlements App/Lisa.entitlements) $(APP)

# App/dmg.DS_Store is the window's layout, as Finder saved it: its size and where the two icons are.
dmg: app
	rm -rf build/dmg $(DMG)
	mkdir -p build/dmg
	cp -R $(APP) build/dmg/
	ln -s /Applications build/dmg/Applications
	cp App/dmg.DS_Store build/dmg/.DS_Store
	hdiutil create -volname Lisa -srcfolder build/dmg -fs HFS+ -format UDZO -ov $(DMG)
	rm -rf build/dmg
	$(if $(filter-out -,$(SIGN)),codesign --sign "$(SIGN)" --timestamp $(DMG))

run: app
	open $(APP)
test:
	swift test
test-model:
	LISA_MODEL_TEST=1 swift test --no-parallel
IOS_SIMULATOR = iPhone 18 Pro
test-ios:
	set -o pipefail; xcodebuild test -scheme LisaWeb -destination "platform=iOS Simulator,name=$(IOS_SIMULATOR),OS=latest" -derivedDataPath .build/xcode 2>&1 | grep -E "^(✔|✘|↳)|TEST (SUCCEEDED|FAILED)|error:"
ios:
	set -o pipefail; xcodebuild build -project App/Lisa.xcodeproj -scheme Lisa -destination "platform=iOS Simulator,name=$(IOS_SIMULATOR),OS=latest" -derivedDataPath .build/app 2>&1 | grep -E "error:|BUILD (SUCCEEDED|FAILED)"
clean:
	rm -rf build .build
.PHONY: app dmg run test test-model test-ios ios clean
