# OpenLane 2 plugin for this project. OpenLane imports any module named
# openlane_plugin_* on its Python path (openlane/plugins.py); put
# asic/flow on PYTHONPATH and select a step here from a config's
# meta.substituting_steps.
import os

__version__ = "0.4.0"

from openlane.steps import Step
from openlane.steps.openroad import CTS


@Step.factory.register()
class BalancedCTS(CTS):
    """
    OpenLane's OpenROAD.CTS with ``clock_tree_synthesis -balance_levels``,
    which balances tree levels across clock-gate cells (the latch register
    file's per-register dlclkp gates). Same variables, inputs and outputs
    as OpenROAD.CTS; only the script differs (cts_balanced.tcl).
    """

    id = "RiscvCpu.BalancedCTS"
    name = "Clock Tree Synthesis (level-balanced)"

    def get_script_path(self):
        return os.path.join(os.path.dirname(__file__), "cts_balanced.tcl")


# --- Electrical (design) repair across all signoff corners -------------
#
# OpenLane's resizer steps all optimize against RSZ_CORNERS. Timing
# repair needs that limited to the corners the clock target applies to
# (TT for setup, FF for hold); otherwise setup repair chases the slow
# corner's -5ns at a 5ns clock. But max-slew / max-cap / max-fanout are
# electrical limits that must hold at every corner, and the slow corner
# is where slews are worst (694 cell pins over max_transition there,
# 2026-10-30, against 44 at TT). These two steps are OpenLane's own
# design-repair steps with their corner list taken from
# DESIGN_REPAIR_CORNERS instead (falling back to STA_CORNERS).
from typing import List, Optional

from openlane.config import Variable
from openlane.steps.openroad import RepairDesignPostGPL, RepairDesignPostGRT

_design_repair_corners = Variable(
    "DESIGN_REPAIR_CORNERS",
    Optional[List[str]],
    "Corners whose libraries electrical design repair (slew/cap/fanout) "
    "checks against. If unspecified, STA_CORNERS is used.",
)


@Step.factory.register()
class SRAMClockCTS(CTS):
    """OpenROAD.CTS, then a larger buffer on any clock branch that feeds three
    or more SRAMs (cts_sram.tcl): one missed the slew limit at SS. With
    CLOCK_TREE=<net> in the environment, clock_tree.tcl builds that net's tree."""

    id = "RiscvCpu.SRAMClockCTS"
    name = "Clock Tree Synthesis (SRAM branches upsized)"

    def get_script_path(self):
        return os.path.join(os.path.dirname(__file__), "cts_sram.tcl")

    def run(self, state_in, **kwargs):
        kwargs, env = self.extract_env(kwargs)
        env["CLOCK_TREE_SCRIPT"] = os.path.join(os.path.dirname(__file__), "clock_tree.tcl")
        return super().run(state_in, env=env, **kwargs)


@Step.factory.register()
class AllCornerRepairDesignPostGPL(RepairDesignPostGPL):
    id = "RiscvCpu.AllCornerRepairDesignPostGPL"
    name = "Repair Design (Post-Global Placement, all corners)"
    config_vars = RepairDesignPostGPL.config_vars + [_design_repair_corners]

    def run(self, state_in, **kwargs):
        if self.config["DESIGN_REPAIR_CORNERS"] is None:
            kwargs["corners_key"] = "STA_CORNERS"
        else:
            kwargs["corners_key"] = "DESIGN_REPAIR_CORNERS"
        return super().run(state_in, **kwargs)


@Step.factory.register()
class AllCornerRepairDesignPostGRT(RepairDesignPostGRT):
    id = "RiscvCpu.AllCornerRepairDesignPostGRT"
    name = "Repair Design (Post-Global Routing, all corners)"
    config_vars = RepairDesignPostGRT.config_vars + [_design_repair_corners]

    def run(self, state_in, **kwargs):
        if self.config["DESIGN_REPAIR_CORNERS"] is None:
            kwargs["corners_key"] = "STA_CORNERS"
        else:
            kwargs["corners_key"] = "DESIGN_REPAIR_CORNERS"
        return super().run(state_in, **kwargs)


