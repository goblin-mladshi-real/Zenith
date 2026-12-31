#!/bin/sh
# Запуск тестов из tests/*.z через bootstrap-хост (build/linux/zenith).
# Для каждого .z проверяем все три бэкенды:
#   .elf — дефолт (zenith f -o base), программа запускается (timeout 10);
#   .so   — --lib (zenith f --lib -o base);
#   .ko   — --ko  (zenith f --ko  -o base).
# Файлы *_lib (без main) пропускают запуск .elf.
# thread_ops пропускается для .ko: thread builtins недоступны в driver-режиме.
set -e
cd "$(dirname "$0")/.."
ZENITH="build/linux/zenith"
TMP="$(mktemp -d)"
fail=0
for f in tests/*.z; do
    base="$(basename "$f" .z)"
    echo "== $base"
    # .elf: компилировать
    if ! "$ZENITH" "$f" -o "$TMP/$base" > "$TMP/$base.elf.log" 2>&1; then
        echo "FAIL compile $base (elf)"
        tail -5 "$TMP/$base.elf.log"
        fail=1
        continue
    fi
    if [ ! -f "$TMP/$base.elf" ]; then
        echo "FAIL no .elf for $base"
        fail=1
        continue
    fi
    case "$base" in
        *_lib)
            echo "OK $base (elf, no run: library file)"
            ;;
        *)
            if ! timeout 10 "$TMP/$base.elf" > "$TMP/$base.run" 2>&1; then
                echo "FAIL run $base (timeout or crash)"
                fail=1
                continue
            fi
            echo "OK $base (elf)"
            ;;
    esac
    # .so: --lib
    if ! "$ZENITH" "$f" --lib -o "$TMP/$base" > "$TMP/$base.so.log" 2>&1; then
        echo "FAIL compile $base (--lib)"
        tail -5 "$TMP/$base.so.log"
        fail=1
        continue
    fi
    if [ ! -f "$TMP/$base.so" ]; then
        echo "FAIL no .so for $base"
        fail=1
        continue
    fi
    echo "OK $base (--lib .so)"
    # .ko: --ko (в driver-режиме недоступны thread builtins)
    case "$base" in
        thread_ops)
            echo "SKIP $base (--ko: thread builtins недоступны в driver-режиме)"
            continue
            ;;
    esac
    if ! "$ZENITH" "$f" --ko -o "$TMP/$base" > "$TMP/$base.ko.log" 2>&1; then
        echo "FAIL compile $base (--ko)"
        tail -5 "$TMP/$base.ko.log"
        fail=1
        continue
    fi
    if [ ! -f "$TMP/$base.ko" ]; then
        echo "FAIL no .ko for $base"
        fail=1
        continue
    fi
    echo "OK $base (--ko .ko)"
done
rm -rf "$TMP"
exit $fail
