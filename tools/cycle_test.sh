#!/bin/sh
# Regression test for include/use file splicing:
#   * mutual `use` cycle (a uses b, b uses a) is a no-op, not an error;
#   * mutual `include` cycle is a no-op, not an error;
#   * diamond include emits the common file once;
#   * a file may `use` itself;
#   * relative paths without a directory component resolve next to the file.
# Usage: tools/cycle_test.sh [path-to-zenith]
set -e

Z="${1:-build/linux/zenith}"
case "$Z" in
    /*) ;;
    *)  Z="$(pwd)/$Z" ;;
esac
if [ ! -x "$Z" ]; then
    echo "cycle_test: compiler '$Z' is not executable" >&2
    exit 1
fi

TMP="$(mktemp -d "${TMPDIR:-/tmp}/zenith_cycles.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT
cd "$TMP"

fail() {
    echo "cycle_test: $*" >&2
    if [ -f compile.log ]; then
        tail -20 compile.log >&2
    fi
    exit 1
}

run_case() {
    _name="$1"; _src="$2"; _out="$3"; _want="$4"
    if ! "$Z" "$_src" -o "$_out" > compile.log 2>&1; then
        fail "$_name: compile failed"
    fi
    if [ ! -x "$_out.elf" ]; then
        fail "$_name: no $_out.elf produced"
    fi
    _got="$(./"$_out.elf" 2>&1 || true)"
    case "$_got" in
        *"$_want"*) echo "cycle_test: $_name OK" ;;
        *) fail "$_name: got '$_got', expected '$_want'" ;;
    esac
}

# ---- 1. mutual `use` cycle ------------------------------------------------
cat > use_a.z <<'EOF'
use use_b

func from_a() -> int
    return from_b() + 1
end
EOF

cat > use_b.z <<'EOF'
app linux
use use_a

func from_b() -> int
    return 41
end

func main() -> int
    if from_a() == 42
        print("use cycle: ok")
        return 0
    end
    print("use cycle: FAIL")
    return 1
end
EOF

run_case "use-cycle" use_b.z use_b "use cycle: ok"

# ---- 2. mutual `include` cycle -------------------------------------------
cat > inc_a.z <<'EOF'
include "inc_main.z"

func inc_a_fn() -> int
    return 7
end
EOF

cat > inc_main.z <<'EOF'
app linux
include "inc_a.z"

func main() -> int
    if inc_a_fn() == 7
        print("include cycle: ok")
        return 0
    end
    print("include cycle: FAIL")
    return 1
end
EOF

run_case "include-cycle" inc_main.z inc_main "include cycle: ok"

# ---- 3. diamond include (common file included through two paths) ---------
cat > common.z <<'EOF'
func common_fn() -> int
    return 5
end
EOF

cat > inc_b.z <<'EOF'
include "common.z"

func b_fn() -> int
    return 10
end
EOF

cat > inc_c.z <<'EOF'
include "common.z"

func c_fn() -> int
    return 20
end
EOF

cat > diamond.z <<'EOF'
app linux
include "inc_b.z"
include "inc_c.z"

func main() -> int
    if b_fn() + c_fn() + common_fn() == 35
        print("diamond include: ok")
        return 0
    end
    print("diamond include: FAIL")
    return 1
end
EOF

run_case "diamond-include" diamond.z diamond "diamond include: ok"

# ---- 4. self `use` --------------------------------------------------------
cat > selfuse.z <<'EOF'
app linux
use selfuse

func main() -> int
    print("self use: ok")
    return 0
end
EOF

run_case "self-use" selfuse.z selfuse "self use: ok"

echo "cycle_test: all OK"
