# shellcheck shell=bash
# Sourced by run_part_cells.sh, every_layer_is_in_a_part.sh and runner_steps_cite_the_specs_of_their_cells.sh.
# The phases of a part's cells in the order the cluster job reaches them: before the cluster exists, after the Flux
# controllers and before the candidate is reconciled, and after the part's layers are Ready. The `after` of a cell in
# PARTS_FILE names one, and the last is the default.
CELL_PHASES=(before-cluster before-reconcile after-reconcile)
DEFAULT_CELL_PHASE=after-reconcile
