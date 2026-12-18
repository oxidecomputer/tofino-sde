#!/bin/bash

set -e
set -x

export PATH=${PATH}:~/.local/bin
typeset -r BUCKET=https://oxide-tofino-build.s3.us-west-2.amazonaws.com
typeset -i ILLUMOS=0

[ "$(uname -s)" == SunOS ] && ILLUMOS=1

function get_firmware() {
    FW_DIR=${SDE}/install/share/tofino_sds_fw/credo
    mkdir -p "$FW_DIR"
    wget -P /tmp $BUCKET/serdes_fw.tar.gz
    (cd "$FW_DIR" ; tar xvfz /tmp/serdes_fw.tar.gz)
}

function apply_patch() {
    local dir=$1 patch
    patch=$(cat)
    (
        cd "$dir"
        if patch -p1 -F0 -R -s -f --dry-run <<< "$patch" > /dev/null; then
            echo "$dir: patch already applied"
        elif patch -p1 -F0 -N -s -f --dry-run <<< "$patch" > /dev/null; then
            patch -p1 -F0 -N <<< "$patch"
        else
            echo "$dir: patch does not apply" >&2
            exit 1
        fi
    )
}

# The abseil in $SDE/install used by the Linux build calls free() rather than
# std::free() in layout.h.
function patch_abseil() {
    apply_patch "$SDE"/install/include/absl/container/internal << 'EOF'
--- a/layout.h
+++ b/layout.h
@@ -301,7 +301,7 @@
 #endif
   if (status == 0 && demangled != nullptr) {  // Demangling succeeded.
     absl::StrAppend(&out, "<", demangled, ">");
-    free(demangled);
+    std::free(demangled);
   } else {
 #if defined(__GXX_RTTI) || defined(_CPPRTTI)
     absl::StrAppend(&out, "<", typeid(T).name(), ">");
EOF
}

# The protobuf release that p4c fetches uses memcpy() without including
# <cstring>. Fixed upstream in later protobuf releases.
function patch_protobuf() {
    apply_patch "$SDE"/build/_deps/protobuf-src << 'EOF'
--- a/third_party/utf8_range/utf8_validity.cc
+++ b/third_party/utf8_range/utf8_validity.cc
@@ -19,6 +19,7 @@
 
 #include <cstddef>
 #include <cstdint>
+#include <cstring>
 
 #include "absl/strings/ascii.h"
 #include "absl/strings/string_view.h"
EOF
}

# phv_kit.cpp uses boost::bind without including <boost/bind/bind.hpp>.
function patch_p4c() {
    apply_patch "$SDE"/pkgsrc/p4-compilers/p4c << 'EOF'
--- a/backends/tofino/bf-p4c/phv/v2/phv_kit.cpp
+++ b/backends/tofino/bf-p4c/phv/v2/phv_kit.cpp
@@ -18,6 +18,8 @@
 
 #include "backends/tofino/bf-p4c/phv/v2/phv_kit.h"
 
+#include <boost/bind/bind.hpp>
+
 #include "backends/tofino/bf-p4c/phv/slicing/phv_slicing_iterator.h"
 
 namespace PHV {
EOF
}

function patch_sources() {
    if ((ILLUMOS)); then
        patch_p4c
    fi
    patch_protobuf
}

function prework() {
    if ((ILLUMOS)); then
        echo Wrapping wrap_libport_mgr_hw
        (cd "$SDE"/oxide/wrap_libport_mgr_hw ; gmake clean; gmake install)
    else
        patch_abseil
    fi

    RAPIDJSON_DIR=${SDE}/oxide/rapidjson
    if [ ! -d "$RAPIDJSON_DIR" ]; then
        (cd "$SDE"/oxide ; git clone https://github.com/Tencent/rapidjson.git)
    fi
}

function configure_build {
    if ((!ILLUMOS)); then
        # We only want to build the sidecar code on helios
        BSP=OFF
        LINKER_FLAGS=""
        BOOST_DIR=/usr/include
        BOOST_STATIC_RUNTIME='OFF'
        CXX_FLAGS="-I${SDE}/oxide/rapidjson/include"
        C_FLAGS=""
        export LD_LIBRARY_PATH=${SDE}/install/lib
        CMAKE_EXTRA_ARGS=

        # Use a known-working toolchain unless told otherwise.
        #
        # Linux builds more code than illumos and benefits from the
        # more forgiving gcc-11.
        #
        # https://github.com/oxidecomputer/tofino-sde/issues/20
        if [ -z "$CC" ]; then
            export CC="gcc-11"
        fi

        if [ -z "$CXX" ]; then
            export CXX="g++-11"
        fi
    else
        BSP=ON
        LINKER_FLAGS="-lnsl -lsocket"
        BOOST_DIR=/opt/ooce/boost/include
        BOOST_STATIC_RUNTIME='ON'
        CXX_FLAGS="-D__EXTENSIONS__ -I${SDE}/oxide/rapidjson/include"
        C_FLAGS="-D__EXTENSIONS__ -D_POSIX_PTHREAD_SEMANTICS"
        PATH+=:/usr/gnu/bin:/opt/ooce/bin
        CMAKE_EXTRA_ARGS="-DCMAKE_LIBRARY_ARCHITECTURE=amd64"

        if [ -z "$CC" ]; then
            export CC="gcc-12"
        fi

        if [ -z "$CXX" ]; then
            export CXX="g++-12"
        fi
    fi

    cd "$SDE"/build
    cmake "$SDE" \
        -DASIC=ON  \
        -DTOFINO=OFF \
        -DTOFINO2=ON \
        -DBUILD_MODEL=ON \
        -DBFRT=ON \
        -DBFRT-GENERIC-FLAGS=OFF \
        -DTHRIFT-DRIVER=OFF \
        -DTHRIFT-DIAGS=OFF \
        -DTHRIFT-SWITCH=OFF \
        -DGRPC=OFF \
        -DBF-DIAGS=OFF \
        -DSWITCH=OFF \
        -DSAI=OFF \
        -DTCMALLOC=OFF \
        -DBF-PYTHON=OFF \
        -DKERNEL-MODULES=OFF \
        -DBSP=$BSP \
        -DRAPIDJSON_DIR="$RAPIDJSON_DIR"/include \
        -DP4C_USE_PREINSTALLED_ABSEIL=ON \
        -DP4C_USE_PREINSTALLED_PROTOBUF=OFF \
        -DBoost_INCLUDE_DIRS=${BOOST_DIR} \
        -DBoost_USE_STATIC_RUNTIME=${BOOST_STATIC_RUNTIME} \
        -DBoost_USE_STATIC_LIBS='ON' \
        -DCMAKE_BUILD_TYPE='Release' \
        -DCMAKE_LINKER='lld' \
        -DCMAKE_INSTALL_PREFIX="$SDE"/install \
        -DCMAKE_CXX_FLAGS="$CXX_FLAGS" \
        -DCMAKE_EXE_LINKER_FLAGS="$LINKER_FLAGS" \
        -DCMAKE_C_FLAGS="$C_FLAGS" \
        -DLIBEV_EV_CHILD_ENABLE=0 \
        $CMAKE_EXTRA_ARGS
}

function build {
    cd "$SDE"/build
    gmake -j "$JOBS" install
    if ((ILLUMOS)); then
        get_firmware
    else
        cd "$SDE"/oxide/remote_model ; make install
    fi
}

function usage() {
    printf "%s [-h] [-j <jobs>]\n" "$0"
    printf "    -h \tThis message\n"
    printf "    -j \tTell (g)make how many jobs to spawn\n"
}

export SDE
SDE=$(git rev-parse --show-toplevel)
echo Building SDE at git root: "$SDE"
mkdir "$SDE"/build || echo "$SDE"/build already exists

export JOBS=8
while getopts hj: opt; do
    if [ "$opt" == "h" ]; then
        usage "$0"
        exit 0
    elif [ "$opt" == "j" ]; then
        JOBS=$OPTARG
    else
        usage "$0"
        exit 1
    fi
done

if ((ILLUMOS)); then
    alias make=gmake
fi

prework
configure_build
patch_sources
build

