.PHONY: build test run install release previews watch-build watch-demo watch-test watch-archive
build:
	bash scripts/build.sh
test:
	bash scripts/test.sh
run: build
	open dist/jiavis-island.app
install: build
	swift scripts/Install.swift
	open "$(HOME)/Applications/jiavis-island.app"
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
