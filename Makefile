.PHONY: build test run install release previews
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
