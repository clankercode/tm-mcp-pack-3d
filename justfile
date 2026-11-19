import? 'native/justfile'

dev:
    ./build.sh dev

release-check:
    ./build.sh release-check

native:
    ./build.sh native

test:
    ./tools/run-plugin-tests.sh
