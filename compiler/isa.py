"""Reference helpers for the draft 128-bit accelerator instruction format.

The opcode values and fields mirror the current top-level README. Nexys-specific
field allocation is still under discussion; keep this module in sync when the
ISA document is revised.
"""

from dataclasses import dataclass

INSTRUCTION_BITS = 128
INSTRUCTION_BYTES = INSTRUCTION_BITS // 8
OPCODE_SHIFT = 120
DEPENDENCY_SHIFT = 116
SUBOPCODE_SHIFT = 112
PAYLOAD_BITS = 112

OPCODES = {
    "LD_W": 0x01,
    "LD_A": 0x02,
    "LD_KV": 0x03,
    "ST_A": 0x04,
    "ST_KV": 0x05,
    "GEMM": 0x10,
    "GEMV": 0x11,
    "REQ": 0x20,
    "VOP": 0x30,
    "ATTN": 0x40,
    "LOOP": 0x50,
    "SYNC": 0x51,
    "IRQ": 0x52,
    "HALT": 0x53,
    "SETREG": 0x60,
}


@dataclass(frozen=True)
class Instruction:
    opcode: int
    dependencies: int = 0
    subopcode: int = 0
    payload: int = 0


def encode(instruction: Instruction) -> int:
    """Pack one instruction into an unsigned 128-bit integer."""
    limits = (("opcode", instruction.opcode, 8),
              ("dependencies", instruction.dependencies, 4),
              ("subopcode", instruction.subopcode, 4),
              ("payload", instruction.payload, PAYLOAD_BITS))
    for name, value, width in limits:
        if not isinstance(value, int) or not 0 <= value < (1 << width):
            raise ValueError(f"{name} must be an integer in [0, 2^{width})")
    return ((instruction.opcode << OPCODE_SHIFT)
            | (instruction.dependencies << DEPENDENCY_SHIFT)
            | (instruction.subopcode << SUBOPCODE_SHIFT)
            | instruction.payload)


def decode(word: int) -> Instruction:
    """Unpack an unsigned 128-bit integer into instruction fields."""
    if not isinstance(word, int) or not 0 <= word < (1 << INSTRUCTION_BITS):
        raise ValueError("word must be an unsigned 128-bit integer")
    return Instruction(
        opcode=(word >> OPCODE_SHIFT) & 0xFF,
        dependencies=(word >> DEPENDENCY_SHIFT) & 0xF,
        subopcode=(word >> SUBOPCODE_SHIFT) & 0xF,
        payload=word & ((1 << PAYLOAD_BITS) - 1),
    )


def to_bytes(instruction: Instruction) -> bytes:
    """Serialize in big-endian order (opcode occupies byte 0)."""
    return encode(instruction).to_bytes(INSTRUCTION_BYTES, "big")


def from_bytes(data: bytes) -> Instruction:
    if len(data) != INSTRUCTION_BYTES:
        raise ValueError(f"instruction must contain exactly {INSTRUCTION_BYTES} bytes")
    return decode(int.from_bytes(data, "big"))
