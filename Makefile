pre:
	mkdir -p build

deps: pre
	wget -O build/seabios.bin https://github.com/copy/v86/raw/b8a39b11dd2076870699e6cac053556271b9bfab/bios/seabios.bin
	wget -O build/vgabios.bin https://github.com/copy/v86/raw/b8a39b11dd2076870699e6cac053556271b9bfab/bios/vgabios.bin

build-img: pre
	cp boot/mini.raw build/mini.raw

build: deps build-img
	sed "s/__MINI_RAW_SIZE__/$$(stat -c %s boot/mini.raw)/" index.html > build/index.html

qemu: build-img
	qemu-system-i386 -display sdl -m 512 -drive file=build/mini.raw,format=raw

rebuild-mini:
	./boot/rebuild-mini.sh

serve:
	cd build && npx http-server -c 1

clean:
	rm -rf build
