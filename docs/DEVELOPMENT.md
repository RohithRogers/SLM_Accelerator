# Development and automated tests

## Local test run

The current fast test suite uses only Python's standard library. From the
repository root, run:

```powershell
python run_tests.py
```

or, on any platform:

```sh
python -m unittest discover -s tb -p 'test_*.py' -v
```

The ISA tests check the draft 128-bit field positions and widths, big-endian
byte serialization, round trips, invalid values, and agreement between the
reference opcode table and `README.md`.

## Git workflow

1. Create a focused branch from `main` (for example, `isa/field-layout`).
2. Make a small change and run the local test command above.
3. Commit the code and tests together with a descriptive message.
4. Push the branch and open a pull request to `main`.
5. The **Automated tests** GitHub Actions workflow runs for every push and pull
   request. Merge after it passes and the team has reviewed interface changes.

The workflow is the shared automated gate; a local test run does not prove that
GitHub Actions was triggered. S0.4's trigger criterion is met once this workflow
has run on a pushed test commit.

## ISA test boundary

`compiler/isa.py` is a reference for the current README draft. It does not
replace the Nexys-specific ISA v0.1 or settle the field meanings within the
112-bit payload. When the team freezes the ISA, update the reference module and
its tests from that agreed document. RTL simulation tests can be added to this
same workflow when the project selects and installs a simulator/toolchain.