# --- Post-route antenna repair -------------------------------------------
from openlane.steps.openroad import DetailedRouting

_drt_antenna_iters = Variable(
    "DRT_ANTENNA_REPAIR_ITERS",
    int,
    "Maximum rounds of post-route antenna repair (diodes on the nets that "
    "still violate after detailed routing, then incremental re-routing).",
    default=5,
)


@Step.factory.register()
class DetailedRoutingAntennaRepair(DetailedRouting):
    """
    OpenLane's OpenROAD.DetailedRouting followed by post-route antenna
    repair (drt_antenna.tcl). Same inputs and outputs.
    """

    id = "RiscvCpu.DetailedRoutingAntennaRepair"
    name = "Detailed Routing (with post-route antenna repair)"
    config_vars = DetailedRouting.config_vars + [_drt_antenna_iters]

    def get_script_path(self):
        return os.path.join(os.path.dirname(__file__), "drt_antenna.tcl")

    def run(self, state_in, **kwargs):
        kwargs, env = self.extract_env(kwargs)
        env["ROUTED_EDITS_SCRIPT"] = os.path.join(os.path.dirname(__file__), "routed_edits.tcl")
        return super().run(state_in, env=env, **kwargs)


# --- Hold repair without setup repair --------------------------------------
from openlane.steps.openroad import ResizerTimingPostGRT


@Step.factory.register()
class TimingPostGRT(ResizerTimingPostGRT):
    """
    OpenROAD.ResizerTimingPostGRT; with HOLD_ONLY=1 in the environment only its
    hold repair (timing_postgrt.tcl). The setup repair copies cells after the
    electrical repair, and some then miss the slew limit
    (asic/caravel_wrapper/run_accel.sh).
    """

    id = "RiscvCpu.TimingPostGRT"
    name = "Resizer Timing (Post-Global Routing, hold only on request)"

    def get_script_path(self):
        return os.path.join(os.path.dirname(__file__), "timing_postgrt.tcl")

    def run(self, state_in, **kwargs):
        kwargs, env = self.extract_env(kwargs)
        env["LAYOUT_EDITS_SCRIPT"] = os.path.join(os.path.dirname(__file__), "layout_edits.tcl")
        return super().run(state_in, env=env, **kwargs)


# --- Reading Magic's feedback file in linear time ----------------------------
# OpenLane's DRC.from_magic_feedback copies the rest of the file for every entry:
# 10 minutes of Magic.SpiceExtraction on the whole chip (130,000 entries).
# Same results, one pass.
import shlex
from decimal import Decimal

from openlane.common import drc as _drc


def _from_magic_feedback(cls, feedback, cif_scale, module):
    words = iter(shlex.shlex(feedback.read(), posix=True))
    violations, box, count = {}, None, 0
    try:
        for word in words:
            if word == "box":
                box = tuple(Decimal(next(words)) * cif_scale for _ in range(4))
                count += 1
            elif word == "feedback":
                sub = next(words)
                if sub != "add":
                    raise ValueError(f"Unsupported feedback subcommand {sub}")
                rule = next(words)
                next(words)
                if box is None:
                    raise ValueError("Attempted to add feedback without a box selected")
                if rule not in violations:
                    layer, num = "UNKNOWN", f"UNKNOWN{len(violations)}"
                    if "Illegal overlap" in rule:
                        num = "ILLEGAL_OVERLAP"
                        if match := _drc.illegal_overlap_rx.search(rule):
                            layer = "-".join((match[1], match[2]))
                    violations[rule] = _drc.Violation([(layer, num)], rule, [])
                violations[rule].bounding_boxes.append(box)
    except StopIteration:
        raise ValueError("Magic's feedback file ends inside a command") from None
    return cls(module, {v.category_name: v for v in violations.values()}), count


_drc.DRC.from_magic_feedback = classmethod(_from_magic_feedback)
