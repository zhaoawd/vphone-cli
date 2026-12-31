CC        ?= clang
AR        ?= ar
OUT       ?= .
CODESIGN  ?= 1
ARCHFLAGS := -arch arm64 -mmacosx-version-min=15.2
CFLAGS    := -Wall -Wextra -Werror -O2 -std=c11 -fno-common $(ARCHFLAGS)
OBJCFLAGS := -Wall -Wextra -Werror -O2 -fobjc-arc -fno-common $(ARCHFLAGS)
LDFLAGS   := $(ARCHFLAGS) -framework Hypervisor -framework ParavirtualizedGraphics -framework Metal \
             -framework Foundation -framework IOSurface -framework CoreGraphics \
             -framework ImageIO -framework AudioToolbox -framework AppKit -framework QuartzCore \
             -lcompression -lbsm -lpthread

LIB        := $(OUT)/libvphone_hv.a
TARGET     := $(OUT)/vphone-hv
BENCH      := $(OUT)/vphone-bench
BLKBENCH   := $(OUT)/blkbench
BLKIO_SRCS := vphone_hv_blkio.c vphone_hv_blkio_read.c vphone_hv_blkio_send.c \
              vphone_hv_blkio_nbd.c vphone_hv_blkio_nbd_proto.c \
              vphone_hv_blkio_cache.c vphone_hv_blkio_file.c vphone_hv_blkio_options.c vphone_hv_blktrace.c
LIB_C_SRCS := vphone_hv_main.c vphone_hv_boot.c vphone_hv_dfu.c vphone_hv_mmio.c \
              vphone_hv_simple_blk.c vphone_hv_avp_periph.c \
              vphone_hv_mmu.c vphone_hv_trap.c vphone_hv_vcpu.c vphone_hv_session.c \
              vphone_hv_cli.c vphone_hv_fw.c vphone_hv_nvram.c vphone_hv_shadow.c vphone_hv_xlat.c vphone_hv_cssc.c vphone_hv_qos.c \
              vphone_hv_pci.c vphone_hv_pci_vq.c vphone_hv_pci_snap.c \
              vphone_hv_pci_blk.c vphone_hv_pci_balloon.c \
              vphone_hv_pci_vsock.c vphone_hv_pci_net.c \
              vphone_hv_pci_input.c vphone_hv_pci_snd.c \
              vphone_hv_pci_fs.c vphone_hv_pci_fs_inode.c vphone_hv_pci_power.c vphone_hv_pci_blkio.c $(BLKIO_SRCS) \
              vphone_hv_periph.c vphone_hv_snap.c vphone_hv_sep.c vphone_hv_sep_vcpu.c vphone_hv_psci.c \
              vphone_hv_t8110_coproc.c vphone_hv_t8110_dcp_vm.c vphone_hv_t8110_gfx_vm.c vphone_hv_t8110_board.c vphone_hv_t8110_boot.c \
              vphone_hv_gdb.c vphone_hv_t8110_usb.c \
              vphone_hv_usb.c vphone_hv_usb_transport.c vphone_hv_usb_xfer.c \
              vphone_hv_usb_rpc.c vphone_hv_usb_mux_plist.c vphone_hv_usb_pair.c vphone_hv_usb_mux_proto.c vphone_hv_usb_mux.c \
              vphone_hv_usb_ip.c vphone_hv_usb_export.c vphone_hv_unix.c
LIB_M_SRCS := vphone_hv_gpu.m vphone_hv_gpu_display.m vphone_hv_frame.m vphone_hv_ui.m \
              vphone_hv_t8110_gfx_metal.m \
              vphone_hv_avp_accel.m vphone_hv_avp_vt.m vphone_hv_avp_scaler.m
LIB_OBJS   := $(addprefix $(OUT)/,$(LIB_C_SRCS:.c=.o) $(LIB_M_SRCS:.m=.o))
MAIN_SRC   := vphone_hv_standalone_main.c
MAIN_OBJ   := $(OUT)/vphone_hv_standalone_main.o
HDRS       := vphone_hv.h vphone_hv_main_internal.h vphone_hv_mmio_internal.h vphone_hv_periph.h vphone_hv_snap.h \
              vphone_hv_xlat.h vphone_hv_cssc.h vphone_hv_qos.h vphone_hv_mmio_access.h \
              vphone_hv_pci_internal.h vphone_hv_pci_fs_internal.h vphone_hv_sep_internal.h \
              vphone_hv_gpu_internal.h vphone_hv_frame.h vphone_hv_ui.h \
              vphone_hv_avp_accel.h vphone_hv_avp_accel_internal.h \
              vphone_hv_gdb.h vphone_hv_usb.h vphone_hv_usb_internal.h vphone_hv_usb_ip.h vphone_hv_embed.h \
              vphone_hv_t8110_coproc.h vphone_hv_t8110_dcp_vm.h vphone_hv_t8110_gfx_vm.h vphone_hv_t8110_gfx_metal.h vphone_hv_t8110_board.h vphone_hv_t8110_boot.h \
              vphone_hv_unix.h vphone_hv_t8110_usb.h vphone_hv_t8110_gfx_fifo.h \
              vphone_hv_blkio.h vphone_hv_blkio_options.h vphone_hv_blkio_internal.h vphone_hv_blkio_core.h \
              vphone_hv_blkio_nbd_internal.h

