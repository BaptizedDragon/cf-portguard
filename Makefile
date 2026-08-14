.PHONY: deploy

deploy:
	ZIG_GLOBAL_CACHE_DIR=.zig-global-cache zig build deploy
