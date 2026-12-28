import struct

REQ_PROXY = 0x01AA55FF
CHECKSUM_INIT = 0xDEADBEEF
CHECKSUM_FINAL = 0xADDEDBAD
S_OK = 0
S_BADCMD = -1

KNOWN_RANGES = [
    (0x000, 0x016),
    (0x100, 0x118),
    (0x200, 0x207),
    (0x300, 0x314),
    (0x400, 0x401),
    (0x500, 0x50B),
    (0x600, 0x604),
    (0x700, 0x704),
    (0x800, 0x805),
    (0x900, 0x904),
    (0xA00, 0xA02),
    (0xB00, 0xB03),
    (0xC00, 0xC18),
    (0xD00, 0xD09),
    (0xE00, 0xE01),
    (0xF00, 0xF03),
    (0x1000, 0x1000),
    (0x1100, 0x1104),
    (0x1200, 0x1201),
    (0x1300, 0x1300),
    (0x1400, 0x1401),
]

P_NOP = 0x000
P_EXIT = 0x001
P_GET_BASE = 0x004
P_WRITE32 = 0x101
P_READ32 = 0x105
P_PMGR_POWER_ENABLE = 0x800


def is_known_opcode(opcode):
    return any(lo <= opcode <= hi for lo, hi in KNOWN_RANGES)


def checksum(data):
    total = CHECKSUM_INIT
    for b in data:
        total = ((total * 31337) + (b ^ 0x5A)) & 0xFFFFFFFF
    return total ^ CHECKSUM_FINAL


def frame_request(opcode, args):
    if len(args) != 6:
        raise ValueError("ProxyRequest requires exactly 6 args")
    body = struct.pack("<QQQQQQQ", opcode, *args)
    frame = struct.pack("<I", REQ_PROXY) + body
    return frame + struct.pack("<I", checksum(frame))


def parse_request_frame(frame):
    if len(frame) != 4 + 56 + 4:
        raise ValueError(f"bad frame length {len(frame)}")
    header = struct.unpack_from("<I", frame, 0)[0]
    if header != REQ_PROXY:
        raise ValueError(f"bad frame magic {header:#x}")
    want = struct.unpack_from("<I", frame, len(frame) - 4)[0]
    if want != checksum(frame[:-4]):
        raise ValueError("frame checksum mismatch")
    opcode, *args = struct.unpack("<QQQQQQQ", frame[4:60])
    return opcode, args


class ReplayMismatch(Exception):
    pass


class ReplayDevice:
    def __init__(self, events):
        self.pairs = []
        pending = None
        for ev in events:
            if ev["type"] == "request":
                if pending is not None:
                    raise ValueError("fixture: request without reply")
                pending = ev
            elif ev["type"] == "reply":
                if pending is None:
                    raise ValueError("fixture: reply without request")
                self.pairs.append((pending, ev))
                pending = None
            else:
                raise ValueError(f"fixture: unknown event type {ev['type']!r}")
        if pending is not None:
            raise ValueError("fixture: truncated final request")
        self.index = 0

    def exchange(self, opcode, args):
        if self.index >= len(self.pairs):
            raise ReplayMismatch(f"unexpected request opcode={opcode:#x}: fixture exhausted")
        req, rep = self.pairs[self.index]
        frame_opcode, frame_args = parse_request_frame(bytes.fromhex(req["frame_hex"]))
        if frame_opcode != req["opcode"] or frame_args != list(req["args"]):
            raise ReplayMismatch("fixture frame_hex disagrees with semantic request")
        if opcode != req["opcode"] or list(args) != list(req["args"]):
            raise ReplayMismatch(
                f"order/args mismatch at #{self.index}: "
                f"expected opcode={req['opcode']:#x} args={req['args']}, "
                f"got opcode={opcode:#x} args={list(args)}"
            )
        if rep["opcode"] != opcode:
            raise ReplayMismatch("reply opcode echo mismatch")
        if rep["status"] not in (S_OK, S_BADCMD):
            raise ReplayMismatch(f"invalid reply status {rep['status']}")
        self.index += 1
        return rep["status"], rep["retval"]

    def exhausted(self):
        return self.index == len(self.pairs)


class VirtualProxy:
    def __init__(self, base=0x100000000, fail_read_addrs=()):
        self.base = base
        self.mem = {}
        self.fail_read_addrs = set(fail_read_addrs)

    def exchange(self, opcode, args):
        if len(args) != 6:
            raise ValueError("ProxyRequest requires exactly 6 args")
        if opcode == P_NOP:
            return (S_OK, 0)
        if opcode == P_GET_BASE:
            return (S_OK, self.base)
        if opcode == P_READ32:
            if args[0] in self.fail_read_addrs:
                return (S_BADCMD, 0)
            return (S_OK, self.mem.get(args[0], 0))
        if opcode == P_WRITE32:
            self.mem[args[0]] = args[1] & 0xFFFFFFFF
            return (S_OK, 0)
        if opcode == P_EXIT:
            return (S_OK, args[0] if args[0] else 1)
        if is_known_opcode(opcode):
            return (S_OK, 0)
        return (S_BADCMD, 0)
