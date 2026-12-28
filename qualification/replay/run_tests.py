import json
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from replay import (
    P_GET_BASE,
    P_NOP,
    P_PMGR_POWER_ENABLE,
    P_READ32,
    P_WRITE32,
    ReplayDevice,
    ReplayMismatch,
    VirtualProxy,
    frame_request,
    is_known_opcode,
    parse_request_frame,
)

FIXTURE = os.path.join(os.path.dirname(os.path.abspath(__file__)), "fixtures", "synthetic-t8103-v1.jsonl")

passed = []
failed = []


def check(name, fn):
    try:
        fn()
        passed.append(name)
        print(f"PASS {name}")
    except Exception as e:
        failed.append((name, e))
        print(f"FAIL {name}: {e}")


def load_fixture():
    with open(FIXTURE) as f:
        return [json.loads(line) for line in f if line.strip()]


def expect_mismatch(name, fn):
    def inner():
        try:
            fn()
        except ReplayMismatch:
            return
        raise AssertionError(f"{name}: expected ReplayMismatch")

    return inner


def main():
    events = load_fixture()
    requests = [e for e in events if e["type"] == "request"]

    def happy():
        dev = ReplayDevice(events)
        for req in requests:
            status, retval = dev.exchange(req["opcode"], req["args"])
            rep = [e for e in events if e["type"] == "reply"][requests.index(req)]
            assert status == rep["status"], (status, rep)
            assert retval == rep["retval"], (retval, rep)
        assert dev.exhausted()

    def error_injection():
        dev = ReplayDevice(events)
        for req in requests:
            status, _ = dev.exchange(req["opcode"], req["args"])
            if req["opcode"] == P_PMGR_POWER_ENABLE:
                assert status == -1, "recorded error reply must propagate as S_BADCMD"

    def out_of_order():
        dev = ReplayDevice(events)
        dev.exchange(requests[1]["opcode"], requests[1]["args"])

    def args_mismatch():
        dev = ReplayDevice(events)
        dev.exchange(P_READ32, [0xDEAD0000, 0, 0, 0, 0, 0])

    def unknown_opcode_rejected():
        vp = VirtualProxy()
        status, _ = vp.exchange(0xDEAD, [0] * 6)
        assert status == -1
        assert not is_known_opcode(0xDEAD)
        assert is_known_opcode(P_PMGR_POWER_ENABLE)

    def unknown_opcode_vs_replay():
        dev = ReplayDevice(events)
        dev.exchange(0xDEAD, [0] * 6)

    def virtual_readback_and_fault_injection():
        vp = VirtualProxy(fail_read_addrs={0xBAD0})
        assert vp.exchange(P_WRITE32, [0x200210000, 0xAB, 0, 0, 0, 0]) == (0, 0)
        assert vp.exchange(P_READ32, [0x200210000, 0, 0, 0, 0, 0]) == (0, 0xAB)
        assert vp.exchange(P_READ32, [0xBAD0, 0, 0, 0, 0, 0])[0] == -1
        assert vp.exchange(P_GET_BASE, [0] * 6) == (0, 0x100000000)

    def wire_checksum():
        frame = frame_request(P_NOP, [0] * 6)
        opcode, args = parse_request_frame(frame)
        assert opcode == P_NOP and args == [0] * 6
        bad = bytearray(frame)
        bad[10] ^= 0xFF
        try:
            parse_request_frame(bytes(bad))
        except ValueError:
            return
        raise AssertionError("corrupted frame must fail checksum")

    def bounds():
        vp = VirtualProxy()
        try:
            vp.exchange(P_NOP, [0] * 5)
        except ValueError:
            pass
        else:
            raise AssertionError("args len != 6 must be rejected")
        try:
            frame_request(P_NOP, [0] * 7)
        except ValueError:
            return
        raise AssertionError("frame_request args len != 6 must be rejected")

    check("replay-happy-path", happy)
    check("replay-error-injection-propagates", error_injection)
    check("replay-out-of-order-rejected", expect_mismatch("out-of-order", out_of_order))
    check("replay-args-mismatch-rejected", expect_mismatch("args-mismatch", args_mismatch))
    check("virtual-unknown-opcode-s-badcmd", unknown_opcode_rejected)
    check("replay-unknown-opcode-rejected", expect_mismatch("unknown", unknown_opcode_vs_replay))
    check("virtual-readback-fault-injection", virtual_readback_and_fault_injection)
    check("wire-checksum", wire_checksum)
    check("bounds-args-len", bounds)

    print(f"passed={len(passed)} failed={len(failed)}")
    return 1 if failed else 0


if __name__ == "__main__":
    raise SystemExit(main())
