"""Fast software checks for the currently documented draft ISA."""

import re
import sys
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "compiler"))

from isa import Instruction, OPCODES, decode, encode, from_bytes, to_bytes  # noqa: E402


class IsaTests(unittest.TestCase):
    def test_opcode_table_matches_readme(self):
        readme = (ROOT / "README.md").read_text(encoding="utf-8")
        table = readme.split("| Opcode | Mnemonic | Queue |", 1)[1].split("\n\n", 1)[0]
        documented = {
            mnemonic: int(code, 16)
            for code, mnemonic in re.findall(r"\|\s*`0x([0-9A-Fa-f]+)`\s*\|\s*([A-Z_]+)\s*\|", table)
        }
        self.assertEqual(documented, OPCODES)

    def test_documented_fields_pack_to_expected_positions(self):
        instruction = Instruction(0x30, dependencies=0xA, subopcode=0x5, payload=(1 << 112) - 1)
        expected = (0x30 << 120) | (0xA << 116) | (0x5 << 112) | ((1 << 112) - 1)
        self.assertEqual(encode(instruction), expected)
        self.assertEqual(decode(expected), instruction)

    def test_all_documented_opcodes_round_trip(self):
        for opcode in OPCODES.values():
            with self.subTest(opcode=opcode):
                instruction = Instruction(opcode, dependencies=0xF, subopcode=0xE,
                                          payload=0x123456789ABCDEF)
                self.assertEqual(decode(encode(instruction)), instruction)

    def test_byte_serialization_is_big_endian(self):
        instruction = Instruction(0x01, dependencies=2, subopcode=3, payload=0x1234)
        raw = to_bytes(instruction)
        self.assertEqual(len(raw), 16)
        self.assertEqual(raw[0], 0x01)
        self.assertEqual(raw[1] >> 4, 2)
        self.assertEqual(raw[1] & 0xF, 3)
        self.assertEqual(from_bytes(raw), instruction)

    def test_rejects_out_of_range_fields_and_wrong_word_sizes(self):
        for instruction in (
            Instruction(0x100), Instruction(1, dependencies=16),
            Instruction(1, subopcode=16), Instruction(1, payload=1 << 112),
        ):
            with self.subTest(instruction=instruction), self.assertRaises(ValueError):
                encode(instruction)
        for word in (-1, 1 << 128):
            with self.subTest(word=word), self.assertRaises(ValueError):
                decode(word)
        for raw in (b"", bytes(15), bytes(17)):
            with self.subTest(length=len(raw)), self.assertRaises(ValueError):
                from_bytes(raw)


if __name__ == "__main__":
    unittest.main(verbosity=2)
