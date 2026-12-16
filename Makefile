# make: build/Lisa.app. make run: build and open it. make test: the tests without a model.
# make test-model: also a conversation and drawings with the real models (they must be in the Hugging Face cache).
APP = build/Lisa.app

app:
	swift build -c release
	rm -rf $(APP)
	mkdir -p $(APP)/Contents/MacOS $(APP)/Contents/Resources
	cp "$$(swift build -c release --show-bin-path)/LisaUI" $(APP)/Contents/MacOS/Lisa
	strip -rSTx $(APP)/Contents/MacOS/Lisa # the copy in .build keeps its symbols, to read crash reports
	cp App/Info.plist $(APP)/Contents/
	cp App/Lisa.icns $(APP)/Contents/Resources/
	codesign --force --sign - $(APP)

run: app
	open $(APP)
test:
	swift test
test-model:
	LISA_MODEL_TEST=1 swift test --no-parallel
clean:
	rm -rf build .build
.PHONY: app run test test-model clean
