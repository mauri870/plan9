#!/bin/bash
# rebuild-mini.sh - rebuild boot/mini.raw from source.
#
# Boots the diskless Plan 9 VM (like boot/qemu), which shares this checkout
# via u9fs, drives it over its serial console to rebuild the 386 kernel,
# 9load, and the sys/lib/dist/mini image, then copies the result back to
# boot/mini.raw on the host.
set -euo pipefail

cd "$(dirname "$0")"
BOOTDIR=$(pwd)
REPO=$(dirname "$BOOTDIR")
WORKDIR=$(mktemp -d)
LOG="$WORKDIR/qemuout.log"
FIFO="$WORKDIR/qemuin"
mkfifo "$FIFO"

MARK=0
QEMU_PID=""
OK=""

cleanup() {
	if [ -n "$QEMU_PID" ]; then
		pkill -P "$QEMU_PID" 2>/dev/null
		kill "$QEMU_PID" 2>/dev/null
	fi
	if [ -n "$OK" ]; then
		rm -rf "$WORKDIR"
	else
		echo "rebuild-mini: failed, log kept at $LOG" >&2
	fi
}
trap cleanup EXIT

wait_for() {
	local pattern=$1 timeout=${2:-60} waited=0
	while ! grep -qF "$pattern" "$LOG" 2>/dev/null; do
		sleep 1
		waited=$((waited + 1))
		if [ "$waited" -ge "$timeout" ]; then
			echo "rebuild-mini: timed out waiting for '$pattern'" >&2
			tail -n 40 "$LOG" >&2
			exit 1
		fi
	done
}

send() {
	printf '%s\n' "$1" > "$FIFO"
}

run() {
	local cmd=$1 timeout=${2:-120}
	MARK=$((MARK + 1))
	send "$cmd; echo REBUILD_MARK_$MARK"
	wait_for "REBUILD_MARK_$MARK" "$timeout"
}

echo "rebuild-mini: building u9fs"
make -C "$REPO/sys/src/cmd/unix/u9fs" >/dev/null

echo "rebuild-mini: booting diskless VM"
u9fs="guestfwd=tcp:10.0.2.1:564-cmd:$REPO/sys/src/cmd/unix/u9fs/u9fs -a none -u $USER $REPO"
tftp="tftp=$REPO"
KVM_FLAG=""
[ -w /dev/kvm ] && KVM_FLAG="-enable-kvm"

exec 3<>"$FIFO"
qemu-system-x86_64 $KVM_FLAG -cpu host -m 4G -smp 1 -serial stdio \
	-drive file="$BOOTDIR/pxeboot.raw",format=raw -snapshot \
	-device virtio-net-pci,netdev=net0,mac=52:54:00:12:34:56 \
	-netdev "user,id=net0,$u9fs,$tftp" \
	-display none <&3 >"$LOG" 2>&1 &
QEMU_PID=$!

wait_for "Selection" 60
send "4"
wait_for "bootfile:" 30
send "2"
wait_for "term%" 60

echo "rebuild-mini: rebuilding 9pc"
run "cd /sys/src/9/pc && mk 9pc" 600

echo "rebuild-mini: rebuilding 9pcgz"
run "mk 'CONF=pcgz' 9pcgz" 300

echo "rebuild-mini: rebuilding 9load"
run "cd /sys/src/9/pcboot && mk clean && mk 9load" 300

echo "rebuild-mini: installing kernel binaries"
run "cp /sys/src/9/pc/9pc /386/9pc" 60
run "cp /sys/src/9/pc/9pcgz /386/9pcgz" 60
run "cp /sys/src/9/pcboot/9load /386/9load" 60

echo "rebuild-mini: rebuilding mini.raw"
run "bind /sys/lib/dist/mini/termrc.local /rc/bin/termrc.local"
run "cd /sys/lib/dist/mini && mk clean && mk" 600

echo "rebuild-mini: extracting mini.raw"
run "cp /root/boot/mini.raw /sys/lib/dist/mini/mini.raw.new" 600

# u9fs can lag behind rc's cp returning: wait for the host-side copy of the
# file to stop growing before tearing down the VM, or the write gets
# truncated.
OUT="$REPO/sys/lib/dist/mini/mini.raw.new"
prev=-1
waited=0
stable=0
while :; do
	size=$(stat -c '%s' "$OUT" 2>/dev/null || echo 0)
	echo "rebuild-mini: mini.raw.new size=$size"
	if [ "$size" -gt 0 ] && [ "$size" -eq "$prev" ]; then
		stable=$((stable + 1))
		if [ "$stable" -ge 3 ]; then
			break
		fi
	else
		stable=0
	fi
	prev=$size
	sleep 3
	waited=$((waited + 3))
	if [ "$waited" -ge 900 ]; then
		echo "rebuild-mini: timed out waiting for mini.raw.new to settle" >&2
		exit 1
	fi
done

kill "$QEMU_PID" 2>/dev/null || true
QEMU_PID=""

mv "$REPO/sys/lib/dist/mini/mini.raw.new" "$REPO/boot/mini.raw"
echo "rebuild-mini: wrote $REPO/boot/mini.raw"
OK=1
