.PHONY: build test run install release previews watch-build watch-demo watch-test watch-archive
build:
	bash scripts/build.sh
test:
	bash scripts/test.sh
run: build
	open "dist/Mac.noindex/Jarvis Island.app"
# Preserve the embedded extension on local upgrades. Explicit signing choices still win.
ifneq ($(wildcard $(HOME)/Applications/Jarvis\ Island.app/Contents/PlugIns/JarvisFinder.appex),)
install: export SIGNING_IDENTITY ?= Apple Development
endif
install: build
	swift scripts/Install.swift
	open "$(HOME)/Applications/Jarvis Island.app"
release:
	bash scripts/release.sh
previews:
	swift run jiavis-island --render docs/images
watch-build:
	bash scripts/watch.sh build
watch-demo:
	bash scripts/watch.sh demo
watch-test:
	bash scripts/watch.sh test
watch-archive:
	bash scripts/watch.sh archive
