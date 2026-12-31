# J313 platform boundary

The source inventory in `sources.lock` omits packages built from the distribution
repository itself. Check both the 40 matched sources and the 92 package directories
in [alarm-aurora at e751ec18](https://github.com/aurora-silicon/alarm-aurora/tree/e751ec18f64279985fdf6bbfc733e8939172fffb/packages).
The archive SHA-256 is `bf991d6094f13f349f6e4fbd9577e6c04b9c4c9ee93eedb9da9b95a9f5fd1301`.
The classification below describes the initial J313 target. It does not imply that
a donor binary is installed. The build and runtime proofs remain separate.

## Package disposition

Each row names donor recipe directories. The lock calls linux-aurora
`kernel-aurora` and alsa-utils-aurora `alsa-utils`.

| Disposition | Recipes | Reason |
| --- | --- | --- |
| Adopt | aura uboot-aurora linux-aurora | Keep matched boot code, DTBs, kernel and signed modules together. Use the official Stage 1 release at the provisioning boundary. |
| Adapt | mesa-aurora | Retain the matched DRM interface and the musl build. The shim tests do not qualify AGX. |
| Adapt | aurora-boot aurora-firmware aurora-system-fixes | Translate boot ordering and device rules into Laputa init and device policy. Drop distro service management. |
| Adapt | aurora-wifi-firmware aurora-stub-tools aurora-bless update-aura lzfse | Keep the donor installer and its firmware tools at the authorized provisioning boundary. Do not install APFS or NVRAM writers into the session. |
| Adapt | aurora-kbd-light upower-aurora power-profiles-daemon iio-sensor-proxy-aurora | Use Apple sensor and battery interfaces. Replace desktop bus and service bindings. Automatic brightness and suspend are pending. |
| Adapt | alsa-utils-aurora alsa-ucm-conf-aurora | Preserve board selection and the prohibition on restoring controls locked by another process. Check these before enabling any native audio path. |
| Canonical | aurora-firstboot aurora-keep-config aurora-keyring aurora-diag | Laputa PM, generations, xinit and platform qualification own these duties. No pacman trust bootstrap. |
| Canonical | ffmpeg firefox kwin-aurora mutter-aurora libinput | Use the Laputa media graph, native Manganese and Tinyland input path. Browser coverage and gesture parity remain separate gates. |
| Canonical | iwd-aurora networkmanager-aurora | Laputa networking and wpa_supplicant own association. Apple calibration and native radio behavior remain open. |
| Hardware | speakerguardd-v2 aurora-speaker-upgrade aurora-audio bankstown lsp-plugins-lv2 triforce-lv2 | Preserve protection, tuning, DSP and microphone requirements. No internal speaker output until qualified. |
| Hardware | avd-fw libva-v4l2-request-avd | Check device firmware, request decoding and encoding against software output before enabling acceleration in Play. |
| Hardware | aurora-sep aurora-sep-host-state aurora-xart aurora-touchid-rearm libfprint-aurora fprintd-aurora | Keep SEP state untouched. No fingerprint login, identity migration or enrollment during bring-up. |
| Exclude | aurora-fido aurora-sep-luks aurora-sep-sk | Optional SEP consumers outside the initial authentication and storage contract. |
| Exclude | aurora-control aurora-cec aurora-j604-fan-profile aurora-m5-platform-config aurora-neo-platform-config nvidia-open-aurora-dkms aurora-nvidia-egpu aurora-nvidia-egpu-upload-shadow | Distribution settings, other boards, built-in HDMI or external NVIDIA devices. |
| Exclude | aurora-camera-denoise pipewire gst-plugins-bad-libs gst-plugins-good nqptp vmaf | Foreign audio stack, effects and distribution media extras. |
| Exclude | aurora-flatpak-gl aurora-flatpak-gl-x86_64 aurora-gnome-topbar aurora-logos aurora-omarchy-polkit gnome-control-center-aurora gnome-settings-daemon-aurora gnome-shell-aurora gtk2 kinfocenter ksystemstats plasma-desktop plasma-login-manager plasma-setup plymouth plymouth-theme-aurora xorg-xwayland-aurora | Foreign sessions, integration, splash and branding. |
| Exclude | android-translation-layer aurora-proton aurora-steam-native fex-emu mesa-aurora-fex-guest qemu-user-static omarchy-ane-tools mil-hwx-compiler omdrop-awdl | Translated applications, development tools and optional wireless sharing. |
| Exclude | btop ddcutil docker fwupd libdisplay-info0.3 udisks2 | No initial J313 dependency on these distribution utilities or services. |

## Device and service order

1. Provision through the authorized Aurora installer. Keep each machine's
   `vendorfw/firmware.cpio` outside the common image. Bind its digest to a trusted
   boot record independently of the ESP. A catalog signature alone cannot
   authenticate a locally produced archive.
2. The donor's `aurora-vendor-firmware.service` precedes root mount. The runtime
   `aurora-peripherals.service` follows local filesystems and precedes Bluetooth.
   The XSH staging helper checks a private copy, extracts into a fresh directory
   and publishes only a complete tree with a nonempty manifest. It requires a
   single writer and a private runtime parent. The handoff helper does not set
   the kernel search path or load modules; the diagnostic initrd verifies the
   bound archive digest, extracts onto a private tmpfs, sets the firmware
   search path and emits a console marker, while loading remains with normal
   device probing. A failed handoff must keep firmware consumers deferred while
   leaving independent input and recovery available.
3. The J313 tree declares SPI HID, SMC, AOP and a PCI Bluetooth function.
   Retain the firmware trackpad click mode unless an actuator exists. Do not
   apply the Neo MT7932 calibration list or require DockChannel for J313 input.
   Load USB host support before optional peripheral probes. Recheck wake settings
   for external HID and the internal keyboard after sleep.
4. Queue display suppliers and DCP without blocking root mount. Separate the
   render-only GPU from the display card. Keep thermal ownership with the
   kernel and SMC. Do not copy the donor's blanket PCIe power defaults or
   another board's fan and lid settings. Check battery reporting, brightness,
   wake and thermal limits on the machine before enabling policy.
5. Keep ANS discovery separate from modeled storage. Laputa owns generation
   selection, XFS state and rollback. The donor's Limine confirmation, keyring,
   splash and greeter hooks do not confirm a Laputa boot.
6. Keep internal speaker routes disabled. The donor requires provisioning,
   self-check, profile activation, switch test and supervision. No ALSA fixture,
   USB headset or software DSP result authorizes bypassing a protection step.

Run `XSH_MODULE_PATH="$PWD" xsht test tests/firmware_test.xsh` for private
host fixtures. The donor's `docs/vendor-firmware.md`, `packages/aurora-firmware/`,
`packages/aurora-system-fixes/`, `packages/aurora-boot/aurora-early-kms` and
`packages/speakerguardd-v2/PKGBUILD` define the ordering and safety references.
