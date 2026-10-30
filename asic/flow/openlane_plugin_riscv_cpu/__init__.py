# OpenLane 2 plugin for this project. OpenLane imports any module named
# openlane_plugin_* on its Python path (openlane/plugins.py); put
# asic/flow on PYTHONPATH and select a step here from a config's
# meta.substituting_steps.
import os

__version__ = "0.1.0"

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
