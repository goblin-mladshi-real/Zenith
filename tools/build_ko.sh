#!/bin/bash
# build_ko.sh — modpost-pipeline для .ko (порт codegen_ko.cpp buildKO,
# строки 684..826 C++): из ET_REL driver-объекта (секции .text/.rodata/
# .modinfo/.data/.symtab/...) собирает итоговый .ko через
#   modpost -> gcc (.mod.c) -> gcc (module-common.c) -> ld -r.
#
# usage: build_ko.sh <input.o> <output.ko>
set -e

IN="$1"
OUT="$2"

REV="$(uname -r)"
BUILD="/lib/modules/$REV/build"
if [ ! -d "$BUILD" ]; then
    BUILD="/lib/modules/current/build"
fi
if [ ! -d "$BUILD" ] || [ ! -x "$BUILD/scripts/mod/modpost" ]; then
    echo "build_ko.sh: no kernel build tree via /lib/modules/$REV/build (need linux-headers installed)" >&2
    exit 1
fi

# COMMON: the source-header tree (include/linux lives there on split
# builds). Probe order: unified tree -> Debian's `source` symlink next to
# `build` -> sibling linux-headers-<ver>-common -> BUILD as-is.
if [ -d "$BUILD/include/linux" ]; then
    COMMON="$BUILD"
elif [ -e "$BUILD/source/include/linux" ]; then
    COMMON="$(readlink -f "$BUILD/source")"
else
    BASE="$(readlink -f "$BUILD")"
    CAND="$(dirname "$BASE")/$(basename "$BASE" | sed 's/-[^-]*$//')-common"
    if [ -d "$CAND/include/linux" ]; then
        COMMON="$CAND"
    else
        COMMON="$BUILD"
    fi
fi
if [ ! -d "$COMMON/include/linux" ]; then
    echo "build_ko.sh: no kernel headers under $COMMON" >&2
    exit 1
fi

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

STEM="$(basename "$IN" .o)"
cp "$IN" "$TMP/$STEM.o"
printf 'KBUILD_MODNAME:="%s" -DKBUILD_MODNAME="%s"\n' "$STEM" "$STEM" > "$TMP/.$STEM.o.cmd"
echo "$TMP/$STEM.o" > "$TMP/modules.order"
# modpost reads <module>.mod (the object list), not a hidden `.mod`.
echo "$STEM.o" > "$TMP/$STEM.mod"

cd "$TMP"
MODPOST="$BUILD/scripts/mod/modpost"
if [ -f "$BUILD/Module.symvers" ]; then
    "$MODPOST" -M -m -o Module.symvers -T modules.order -i "$BUILD/Module.symvers"
else
    "$MODPOST" -M -m -o Module.symvers -T modules.order
fi

CF="-std=gnu11 -fshort-wchar -funsigned-char -fno-common -fno-PIE -fno-strict-aliasing -mno-sse -mno-mmx -mno-sse2 -mno-3dnow -mno-avx -m64 -mno-80387 -mno-fp-ret-in-387 -mpreferred-stack-boundary=3 -mskip-rax-setup -mtune=generic -mno-red-zone -mcmodel=kernel -fno-asynchronous-unwind-tables -fno-delete-null-pointer-checks -O2 -fno-strict-overflow -fno-stack-check -fconserve-stack -fcf-protection=branch -DMODULE -D__KERNEL__"
INC="-nostdinc -I$COMMON/arch/x86/include -I$BUILD/arch/x86/include/generated -I$COMMON/include -I$BUILD/include -I$COMMON/arch/x86/include/uapi -I$BUILD/arch/x86/include/generated/uapi -I$COMMON/include/uapi -I$BUILD/include/generated/uapi"
PRES="-include $COMMON/include/linux/compiler-version.h -include $COMMON/include/linux/kconfig.h -include $COMMON/include/linux/compiler_types.h"

gcc $CF -DKBUILD_BASENAME=\"$STEM\" -DKBUILD_MODNAME=\"$STEM\" $INC $PRES -c -o "$TMP/$STEM.mod.o" "$TMP/$STEM.mod.c"
gcc $CF $INC $PRES -c -o "$TMP/.module-common.o" "$BUILD/scripts/module-common.c"

ld -r -m elf_x86_64 -z noexecstack --no-warn-rwx-segments --build-id=sha1 -T "$BUILD/arch/x86/module.lds" -o "$OUT" "$TMP/$STEM.o" "$TMP/$STEM.mod.o" "$TMP/.module-common.o"

echo "Built kernel module: $OUT"
