# uvm-agent

UVM verification-environment skill. Canonical name: `uvm-env`.

Load [`uvm-env/SKILL.md`](uvm-env/SKILL.md). Cursor also discovers it via `.cursor/skills/uvm-env`.

## How another skill calls it

1. Load the skill named `uvm-env` (read `uvm-env/SKILL.md` and follow it).
2. Review an existing environment:
   `python uvm-env/scripts/uvm_review.py <proj>/tb --strict`
3. Build, run, check, or regress:
   `python uvm-env/scripts/uvm_run.py --help`
4. Run the DV task loop only after the caller has given the requirement, the test goal, and the authorization scope. The caller may be a person or a parent agent. If any of these is missing, stop and ask the caller; do not treat them as already approved:
   follow `uvm-env/references/dv-flow.md`. Final sign-off stays with the caller. This skill does not supply it. Architecture decisions already given by the caller are reused; missing ones stop and ask the caller.

Steps 2 and 3 remain available on their own. They are not the DV task loop.

This skill covers IP-level and above UVM environments. When it is used, debugging follows this skill's `messaging-debug.md` and the DV-loop Debug Engineer. Module-level work or directed testbenches outside this skill are left to the caller to decide the next step. Sign-off stays with the caller. The caller may be a person or a parent agent.