# Disk engine tests. They need no entitlement and no guest:
#   make test-blkio            plain build, then ASan+UBSan and TSan
#   make test-blkio BLKIO_ARGS="crash barrier"   only tests whose name contains one of these
BLKIO_TESTS   := Tests/BlkioTests.c Tests/BlkioFakeServer.c
BLKIO_TCFLAGS := -DBLKIO_TESTING -Wall -Wextra -Werror -O1 -g -std=c11 -fno-common $(ARCHFLAGS)
BLKIO_TDEPS   := $(BLKIO_TESTS) Tests/BlkioFakeServer.h $(BLKIO_SRCS) $(HDRS)

.PHONY: all clean test-snapshot loc test-power-source test-shadow-tlbi test-owed-flush-model test-tlbi-stub test-saved-gfni test-cssc test-sep-mbox test-ram-entry test-code-copies test-nvram-bank test-qos test-blkio test-usb test-usb-ip blkbench bench

all: $(LIB) $(TARGET)

.PHONY: test-dt
test-dt: $(OUT)/vphone_hv_fw.o
	$(CC) $(CFLAGS) Tests/DeviceTreeTests.c $< -lcompression -o $(OUT)/DeviceTreeTests
	@$(OUT)/DeviceTreeTests

# Research harness only. The bundle keeps the existing CLI and guest identity.
T8110_SRC := $(wildcard T8110/*.swift)
T8110_TESTS := $(wildcard Tests/T8110/*.swift)
T8110_LAB := $(wildcard T8110/Lab/*.swift)
# Share the existing offline APFS reader with the research harness only.
T8110_LAB += ../VPhoneKit/VPhoneCoreKit/Firmware/VPhoneAPFSInodeTable.swift \
             ../VPhoneKit/VPhoneCoreKit/Firmware/VPhoneAPFSSnapshot.swift
T8110_COMMON := $(T8110_SRC) $(OUT)/vphone_hv_fw.o $(OUT)/vphone_hv_frame.o $(OUT)/vphone_hv_t8110_coproc.o $(OUT)/vphone_hv_t8110_dcp_vm.o $(OUT)/vphone_hv_t8110_gfx_vm.o $(OUT)/vphone_hv_t8110_gfx_metal.o $(OUT)/vphone_hv_qos.o T8110/Bridge.h vphone_hv_mmio_access.h vphone_hv_t8110_coproc.h Makefile
T8110_LINK := -lcompression -lbsm -lpthread -framework Hypervisor -framework Metal -framework IOSurface -framework QuartzCore -framework CoreGraphics -framework ImageIO
T8110_SWIFT := xcrun swiftc -parse-as-library -swift-version 6 -warnings-as-errors -target arm64-apple-macosx15.2 \
               -module-cache-path "$(abspath $(OUT)/.build/T8110Modules)"

.PHONY: test-t8110 test-t8110-metal test-t8110-shaders test-t8110-agx test-t8110-submit t8110-lab
test-t8110: test-dt $(OUT)/T8110Tests
	@$(OUT)/T8110Tests $(if $(T8110_INPUTS),"$(T8110_INPUTS)")

# Optional host sampling and raw output retention for the DCP controls.
.PHONY: test-t8110-dcp-recorder
test-t8110-dcp-recorder: $(OUT)/RecordDCP $(OUT)/CompareDCPSequence
	@zsh Tests/T8110/Diagnostics/RecordDCPTests.zsh "$<"
	@zsh Tests/T8110/Diagnostics/CompareDCPSequenceTests.zsh "$(OUT)/CompareDCPSequence"

$(OUT)/RecordDCP $(OUT)/CompareDCPSequence: $(OUT)/%: Tests/T8110/Diagnostics/%.swift Tests/T8110/Diagnostics/DCPRecord.swift Makefile
	@mkdir -p "$(OUT)"
	$(T8110_SWIFT) -O $(filter %.swift,$^) -o "$@"

.PHONY: test-t8110-boot
test-t8110-boot: $(OUT)/T8110Tests t8110-lab
	@test -n "$(T8110_INPUTS)" || { echo "Set T8110_INPUTS to the D16AP firmware directory"; exit 1; }
	@$(OUT)/T8110Tests --boot "$(T8110_INPUTS)"
	@$(OUT)/vphone-t8110-lab stage "$(T8110_INPUTS)"
	@zsh Tests/T8110/StorageStage.zsh "$(OUT)/vphone-t8110-lab" "$(T8110_INPUTS)"

t8110-lab: $(OUT)/vphone-t8110-lab

.PHONY: test-t8110-rootfs-map
test-t8110-rootfs-map: t8110-lab
	@test -n "$(T8110_INPUTS)" || { echo "Set T8110_INPUTS to the D16AP firmware directory"; exit 1; }
	@zsh Tests/T8110/APRootFSMap.zsh "$(OUT)/vphone-t8110-lab" "$(T8110_INPUTS)" "$(OUT)"

.PHONY: test-t8110-ap-maps
test-t8110-ap-maps: t8110-lab
	@test -n "$(T8110_INPUTS)" || { echo "Set T8110_INPUTS to the D16AP firmware directory"; exit 1; }
	@zsh Tests/T8110/APMaps.zsh "$(OUT)/vphone-t8110-lab" "$(T8110_INPUTS)"

.PHONY: test-t8110-ap test-t8110-h26-ap
test-t8110-ap test-t8110-h26-ap: $(OUT)/T8110Tests t8110-lab
	@test -n "$(T8110_INPUTS)" || { echo "Set T8110_INPUTS to the D16AP firmware directory"; exit 1; }
	@$(OUT)/T8110Tests --boot "$(T8110_INPUTS)"
	@zsh Tests/T8110/APEntry.zsh "$(OUT)/vphone-t8110-lab" "$(T8110_INPUTS)" $(if $(filter test-t8110-h26-ap,$@),--h26)
	@zsh Tests/T8110/APReadback.zsh "$(OUT)/vphone-t8110-lab" "$(T8110_INPUTS)"

.PHONY: test-t8110-h26-gfx
test-t8110-h26-gfx: $(OUT)/T8110Tests t8110-lab
	@test -n "$(T8110_INPUTS)" || { echo "Set T8110_INPUTS to the D16AP firmware directory"; exit 1; }
	@$(OUT)/T8110Tests --gfx "$(T8110_INPUTS)"
	@zsh Tests/T8110/H26GFXEntry.zsh "$(OUT)/vphone-t8110-lab" "$(T8110_INPUTS)"

.PHONY: test-t8110-gfx test-t8110-gfx-repeat
test-t8110-gfx test-t8110-gfx-repeat: $(OUT)/T8110Tests t8110-lab
	@test -n "$(T8110_INPUTS)" || { echo "Set T8110_INPUTS to the D16AP firmware directory"; exit 1; }
	@$(OUT)/T8110Tests --gfx "$(T8110_INPUTS)"
	@zsh Tests/T8110/GFXEntry.zsh "$(OUT)/vphone-t8110-lab" "$(T8110_INPUTS)" $(if $(filter test-t8110-gfx-repeat,$@),--repeat)
	@zsh Tests/T8110/GFXStartup.zsh "$(OUT)" "$(T8110_INPUTS)"

GFX_REPEAT_TARGETS = test-t8110-gfx-asc-repeat test-t8110-gfx-h5-repeat test-t8110-gfx-hello-repeat \
                     test-t8110-gfx-irq-repeat test-t8110-gfx-inbox-repeat test-t8110-gfx-map-repeat
.PHONY: $(GFX_REPEAT_TARGETS)
test-t8110-gfx-asc-repeat: GFX_REPEAT = --repeat
test-t8110-gfx-h5-repeat: GFX_REPEAT = --repeat-h5
test-t8110-gfx-hello-repeat: GFX_REPEAT = --repeat-hello
test-t8110-gfx-irq-repeat: GFX_REPEAT = --repeat-irq
test-t8110-gfx-inbox-repeat: GFX_REPEAT = --repeat-inbox
test-t8110-gfx-map-repeat: GFX_REPEAT = --repeat-map
$(GFX_REPEAT_TARGETS): $(OUT)/T8110Tests t8110-lab
	@test -n "$(T8110_INPUTS)" || { echo "Set T8110_INPUTS to the D16AP firmware directory"; exit 1; }
	@zsh Tests/T8110/GFXStartup.zsh "$(OUT)" "$(T8110_INPUTS)" $(GFX_REPEAT)

.PHONY: test-t8110-dcp
test-t8110-dcp: $(OUT)/T8110Tests t8110-lab
	@test -n "$(T8110_INPUTS)" || { echo "Set T8110_INPUTS to the D16AP firmware directory"; exit 1; }
	@$(OUT)/T8110Tests --dcp "$(T8110_INPUTS)"
	@zsh Tests/T8110/DCPEntry.zsh "$(OUT)/vphone-t8110-lab" "$(T8110_INPUTS)"

test-t8110-metal: $(OUT)/T8110Tests
	@$(OUT)/T8110Tests --metal

# Board and synthetic graphics queues only. Set T8110_SHADERS to an
# existing archive directory to include the native Metal comparisons.
.PHONY: test-t8110-graphics
test-t8110-graphics: $(OUT)/T8110Tests
	@test -n "$(T8110_INPUTS)" || { echo "Set T8110_INPUTS to the D16AP firmware directory"; exit 1; }
	@$(OUT)/T8110Tests --graphics "$(T8110_INPUTS)" $(if $(T8110_SHADERS),"$(T8110_SHADERS)"/vphone_*.gpulib "$(T8110_SHADERS)"/draw_*.gpulib)

test-t8110-shaders: $(OUT)/T8110Tests
	zsh Tests/T8110/Shaders/build.zsh "$(OUT)/.build/G14P"
	@$(OUT)/T8110Tests --archive $(OUT)/.build/G14P/vphone_*.gpulib $(OUT)/.build/G14P/draw_*.gpulib

test-t8110-agx: test-t8110-shaders
	@$(OUT)/T8110Tests --metal $(OUT)/.build/G14P/vphone_*.gpulib $(OUT)/.build/G14P/draw_*.gpulib

test-t8110-submit: t8110-lab test-t8110-shaders
	@test -n "$(T8110_INPUTS)" || { echo "Set T8110_INPUTS to the D16AP firmware directory"; exit 1; }
	zsh Tests/T8110/Submission.zsh "$(OUT)/vphone-t8110-lab" "$(T8110_INPUTS)" \
		"$(OUT)/.build/G14P/vphone_scale.gpulib" "$(OUT)/.build/G14P/draw_cyan.gpulib"
	zsh Tests/T8110/FrameSequence.zsh "$(OUT)/vphone-t8110-lab" "$(T8110_INPUTS)" \
		"$(OUT)/.build/G14P/vphone_scale.gpulib" "$(OUT)/.build/G14P/draw_tex.gpulib" "$(OUT)/.build/G14P/draw_fill.gpulib"

.PHONY: test-t8110-dcp-frame
test-t8110-dcp-frame: t8110-lab $(if $(T8110_SHADERS),,test-t8110-shaders)
	@test -n "$(T8110_INPUTS)" || { echo "Set T8110_INPUTS to the D16AP firmware directory"; exit 1; }
	zsh Tests/T8110/DCPFrame.zsh "$(OUT)/vphone-t8110-lab" "$(T8110_INPUTS)" \
		"$(if $(T8110_SHADERS),$(T8110_SHADERS),$(OUT)/.build/G14P)"

.PHONY: test-t8110-dcp-timing
test-t8110-dcp-timing: t8110-lab $(if $(T8110_SHADERS),,test-t8110-shaders)
	@test -n "$(T8110_INPUTS)" || { echo "Set T8110_INPUTS to the D16AP firmware directory"; exit 1; }
	@zsh Tests/T8110/Diagnostics/StreamTiming.zsh "$(OUT)/vphone-t8110-lab" "$(T8110_INPUTS)" \
		"$(if $(T8110_SHADERS),$(T8110_SHADERS),$(OUT)/.build/G14P)"

.PHONY: test-t8110-storage-display
test-t8110-storage-display: t8110-lab $(if $(T8110_SHADERS),,test-t8110-shaders)
	@test -n "$(T8110_INPUTS)" || { echo "Set T8110_INPUTS to the D16AP firmware directory"; exit 1; }
	@zsh Tests/T8110/StorageStartupDisplay.zsh "$(OUT)/vphone-t8110-lab" "$(T8110_INPUTS)" \
		"$(if $(T8110_SHADERS),$(T8110_SHADERS),$(OUT)/.build/G14P)"

.PHONY: test-t8110-board
test-t8110-board: t8110-lab $(if $(T8110_SHADERS),,test-t8110-shaders)
	@test -n "$(T8110_INPUTS)" || { echo "Set T8110_INPUTS to the D16AP firmware directory"; exit 1; }
	zsh Tests/T8110/BoardSequence.zsh "$(OUT)/vphone-t8110-lab" "$(T8110_INPUTS)" \
		"$(if $(T8110_SHADERS),$(T8110_SHADERS),$(OUT)/.build/G14P)"

.PHONY: test-t8110-storage
test-t8110-storage: t8110-lab
	@test -n "$(T8110_INPUTS)" || { echo "Set T8110_INPUTS to the D16AP firmware directory"; exit 1; }
	@$(OUT)/vphone-t8110-lab storage "$(T8110_INPUTS)"
	@$(OUT)/vphone-t8110-lab storage-queues "$(T8110_INPUTS)"

$(OUT)/ConsoleGuest.o: T8110/Lab/ConsoleGuest.S T8110/Lab/StorageGuest.inc T8110/Lab/ANSVolume.inc T8110/Lab/G14Loop.inc T8110/Lab/TreeGuest.inc
	@mkdir -p $(OUT)
	$(CC) $(ARCHFLAGS) -c $< -o $@

.PHONY: test-t8110-smp
test-t8110-smp: t8110-lab
	@test -n "$(T8110_INPUTS)" || { echo "Set T8110_INPUTS to the D16AP firmware directory"; exit 1; }
	@$(OUT)/vphone-t8110-lab smp "$(T8110_INPUTS)"

.PHONY: test-t8110-storage-smp
test-t8110-storage-smp: t8110-lab
	@test -n "$(T8110_INPUTS)" || { echo "Set T8110_INPUTS to the D16AP firmware directory"; exit 1; }
	@zsh Tests/T8110/StorageSMP.zsh "$(OUT)/vphone-t8110-lab" "$(T8110_INPUTS)"

.PHONY: test-t8110-storage-readiness
test-t8110-storage-readiness: t8110-lab
	@test -n "$(T8110_INPUTS)" || { echo "Set T8110_INPUTS to the D16AP firmware directory"; exit 1; }
	@zsh Tests/T8110/StorageReadiness.zsh "$(OUT)/vphone-t8110-lab" "$(T8110_INPUTS)" $(if $(T8110_SHADERS),"$(T8110_SHADERS)")

.PHONY: test-t8110-storage-timing
test-t8110-storage-timing: t8110-lab
	@test -n "$(T8110_INPUTS)" || { echo "Set T8110_INPUTS to the D16AP firmware directory"; exit 1; }
	@zsh Tests/T8110/StorageTiming.zsh "$(OUT)/vphone-t8110-lab" "$(T8110_INPUTS)"

.PHONY: test-t8110-storage-volume
test-t8110-storage-volume: t8110-lab
	@test -n "$(T8110_INPUTS)" || { echo "Set T8110_INPUTS to the D16AP firmware directory"; exit 1; }
	@zsh Tests/T8110/StorageVolume.zsh "$(OUT)/vphone-t8110-lab" "$(T8110_INPUTS)"

ANS_NATIVE_TARGETS := test-t8110-storage-native test-t8110-storage-native-delays test-t8110-storage-root test-t8110-storage-metadata
ANS_NATIVE_TARGETS += test-t8110-storage-stepped test-t8110-storage-stepped-delays
.PHONY: $(ANS_NATIVE_TARGETS)
$(ANS_NATIVE_TARGETS): t8110-lab
	@test -n "$(T8110_INPUTS)" || { echo "Set T8110_INPUTS to the D16AP firmware directory"; exit 1; }
	@zsh Tests/T8110/StorageNative.zsh "$(OUT)/vphone-t8110-lab" "$(T8110_INPUTS)" $(patsubst test-t8110-storage-%,--%,$(filter-out test-t8110-storage-native,$@))

ANS_MOUNT_TARGETS := test-t8110-storage-mount test-t8110-storage-file test-t8110-storage-startup test-t8110-storage-mount-root
ANS_MOUNT_TARGETS += test-t8110-storage-mount-stepped
.PHONY: $(ANS_MOUNT_TARGETS)
$(ANS_MOUNT_TARGETS): t8110-lab
	@test -n "$(T8110_INPUTS)" || { echo "Set T8110_INPUTS to the D16AP firmware directory"; exit 1; }
	@zsh Tests/T8110/StorageMount.zsh "$(OUT)/vphone-t8110-lab" "$(T8110_INPUTS)" $(patsubst test-t8110-storage-%,--%,$(filter-out test-t8110-storage-mount,$@))

ANS_DISPLAY_TARGETS := test-t8110-storage-mount-display test-t8110-storage-mount-stepped-display
.PHONY: $(ANS_DISPLAY_TARGETS)
$(ANS_DISPLAY_TARGETS): t8110-lab $(if $(T8110_SHADERS),,test-t8110-shaders)
	@test -n "$(T8110_INPUTS)" || { echo "Set T8110_INPUTS to the D16AP firmware directory"; exit 1; }
	@for frames in 6 82; do \
		zsh Tests/T8110/StorageMount.zsh "$(OUT)/vphone-t8110-lab" "$(T8110_INPUTS)" $(patsubst test-t8110-storage-%,--%,$@) \
			"$(if $(T8110_SHADERS),$(T8110_SHADERS),$(OUT)/.build/G14P)" "$$frames" || exit 1; \
	done

.PHONY: test-t8110-storage-delays
test-t8110-storage-delays: t8110-lab
	@test -n "$(T8110_INPUTS)" || { echo "Set T8110_INPUTS to the D16AP firmware directory"; exit 1; }
	@zsh Tests/T8110/StorageVolume.zsh "$(OUT)/vphone-t8110-lab" "$(T8110_INPUTS)" --all-delays

.PHONY: test-t8110-storage-sequence
test-t8110-storage-sequence: t8110-lab $(if $(T8110_SHADERS),,test-t8110-shaders)
	@test -n "$(T8110_INPUTS)" || { echo "Set T8110_INPUTS to the D16AP firmware directory"; exit 1; }
	@T8110_SHADERS="$(if $(T8110_SHADERS),$(T8110_SHADERS),$(OUT)/.build/G14P)" \
		zsh Tests/T8110/StorageVolume.zsh "$(OUT)/vphone-t8110-lab" "$(T8110_INPUTS)" --sequence

.PHONY: test-t8110-exclusive
test-t8110-exclusive: t8110-lab
	@zsh Tests/T8110/ExclusiveGuest.zsh "$(OUT)/vphone-t8110-lab"

$(OUT)/ClusterGuest.o: T8110/Lab/ClusterGuest.S
	@mkdir -p $(OUT)
	$(CC) $(ARCHFLAGS) -c $< -o $@

$(OUT)/ExclusiveGuest.o: T8110/Lab/ExclusiveGuest.S
	@mkdir -p $(OUT)
	$(CC) $(ARCHFLAGS) -c $< -o $@

$(OUT)/GFXPermissionGuest.o: T8110/Lab/GFXPermissionGuest.S
	@mkdir -p $(OUT)
	$(CC) $(ARCHFLAGS) -c $< -o $@

T8110_USB_OBJS := $(filter %/vphone_hv_t8110_usb.o %/vphone_hv_unix.o $(OUT)/vphone_hv_usb%.o,$(LIB_OBJS))
$(OUT)/vphone-t8110-lab: $(T8110_COMMON) $(T8110_LAB) $(OUT)/vphone_hv_t8110_board.o $(T8110_USB_OBJS) $(OUT)/ConsoleGuest.o $(OUT)/ClusterGuest.o $(OUT)/ExclusiveGuest.o $(OUT)/GFXPermissionGuest.o T8110/Lab/Bridge.h entitlements.plist
	$(T8110_SWIFT) -O -import-objc-header T8110/Lab/Bridge.h $(filter %.swift %.o,$^) $(T8110_LINK) -o $@
ifeq ($(CODESIGN),1)
	codesign -s - --entitlements entitlements.plist -f $@
endif

$(OUT)/T8110Tests: $(T8110_COMMON) $(T8110_TESTS)
	$(T8110_SWIFT) -g -import-objc-header T8110/Bridge.h $(filter %.swift %.o,$^) $(T8110_LINK) -o $@

$(OUT)/%.o: %.c $(HDRS)
	@mkdir -p $(OUT)
	$(CC) $(CFLAGS) -c $< -o $@

$(OUT)/%.o: %.m $(HDRS)
	@mkdir -p $(OUT)
	$(CC) $(OBJCFLAGS) -c $< -o $@

$(LIB): $(LIB_OBJS)
	@mkdir -p $(OUT)
	rm -f $@
	$(AR) rcs $@ $(LIB_OBJS)

$(TARGET): $(MAIN_OBJ) $(LIB)
	@mkdir -p $(OUT)
	$(CC) $(MAIN_OBJ) $(LIB) $(LDFLAGS) -o $@
ifeq ($(CODESIGN),1)
	codesign -s - --entitlements entitlements.plist -f $@
endif

blkbench: $(BLKBENCH)

bench: $(BENCH)

$(BENCH): $(OUT)/vphone_hv_bench.o $(LIB)
	@mkdir -p $(OUT)
	$(CC) $(OUT)/vphone_hv_bench.o $(LIB) $(LDFLAGS) -o $@
ifeq ($(CODESIGN),1)
	codesign -s - --entitlements entitlements.plist -f $@
endif

$(BLKBENCH): $(OUT)/vphone_hv_blkbench.o $(addprefix $(OUT)/,$(BLKIO_SRCS:.c=.o))
	$(CC) $(ARCHFLAGS) $^ -o $@

$(OUT)/blkio-tests: $(BLKIO_TDEPS)
	@mkdir -p $(OUT)
	$(CC) $(BLKIO_TCFLAGS) $(BLKIO_TESTS) $(BLKIO_SRCS) -o $@

$(OUT)/blkio-tests-asan: $(BLKIO_TDEPS)
	@mkdir -p $(OUT)
	$(CC) $(BLKIO_TCFLAGS) -fsanitize=address,undefined $(BLKIO_TESTS) $(BLKIO_SRCS) -o $@

$(OUT)/blkio-tests-tsan: $(BLKIO_TDEPS)
	@mkdir -p $(OUT)
	$(CC) $(BLKIO_TCFLAGS) -fsanitize=thread $(BLKIO_TESTS) $(BLKIO_SRCS) -o $@

# The same request path through the virtqueue, with a fake guest driver.
$(OUT)/blkio-virtio-tests: Tests/BlkioVirtioTests.c Tests/BlkioFakeServer.c Tests/BlkioFakeServer.h $(LIB)
	$(CC) $(BLKIO_TCFLAGS) Tests/BlkioVirtioTests.c Tests/BlkioFakeServer.c $(LIB) $(LDFLAGS) -o $@

$(OUT)/blkio-tsan/blkio-virtio-tests: Tests/BlkioVirtioTests.c Tests/BlkioFakeServer.c $(LIB_C_SRCS) $(HDRS)
	$(MAKE) OUT=$(OUT)/blkio-tsan CFLAGS="$(CFLAGS) -g -fsanitize=thread" LDFLAGS="$(LDFLAGS) -fsanitize=thread" \
	  BLKIO_TCFLAGS="$(BLKIO_TCFLAGS) -fsanitize=thread" $@

test-blkio: $(OUT)/blkio-tests $(OUT)/blkio-tests-asan $(OUT)/blkio-tests-tsan $(OUT)/blkio-virtio-tests \
            $(OUT)/blkio-tsan/blkio-virtio-tests
	$(OUT)/blkio-tests $(BLKIO_ARGS)
	$(OUT)/blkio-virtio-tests
	BLKIO_OPS=800 $(OUT)/blkio-tests-asan $(BLKIO_ARGS)
	BLKIO_OPS=800 TSAN_OPTIONS=halt_on_error=1 $(OUT)/blkio-tests-tsan $(BLKIO_ARGS)
	TSAN_OPTIONS="halt_on_error=1 suppressions=Tests/BlkioVirtioTests.tsan" $(OUT)/blkio-tsan/blkio-virtio-tests

loc:
	wc -l vphone_hv.h vphone_hv_embed.h $(LIB_C_SRCS) $(LIB_M_SRCS) $(MAIN_SRC)

test-power-source:
	@mkdir -p $(OUT)
	$(CC) -Wall -Wextra -Werror -fsanitize=address,undefined -std=c11 \
		Tests/PowerSourceTests.c vphone_hv_pci_power.c -o $(OUT)/PowerSourceTests
	@$(OUT)/PowerSourceTests

test-shadow-tlbi: $(LIB)
	@mkdir -p $(OUT)
	$(CC) -Wall -Wextra -Werror -fsanitize=address,undefined -g -std=c11 -fno-common $(ARCHFLAGS) \
		Tests/ShadowTLBITests.c $(LIB) $(LDFLAGS) -o $(OUT)/ShadowTLBITests
	@$(OUT)/ShadowTLBITests

# Several vCPUs with modelled TLBs run SPTM calls in forced and random orders over the real shadow and debt code; broken rules have to be caught.
test-owed-flush-model: $(LIB)
	@mkdir -p $(OUT)
	$(CC) -Wall -Wextra -Werror -O2 -g -std=c11 -fno-common $(ARCHFLAGS) \
		Tests/OwedFlushModel.c $(LIB) $(LDFLAGS) -o $(OUT)/OwedFlushModel
	@$(OUT)/OwedFlushModel

test-tlbi-stub: $(LIB)
	@mkdir -p $(OUT)
	$(CC) -Wall -Wextra -Werror -fsanitize=address,undefined -g -std=c11 -fno-common $(ARCHFLAGS) \
		Tests/TLBIStubTests.c $(LIB) $(LDFLAGS) -o $(OUT)/TLBIStubTests
	@$(OUT)/TLBIStubTests

test-saved-gfni: $(LIB)
	@mkdir -p $(OUT)
	$(CC) -Wall -Wextra -Werror -fsanitize=address,undefined -g -std=c11 -fno-common $(ARCHFLAGS) \
		Tests/SavedGfniTests.c $(LIB) $(LDFLAGS) -o $(OUT)/SavedGfniTests
	@$(OUT)/SavedGfniTests

test-cssc:
	@mkdir -p $(OUT)
	$(CC) -Wall -Wextra -Werror -fsanitize=undefined -g -std=c11 -fno-common $(ARCHFLAGS) \
		Tests/CsscTests.c vphone_hv_cssc.c -o $(OUT)/CsscTests
	@$(OUT)/CsscTests

test-sep-mbox: $(LIB)
	@mkdir -p $(OUT)
	$(CC) -Wall -Wextra -Werror -fsanitize=address,undefined -g -std=c11 -fno-common $(ARCHFLAGS) \
		Tests/SepMboxTests.c $(LIB) $(LDFLAGS) -o $(OUT)/SepMboxTests
	@$(OUT)/SepMboxTests

.PHONY: test-vsock-credit
test-vsock-credit:
	@mkdir -p $(OUT)
	$(CC) -Wall -Wextra -Werror -O1 -g -fsanitize=address,undefined -std=c11 $(ARCHFLAGS) -Wl,-dead_strip \
		Tests/VsockCreditTests.c vphone_hv_pci_vq.c -o $(OUT)/VsockCreditTests
	@$(OUT)/VsockCreditTests

test-ram-entry: $(LIB)
	@mkdir -p $(OUT)
	$(CC) -Wall -Wextra -Werror -fsanitize=address,undefined -g -std=c11 -fno-common $(ARCHFLAGS) \
		Tests/RamEntryTests.c $(LIB) $(LDFLAGS) -o $(OUT)/RamEntryTests
	@$(OUT)/RamEntryTests

test-code-copies:
	@mkdir -p $(OUT)
	$(CC) -Wall -Wextra -Werror -g -fsanitize=address,undefined -std=c11 -mmacosx-version-min=15.2 \
		-Dhv_vm_map=fake_vm_map -Dhv_vm_unmap=fake_vm_unmap \
		Tests/CodeCopyTests.c vphone_hv_shadow.c vphone_hv_xlat.c -o $(OUT)/CodeCopyTests
	@$(OUT)/CodeCopyTests

test-nvram-bank: $(LIB)
	@mkdir -p $(OUT)
	$(CC) -Wall -Wextra -Werror -fsanitize=address,undefined -g -std=c11 -fno-common $(ARCHFLAGS) \
		Tests/NvramBankTests.c $(LIB) $(LDFLAGS) -o $(OUT)/NvramBankTests
	@$(OUT)/NvramBankTests

test-qos:
	@mkdir -p $(OUT)
	$(CC) -Wall -Wextra -Werror -g -fsanitize=address,undefined -std=c11 -mmacosx-version-min=15.2 \
		Tests/QoSTests.c vphone_hv_qos.c -lpthread -o $(OUT)/QoSTests
	@$(OUT)/QoSTests

.PHONY: test-gpu-tasks test-display-sink test-t8110-coproc test-t8110-hv-board test-t8110-hv-boot
test-gpu-tasks: $(LIB)
	@mkdir -p $(OUT)
	$(CC) -Wall -Wextra -Werror -fsanitize=address,undefined -g -fobjc-arc -fno-common $(ARCHFLAGS) \
		Tests/GpuTaskTests.m $(LIB) $(LDFLAGS) -o $(OUT)/GpuTaskTests
	@$(OUT)/GpuTaskTests

test-display-sink: $(LIB)
	@mkdir -p $(OUT)
	$(CC) -Wall -Wextra -Werror -fsanitize=address,undefined -g -fobjc-arc -fno-common $(ARCHFLAGS) \
		Tests/DisplaySinkTests.m $(LIB) $(LDFLAGS) -o $(OUT)/DisplaySinkTests
	@$(OUT)/DisplaySinkTests

test-t8110-coproc: $(LIB) $(TARGET)
	@mkdir -p $(OUT)
	$(CC) -Wall -Wextra -Werror -fsanitize=address,undefined -g -std=c11 -fno-common $(ARCHFLAGS) \
		Tests/T8110CoprocTests.c $(LIB) $(LDFLAGS) -o $(OUT)/T8110CoprocTests
	@$(OUT)/T8110CoprocTests "$(TARGET)"

test-t8110-hv-board: $(LIB) $(TARGET)
	@mkdir -p $(OUT)
	$(CC) -Wall -Wextra -Werror -fsanitize=address,undefined -g -std=c11 -fno-common $(ARCHFLAGS) \
		Tests/T8110BoardTests.c $(LIB) $(LDFLAGS) -o $(OUT)/T8110BoardTests
ifeq ($(CODESIGN),1)
	codesign -s - --entitlements entitlements.plist -f $(OUT)/T8110BoardTests
endif
	@$(OUT)/T8110BoardTests "$(TARGET)"

test-t8110-hv-boot: $(LIB) $(TARGET)
	@test -n "$(T8110_INPUTS)" || { echo "Set T8110_INPUTS to the D16AP firmware directory"; exit 1; }
	@mkdir -p $(OUT)
	$(CC) -Wall -Wextra -Werror -fsanitize=address,undefined -g -std=c11 -fno-common $(ARCHFLAGS) \
		Tests/T8110BootTests.c $(LIB) $(LDFLAGS) -o $(OUT)/T8110BootTests
ifeq ($(CODESIGN),1)
	codesign -s - --entitlements entitlements.plist -f $(OUT)/T8110BootTests
endif
	@$(OUT)/T8110BootTests "$(T8110_INPUTS)" --worker "$(TARGET)" $(if $(T8110_BOOT_REPEAT),--repeat $(T8110_BOOT_REPEAT))

USB_SRCS := vphone_hv_usb.c vphone_hv_usb_transport.c vphone_hv_usb_xfer.c vphone_hv_usb_rpc.c \
            vphone_hv_usb_mux.c vphone_hv_usb_mux_proto.c vphone_hv_usb_mux_plist.c vphone_hv_usb_pair.c \
            vphone_hv_usb_ip.c vphone_hv_usb_export.c vphone_hv_qos.c vphone_hv_unix.c

test-usb:
	@mkdir -p $(OUT)
	$(CC) -Wall -Wextra -Werror -fsanitize=address,undefined -g -std=c11 -fno-common $(ARCHFLAGS) \
		Tests/UsbTransportTests.c vphone_hv_pci_vq.c $(USB_SRCS) -lpthread -o $(OUT)/UsbTransportTests
	@$(OUT)/UsbTransportTests

test-usb-ip:
	@mkdir -p $(OUT)
	$(CC) -Wall -Wextra -Werror -fsanitize=address,undefined -g -std=c11 -fno-common $(ARCHFLAGS) \
		Tests/UsbIpTests.c vphone_hv_usb_ip.c -o $(OUT)/UsbIpTests
	@$(OUT)/UsbIpTests
	$(CC) -Wall -Wextra -Werror -fsanitize=address,undefined -g -std=c11 -fno-common $(ARCHFLAGS) \
		-DVPHONE_USB_EXPORT_CONTROL_TIMEOUT_MS=500 Tests/UsbExportTests.c $(USB_SRCS) -lpthread -o $(OUT)/UsbExportTests
	@$(OUT)/UsbExportTests
	$(CC) -Wall -Wextra -Werror -fsanitize=thread -g -O1 -std=c11 -fno-common $(ARCHFLAGS) \
		-DVPHONE_USB_EXPORT_CONTROL_TIMEOUT_MS=500 Tests/UsbExportTests.c $(USB_SRCS) -lpthread -o $(OUT)/UsbExportTests-tsan
	@$(OUT)/UsbExportTests-tsan

clean:
	rm -rf $(OUT)/.build/T8110Modules $(OUT)/.build/G14P
	rm -f $(OUT)/DeviceTreeTests $(OUT)/T8110Tests $(OUT)/vphone-t8110-lab $(OUT)/ConsoleGuest.o $(OUT)/ClusterGuest.o $(OUT)/ExclusiveGuest.o $(OUT)/GFXPermissionGuest.o
	rm -f $(LIB_OBJS) $(MAIN_OBJ) $(LIB) $(TARGET) $(BENCH) $(OUT)/vphone_hv_bench.o $(BLKBENCH) $(OUT)/vphone_hv_blkbench.o \
	  $(OUT)/PowerSourceTests $(OUT)/ShadowTLBITests $(OUT)/OwedFlushModel $(OUT)/TLBIStubTests $(OUT)/SepMboxTests $(OUT)/RamEntryTests $(OUT)/CodeCopyTests $(OUT)/VsockCreditTests $(OUT)/NvramBankTests $(OUT)/QoSTests $(OUT)/GpuTaskTests $(OUT)/DisplaySinkTests $(OUT)/T8110CoprocTests $(OUT)/T8110BoardTests $(OUT)/T8110BootTests $(OUT)/UsbTransportTests $(OUT)/UsbIpTests $(OUT)/UsbExportTests $(OUT)/UsbExportTests-tsan $(OUT)/snapshot_tests \
	  $(addprefix $(OUT)/,blkio-tests blkio-tests-asan blkio-tests-tsan blkio-virtio-tests)
	rm -rf $(addprefix $(OUT)/,blkio-tsan OwedFlushModel.dSYM blkio-tests.dSYM blkio-tests-asan.dSYM blkio-tests-tsan.dSYM blkio-virtio-tests.dSYM UsbTransportTests.dSYM GpuTaskTests.dSYM DisplaySinkTests.dSYM T8110CoprocTests.dSYM T8110BoardTests.dSYM T8110BootTests.dSYM UsbIpTests.dSYM UsbExportTests.dSYM UsbExportTests-tsan.dSYM)

test-snapshot: $(OUT)/libvphone_hv.a Tests/SnapshotTests.c
	$(CC) $(CFLAGS) Tests/SnapshotTests.c $(OUT)/libvphone_hv.a $(LDFLAGS) -o $(OUT)/snapshot_tests
ifeq ($(CODESIGN),1)
	codesign -s - --entitlements entitlements.plist -f $(OUT)/snapshot_tests
endif
	$(OUT)/snapshot_tests
