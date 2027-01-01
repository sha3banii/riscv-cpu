# Submitting to ChipFoundry

Nothing here has been sent. Dates and prices: `CLAUDE.md`, "ChipFoundry". Steps read from their command-line tool
(`cf`, version 2.8.0) and their project template on GitHub, 2027-01-01.

## The folder

```
asic/caravel_wrapper/make_submission.sh <run dir of the final layout> <out dir>
```
makes the project folder in their layout, and a README for it. Their `cf push` uploads three files over SFTP or HTTPS:
the layout (`gds/user_project_wrapper.gds`, 313MB), `verilog/rtl/user_defines.v` and `.cf/project.json`.
The layout is not compressed, as their newest checker crashes on a compressed one (found here 2027-01-01).
**Don't use `cf push --remote`:** it takes the files from GitHub, and the layout contains ChipFoundry's SRAM, which must
not be on a public repository.

## Their checklist

| Item | State |
|---|---|
| Top is named `user_project_wrapper`, pins as in their template | yes (precheck) |
| Whole-chip simulation with the source and with the gates | both pass (`docs/caravel_soc.md`) |
| Layout matches the netlist, design rules | yes, except their optional Magic check, which reports 140 places, all inside their SRAM |
| Precheck | passes on this folder: 15 of 15 required checks (cf-precheck 1.4.0, 2027-01-01) |
| README for the project | written by the script |

## Steps, all by the owner

1. Create an account, reserve ($500, not refunded), accept the terms.
2. In the folder: `cf login`, then `cf init` (name, type `digital`, shuttle; leave the GitHub address empty).
3. Put an SSH key on the account, or use `cf push --https`.
4. `cf push --dry-run`: must list the three files above and nothing else. Then `cf push`, and `cf submit` for their review.
5. Read their report (`cf view-tapeout-report`), then `cf confirm`: the final word.
