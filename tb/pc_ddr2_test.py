#!/usr/bin/env python3
"""
PC <-> Nexys A7 DDR2 UART test.
Packet:
  WRITE: 'W' + 3-byte big-endian byte address + 1-byte length + payload
  READ : 'R' + 3-byte big-endian byte address + 1-byte length
Write response: 0x06 ACK or 0x15 NAK.
Read response: exactly LEN raw bytes (no ACK prefix).
"""
import sys
import time
import serial

BAUD = 115200
TIMEOUT = 5
ACK = 0x06
NAK = 0x15
MAX_PACKET = 248
BASE_ADDR = 0x000020
TEST_LENGTHS = [8, 16, 24, 32, 64, 128, 248]


def validate(addr, length):
    if not (0 <= addr <= 0xFFFFFF):
        raise ValueError("Address must fit in 24 bits")
    if addr % 8:
        raise ValueError("Address must be 8-byte aligned")
    if not (8 <= length <= MAX_PACKET) or length % 8:
        raise ValueError("Length must be 8..248 and a multiple of 8")
    if addr + length > 0x1000000:
        raise ValueError("Address range exceeds 24-bit byte address space")


def read_exact(ser, count):
    data = bytearray()
    while len(data) < count:
        part = ser.read(count - len(data))
        if not part:
            raise TimeoutError(
                f"Timed out: expected {count} bytes, got {len(data)}"
            )
        data.extend(part)
    return bytes(data)


def write_ddr(ser, addr, payload):
    validate(addr, len(payload))
    packet = b'W' + addr.to_bytes(3, 'big') + bytes([len(payload)]) + payload
    ser.write(packet)
    ser.flush()

    response = read_exact(ser, 1)[0]
    if response == NAK:
        raise RuntimeError("FPGA returned NAK for WRITE")
    if response != ACK:
        raise RuntimeError(f"Unexpected WRITE response: 0x{response:02X}")


def read_ddr(ser, addr, length):
    validate(addr, length)
    packet = b'R' + addr.to_bytes(3, 'big') + bytes([length])
    ser.write(packet)
    ser.flush()
    return read_exact(ser, length)


def make_pattern(length, test_number):
    # Different pattern per test; useful for spotting stale/repeated chunks.
    return bytes(((i + test_number * 37) ^ 0xA5) & 0xFF for i in range(length))


def main():
    if len(sys.argv) != 2:
        print(f"Usage: python {sys.argv[0]} COM5")
        return 2

    port = sys.argv[1]
    passed = failed = 0

    try:
        with serial.Serial(port, BAUD, timeout=TIMEOUT, write_timeout=TIMEOUT) as ser:
            # Allow USB-UART/FPGA reset settling, then clear stale bytes.
            time.sleep(0.3)
            ser.reset_input_buffer()
            ser.reset_output_buffer()

            print(f"Connected to {port} at {BAUD} baud")
            for test_no, length in enumerate(TEST_LENGTHS):
                addr = BASE_ADDR + test_no * 0x100
                payload = make_pattern(length, test_no)
                print(f"\nTEST {test_no + 1}: addr=0x{addr:06X}, "
                      f"length={length} bytes, MIG user writes={length // 8}")

                write_ddr(ser, addr, payload)
                print("  WRITE: ACK")

                result = read_ddr(ser, addr, length)
                if result == payload:
                    print("  READ : exact match")
                    print("  PASS")
                    passed += 1
                else:
                    print("  READ : mismatch")
                    print("  Expected:", payload.hex())
                    print("  Actual  :", result.hex())
                    for i, (a, b) in enumerate(zip(payload, result)):
                        if a != b:
                            print(f"  First mismatch at offset {i}: "
                                  f"expected 0x{a:02X}, got 0x{b:02X}")
                            break
                    failed += 1

            print(f"\nSUMMARY: {passed} passed, {failed} failed")
            return 0 if failed == 0 else 1

    except Exception as exc:
        print(f"\nERROR: {exc}")
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
