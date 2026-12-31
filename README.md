# uvm-agent

UVM verification-environment skill. Canonical name: `uvm-env`.

Load [`uvm-env/SKILL.md`](uvm-env/SKILL.md). Cursor also discovers it via `.cursor/skills/uvm-env`.

## How another skill calls it

1. Load the skill named `uvm-env` (read `uvm-env/SKILL.md` and follow it).
2. Review an existing environment:
   `python uvm-env/scripts/uvm_review.py <proj>/tb --strict`
3. Build, run, check, or regress:
   `python uvm-env/scripts/uvm_run.py --help`

This skill is the sixth `writing-hdl` specialist for IP-level and above UVM environments. Module-level directed testbenches stay with `hdl-verify`.
