#!/bin/sh
# install_zenith.sh — компилирует Zenith из src/main.z (-3s -3r -3d)
# и ставит в ~/.local/bin/zenith (или $PREFIX/zenith).
#
# Сборка чисто-Z: bootstrap-компилятор берётся из
#   build/linux/zenith                (после make -f Makefile.linux),
#   иначе build/selfhost/zenith_stage3.elf (после ./selfhost_build.sh),
#   иначе zenith из PATH.
set -e

SRC_DIR="$(cd "$(dirname "$0")" && pwd)"
MAIN="$SRC_DIR/src/main.z"

OUT_BASE="$SRC_DIR/build/zen/main_install"
OUT_ELF="$OUT_BASE.elf"
LOG="$SRC_DIR/build/zen/main_install.log"

PREFIX="${PREFIX:-$HOME/.local/bin}"
DEST="$PREFIX/zenith"

if [ ! -f "$MAIN" ]; then
    echo "install_zenith: исходник $MAIN не найден." >&2
    exit 1
fi

ZBOOT=""
for cand in "$SRC_DIR/build/linux/zenith" \
            "$SRC_DIR/build/selfhost/zenith_stage3.elf" \
            "$(command -v zenith 2>/dev/null || true)"; do
    if [ -n "$cand" ] && [ -x "$cand" ]; then
        ZBOOT="$cand"
        break
    fi
done
if [ -z "$ZBOOT" ]; then
    echo "install_zenith: нет bootstrap-компилятора." >&2
    echo "install_zenith: соберите: make -f Makefile.linux (или ./selfhost_build.sh)" >&2
    exit 1
fi

NEED_REBUILD=1
if [ -x "$DEST" ]; then
    NEWER="$(find "$SRC_DIR/src" "$SRC_DIR/selfhost" -name '*.z' -newer "$DEST" -print -quit 2>/dev/null || true)"
    if [ -n "$NEWER" ]; then
        echo "install_zenith: исходники новее $DEST — пересобираю (например, $NEWER)"
    else
        echo "install_zenith: $DEST актуален (все .z старше установленного бинарника)"
        NEED_REBUILD=0
    fi
else
    echo "install_zenith: $DEST отсутствует — собираю..."
fi

if [ "$NEED_REBUILD" = "1" ]; then
    mkdir -p "$SRC_DIR/build/zen" "$PREFIX"
    echo "install_zenith: $ZBOOT компилирует $MAIN (-3s -3r -3d)..."
    if ! "$ZBOOT" "$MAIN" -3s -3r -3d -o "$OUT_BASE" > "$LOG" 2>&1; then
        echo "install_zenith: компиляция не удалась:" >&2
        tail -30 "$LOG" >&2
        exit 1
    fi
    if [ ! -f "$OUT_ELF" ]; then
        echo "install_zenith: компилятор не создал $OUT_ELF:" >&2
        tail -30 "$LOG" >&2
        exit 1
    fi
    chmod +x "$OUT_ELF"
    echo "install_zenith: копирую $OUT_ELF -> $DEST"
    cp "$OUT_ELF" "$DEST"
    chmod +x "$DEST"
fi

# Добавляем $PREFIX в PATH, если его там ещё нет.
case ":$PATH:" in
    *":$PREFIX:"*) ;;
    *)
        for rc in "$HOME/.bashrc" "$HOME/.profile"; do
            if [ -f "$rc" ] && ! grep -qF "$PREFIX" "$rc" 2>/dev/null; then
                echo "export PATH=\"$PREFIX:\$PATH\"" >> "$rc"
            fi
        done
        ;;
esac

echo "install_zenith: проверяю..."
if PATH="$PREFIX:$PATH" command -v zenith >/dev/null 2>&1; then
    echo "install_zenith: OK: $(PATH="$PREFIX:$PATH" command -v zenith)"
    PATH="$PREFIX:$PATH" zenith --version
else
    echo "install_zenith: ВНИМАНИЕ: zenith не найден в PATH." >&2
    echo "install_zenith: выполните: export PATH=\"$PREFIX:\$PATH\"" >&2
    exit 1
fi
