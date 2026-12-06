#!/bin/sh
# Bootstrap the native Samaltak VM (ARM64 on macOS, x86-64 on Linux) from boot/bootvm.c + boot/seed.image
# without generating C or using vm/gen/.
#
# Usage: [OUT=build] [VERIFY=1] [NO_PGO=1] boot/bootstrap.sh [output-vm-path]
#
# Stage 0: compile boot/bootvm.c (portable C11 + POSIX, only -lm) -> $OUT/bootvm.
# Stage 1: run boot/seed.image on Stage 0, file in the current VM + LowtalkCompiler
#          sources, and compile a native VM (optimize: false) -> $OUT/samaltak-stage1.
# Stage 2: run Stage 1 (at full JIT speed) to build $OUT/samaltak.image and compile the
#          optimized native VM -> $TARGET (default: $OUT/samaltak-bootstrap).
# Stage 3 (VERIFY=1): run Stage 2 to compile $OUT/samaltak-stage3 and verify
#          Stage 2 and Stage 3 object files are bit-for-bit identical.
set -eu

ROOT=$(cd "$(dirname "$0")/.." && pwd)
OUT=${OUT:-"$ROOT/build/bootstrap"}
mkdir -p "$OUT"
TARGET=${1:-"$OUT/samaltak"}
CC=${CC:-cc}
BOOT_IMAGE=${BOOT_IMAGE:-"$ROOT/boot/seed.image"}
case "$(uname -m)" in
	x86_64|amd64) DEFAULT_PROFILE="$ROOT/vm/direct-x86_64.profdata" ;;
	*) DEFAULT_PROFILE="$ROOT/vm/direct.profdata" ;;
esac
PROFILE=${DIRECT_PGO_PROFILE:-$DEFAULT_PROFILE}

STAGE0="$OUT/bootvm"
STAGE1="$OUT/samaltak-stage1"
SEED_IMG="$OUT/seed.image"
FULL_IMG="$OUT/samaltak.image"

echo "bootstrap: [Stage 0] compiling boot/bootvm.c -> $STAGE0"
"$CC" -O2 -std=gnu11 -Wall -Wextra -Wno-unused-parameter -o "$STAGE0" "$ROOT/boot/bootvm.c" -lm

echo "bootstrap: [Stage 1] compiling native VM on Stage 0 -> $STAGE1"
cd "$ROOT"
"$STAGE0" "$BOOT_IMAGE" --headless --eval "
| files pending failed say t0 compiler |
say := [:s | Smalltalk vm stderrWrite: s , (String with: Character lf)].
t0 := Time millisecondClockValue.
files := OrderedCollection new.
#('src/Kernel-Objects/VMConstants.st' 'src/VM-Lowtalk' 'src/VM-Core/VMCoreModule.st' 'src/VM-Core' 'src/VM-Jit' 'src/VM-Platform' 'src/VM-Translator' 'src/VM-LowtalkCompiler') do: [:each |
	(File isDirectory: each)
		ifTrue: [
			| names |
			names := (Directory fileNames: each) select: [:f | f endsWith: '.st'].
			(names reject: [:f | f endsWith: '.extension.st']) , (names select: [:f | f endsWith: '.extension.st']) do: [:f | files add: each , '/' , f]]
		ifFalse: [files add: each]].
pending := files.
[failed := pending select: [:f | [Compiler fileIn: f. false] on: Error do: [:e | e return: true]].
 failed notEmpty and: [failed size < pending size]] whileTrue: [pending := failed].
failed do: [:f | Compiler fileIn: f].
VMConstants initialize.
(Smalltalk allClasses select: [:c | (#('VM-Lowtalk' 'VM-Core' 'VM-Jit' 'VM-Platform' 'VM-Translator' 'VM-LowtalkCompiler') includes: c packageName) and: [c class includesSelector: #initialize]])
	do: [:c | c initialize].
say value: 'bootstrap: [Stage 1] filed in VM sources in ' , (Time millisecondClockValue - t0) printString , ' ms'.
t0 := Time millisecondClockValue.
compiler := (Smalltalk at: #LowtalkCompiler) new.
compiler optimize: false.
compiler buildPlatformVMTo: '$STAGE1'.
say value: 'bootstrap: [Stage 1] compiled native VM in ' , (Time millisecondClockValue - t0) printString , ' ms'.
'ok'
" >/dev/null

echo "bootstrap: [Stage 2] building fresh image on Stage 1 -> $FULL_IMG"
BOOT_IMAGE="$BOOT_IMAGE" "$ROOT/boot/build-image.sh" "$ROOT/src" "$SEED_IMG" "$STAGE1"
"$STAGE1" "$SEED_IMG" --headless --stage2 "$FULL_IMG"

if [ -f "$PROFILE" ] && [ -z "${NO_PGO:-}" ]; then
	BUILD_EXPR="LowtalkCompiler buildPlatformVMTo: '$TARGET' profile: '$PROFILE'"
else
	BUILD_EXPR="LowtalkCompiler buildPlatformVMTo: '$TARGET'"
fi

echo "bootstrap: [Stage 2] compiling optimized native VM -> $TARGET"
"$STAGE1" "$FULL_IMG" --headless --eval "$BUILD_EXPR" >/dev/null

if [ "${VERIFY:-0}" = 1 ]; then
	STAGE3="$OUT/samaltak-stage3"
	if [ -f "$PROFILE" ] && [ -z "${NO_PGO:-}" ]; then
		VERIFY_EXPR="LowtalkCompiler buildPlatformVMTo: '$STAGE3' profile: '$PROFILE'"
	else
		VERIFY_EXPR="LowtalkCompiler buildPlatformVMTo: '$STAGE3'"
	fi
	echo "bootstrap: [Stage 3] recompiling with Stage 2 -> $STAGE3"
	"$TARGET" "$FULL_IMG" --headless --eval "$VERIFY_EXPR" >/dev/null
	if cmp -s "$TARGET.o" "$STAGE3.o"; then
		echo "bootstrap: [Verify] Stage 2 and Stage 3 object files are bit-for-bit identical!"
	else
		echo "bootstrap: [Verify] FAILED: $TARGET.o and $STAGE3.o differ!" >&2
		exit 1
	fi
fi

echo "bootstrap: done -> $TARGET"
