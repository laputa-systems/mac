# reims-vgpu protocol review

This is a bounded review of reusable ideas in
[steelbrain/reims-vgpu](https://github.com/steelbrain/reims-vgpu) at
`80f07abc2815583f16d364547a2ee9071a18519b` (2026-12-30), from the repository's
published design documents and wire header. Only the documents were read. No
code was reused; the repository is GPL-2.0-or-later OR LGPL-3.0-or-later.

## What reims-vgpu is and is not

reims-vgpu is a custom QEMU PCI display device (vendor:device `1234:5247`)
with its own guest-side macOS kexts and Metal bundle and a host library that
runs the streamed Metal calls on Vulkan through metal2vulkan. It is a virtual
GPU for macOS guests, not an emulator of Apple GPU hardware. It implements no
AGX register interface, no Apple AGX UAPI used by Aurora's native Rust GPU
driver or Mesa Honeykrisp, no DCP, and none of the kernel DMA-BUF or scanout
contracts. Adopting it would not execute our driver and would prove nothing
about AGX, DCP, DMA-BUF handling or physical scanout. It is a supplemental
research reference only. The Mesa DRM shim, virtio graphics and physical
hardware qualification strategy stay unchanged.

## Reusable ideas

### Shared graphics buffers and resource lifetime

reims-vgpu reaches guest RAM only through the host's mapping of it and never
holds a Rust reference into guest memory. Handles are not `Clone`; another
reference is an explicit retain and `Drop` is the release. Each guest process
is a context with its own resources, queues and address and ID space.
Resources are allocated as a few large host blocks, imported into Vulkan once
and sub-allocated by the guest. Surface page caches carry generations and are
refilled around command buffers that may write them.

Our layout already assigns that boundary to the Linux DRM and DMA-BUF
contracts, Mesa, and the virtio-gpu and virgl device models. `mac` owns no
transport in which to change a handle or lifetime rule. The Mesa DRM shim is
a no-op UAPI used only for AGX compiler tests; it does not model resources.
This idea informs a future host-side protocol model if one is ever authorised,
and has no change here.

### Asynchronous command submission and completion

reims-vgpu gives each command queue a submission ring and a completion ring.
The host polls the busy ring and the guest rings a doorbell after the host
marks the ring idle. Each ring has its own host worker. Completion records
carry a sequence number, status, Metal error and GPU times. Interrupts fire
only when the guest armed one, over several MSI-X vectors. Ordering ops and
queue barriers carry cross-queue constraints explicitly.

The virtual path already gets this from virtio-gpu queues and virgl, and the
native path is the Aurora Linux driver's AGX ring contract. `mac` does not
implement either. No change here.

### Shader translation and compilation caching

reims-vgpu crosses the boundary at Metal: the guest's AIR crosses once, named
by its SHA-256, with each pipeline's descriptor and function constants. The
host runtime keeps its translation cache in a per-user cache directory
(`reims-vgpu-rt`) and the host driver keeps its own compile caches. The
repository measured both. On an RTX 2080 host, a first boot with an empty
cache against a warm second boot went from 12.5 s to 3.7 s of summed pipeline
creation and 2.8 s to 0.45 s of summed translation. On an M3 Max under HVF
with macOS 27.0.1, Apple's compiler service received 640 requests with a 30.5 s
longest compile and 45.8 s to the first IOSurface on the first boot, against
94 requests, 3.5 s and 12.8 s on the second boot (measured 2026-12-22; other
jobs ran on the host).

We do not translate Metal. Mesa's AGX compiler is the donor and has its own
caches. But the virtual desktop tests render through host Mesa and virgl, so
host shader and pipeline cache state can change apparent boot time in the same
way. That is a measurement constraint for
[VM checkpoints](vm-checkpoints.md#risks-and-measurements), not a new
component to build.

### Host-independent graphics transport

reims-vgpu defines one wire format in the host crate, generates a C header
from it, pins every record size in a size table and checks the header compiles
as C11 and C++17 without warnings. A C API isolates QEMU's device from the
library, and the core is generic over the host platform. Wire changes move
either a negotiated feature bit or the wire version, and a guest of another
version leaves the device.

`mac` owns no GPU transport. virtio-gpu is the host-independent virtual
transport, and the native path is the Apple hardware contract. The practice of
one versioned wire definition with checked layouts could inform a future
narrow DCP or RTKit protocol fixture, which the roadmap admits only under a
separate decision to expand DCP work. No ticket is filed for that.

### Headless graphics testing

reims-vgpu's `core::testkit` is a `FakePlatform` that models Metal objects,
logs the calls whose order is observable and scripts raises, errors and crashes
without a GPU. Tests assert guest-visible bytes, MMIO reads, interrupts, host
calls in order and object release order. A no-GPU test profile excludes tests
that need a real device, the header layout is compiled as C11 and C++17, and
the repository tags claims measured, read, cited or unknown. VM boots remain
the only check of what a guest's frameworks choose from the device.

Our qualification already keeps these separations: the no-op DRM shim and
host compiler checks cover the AGX3 compiler, including all 3,208 `agx_tests`
cases on x86_64 without a GPU; the ARM64 Mesa runtime probe runs under QEMU
user with a test shim; virtual desktop tests use virtio 2D or virgl; physical
AGX and DCP claims require hardware and remain outstanding. The tag discipline
matches our `pass_build`, `pass_virtual` and `pass_hardware` receipts. Nothing
new is adopted here.

## Verdict

reims-vgpu is a well-documented reference for how a virtual GPU protocol can
be versioned, tested without a GPU and saved across VM suspend, including
binding a saved device image to the GPU, driver and build before load
(reims-vgpu's `docs/architecture.md` section 15.5 and `docs/qemu.md`
"Migration, and its known limit"). None of its protocol or code should
replace our virtio, Mesa DRM-shim or native Apple DRM strategy. No follow-up
ticket is needed. Its shader-cache measurement is the one input that changes
an active plan, and it is recorded in the checkpoint scope above.
