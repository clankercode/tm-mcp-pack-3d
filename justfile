dev:
    ./build.sh dev

release-check:
    ./build.sh release-check

native:
    ./build.sh native

test:
    ./tools/run-plugin-tests.sh

native-build:
    @just --justfile native/justfile native-build

native-unit:
    @just --justfile native/justfile native-unit

native-lifecheck:
    @just --justfile native/justfile native-lifecheck

native-loadcheck:
    @just --justfile native/justfile native-loadcheck

native-oracle:
    @just --justfile native/justfile native-oracle

native-render:
    @just --justfile native/justfile native-render

native-all:
    @just --justfile native/justfile native-all
