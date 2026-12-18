#!/bin/bash

set -ex

# https://github.com/pyinstaller/pyinstaller/issues/9280
PYINSTALLER_VERSION="pyinstaller>=6.17"

if [ "$(uname -s)" == SunOS ]; then
    PYVER=$(python -c 'import sys; print("%d%d" % sys.version_info[:2])')
    pkglist=(
        abseil
        boost
        cmake
        gcc12
	protobuf@latest
        pyyaml-$PYVER
    )
    pfexec env PKG_SUCCESS_ON_NOP=1 pkg install "${pkglist[@]}"
    python -m pip install jsl "$PYINSTALLER_VERSION"
else
    sudo apt install -y python3-pip gcc-11 g++-11
    python3 -m pip install jsl "$PYINSTALLER_VERSION"

    SDE=$(git rev-parse --show-toplevel)
    export PATH=$PATH:~/.local/bin

    # This is very slow and adds a lot of stuff we don't really need.
    # Unfortunately, the stock ubuntu variants of the different packages make
    # the build unhappy. At some point it might be worth spending a little time
    # getting this tool to install just the specific things we need (just
    # abseil, I think).
    "$SDE"/p4studio/p4studio dependencies install
fi
